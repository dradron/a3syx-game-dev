@tool
extends RefCounted
## Base class for a family of tools. Provides schema building, path validation,
## node lookup and undo/redo helpers shared by every group.

const ToolBase = preload("tool_base.gd")
const JsonConvert = preload("json_convert.gd")

const PLUGIN_DIR := "res://addons/godot_pilot/"

var plugin: EditorPlugin


func _init(p_plugin: EditorPlugin) -> void:
	plugin = p_plugin


## Override: return an Array of ToolBase.
func get_tools() -> Array:
	return []


# ---------------------------------------------------------------- building tools

func _tool(tool_name: String, kind: String, description: String, properties: Dictionary, required: Array, method: Callable) -> RefCounted:
	var schema := {"type": "object", "properties": properties}
	if not required.is_empty():
		schema["required"] = required
	return ToolBase.new(tool_name, kind, description, schema, method)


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
			return "GodotPilot does not modify its own addon folder"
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
	ur.create_action("GodotPilot: " + action)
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
