@tool
extends "tool_group.gd"
## Project configuration: any project setting, the input map, autoloads, editor plugins,
## layer names, audio buses, plus a ClassDB search. Changes are saved to project.godot (or the
## bus layout file) and are undoable.

const OWN_PLUGIN := "godot_pilot"
const OWN_AUTOLOAD := "GodotPilotRuntime"
const LAYER_KINDS := ["2d_physics", "3d_physics", "2d_render", "3d_render", "2d_navigation", "3d_navigation", "avoidance"]
const MAX_SETTINGS := 300


func get_tools() -> Array:
	return [
		_tool("get_project_setting", ToolBase.KIND_READ,
			"Read a project setting (e.g. \"display/window/size/viewport_width\"), or every setting under a prefix ending in \"/\" (e.g. \"physics/2d/\").",
			{"name": s_str("Setting name, or a prefix ending in \"/\".")},
			["name"], _get_project_setting),
		_tool("set_project_setting", ToolBase.KIND_WRITE,
			"Change a project setting and save project.godot. Values use JSON (numbers, booleans, strings, [x, y] vectors, \"#rrggbb\" colors).",
			{"name": s_str("Setting name."), "value": s_any("New value; null resets it to the default.")},
			["name"], _set_project_setting),
		_tool("list_input_actions", ToolBase.KIND_READ,
			"List the input map: each action with its deadzone and events (keys, mouse buttons, joypad).",
			{"include_builtin": s_bool("Include the built-in ui_* actions (default false).")},
			[], _list_input_actions),
		_tool("add_input_action", ToolBase.KIND_WRITE,
			"Create an input action or add events to it. Events are strings: a key (\"W\", \"Space\", \"Ctrl+S\", \"Up\"), \"mouse_left\"/\"mouse_right\"/\"mouse_middle\"/\"wheel_up\"/\"wheel_down\", \"joy_button_0\" or \"joy_axis_0-\"/\"joy_axis_1+\".",
			{
				"action": s_str("Action name, e.g. \"jump\"."),
				"events": s_arr("Events to bind."),
				"deadzone": s_num("Deadzone (default 0.5)."),
				"replace": s_bool("Replace existing events instead of adding (default false)."),
			},
			["action"], _add_input_action),
		_tool("remove_input_action", ToolBase.KIND_WRITE,
			"Delete an input action from the input map.",
			{"action": s_str("Action name.")},
			["action"], _remove_input_action),
		_tool("add_autoload", ToolBase.KIND_WRITE,
			"Register a script or scene as an autoload (global singleton).",
			{"name": s_str("Global name, e.g. \"GameState\"."), "path": s_str("res:// path of a .gd or .tscn.")},
			["name", "path"], _add_autoload),
		_tool("remove_autoload", ToolBase.KIND_WRITE,
			"Unregister an autoload.",
			{"name": s_str("Autoload name.")},
			["name"], _remove_autoload),
		_tool("list_plugins", ToolBase.KIND_READ,
			"List the editor plugins in res://addons and whether each is enabled.",
			{}, [], _list_plugins),
		_tool("set_plugin_enabled", ToolBase.KIND_WRITE,
			"Enable or disable an editor plugin from res://addons.",
			{"name": s_str("Plugin folder name under res://addons."), "enabled": s_bool("true to enable.")},
			["name", "enabled"], _set_plugin_enabled),
		_tool("list_layer_names", ToolBase.KIND_READ,
			"List named layers (physics, render, navigation, avoidance) from Project Settings > Layer Names.",
			{"kind": s_enum("Which layers (default: all kinds).", LAYER_KINDS)},
			[], _list_layer_names),
		_tool("set_layer_name", ToolBase.KIND_WRITE,
			"Name a layer, e.g. 2d_physics layer 2 = \"enemies\". Empty name clears it.",
			{"kind": s_enum("Layer kind.", LAYER_KINDS), "layer": s_int("Layer number (1-32)."), "name": s_str("Layer name.")},
			["kind", "layer", "name"], _set_layer_name),
		_tool("list_audio_buses", ToolBase.KIND_READ,
			"List the audio buses: volume, mute/solo/bypass, send target and effects.",
			{}, [], _list_audio_buses),
		_tool("set_audio_bus", ToolBase.KIND_WRITE,
			"Create or change an audio bus and save the bus layout. Only the given fields change.",
			{
				"name": s_str("Bus name (created if missing)."),
				"volume_db": s_num("Volume in dB."),
				"mute": s_bool("Mute."),
				"solo": s_bool("Solo."),
				"bypass_effects": s_bool("Bypass effects."),
				"send": s_str("Bus this one outputs to (default Master)."),
				"add_effect": s_str("Add an effect by class, e.g. \"AudioEffectReverb\"."),
				"rename_to": s_str("New name for the bus."),
				"remove": s_bool("Delete the bus."),
			},
			["name"], _set_audio_bus),
		_tool("search_classes", ToolBase.KIND_READ,
			"Search Godot's classes (and project class_name scripts) by name, optionally only those inheriting a base, e.g. every Control or every Resource with \"Shape\" in its name.",
			{"query": s_str("Text the class name contains (may be empty with base)."), "base": s_str("Only classes that inherit this one.")},
			[], _search_classes),
	]


