@tool
extends "tool_group.gd"
## Driving the editor itself: opening files, switching screens, undo/redo, editor settings,
## script outlines and running a GDScript snippet inside the editor.

const MAIN_SCREENS := ["2D", "3D", "Script", "AssetLib", "Game"]
## Editor settings GodotPilot never reads or writes (its own keys hold API keys and tokens).
const PRIVATE_SETTING_WORDS := ["godot_pilot", "api_key", "token", "password", "secret"]


func get_tools() -> Array:
	return [
		_tool("open_in_editor", ToolBase.KIND_READ,
			"Show a file to the user: scenes open in the scene editor, scripts in the Script editor (optionally at a line), other resources in the Inspector.",
			{"path": s_str("res:// path."), "line": s_int("Line to jump to in a script (1-based).")},
			["path"], _open_in_editor),
		_tool("select_in_filesystem", ToolBase.KIND_READ,
			"Highlight a file or folder in the FileSystem dock.",
			{"path": s_str("res:// path.")},
			["path"], _select_in_filesystem),
		_tool("set_main_screen", ToolBase.KIND_READ,
			"Switch the editor's main screen (2D, 3D, Script, AssetLib, Game).",
			{"screen": s_enum("Screen name.", MAIN_SCREENS)},
			["screen"], _set_main_screen),
		_tool("editor_undo", ToolBase.KIND_WRITE,
			"Undo the last editor action (same as Ctrl+Z), including GodotPilot's own changes.",
			{"history": s_enum("Which history (default auto: the edited scene's, else the global one).", ["auto", "scene", "global"])},
			[], _editor_undo),
		_tool("editor_redo", ToolBase.KIND_WRITE,
			"Redo the last undone editor action (same as Ctrl+Shift+Z).",
			{"history": s_enum("Which history (default auto).", ["auto", "scene", "global"])},
			[], _editor_redo),
		_tool("get_editor_setting", ToolBase.KIND_READ,
			"Read an editor setting (e.g. \"interface/editor/editor_language\"), or all settings under a prefix ending in \"/\".",
			{"name": s_str("Setting name or prefix.")},
			["name"], _get_editor_setting),
		_tool("set_editor_setting", ToolBase.KIND_WRITE,
			"Change an editor setting (applies to this machine, not the project).",
			{"name": s_str("Setting name."), "value": s_any("New value.")},
			["name", "value"], _set_editor_setting),
		_tool("get_script_info", ToolBase.KIND_READ,
			"Outline of a GDScript file: class_name, extends, signals, enums, constants, exported and other member variables, and functions with line numbers.",
			{"path": s_str("res:// path of a .gd file.")},
			["path"], _get_script_info),
		dangerous(_tool("run_gdscript", ToolBase.KIND_WRITE,
			"Run GDScript code inside the editor and return its result (the body of a function: use `return` to send a value back). `editor` is EditorInterface and `scene` is the edited scene root. Use for bulk edits or queries no other tool covers. Changes made this way are NOT undoable.",
			{"code": s_str("Function body, e.g. \"var n := 0\\nfor c in scene.get_children(): n += 1\\nreturn n\".")},
			["code"], _run_gdscript)),
	]


