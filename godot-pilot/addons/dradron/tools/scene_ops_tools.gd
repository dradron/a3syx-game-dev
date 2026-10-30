@tool
extends "tool_group.gd"
## Scene-level operations: reloading, turning a branch into its own scene, inherited scenes
## and dependency listing.


func get_tools() -> Array:
	return [
		_tool("reload_scene", ToolBase.KIND_WRITE,
			"Reload the edited scene from disk, discarding unsaved changes in the editor.",
			{}, [], _reload_scene),
		_tool("save_branch_as_scene", ToolBase.KIND_WRITE,
			"Save a node and its children as a new .tscn, then (by default) replace the branch with an instance of it. Like Scene dock > Save Branch as Scene.",
			{
				"path": s_str("Node path of the branch root."),
				"scene_path": s_str("res:// path of the new .tscn."),
				"replace": s_bool("Replace the branch with an instance of the new scene (default true)."),
			},
			["path", "scene_path"], _save_branch),
		_tool("create_inherited_scene", ToolBase.KIND_WRITE,
			"Create a new scene that inherits from an existing one (Scene > New Inherited Scene) and open it.",
			{
				"base_scene": s_str("res:// path of the scene to inherit from."),
				"path": s_str("res:// path of the new .tscn."),
				"open": s_bool("Open the new scene in the editor (default true)."),
			},
			["base_scene", "path"], _create_inherited),
		_tool("get_scene_dependencies", ToolBase.KIND_READ,
			"List the files a scene or resource depends on (scripts, textures, sub-scenes...).",
			{
				"path": s_str("res:// path of a scene or resource (default: the edited scene)."),
				"recursive": s_bool("Also list dependencies of dependencies (default false)."),
			},
			[], _get_dependencies),
	]


