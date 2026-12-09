@tool
extends RefCounted
## Base class for a family of tools. Provides schema building, path validation,
## node lookup and undo/redo helpers shared by every group.

const ToolBase = preload("tool_base.gd")
const JsonConvert = preload("json_convert.gd")
const DiskSync = preload("disk_sync.gd")

const PLUGIN_DIR := "res://addons/dradron/"

var plugin: EditorPlugin


func _init(p_plugin: EditorPlugin) -> void:
	plugin = p_plugin


## Override: return an Array of ToolBase.
func get_tools() -> Array:
	return []


# ---------------------------------------------------------------- tool profiles
# Core groups are always offered to the model. Optional groups are offered when the project
# uses them (is_relevant) or the user turns them on in Settings > Tools. Every tool stays
# reachable through find_tools / call_tool, so hiding a group never removes a capability.

## Short id used in settings, e.g. "tilemap".
func group_id() -> String:
	return get_script().resource_path.get_file().get_basename().trim_suffix("_tools")


## Name shown in Settings and in find_tools.
func group_title() -> String:
	return group_id().capitalize()


## Override and return true for groups that are always offered.
func is_core() -> bool:
	return false


## Override: node/script classes whose presence in the project makes this group relevant.
func relevant_classes() -> Array:
	return []


## `project_classes` holds every node type and script base used in the project's scenes and
## scripts (see tool_registry.gd). Override for other signals, e.g. "the game is running".
func is_relevant(project_classes: Dictionary) -> bool:
	for c in relevant_classes():
		if project_classes.has(c):
			return true
	return false


# ---------------------------------------------------------------- building tools

func _tool(tool_name: String, kind: String, description: String, properties: Dictionary, required: Array, method: Callable) -> RefCounted:
	var schema := {"type": "object", "properties": properties}
	if not required.is_empty():
		schema["required"] = required
	return ToolBase.new(tool_name, kind, description, schema, method)


## Marks a tool as dangerous (asks even with Auto-approve on).
static func dangerous(tool: RefCounted) -> RefCounted:
	tool.dangerous = true
	return tool


# ---------------------------------------------------------------- undoable file operations

## Captures the current bytes of each path (null = file does not exist).
static func snapshot(paths: Array) -> Dictionary:
	var out := {}
	for p in paths:
		var path := str(p)
		out[path] = FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else null
	return out


## Registers an undo action for a file operation that has already been done: `before` is a
## snapshot taken before it; the current state becomes the redo state.
func record_files(action: String, before: Dictionary) -> void:
	var after := snapshot(before.keys())
	var ur := undo_redo()
	ur.create_action("Dradron: " + action)
	ur.add_do_method(self, "_restore_files", after)
	ur.add_undo_method(self, "_restore_files", before)
	ur.commit_action(false)


## Undo/redo target: writes or deletes files so they match `state`, then tells the editor.
func _restore_files(state: Dictionary) -> void:
	for p: String in state:
		var bytes: Variant = state[p]
		if bytes == null:
			if FileAccess.file_exists(p):
				DirAccess.remove_absolute(ProjectSettings.globalize_path(p))
		else:
			DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(p.get_base_dir()))
			var f := FileAccess.open(p, FileAccess.WRITE)
			if f != null:
				f.store_buffer(bytes)
				f.close()
		if ResourceLoader.has_cached(p) and FileAccess.file_exists(p):
			ResourceLoader.load(p, "", ResourceLoader.CACHE_MODE_REPLACE)
		# Per-file update (also registers the file's uid); request_scan() alone is skipped while
		# another scan is running, which left restored scenes with a stale uid.
		if not p.get_extension() in ["import", "uid"]:
			refresh_file(p)
	request_scan()


# ---------------------------------------------------------------- processes