# ---------------------------------------------------------------- settings

func _get_project_setting(args: Dictionary) -> Dictionary:
	var name := str(args.name).strip_edges()
	if name.ends_with("/"):
		var out := {}
		for p in ProjectSettings.get_property_list():
			var key := str(p.name)
			if key.begins_with(name) and not (int(p.usage) & PROPERTY_USAGE_CATEGORY):
				out[key] = JsonConvert.to_json(ProjectSettings.get_setting(key), 1)
				if out.size() >= MAX_SETTINGS:
					break
		if out.is_empty():
			return fail("No settings start with '%s'" % name)
		return ok({"settings": out})
	if not ProjectSettings.has_setting(name):
		return fail("Unknown setting '%s'. Pass a prefix ending in \"/\" to browse." % name, {"similar": _similar_settings(name)})
	var result := {"name": name, "value": JsonConvert.to_json(ProjectSettings.get_setting(name), 1)}
	var def: Variant = ProjectSettings.property_get_revert(name)
	if def != null:
		result["default"] = JsonConvert.to_json(def, 1)
	return ok(result)


static func _similar_settings(name: String) -> Array:
	var leaf := name.get_file().to_lower()
	var out: Array = []
	for p in ProjectSettings.get_property_list():
		var key := str(p.name)
		if leaf != "" and key.to_lower().contains(leaf):
			out.append(key)
			if out.size() >= 10:
				break
	return out


func _set_project_setting(args: Dictionary) -> Dictionary:
	var name := str(args.name).strip_edges()
	if name == "" or name.begins_with("autoload/") or name.begins_with("editor_plugins/"):
		return fail("Use add_autoload / set_plugin_enabled for autoloads and plugins")
	var exists := ProjectSettings.has_setting(name)
	var old: Variant = ProjectSettings.get_setting(name) if exists else null
	var value: Variant = args.get("value")
	if value == null:
		value = ProjectSettings.property_get_revert(name)
	elif exists and old != null:
		var r := JsonConvert.from_json_like(value, old)
		if not r.ok:
			return fail(r.error)
		value = r.value
	var ur := undo_redo()
	ur.create_action("GodotPilot: Set %s" % name)
	ur.add_do_method(ProjectSettings, "set_setting", name, value)
	ur.add_do_method(ProjectSettings, "save")
	ur.add_undo_method(ProjectSettings, "set_setting", name, old)
	ur.add_undo_method(ProjectSettings, "save")
	ur.commit_action()
	var result := {"name": name, "value": JsonConvert.to_json(ProjectSettings.get_setting(name, null), 1), "previous": JsonConvert.to_json(old, 1)}
	if not exists:
		result["note"] = "This setting did not exist before; check the name if you expected an engine setting."
	return ok(result)


# ---------------------------------------------------------------- input map

func _list_input_actions(args: Dictionary) -> Dictionary:
	var builtin: bool = args.get("include_builtin", false)
	var out := {}
	for p in ProjectSettings.get_property_list():
		var key := str(p.name)
		if not key.begins_with("input/"):
			continue
		var action := key.substr(6)
		if action.begins_with("ui_") and not builtin:
			continue
		var data: Variant = ProjectSettings.get_setting(key)
		var events: Array = []
		var deadzone := 0.5
		if typeof(data) == TYPE_DICTIONARY:
			deadzone = float(data.get("deadzone", 0.5))
			for ev in data.get("events", []):
				if ev is InputEvent:
					events.append(event_label(ev))
		out[action] = {"deadzone": deadzone, "events": events}
	return ok({"actions": out})