func _open_in_editor(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not FileAccess.file_exists(path):
		return fail("File not found: " + path)
	var ext := path.get_extension().to_lower()
	if ext in ["tscn", "scn"]:
		EditorInterface.open_scene_from_path(path)
		return ok({"opened": path, "in": "scene editor"})
	var res: Resource = load(path) if ResourceLoader.exists(path) else null
	if res is Script:
		EditorInterface.set_main_screen_editor("Script")
		EditorInterface.edit_script(res, int(args.get("line", 1)) - 1 if args.has("line") else -1)
		return ok({"opened": path, "in": "script editor"})
	if res != null:
		EditorInterface.edit_resource(res)
		return ok({"opened": path, "in": "inspector"})
	EditorInterface.select_file(path)
	return ok({"opened": path, "in": "filesystem dock"})


func _select_in_filesystem(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not FileAccess.file_exists(path) and not DirAccess.dir_exists_absolute(path):
		return fail("Not found: " + path)
	EditorInterface.select_file(path)
	return ok({"selected": path})


func _set_main_screen(args: Dictionary) -> Dictionary:
	var screen := str(args.screen)
	if screen == "Game" and Engine.get_version_info().hex < 0x040400:
		return fail("The Game screen needs Godot 4.4 or later")
	EditorInterface.set_main_screen_editor(screen)
	return ok({"screen": screen})


# ---------------------------------------------------------------- undo / redo

func _history(which: String, for_redo: bool) -> UndoRedo:
	var ur := undo_redo()
	var global := ur.get_history_undo_redo(EditorUndoRedoManager.GLOBAL_HISTORY)
	var root := scene_root()
	var scene: UndoRedo = null
	if root != null:
		scene = ur.get_history_undo_redo(ur.get_object_history_id(root))
	match which:
		"scene":
			return scene
		"global":
			return global
	var has := func(h: UndoRedo) -> bool: return h != null and (h.has_redo() if for_redo else h.has_undo())
	if has.call(scene):
		return scene
	return global if has.call(global) else null


func _editor_undo(args: Dictionary) -> Dictionary:
	var h := _history(str(args.get("history", "auto")), false)
	if h == null or not h.has_undo():
		return fail("Nothing to undo")
	var name := h.get_current_action_name()
	h.undo()
	return ok({"undone": name})


func _editor_redo(args: Dictionary) -> Dictionary:
	var h := _history(str(args.get("history", "auto")), true)
	if h == null or not h.has_redo():
		return fail("Nothing to redo")
	h.redo()
	return ok({"redone": h.get_current_action_name()})


# ---------------------------------------------------------------- editor settings

static func _private_setting(name: String) -> bool:
	var lower := name.to_lower()
	for w in PRIVATE_SETTING_WORDS:
		if lower.contains(w):
			return true
	return false


func _get_editor_setting(args: Dictionary) -> Dictionary:
	var name := str(args.name).strip_edges()
	var es := EditorInterface.get_editor_settings()
	if name.ends_with("/"):
		var out := {}
		for p in es.get_property_list():
			var key := str(p.name)
			if key.begins_with(name) and not _private_setting(key) and es.has_setting(key):
				out[key] = JsonConvert.to_json(es.get_setting(key), 1)
				if out.size() >= 300:
					break
		return ok({"settings": out})
	if _private_setting(name):
		return fail("GodotPilot does not read its own or credential settings")
	if not es.has_setting(name):
		return fail("Unknown editor setting '%s'" % name)
	return ok({"name": name, "value": JsonConvert.to_json(es.get_setting(name), 1)})


func _set_editor_setting(args: Dictionary) -> Dictionary:
	var name := str(args.name).strip_edges()
	if _private_setting(name):
		return fail("GodotPilot settings are changed in its own settings dialog")
	var es := EditorInterface.get_editor_settings()
	if not es.has_setting(name):
		return fail("Unknown editor setting '%s'" % name)
	var old: Variant = es.get_setting(name)
	var r := JsonConvert.from_json_like(args.value, old)
	if not r.ok:
		return fail(r.error)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Editor setting " + name)
	ur.add_do_method(es, "set_setting", name, r.value)
	ur.add_undo_method(es, "set_setting", name, old)
	ur.commit_action()
	return ok({"name": name, "value": JsonConvert.to_json(es.get_setting(name), 1), "previous": JsonConvert.to_json(old, 1)})


# ---------------------------------------------------------------- scripts

func _get_script_info(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := check_path(path)
	if err != "":
		return fail(err)
	if path.get_extension() != "gd":
		return fail("Only .gd files are supported")
	if not FileAccess.file_exists(path):
		return fail("File not found: " + path)
	return ok(outline(path, read_text(path)))


## Parses top-level declarations (and inner classes) from GDScript source.
static func outline(path: String, source: String) -> Dictionary:
	var info := {"path": path, "class_name": "", "extends": "", "signals": [], "enums": [], "constants": [], "exports": [], "variables": [], "functions": [], "inner_classes": []}
	var re_func := RegEx.create_from_string("^(static\\s+)?func\\s+([A-Za-z_]\\w*)\\s*(\\([^)]*\\))?\\s*(->\\s*[^:]+)?")
	var re_var := RegEx.create_from_string("^(@export\\S*(?:\\([^)]*\\))?\\s+)?(?:@onready\\s+)?(static\\s+)?var\\s+([A-Za-z_]\\w*)\\s*(:\\s*[^=]+?)?\\s*(:?=.*)?$")
	var pending_export := ""
	var lines := source.split("\n")
	for i in lines.size():
		var raw := lines[i]
		var line := raw.strip_edges(false, true)
		if line == "" or line.begins_with("#"):
			continue
		if raw.begins_with("\t") or raw.begins_with(" "):
			continue
		if line.begins_with("class_name "):
			info["class_name"] = line.substr(11).get_slice(" ", 0).strip_edges()
		elif line.begins_with("extends "):
			info["extends"] = line.substr(8).strip_edges()
		elif line.begins_with("signal "):
			info.signals.append(line.substr(7).strip_edges())
		elif line.begins_with("enum "):
			info.enums.append(line.substr(5).get_slice("{", 0).strip_edges())
		elif line.begins_with("const "):
			info.constants.append(line.substr(6).get_slice("=", 0).get_slice(":", 0).strip_edges())
		elif line.begins_with("class "):
			info.inner_classes.append({"name": line.substr(6).get_slice(":", 0).get_slice(" ", 0), "line": i + 1})
		elif line.begins_with("@export") and not line.contains(" var "):
			pending_export = line
		else:
			var mf := re_func.search(line)
			if mf != null:
				var sig := mf.get_string(2) + (mf.get_string(3) if mf.get_string(3) != "" else "()")
				if mf.get_string(4) != "":
					sig += " " + mf.get_string(4).strip_edges()
				info.functions.append({"signature": ("static " if mf.get_string(1) != "" else "") + sig, "line": i + 1})
				continue
			var mv := re_var.search(line)
			if mv != null:
				var entry := {"name": mv.get_string(3), "line": i + 1}
				var t := mv.get_string(4).trim_prefix(":").strip_edges()
				if t != "":
					entry["type"] = t
				var dv := mv.get_string(5).trim_prefix(":").trim_prefix("=").strip_edges()
				if dv != "":
					entry["default"] = dv.left(80)
				if mv.get_string(1) != "" or pending_export != "":
					info.exports.append(entry)
				else:
					info.variables.append(entry)
			pending_export = ""
	info["line_count"] = lines.size()
	return info


func _run_gdscript(args: Dictionary) -> Dictionary:
	var body := str(args.code).replace("\r", "")
	var indented := PackedStringArray()
	for l in body.split("\n"):
		indented.append("\t" + l)
	var src := "@tool\nextends RefCounted\n\n\nfunc run(editor: Object, scene: Node) -> Variant:\n%s\n\treturn null\n" % "\n".join(indented)
	var script := GDScript.new()
	script.source_code = src
	var err := script.reload()
	if err != OK:
		return fail("The code does not compile (%s). Check the Output panel for the parse error; the code is used as a function body, so indent consistently with tabs." % error_string(err))
	var obj: RefCounted = script.new()
	var result: Variant = await obj.call("run", EditorInterface, scene_root())
	return ok({"result": JsonConvert.to_json(result, 2)})


func group_title() -> String:
	return "Editor control"


func is_core() -> bool:
	return true