## Runs a Godot subprocess on this project (headless) and waits without blocking the editor.
## Output goes to a log file, so no pipes or threads are involved. Returns { code, output }.
func run_godot(args: Array, timeout_ms: int) -> Dictionary:
	var log_path := OS.get_cache_dir().path_join("dradron/run_%d.log" % Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(log_path.get_base_dir())
	var cli := PackedStringArray(["--headless", "--path", ProjectSettings.globalize_path("res://"), "--log-file", log_path])
	cli.append_array(PackedStringArray(args))
	return await _wait_process(OS.create_process(OS.get_executable_path(), cli, false), log_path, timeout_ms)


## Runs a shell command in the project folder (cmd on Windows, sh elsewhere) via a temporary
## script file whose output is redirected to a log file. Returns { code, output }.
func run_shell(command: String, timeout_ms: int) -> Dictionary:
	var dir := OS.get_cache_dir().path_join("dradron")
	DirAccess.make_dir_recursive_absolute(dir)
	var stamp := Time.get_ticks_usec()
	var log_path := dir.path_join("shell_%d.log" % stamp)
	var root := ProjectSettings.globalize_path("res://")
	var script_path: String
	var pid: int
	if OS.get_name() == "Windows":
		script_path = dir.path_join("shell_%d.bat" % stamp)
		var bat := "@echo off\r\ncd /d \"%s\"\r\n(\r\n%s\r\n) > \"%s\" 2>&1\r\nexit /b %%ERRORLEVEL%%\r\n" % [root.replace("/", "\\"), command, log_path.replace("/", "\\")]
		var f := FileAccess.open(script_path, FileAccess.WRITE)
		f.store_string(bat)
		f.close()
		pid = OS.create_process("cmd.exe", PackedStringArray(["/c", script_path.replace("/", "\\")]), false)
	else:
		script_path = dir.path_join("shell_%d.sh" % stamp)
		var sh := "cd '%s' || exit 1\n{\n%s\n} > '%s' 2>&1\n" % [root.replace("'", "'\\''"), command, log_path.replace("'", "'\\''")]
		var f2 := FileAccess.open(script_path, FileAccess.WRITE)
		f2.store_string(sh)
		f2.close()
		pid = OS.create_process("/bin/sh", PackedStringArray([script_path]), false)
	var r: Dictionary = await _wait_process(pid, log_path, timeout_ms)
	DirAccess.remove_absolute(script_path)
	return r


## Bumped by stop_running(); a waiting process started before the bump is killed.
static var _stop_serial := 0


## Stop in the dock: ends every command a tool is waiting on (shell commands, headless Godot
## runs, exports), including the processes they started.
static func stop_running() -> void:
	_stop_serial += 1


## Ends a process and everything it started. On Windows a command runs inside cmd.exe, so
## killing only that pid would leave the real work (Godot, Gradle, ...) running.
static func kill_tree(pid: int) -> void:
	if pid <= 0 or not OS.is_process_running(pid):
		return
	if OS.get_name() == "Windows":
		OS.execute("taskkill", ["/PID", str(pid), "/T", "/F"])
	if OS.is_process_running(pid):
		OS.kill(pid)


## A command still running after this long gets a watcher for alert boxes (dialog_watcher.ps1).
const DIALOG_WATCH_AFTER_MS := 1500


## Windows only: starts dialog_watcher.ps1 for the process tree of `pid`. Returns its pid or -1.
func _start_dialog_watcher(pid: int, log_path: String) -> int:
	if OS.get_name() != "Windows":
		return -1
	var ps1 := ProjectSettings.globalize_path(PLUGIN_DIR.path_join("tools/dialog_watcher.ps1"))
	if not FileAccess.file_exists(ps1):
		return -1
	return OS.create_process("powershell.exe", PackedStringArray(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
		"-WindowStyle", "Hidden", "-File", ps1.replace("/", "\\"), "-RootPid", str(pid), "-Log", log_path.replace("/", "\\")]), false)


## Ends the watcher and returns what it closed, as lines for the command's output.
func _collect_dialogs(watcher: Dictionary) -> String:
	if int(watcher.pid) > 0 and OS.is_process_running(int(watcher.pid)):
		OS.kill(int(watcher.pid))
	var out := ""
	if FileAccess.file_exists(watcher.log):
		for line in FileAccess.get_file_as_string(watcher.log).replace("\r", "").split("\n", false):
			out += "\n[Dradron closed an alert box the command showed (it would have waited for a click): %s]" % line.strip_edges()
		DirAccess.remove_absolute(watcher.log)
	return out


