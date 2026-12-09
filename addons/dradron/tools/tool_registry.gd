@tool
extends RefCounted
## Single source of truth for every tool. The chat agent reads schemas from here and the
## bridge serves `list_tools` from here, so the MCP server never hard-codes a tool.
##
## list() returns the tools offered to the model under the current tool profile (Settings >
## Tools); list_all() returns every tool. Hidden tools are still callable via call_tool.

const Settings = preload("../settings.gd")

const PROFILE_SMART := "smart"
const PROFILE_ALL := "all"
const CLASS_SCAN_TTL_MS := 30000
const CLASS_SCAN_MAX_FILES := 3000

var _tools: Dictionary = {}  # name -> ToolBase
var _order: Array[String] = []
var _groups: Array = []  # keeps group objects (and their undo callbacks) alive
var _group_of: Dictionary = {}  # tool name -> group
var _classes: Dictionary = {}
var _classes_at := -CLASS_SCAN_TTL_MS


func register(tool: RefCounted, group: RefCounted = null) -> void:
	if _tools.has(tool.name):
		push_warning("Dradron: duplicate tool '%s' ignored" % tool.name)
		return
	_tools[tool.name] = tool
	_order.append(tool.name)
	if group != null:
		_group_of[tool.name] = group


func register_group(group: RefCounted) -> void:
	_groups.append(group)
	for tool: RefCounted in group.get_tools():
		register(tool, group)


func get_tool(tool_name: String) -> RefCounted:
	return _tools.get(tool_name)


func has_tool(tool_name: String) -> bool:
	return _tools.has(tool_name)


## Every tool name, listed or not.
func names() -> Array[String]:
	return _order.duplicate()


## Tools offered to the model under the current profile.
func list() -> Array:
	var out: Array = []
	var names := listed_names()
	for n in names:
		var d: Dictionary = _tools[n].to_dict()
		if n == "find_tools" and names.size() < _order.size():
			d["description"] = str(d.description) + " Groups not listed now (pass as group): " + ", ".join(_hidden_group_ids()) + "."
		out.append(d)
	return out


func _hidden_group_ids() -> PackedStringArray:
	var out := PackedStringArray()
	for g in _groups:
		if not is_group_listed(g):
			out.append(g.group_id())
	return out


func list_all() -> Array:
	var out: Array = []
	for n in _order:
		out.append(_tools[n].to_dict())
	return out


func listed_names() -> Array[String]:
	if str(Settings.get_value("tools/profile")) == PROFILE_ALL:
		return names()
	var on := {}
	for g in _groups:
		on[g] = is_group_listed(g)
	var out: Array[String] = []
	for n in _order:
		var g: RefCounted = _group_of.get(n)
		if g == null or on[g]:
			out.append(n)
	return out


func groups() -> Array:
	return _groups.duplicate()


func group_of(tool_name: String) -> RefCounted:
	return _group_of.get(tool_name)


func tools_of(group: RefCounted) -> Array[String]:
	var out: Array[String] = []
	for n in _order:
		if _group_of.get(n) == group:
			out.append(n)
	return out


## Settings > Tools override for an optional group: "auto" (default), "on" or "off".
static func group_mode(group_id: String) -> String:
	var overrides: Variant = Settings.get_value("tools/groups")
	if typeof(overrides) == TYPE_DICTIONARY:
		return str((overrides as Dictionary).get(group_id, "auto"))
	return "auto"


## Core groups a local model does without (they stay reachable through find_tools): each listed
## tool costs context that a small local window cannot spare.
const LOCAL_SKIP := ["git", "web", "editor", "vision"]


func is_group_listed(group: RefCounted) -> bool:
	if str(Settings.get_value("tools/profile")) == PROFILE_ALL:
		return true
	var mode := group_mode(group.group_id())
	if mode == "on":
		return true
	if mode == "off" and not group.is_core():
		return false
	if Settings.is_local_model():
		# Lean set for local models: the core groups only, minus a few.
		return group.is_core() and not group.group_id() in LOCAL_SKIP
	if group.is_core():
		return true
	return group.is_relevant(project_classes())


## Node types and script bases used anywhere in the project (scenes and scripts, addons
## excluded). Cached for a short time; used to decide which optional groups are relevant.
func project_classes() -> Dictionary:
	if Time.get_ticks_msec() - _classes_at < CLASS_SCAN_TTL_MS:
		return _classes
	_classes_at = Time.get_ticks_msec()
	_classes = {}
	var files: Array = []
	_collect("res://", files)
	var type_re := RegEx.create_from_string("type=\"([A-Za-z0-9_]+)\"")
	var extends_re := RegEx.create_from_string("(?m)^extends\\s+([A-Za-z0-9_]+)")
	for f: String in files:
		var text := FileAccess.get_file_as_string(f)
		var re := type_re if f.ends_with(".tscn") else extends_re
		for m in re.search_all(text):
			_classes[m.get_string(1)] = true
	return _classes


static func _collect(dir: String, out: Array) -> void:
	if out.size() >= CLASS_SCAN_MAX_FILES:
		return
	var da := DirAccess.open(dir)
	if da == null:
		return
	for f in da.get_files():
		if f.ends_with(".tscn") or f.ends_with(".gd"):
			out.append(dir.path_join(f))
	for sub in da.get_directories():
		var p := dir.path_join(sub)
		if sub.begins_with(".") or p == "res://addons" or FileAccess.file_exists(p.path_join(".gdignore")):
			continue
		_collect(p, out)


func clear() -> void:
	_tools.clear()
	_order.clear()
	_groups.clear()
	_group_of.clear()