static func event_label(ev: InputEvent) -> String:
	if ev is InputEventKey:
		var k := ev as InputEventKey
		var code: int = k.keycode if k.keycode != KEY_NONE else k.physical_keycode
		return OS.get_keycode_string(code | k.get_modifiers_mask())
	if ev is InputEventMouseButton:
		return {MOUSE_BUTTON_LEFT: "mouse_left", MOUSE_BUTTON_RIGHT: "mouse_right", MOUSE_BUTTON_MIDDLE: "mouse_middle",
			MOUSE_BUTTON_WHEEL_UP: "wheel_up", MOUSE_BUTTON_WHEEL_DOWN: "wheel_down"}.get((ev as InputEventMouseButton).button_index, "mouse_%d" % (ev as InputEventMouseButton).button_index)
	if ev is InputEventJoypadButton:
		return "joy_button_%d" % (ev as InputEventJoypadButton).button_index
	if ev is InputEventJoypadMotion:
		var m := ev as InputEventJoypadMotion
		return "joy_axis_%d%s" % [m.axis, "+" if m.axis_value >= 0 else "-"]
	return ev.as_text()


## Parses an event string (see add_input_action). Returns an InputEvent or an error String.
static func parse_event(text: String) -> Variant:
	var t := text.strip_edges()
	var lower := t.to_lower()
	var mouse := {"mouse_left": MOUSE_BUTTON_LEFT, "mouse_right": MOUSE_BUTTON_RIGHT, "mouse_middle": MOUSE_BUTTON_MIDDLE,
		"wheel_up": MOUSE_BUTTON_WHEEL_UP, "wheel_down": MOUSE_BUTTON_WHEEL_DOWN}
	if mouse.has(lower):
		var mb := InputEventMouseButton.new()
		mb.button_index = mouse[lower]
		return mb
	if lower.begins_with("joy_button_") and lower.substr(11).is_valid_int():
		var jb := InputEventJoypadButton.new()
		jb.button_index = lower.substr(11).to_int() as JoyButton
		return jb
	if lower.begins_with("joy_axis_"):
		var rest := lower.substr(9)
		var dir_sign := -1.0 if rest.ends_with("-") else 1.0
		rest = rest.trim_suffix("-").trim_suffix("+")
		if rest.is_valid_int():
			var jm := InputEventJoypadMotion.new()
			jm.axis = rest.to_int() as JoyAxis
			jm.axis_value = dir_sign
			return jm
	var code := OS.find_keycode_from_string(t)
	if code == KEY_NONE:
		return "Unknown event '%s'" % text
	var key := InputEventKey.new()
	key.physical_keycode = code & KEY_CODE_MASK
	key.ctrl_pressed = (code & KEY_MASK_CTRL) != 0
	key.shift_pressed = (code & KEY_MASK_SHIFT) != 0
	key.alt_pressed = (code & KEY_MASK_ALT) != 0
	key.meta_pressed = (code & KEY_MASK_META) != 0
	return key


func _add_input_action(args: Dictionary) -> Dictionary:
	var action := str(args.action).strip_edges()
	if action == "" or action.contains("/"):
		return fail("Invalid action name")
	var key := "input/" + action
	var old: Variant = ProjectSettings.get_setting(key) if ProjectSettings.has_setting(key) else null
	var data := {"deadzone": 0.5, "events": []}
	if typeof(old) == TYPE_DICTIONARY:
		data = (old as Dictionary).duplicate(true)
	if args.has("deadzone"):
		data["deadzone"] = float(args.deadzone)
	var events: Array = [] if args.get("replace", false) else (data.get("events", []) as Array).duplicate()
	var existing: Array = events.map(func(e: InputEvent) -> String: return event_label(e))
	for e in args.get("events", []):
		var ev: Variant = parse_event(str(e))
		if typeof(ev) == TYPE_STRING:
			return fail(ev)
		if event_label(ev) in existing:
			continue
		events.append(ev)
		existing.append(event_label(ev))
	data["events"] = events
	_commit_setting("Input action " + action, key, data, old)
	return ok({"action": action, "deadzone": data.deadzone, "events": existing})


func _remove_input_action(args: Dictionary) -> Dictionary:
	var key := "input/" + str(args.action)
	if not ProjectSettings.has_setting(key):
		return fail("No input action '%s'" % args.action)
	_commit_setting("Remove input action " + str(args.action), key, null, ProjectSettings.get_setting(key))
	return ok({"removed": args.action})


func _commit_setting(action: String, key: String, value: Variant, old: Variant) -> void:
	var ur := undo_redo()
	ur.create_action("GodotPilot: " + action)
	ur.add_do_method(ProjectSettings, "set_setting", key, value)
	ur.add_do_method(ProjectSettings, "save")
	ur.add_undo_method(ProjectSettings, "set_setting", key, old)
	ur.add_undo_method(ProjectSettings, "save")
	ur.commit_action()


# ---------------------------------------------------------------- autoloads / plugins