func _wait_process(pid: int, log_path: String, timeout_ms: int) -> Dictionary:
	if pid <= 0:
		return {"code": -1, "output": "Could not start the process.", "timed_out": false}
	var tree := plugin.get_tree()
	var deadline := Time.get_ticks_msec() + timeout_ms
	var serial := _stop_serial
	var timed_out := false
	var stopped := false
	var started := Time.get_ticks_msec()
	var watcher := {"pid": 0, "log": log_path + ".dialogs"}
	while OS.is_process_running(pid):
		if watcher.pid == 0 and Time.get_ticks_msec() - started > DIALOG_WATCH_AFTER_MS:
			watcher.pid = _start_dialog_watcher(pid, watcher.log)
		if Time.get_ticks_msec() > deadline:
			kill_tree(pid)
			timed_out = true
			break
		if _stop_serial != serial:
			kill_tree(pid)
			stopped = true
			break
		await tree.process_frame
	var code := int(OS.call("get_process_exit_code", pid)) if OS.has_method("get_process_exit_code") else 0
	var text := FileAccess.get_file_as_string(log_path).replace("\r", "") if FileAccess.file_exists(log_path) else ""
	text = JsonConvert.strip_ansi(text)
	DirAccess.remove_absolute(log_path)
	if stopped:
		text += "\n[Stopped by the user before the command finished.]"
	text += _collect_dialogs(watcher)
	return {"code": -1 if timed_out or stopped else code, "output": text, "timed_out": timed_out, "stopped": stopped}


## Last `max_chars` characters of a long output, with a note if trimmed.
static func tail_text(text: String, max_chars: int = 6000) -> String:
	if text.length() <= max_chars:
		return text
	return "... (%d earlier characters)\n" % (text.length() - max_chars) + text.right(max_chars)


static func s_str(description: String) -> Dictionary:
	return {"type": "string", "description": description}


static func s_int(description: String) -> Dictionary:
	return {"type": "integer", "description": description}


static func s_num(description: String) -> Dictionary:
	return {"type": "number", "description": description}


static func s_bool(description: String) -> Dictionary:
	return {"type": "boolean", "description": description}


static func s_obj(description: String) -> Dictionary:
	return {"type": "object", "description": description}


static func s_any(description: String) -> Dictionary:
	return {"description": description}


static func s_arr(description: String, items: Dictionary = {"type": "string"}) -> Dictionary:
	return {"type": "array", "description": description, "items": items}


static func s_enum(description: String, options: Array) -> Dictionary:
	return {"type": "string", "description": description, "enum": options}


static func ok(result: Variant = null) -> Dictionary:
	return ToolBase.ok(result)


static func fail(message: String, result: Variant = null) -> Dictionary:
	return ToolBase.fail(message, result)


# ---------------------------------------------------------------- paths

## Returns "" when `path` is a safe res:// path, otherwise an error message.
static func check_path(path: String, for_write: bool = false) -> String:
	if not path.begins_with("res://"):
		return "Path must start with res:// (got '%s')" % path
	var rel := path.substr(6)
	if rel.contains("\\"):
		return "Use forward slashes in paths"
	for part in rel.split("/"):
		if part == "..":
			return "Path must not contain '..'"
	var root := ProjectSettings.globalize_path("res://").simplify_path()
	var abs_path := ProjectSettings.globalize_path(path).simplify_path()
	if abs_path != root and not abs_path.begins_with(root + "/"):
		return "Path escapes the project folder"
	if for_write:
		if rel == ".godot" or rel.begins_with(".godot/"):
			return "Writing inside res://.godot is not allowed"
		if path.begins_with(PLUGIN_DIR):
			return "Dradron does not modify its own addon folder"
	return ""


## Tells the editor a file was created or changed so the FileSystem dock and caches update.
static func refresh_file(path: String) -> void:
	var efs := EditorInterface.get_resource_filesystem()
	if efs != null:
		efs.update_file(path)