func _reload_scene(_args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var path := root.scene_file_path
	if path == "":
		return fail("The edited scene has never been saved, so there is nothing to reload.")
	EditorInterface.reload_scene_from_path(path)
	DiskSync.note_saved(path)
	return ok({"scene_path": path})


func _save_branch(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	var scene_path := str(args.scene_path)
	var err := check_path(scene_path, true)
	if err != "":
		return fail(err)
	if scene_path.get_extension() != "tscn":
		return fail("Scene path must end with .tscn")
	if FileAccess.file_exists(scene_path):
		return fail("%s already exists" % scene_path)
	if node.scene_file_path != "" and node != root:
		return fail("%s is already an instance of %s" % [node.name, node.scene_file_path])
	var copy := node.duplicate()
	for original in owned_subtree(node, root):
		if original == node:
			continue
		var twin := copy.get_node_or_null(node.get_path_to(original))
		if twin != null:
			twin.owner = copy
	_drop_outside_connections(copy, copy)
	var packed := PackedScene.new()
	var pack_err := packed.pack(copy)
	copy.free()
	if pack_err != OK:
		return fail("Packing failed: " + error_string(pack_err))
	var before := snapshot([scene_path])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(scene_path.get_base_dir()))
	var save_err := ResourceSaver.save(packed, scene_path)
	if save_err != OK:
		return fail("Saving %s failed: %s" % [scene_path, error_string(save_err)])
	refresh_file(scene_path)
	var replace: bool = args.get("replace", true) and node != root
	if not replace:
		record_files("Save branch %s" % node.name, before)
		return ok({"scene_path": scene_path, "replaced": false})
	var instance: Node = (load(scene_path) as PackedScene).instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	instance.name = node.name
	var parent := node.get_parent()
	var index := node.get_index()
	var after := snapshot([scene_path])
	var ur := undo_redo()
	ur.create_action("Dradron: Save branch %s as scene" % node.name, UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(self, "_restore_files", after)
	ur.add_do_method(parent, "remove_child", node)
	ur.add_do_method(parent, "add_child", instance, true)
	ur.add_do_method(parent, "move_child", instance, index)
	ur.add_do_property(instance, "owner", root)
	ur.add_do_reference(instance)
	ur.add_undo_method(parent, "remove_child", instance)
	ur.add_undo_method(parent, "add_child", node, true)
	ur.add_undo_method(parent, "move_child", node, index)
	ur.add_undo_method(self, "_restore_files", before)
	ur.add_undo_reference(node)
	# The instance keeps the branch root's saved connections, in both directions.
	for s in node.get_signal_list():
		for c in node.get_signal_connection_list(s.name):
			if c.flags & CONNECT_PERSIST and instance.has_signal(s.name):
				instance.connect(s.name, c.callable, c.flags)
	for c in node.get_incoming_connections():
		var cb: Callable = c.callable
		if c.flags & CONNECT_PERSIST and cb.get_object() == node:
			var sig: Signal = c["signal"]
			var moved := Callable(instance, cb.get_method())
			ur.add_do_method(sig.get_object(), "connect", sig.get_name(), moved, c.flags)
			ur.add_undo_method(sig.get_object(), "disconnect", sig.get_name(), moved)
	ur.commit_action()
	return ok({"scene_path": scene_path, "replaced": true, "instance": node_path(instance)})


## Connections to nodes outside the branch cannot be saved in the branch's own scene (the
## instance in the original scene keeps them).
static func _drop_outside_connections(n: Node, branch: Node) -> void:
	for c in n.get_incoming_connections():
		var sig: Signal = c["signal"]
		var src := sig.get_object() as Node
		if src != null and src != branch and not branch.is_ancestor_of(src):
			sig.disconnect(c.callable)
	for s in n.get_signal_list():
		for c in n.get_signal_connection_list(s.name):
			var target := (c.callable as Callable).get_object() as Node
			if target != null and target != branch and not branch.is_ancestor_of(target):
				n.disconnect(s.name, c.callable)
	for child in n.get_children():
		_drop_outside_connections(child, branch)


func _create_inherited(args: Dictionary) -> Dictionary:
	var base := str(args.base_scene)
	var path := str(args.path)
	var err := check_path(base)
	if err == "":
		err = check_path(path, true)
	if err != "":
		return fail(err)
	if path.get_extension() != "tscn":
		return fail("Scene path must end with .tscn")
	if not ResourceLoader.exists(base, "PackedScene"):
		return fail("Scene not found: " + base)
	if FileAccess.file_exists(path):
		return fail("%s already exists" % path)
	var state := (load(base) as PackedScene).get_state()
	if state.get_node_count() == 0:
		return fail("Could not read " + base)
	# An inherited scene is a root node that instances the base scene; written directly because
	# PackedScene.pack() flattens the instance.
	var uid := ResourceLoader.get_resource_uid(base)
	var uid_attr := " uid=\"%s\"" % ResourceUID.id_to_text(uid) if uid != ResourceUID.INVALID_ID else ""
	var text := "[gd_scene load_steps=2 format=3]\n\n[ext_resource type=\"PackedScene\"%s path=\"%s\" id=\"1_base\"]\n\n[node name=\"%s\" instance=ExtResource(\"1_base\")]\n" % [
		uid_attr, base, str(state.get_node_name(0)).c_escape()]
	var before := snapshot([path])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var save_err := _store_text(path, text)
	if save_err != OK:
		return fail("Saving failed: " + error_string(save_err))
	refresh_file(path)
	record_files("Create inherited scene", before)
	if args.get("open", true):
		EditorInterface.open_scene_from_path(path)
	return ok({"scene_path": path, "inherits": base})


func _get_dependencies(args: Dictionary) -> Dictionary:
	var path := str(args.get("path", ""))
	if path == "":
		if scene_root() == null or scene_root().scene_file_path == "":
			return fail("Pass a path, or open a saved scene")
		path = scene_root().scene_file_path
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not FileAccess.file_exists(path):
		return fail("File not found: " + path)
	var seen := {}
	var out: Array = []
	_collect_deps(path, args.get("recursive", false), seen, out)
	return ok({"path": path, "dependencies": out})


func _collect_deps(path: String, recursive: bool, seen: Dictionary, out: Array) -> void:
	for d in ResourceLoader.get_dependencies(path):
		var entry := parse_dependency(d)
		if entry.path == "" or seen.has(entry.path):
			continue
		seen[entry.path] = true
		entry["exists"] = FileAccess.file_exists(entry.path) or ResourceLoader.exists(entry.path)
		out.append(entry)
		if recursive and entry.exists and entry.path.get_extension() in ["tscn", "tres", "scn", "res"]:
			_collect_deps(entry.path, true, seen, out)


## ResourceLoader.get_dependencies entries are "path::type" or "uid://..::type::path".
static func parse_dependency(d: String) -> Dictionary:
	var parts := d.split("::")
	var path := ""
	var type := ""
	for p in parts:
		if p.begins_with("res://"):
			path = p
		elif p != "" and not p.begins_with("uid://"):
			type = p
	if path == "" and parts.size() > 0 and parts[0].begins_with("uid://"):
		var id := ResourceUID.text_to_id(parts[0])
		if ResourceUID.has_id(id):
			path = ResourceUID.get_id_path(id)
	return {"path": path, "type": type}


func group_title() -> String:
	return "Scene operations (inherit, save branch, dependencies)"