func _add_autoload(args: Dictionary) -> Dictionary:
	var name := str(args.name).strip_edges()
	var path := str(args.path)
	if not name.is_valid_identifier():
		return fail("'%s' is not a valid identifier" % name)
	if ClassDB.class_exists(name) or Engine.has_singleton(name):
		return fail("'%s' would hide a built-in class or singleton" % name)
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not path.get_extension() in ["gd", "tscn", "scn", "cs"] or not FileAccess.file_exists(path):
		return fail("Autoload must be an existing .gd or .tscn file")
	var key := "autoload/" + name
	if ProjectSettings.has_setting(key):
		return fail("An autoload named '%s' already exists (%s)" % [name, ProjectSettings.get_setting(key)])
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add autoload " + name)
	ur.add_do_method(plugin, "add_autoload_singleton", name, path)
	ur.add_undo_method(plugin, "remove_autoload_singleton", name)
	ur.commit_action()
	return ok({"name": name, "path": path})


func _remove_autoload(args: Dictionary) -> Dictionary:
	var name := str(args.name)
	if name == OWN_AUTOLOAD:
		return fail("GodotPilotRuntime is managed by the GodotPilot plugin")
	var key := "autoload/" + name
	if not ProjectSettings.has_setting(key):
		return fail("No autoload named '%s'" % name)
	var path := str(ProjectSettings.get_setting(key)).trim_prefix("*")
	var ur := undo_redo()
	ur.create_action("GodotPilot: Remove autoload " + name)
	ur.add_do_method(plugin, "remove_autoload_singleton", name)
	ur.add_undo_method(plugin, "add_autoload_singleton", name, path)
	ur.commit_action()
	return ok({"removed": name, "path": path})


func _list_plugins(_args: Dictionary) -> Dictionary:
	var out: Array = []
	var da := DirAccess.open("res://addons")
	if da != null:
		for dir in da.get_directories():
			var cfg_path := "res://addons/%s/plugin.cfg" % dir
			if not FileAccess.file_exists(cfg_path):
				continue
			var cfg := ConfigFile.new()
			cfg.load(cfg_path)
			out.append({
				"name": dir,
				"title": cfg.get_value("plugin", "name", dir),
				"version": cfg.get_value("plugin", "version", ""),
				"enabled": EditorInterface.is_plugin_enabled(dir),
			})
	return ok({"plugins": out})


func _set_plugin_enabled(args: Dictionary) -> Dictionary:
	var name := str(args.name)
	if name == OWN_PLUGIN:
		return fail("GodotPilot cannot enable or disable itself")
	if not FileAccess.file_exists("res://addons/%s/plugin.cfg" % name):
		return fail("No plugin at res://addons/%s" % name)
	var enabled: bool = args.enabled
	var was := EditorInterface.is_plugin_enabled(name)
	if was == enabled:
		return ok({"name": name, "enabled": enabled, "changed": false})
	var ur := undo_redo()
	ur.create_action("GodotPilot: %s plugin %s" % ["Enable" if enabled else "Disable", name])
	ur.add_do_method(EditorInterface, "set_plugin_enabled", name, enabled)
	ur.add_undo_method(EditorInterface, "set_plugin_enabled", name, was)
	ur.commit_action()
	return ok({"name": name, "enabled": EditorInterface.is_plugin_enabled(name), "changed": true})


# ---------------------------------------------------------------- layers

func _list_layer_names(args: Dictionary) -> Dictionary:
	var kinds: Array = [args.kind] if args.has("kind") else LAYER_KINDS
	var out := {}
	for kind in kinds:
		var names := {}
		for i in range(1, 33):
			var key := "layer_names/%s/layer_%d" % [kind, i]
			var n := str(ProjectSettings.get_setting(key, ""))
			if n != "":
				names[str(i)] = n
		out[kind] = names
	return ok({"layers": out})


func _set_layer_name(args: Dictionary) -> Dictionary:
	var layer := int(args.layer)
	var max_layer := 32 if not str(args.kind).ends_with("render") else 20
	if layer < 1 or layer > max_layer:
		return fail("Layer must be 1-%d" % max_layer)
	var key := "layer_names/%s/layer_%d" % [args.kind, layer]
	var old: Variant = ProjectSettings.get_setting(key, "")
	_commit_setting("Layer name", key, str(args.name), old)
	return ok({"kind": args.kind, "layer": layer, "name": args.name})


# ---------------------------------------------------------------- audio