## Asset types Godot must import before they can be loaded (images, audio, fonts, models...).
const IMPORTED_EXTENSIONS := [
	"svg", "png", "jpg", "jpeg", "webp", "bmp", "tga", "exr", "hdr", "ktx", "dds",
	"wav", "ogg", "mp3", "ttf", "otf", "woff", "woff2", "fnt", "font",
	"glb", "gltf", "fbx", "obj", "dae", "blend",
]


static func needs_import(path: String) -> bool:
	return path.get_extension().to_lower() in IMPORTED_EXTENSIONS


## Creates `dir` and waits until the editor's filesystem knows it. Call before writing an asset
## that must be imported into a possibly new folder: Godot 4.3 does not import files written
## into a folder that a running scan is still discovering.
func prepare_dir(dir: String, timeout_ms: int = 15000) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var efs := EditorInterface.get_resource_filesystem()
	var clean := dir.trim_suffix("/") if dir != "res://" else dir
	if efs == null or efs.get_filesystem_path(clean) != null:
		return
	var tree := plugin.get_tree()
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if not efs.is_scanning():
			if efs.get_filesystem_path(clean) != null:
				return
			efs.scan()
		await tree.process_frame


## Imports freshly written asset files right away and waits until each has its .import file.
## A plain scan is not enough on Godot 4.3: it skips files added in the same second as the
## previous scan of their folder. Registering each file and reimporting it works on 4.3 and
## 4.7; occasional scans (not one per frame, which keeps restarting the import) are the
## fallback. Returns true when every file was imported.
func import_assets(paths: Array, timeout_ms: int = 30000) -> bool:
	var efs := EditorInterface.get_resource_filesystem()
	if efs == null:
		return false
	var tree := plugin.get_tree()
	var deadline := Time.get_ticks_msec() + timeout_ms
	while efs.is_scanning() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	var files := PackedStringArray()
	for p in paths:
		files.append(str(p))
		efs.update_file(str(p))
	efs.reimport_files(files)
	var next_scan := Time.get_ticks_msec() + 500
	while Time.get_ticks_msec() < deadline:
		var missing := false
		for f in files:
			if not FileAccess.file_exists(f + ".import"):
				missing = true
		if not missing and not efs.is_scanning():
			return true
		if missing and not efs.is_scanning() and Time.get_ticks_msec() >= next_scan:
			efs.scan()
			next_scan = Time.get_ticks_msec() + 500
		await tree.process_frame
	return false


## Starts a filesystem scan so new or changed assets get imported (no-op if one is running).
static func request_scan() -> void:
	var efs := EditorInterface.get_resource_filesystem()
	if efs != null and not efs.is_scanning():
		efs.scan()


static func read_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	return f.get_as_text()


## Set by write_text_undoable when the write needs the caller's attention (e.g. unsaved edits).
var last_write_warning := ""


## Writes a text file as one undoable action. Undo restores the old content,
## or deletes the file if it did not exist before.
func write_text_undoable(path: String, content: String, action: String) -> Error:
	last_write_warning = ""
	var existed := FileAccess.file_exists(path)
	var old := read_text(path) if existed else ""
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	# Check the path is writable before recording the action.
	var probe := FileAccess.open(path, FileAccess.READ_WRITE if existed else FileAccess.WRITE)
	if probe == null:
		return FileAccess.get_open_error()
	probe.close()
	var ur := undo_redo()
	ur.create_action("Dradron: " + action)
	ur.add_do_method(self, "_apply_text", path, content, true)
	ur.add_undo_method(self, "_apply_text", path, old, existed)
	ur.commit_action()
	return OK


## Undo/redo target: write (exists=true) or delete (exists=false) a file, then sync the editor.
func _apply_text(path: String, content: String, exists: bool) -> void:
	var before := read_text(path)
	if exists:
		_store_text(path, content)
	elif FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	last_write_warning = sync_after_write(path, content if exists else "", before)


static func _store_text(path: String, content: String) -> Error:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(content)
	f.close()
	return OK


