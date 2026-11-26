@tool
extends RefCounted
## Runs tools from the registry for both the chat agent ("chat") and MCP clients ("mcp").
## Validates arguments against the tool's schema, asks for approval when the policy requires
## it, and normalises every result to { ok, result, error[, images] }.

const Settings = preload("../settings.gd")
const ToolBase = preload("tool_base.gd")
const DiskSync = preload("disk_sync.gd")

const SOURCE_CHAT := "chat"
const SOURCE_MCP := "mcp"
## Calls made by the dock's own Claude Code session ("Claude subscription" mode); they follow
## the chat approval rules because the user is chatting in the dock.
const SOURCE_CLAUDE_CODE := "claude_code"

const DECISION_APPROVE := "approve"
const DECISION_REJECT := "reject"
const DECISION_ALWAYS := "always"

signal tool_started(info: Dictionary)
signal tool_finished(info: Dictionary, result: Dictionary)

var registry: RefCounted
## Callable(info: Dictionary) -> String (may be a coroutine). info has
## { id, name, arguments, source }. Unset means "approve".
var approval_handler: Callable
var _session_allowed: Dictionary = {}  # tool name -> true ("Always allow this session")
var _next_id := 0


func _init(p_registry: RefCounted) -> void:
	registry = p_registry


func reset_session_approvals() -> void:
	_session_allowed.clear()


func needs_approval(tool: RefCounted, source: String) -> bool:
	if not tool.is_write() or _session_allowed.has(tool.name):
		return false
	if source == SOURCE_MCP:
		return bool(Settings.get_value("bridge/require_approval"))
	if tool.dangerous:
		return not bool(Settings.get_value("auto_approve_dangerous"))
	return not bool(Settings.get_value("auto_approve"))


## Executes one tool call. `call_id` lets the UI match the call to an existing card.
func execute(tool_name: String, arguments: Variant, source: String = SOURCE_CHAT, call_id: String = "") -> Dictionary:
	if call_id == "":
		_next_id += 1
		call_id = "%s-%d" % [source, _next_id]
	# call_tool runs another tool by name (see meta_tools.gd); unwrap it so approvals, cards and
	# results are those of the real tool.
	if tool_name == "call_tool" and typeof(arguments) == TYPE_DICTIONARY:
		tool_name = str(arguments.get("name", ""))
		arguments = arguments.get("arguments", {})
		if tool_name == "call_tool":
			return _finish({"id": call_id, "name": tool_name, "arguments": arguments, "source": source}, ToolBase.fail("call_tool cannot call itself."))
	var info := {"id": call_id, "name": tool_name, "arguments": arguments, "source": source}
	var tool: RefCounted = registry.get_tool(tool_name)
	if tool == null:
		return _finish(info, ToolBase.fail("Unknown tool '%s'." % tool_name))
	if arguments == null:
		arguments = {}
	if typeof(arguments) != TYPE_DICTIONARY:
		return _finish(info, ToolBase.fail("Tool arguments must be a JSON object."))
	var args: Dictionary = (arguments as Dictionary).duplicate(true)
	var problem := validate_args(tool.input_schema, args)
	if problem != "":
		return _finish(info, ToolBase.fail("Invalid arguments: " + problem))
	info["arguments"] = args
	info["kind"] = tool.kind
	if needs_approval(tool, source) and approval_handler.is_valid():
		info["needs_approval"] = true
		var decision: String = await approval_handler.call(info)
		if decision == DECISION_ALWAYS:
			_session_allowed[tool.name] = true
		elif decision != DECISION_APPROVE:
			return _finish(info, ToolBase.fail("The user rejected this %s call." % tool.name))
	tool_started.emit(info)
	var dialogs_before := editor_dialogs()
	var disk_before := DiskSync.snapshot() if tool.kind == ToolBase.KIND_WRITE else {}
	if tool.kind == ToolBase.KIND_WRITE:
		DiskSync.tools_running += 1
	var result: Variant = await tool.handler.call(args)
	if tool.kind == ToolBase.KIND_WRITE:
		DiskSync.tools_running = maxi(0, DiskSync.tools_running - 1)
	if typeof(result) != TYPE_DICTIONARY or not result.has("ok"):
		result = ToolBase.fail("The tool failed unexpectedly; see the editor Output panel for details.")
	_attach_new_dialogs(result, dialogs_before)
	if tool.kind == ToolBase.KIND_WRITE:
		var closed := close_missing_scene_tabs()
		var reloaded := DiskSync.sync(disk_before)
		if typeof(result.get("result")) == TYPE_DICTIONARY:
			if not closed.is_empty():
				result.result["closed_scene_tabs"] = closed
			if not reloaded.is_empty():
				result.result["reloaded_in_editor"] = reloaded
	return _finish(info, result)