func _list_audio_buses(_args: Dictionary) -> Dictionary:
	var out: Array = []
	for i in AudioServer.bus_count:
		var effects: Array = []
		for e in AudioServer.get_bus_effect_count(i):
			effects.append({"type": AudioServer.get_bus_effect(i, e).get_class(), "enabled": AudioServer.is_bus_effect_enabled(i, e)})
		out.append({
			"name": AudioServer.get_bus_name(i),
			"volume_db": snappedf(AudioServer.get_bus_volume_db(i), 0.01),
			"mute": AudioServer.is_bus_mute(i),
			"solo": AudioServer.is_bus_solo(i),
			"bypass_effects": AudioServer.is_bus_bypassing_effects(i),
			"send": str(AudioServer.get_bus_send(i)),
			"effects": effects,
		})
	return ok({"buses": out, "layout_file": _bus_layout_path()})


static func _bus_layout_path() -> String:
	return str(ProjectSettings.get_setting("audio/buses/default_bus_layout", "res://default_bus_layout.tres"))


func _set_audio_bus(args: Dictionary) -> Dictionary:
	var name := str(args.name)
	var layout_path := _bus_layout_path()
	var before := snapshot([layout_path])
	var before_layout := AudioServer.generate_bus_layout()
	var idx := AudioServer.get_bus_index(name)
	if args.get("remove", false):
		if idx <= 0:
			return fail("Cannot remove " + ("the Master bus" if idx == 0 else "a missing bus"))
		AudioServer.remove_bus(idx)
	else:
		if idx == -1:
			AudioServer.add_bus()
			idx = AudioServer.bus_count - 1
			AudioServer.set_bus_name(idx, name)
		if args.has("volume_db"):
			AudioServer.set_bus_volume_db(idx, float(args.volume_db))
		if args.has("mute"):
			AudioServer.set_bus_mute(idx, bool(args.mute))
		if args.has("solo"):
			AudioServer.set_bus_solo(idx, bool(args.solo))
		if args.has("bypass_effects"):
			AudioServer.set_bus_bypass_effects(idx, bool(args.bypass_effects))
		if args.has("send"):
			if AudioServer.get_bus_index(str(args.send)) == -1:
				AudioServer.set_bus_layout(before_layout)
				return fail("No bus named '%s'" % args.send)
			AudioServer.set_bus_send(idx, str(args.send))
		if args.has("add_effect"):
			var cls := str(args.add_effect)
			if not JsonConvert.class_inherits(cls, "AudioEffect") or not ClassDB.can_instantiate(cls):
				AudioServer.set_bus_layout(before_layout)
				return fail("'%s' is not an AudioEffect class" % cls)
			AudioServer.add_bus_effect(idx, ClassDB.instantiate(cls))
		if args.has("rename_to") and idx > 0:
			AudioServer.set_bus_name(idx, str(args.rename_to))
	var layout := AudioServer.generate_bus_layout()
	var serr := ResourceSaver.save(layout, layout_path)
	if serr != OK:
		AudioServer.set_bus_layout(before_layout)
		return fail("Saving %s failed: %s" % [layout_path, error_string(serr)])
	refresh_file(layout_path)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Audio bus " + name)
	ur.add_do_method(self, "_restore_files", snapshot([layout_path]))
	ur.add_do_method(AudioServer, "set_bus_layout", layout)
	ur.add_undo_method(self, "_restore_files", before)
	ur.add_undo_method(AudioServer, "set_bus_layout", before_layout)
	ur.commit_action(false)
	return _list_audio_buses({})


# ---------------------------------------------------------------- classes

func _search_classes(args: Dictionary) -> Dictionary:
	var q := str(args.get("query", "")).to_lower()
	var base := str(args.get("base", ""))
	if q == "" and base == "":
		return fail("Pass query and/or base")
	if base != "" and not ClassDB.class_exists(base):
		return fail("Unknown base class '%s'" % base)
	var out: Array = []
	var names: Array = Array(ClassDB.get_inheriters_from_class(base)) if base != "" else Array(ClassDB.get_class_list())
	for entry in ProjectSettings.get_global_class_list():
		if base == "" or JsonConvert.class_inherits(str(entry["class"]), base):
			names.append(str(entry["class"]))
	names.sort()
	for c in names:
		var cs := str(c)
		if cs.begins_with("Editor") and base != "" and not base.begins_with("Editor"):
			continue
		if q == "" or cs.to_lower().contains(q):
			out.append(cs)
			if out.size() >= 150:
				break
	return ok({"classes": out, "count": out.size()})


func group_title() -> String:
	return "Project settings, input map, autoloads, audio buses"


func is_relevant(_project_classes: Dictionary) -> bool:
	return true
