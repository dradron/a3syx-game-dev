@tool
extends "tool_group.gd"
## Opening, creating, saving and inspecting scenes.

## Properties shown in the scene tree summary when they differ from the class default.
const KEY_PROPS := [
	"position", "rotation_degrees", "scale", "size", "text", "visible", "texture", "shape",
	"polygon", "mesh", "zoom", "enabled", "current", "motion_mode", "collision_layer",
	"collision_mask", "stream", "autoplay", "anchors_preset", "modulate", "z_index",
	"wait_time", "one_shot", "process_mode",
]


func get_tools() -> Array:
	return [
		_tool("get_open_scene", ToolBase.KIND_READ,
			"Return the edited scene's path and its node tree. Each node has name, type, path (relative to the root, use it in other tools), script, instanced scene and key non-default properties.",
			{"max_depth": s_int("Maximum tree depth to expand (default 12).")},
			[], _get_open_scene),
		_tool("open_scene", ToolBase.KIND_WRITE,
			"Open a scene in the editor and make it the edited scene.",
			{"path": s_str("res:// path of a .tscn/.scn file.")},
			["path"], _open_scene),
		_tool("create_scene", ToolBase.KIND_WRITE,
			"Create a new scene file with a root node of the given type, save it and open it.",
			{
				"path": s_str("res:// path ending in .tscn."),
				"root_type": s_str("Root node class, e.g. \"Node2D\", \"CharacterBody2D\", \"Control\"."),
				"root_name": s_str("Root node name (default: derived from the file name)."),
				"overwrite": s_bool("Replace the file if it already exists (default false)."),
			},
			["path", "root_type"], _create_scene),
		_tool("save_scene", ToolBase.KIND_WRITE,
			"Save the edited scene. Pass path to save it under a new name (required for scenes never saved).",
			{"path": s_str("Optional res:// .tscn path for 'save as'.")},
			[], _save_scene),
	]


func _get_open_scene(args: Dictionary) -> Dictionary:
	var root := scene_root()
	var open := Array(EditorInterface.get_open_scenes())
	if root == null:
		return ok({"scene_path": null, "open_scenes": open, "message": "No scene is being edited."})
	var max_depth := int(args.get("max_depth", 12))
	return ok({
		"scene_path": root.scene_file_path,
		"open_scenes": open,
		"tree": describe_node(root, root, 0, max_depth),
	})


static func describe_node(node: Node, root: Node, depth: int, max_depth: int) -> Dictionary:
	var d := {"name": str(node.name), "type": node.get_class(), "path": str(root.get_path_to(node))}
	var script: Script = node.get_script()
	if script != null:
		d["script"] = script.resource_path if script.resource_path != "" else "<built-in>"
	if node != root and node.scene_file_path != "":
		d["instance_of"] = node.scene_file_path
	var props := {}
	for prop: String in KEY_PROPS:
		if not prop in node:
			continue
		var value: Variant = node.get(prop)
		if JsonConvert.values_equal(value, default_value(node, prop)):
			continue
		props[prop] = JsonConvert.to_json(value, 2)
	if not props.is_empty():
		d["props"] = props
	var groups: Array = []
	for g in node.get_groups():
		if not str(g).begins_with("_"):
			groups.append(str(g))
	if not groups.is_empty():
		d["groups"] = groups
	var kids: Array = []
	for child in node.get_children():
		if child.owner == root:
			kids.append(child)
	if kids.is_empty():
		return d
	if depth >= max_depth:
		d["children_omitted"] = kids.size()
		return d
	var out: Array = []
	for child in kids:
		out.append(describe_node(child, root, depth + 1, max_depth))
	d["children"] = out
	return d


func _open_scene(args: Dictionary) -> Dictionary:
	var path: String = args.path
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not path.get_extension() in ["tscn", "scn"]:
		return fail("Not a scene file: " + path)
	if not ResourceLoader.exists(path):
		return fail("Scene not found: " + path)
	EditorInterface.open_scene_from_path(path)
	var root := scene_root()
	# Switching to an already open tab can take a few frames (seen on 4.3).
	for i in 30:
		if root != null and root.scene_file_path == path:
			break
		await plugin.get_tree().process_frame
		root = scene_root()
	if root == null or root.scene_file_path != path:
		return fail("The editor could not open %s (check the Output panel)." % path)
	return ok({"scene_path": path, "tree": describe_node(root, root, 0, 3)})


func _create_scene(args: Dictionary) -> Dictionary:
	var path: String = args.path
	var root_type: String = args.root_type
	var err := check_path(path, true)
	if err != "":
		return fail(err)
	if path.get_extension() != "tscn":
		return fail("Scene path must end with .tscn")
	if FileAccess.file_exists(path) and not args.get("overwrite", false):
		return fail("%s already exists. Pass overwrite=true or open it with open_scene." % path)
	if not JsonConvert.class_inherits(root_type, "Node"):
		return fail("'%s' is not a Node class" % root_type)
	var root: Object = JsonConvert.instantiate_class(root_type)
	if root == null or not root is Node:
		return fail("Cannot instantiate '%s'" % root_type)
	var root_name := str(args.get("root_name", ""))
	if root_name == "":
		root_name = path.get_file().get_basename().to_pascal_case()
	root.name = root_name
	var packed := PackedScene.new()
	var pack_err := packed.pack(root)
	root.free()
	if pack_err != OK:
		return fail("Packing the scene failed: " + error_string(pack_err))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var save_err := ResourceSaver.save(packed, path)
	if save_err != OK:
		return fail("Saving %s failed: %s" % [path, error_string(save_err)])
	refresh_file(path)
	EditorInterface.open_scene_from_path(path)
	return ok({"scene_path": path, "root": {"name": root_name, "type": root_type, "path": "."}})


func _save_scene(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var path := str(args.get("path", ""))
	if path != "":
		var err := check_path(path, true)
		if err != "":
			return fail(err)
		if path.get_extension() != "tscn":
			return fail("Scene path must end with .tscn")
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
		EditorInterface.save_scene_as(path)
		refresh_file(path)
		return ok({"scene_path": path})
	if root.scene_file_path == "":
		return fail("This scene has never been saved; pass a path (e.g. res://scenes/main.tscn).")
	var save_err := EditorInterface.save_scene()
	if save_err != OK:
		return fail("Saving failed: " + error_string(save_err))
	return ok({"scene_path": root.scene_file_path})


func group_title() -> String:
	return "Scenes"


func is_core() -> bool:
	return true