## Keeps in-memory resources and open Script editor tabs in step with a file that changed on
## disk. Without this, the editor would later save a tab's stale text over the new file.
## Returns a warning when an open tab has unsaved edits of its own (it is left untouched).
static func sync_after_write(path: String, content: String, previous: String = "") -> String:
	refresh_file(path)
	if needs_import(path):
		request_scan()
	var warning := _sync_script_editor_tabs(path, content, previous)
	var ext := path.get_extension()
	if ext in ["gd", "gdshader"] and ResourceLoader.has_cached(path) and FileAccess.file_exists(path):
		var res: Resource = load(path)
		if res is Script:
			res.source_code = content
			res.reload(true)
		elif res is Shader:
			res.code = content
	elif ext in ["tscn", "scn"] and path in EditorInterface.get_open_scenes():
		EditorInterface.reload_scene_from_path(path)
		DiskSync.note_saved(path)
	return warning


static func _sync_script_editor_tabs(path: String, content: String, previous: String) -> String:
	var se := EditorInterface.get_script_editor()
	if se == null:
		return ""
	var is_open := false
	for s in se.get_open_scripts():
		if s != null and s.resource_path == path:
			is_open = true
	if not is_open:
		return ""
	# get_open_scripts() and get_open_script_editors() are not index-aligned when non-script
	# files are open, so the tab is identified by its text matching the file before the write.
	for ed in se.get_open_script_editors():
		var code := ed.get_base_editor() as TextEdit
		if code == null:
			continue
		if code.text == content:
			return ""
		if code.text == previous:
			var line := code.get_caret_line()
			code.text = content
			code.set_caret_line(mini(line, code.get_line_count() - 1))
			# The tab now matches the file: not "unsaved", or Godot would ask about it.
			code.tag_saved_version()
			return ""
	return "%s is open in the Script editor with unsaved changes; saving there would overwrite this write." % path


# ---------------------------------------------------------------- nodes

func undo_redo() -> EditorUndoRedoManager:
	return plugin.get_undo_redo()


static func scene_root() -> Node:
	return EditorInterface.get_edited_scene_root()


## Resolves a node path relative to the edited scene root. "" and "." are the root.
## Also accepts paths that start with the root's own name ("Player/Sprite2D").
static func find_node(path: String) -> Node:
	var root := scene_root()
	if root == null:
		return null
	var p := path.strip_edges()
	if p == "" or p == ".":
		return root
	if p.begins_with("./"):
		p = p.substr(2)
	# A real child path wins over the root's own name (a root "Hello" may have a child "Hello").
	var node := root.get_node_or_null(NodePath(p))
	if node != null:
		return node
	if p == str(root.name):
		return root
	if p.begins_with(str(root.name) + "/"):
		return root.get_node_or_null(NodePath(p.substr(str(root.name).length() + 1)))
	return null


static func node_path(node: Node) -> String:
	var root := scene_root()
	if root == null or node == null:
		return ""
	return str(root.get_path_to(node))


static func no_scene_error() -> Dictionary:
	return fail("No scene is open in the editor. Use open_scene or create_scene first.")


static func node_not_found(path: String) -> Dictionary:
	return fail("Node '%s' not found in the edited scene. Call get_open_scene to see valid paths." % path)


## Nodes in `node`'s subtree (including itself) that should be owned by `root`.
## Does not descend into instanced sub-scenes, whose children belong to the instance.
static func owned_subtree(node: Node, root: Node, include_unowned: bool = false) -> Array[Node]:
	var out: Array[Node] = []
	_collect_owned(node, root, include_unowned, out, true)
	return out


static func _collect_owned(node: Node, root: Node, include_unowned: bool, out: Array[Node], is_top: bool) -> void:
	if is_top or include_unowned or node.owner == root:
		out.append(node)
	if node.scene_file_path != "" and not is_top:
		return
	if is_top and node.scene_file_path != "" and node != root:
		return
	for child in node.get_children():
		_collect_owned(child, root, include_unowned, out, false)


## Godot's default value for a property, used to report only changed values.
static func default_value(obj: Object, prop: String) -> Variant:
	var script: Script = obj.get_script()
	if script != null:
		var v: Variant = script.get_property_default_value(prop)
		if v != null:
			return v
	return ClassDB.class_get_property_default_value(obj.get_class(), prop)