## Closes editor tabs of scenes whose file is gone (deleted or moved, e.g. by a terminal
## command). Godot marks such a tab unsaved and, before every run of the game, asks "Save
## Scene As" for it, which stops the run until someone answers. Returns the closed paths.
static func close_missing_scene_tabs() -> PackedStringArray:
	var gone := PackedStringArray()
	for path in EditorInterface.get_open_scenes():
		if path.begins_with("res://") and not FileAccess.file_exists(path):
			gone.append(path)
	# EditorInterface.close_scene() arrived in Godot 4.4 (called by name so 4.3 still compiles).
	if gone.is_empty() or not EditorInterface.has_method("close_scene"):
		return PackedStringArray()
	var root := EditorInterface.get_edited_scene_root()
	var current := root.scene_file_path if root != null else ""
	var closed := PackedStringArray()
	for path in gone:
		EditorInterface.open_scene_from_path(path)  # an open scene's tab is selected, even if its file is gone
		var tab_root := EditorInterface.get_edited_scene_root()
		if tab_root != null and tab_root.scene_file_path == path and EditorInterface.call("close_scene") == OK:
			closed.append(path)
	if current != "" and not current in gone:
		EditorInterface.open_scene_from_path(current)
	return closed


## Editor dialogs (errors, confirmations) on screen right now, Dradron's own windows excluded.
static func editor_dialogs() -> Array:
	var out: Array = []
	var windows: Array = []
	for id in DisplayServer.get_window_list():
		var obj := instance_from_id(DisplayServer.window_get_attached_instance_id(id))
		if obj != null:
			windows.append(obj)
	windows.append_array(EditorInterface.get_base_control().get_tree().root.get_embedded_subwindows())
	for w in windows:
		if w is AcceptDialog and (w as Window).visible and not w in out and not _is_own_window(w):
			out.append(w)
	return out


static func _is_own_window(w: Window) -> bool:
	var script: Script = w.get_script()
	return w.has_meta("dradron_ui") or (script != null and script.resource_path.begins_with("res://addons/dradron/"))


## Dialogs the editor opened while a tool ran are added to its result, so the model knows
## about errors or questions it cannot see. They stay open for the user.
static func _attach_new_dialogs(result: Dictionary, before: Array) -> void:
	var notes: Array = []
	for d in editor_dialogs():
		if d in before:
			continue
		var dlg := d as AcceptDialog
		var text := dlg.dialog_text.strip_edges()
		if text == "":
			for l in dlg.find_children("*", "Label", true, false):
				if (l as Label).is_visible_in_tree() and (l as Label).text.strip_edges() != "":
					text += (" " if text != "" else "") + (l as Label).text.strip_edges()
		notes.append(("%s: %s" % [dlg.title, text]).left(600))
	if notes.is_empty():
		return
	var res: Variant = result.get("result")
	if typeof(res) == TYPE_DICTIONARY:
		res["editor_dialogs"] = notes
	elif typeof(res) == TYPE_STRING:
		result["result"] = str(res) + "\n[The editor showed a dialog: " + " | ".join(notes) + "]"
	elif res == null:
		result["result"] = {"editor_dialogs": notes}
	else:
		result["result"] = {"result": res, "editor_dialogs": notes}
	if not result.get("ok", false):
		result["error"] = str(result.get("error", "")) + " (The editor showed a dialog: " + " | ".join(notes) + ")"


func _finish(info: Dictionary, result: Dictionary) -> Dictionary:
	if not result.has("error"):
		result["error"] = ""
	if not result.has("result"):
		result["result"] = null
	tool_finished.emit(info, result)
	return result


## Minimal JSON Schema check: object shape, required keys and primitive types.
## Coerces whole-number floats to int for "integer" (Godot's JSON parser yields floats).
static func validate_args(schema: Dictionary, args: Dictionary) -> String:
	for req in schema.get("required", []):
		if not args.has(req) or args[req] == null:
			return "missing required argument '%s'" % req
	var props: Dictionary = schema.get("properties", {})
	for key in args.keys():
		if not props.has(key):
			continue
		var expected: String = props[key].get("type", "")
		var v: Variant = args[key]
		if v == null or expected == "":
			continue
		match expected:
			"string":
				if typeof(v) != TYPE_STRING:
					if typeof(v) in [TYPE_INT, TYPE_FLOAT, TYPE_BOOL]:
						args[key] = str(v)
					else:
						return "'%s' must be a string" % key
				if props[key].has("enum") and not args[key] in props[key].enum:
					return "'%s' must be one of %s" % [key, ", ".join(props[key].enum)]
			"integer":
				if typeof(v) == TYPE_FLOAT and is_equal_approx(v, round(v)):
					args[key] = int(v)
				elif typeof(v) == TYPE_STRING and v.is_valid_int():
					args[key] = v.to_int()
				elif typeof(v) != TYPE_INT:
					return "'%s' must be an integer" % key
			"number":
				if typeof(v) == TYPE_STRING and v.is_valid_float():
					args[key] = v.to_float()
				elif typeof(v) not in [TYPE_INT, TYPE_FLOAT]:
					return "'%s' must be a number" % key
			"boolean":
				if typeof(v) == TYPE_STRING and v.to_lower() in ["true", "false"]:
					args[key] = v.to_lower() == "true"
				elif typeof(v) != TYPE_BOOL:
					return "'%s' must be true or false" % key
			"array":
				if typeof(v) != TYPE_ARRAY:
					return "'%s' must be an array" % key
			"object":
				if typeof(v) != TYPE_DICTIONARY:
					return "'%s' must be an object" % key
	return ""
