@tool
extends "tool_group.gd"
## More node operations in the edited scene: changing a node's type, unique names, editable
## children and Make Local for instances, metadata, editor lock/grouping, wrapping nodes in a
## new parent, copying branches between scenes, and listing/closing open scenes.

## Properties never copied by change_node_type (handled separately or not meaningful).
const SKIP_COPY := ["script", "owner", "name", "scene_file_path"]


func get_tools() -> Array:
	return [
		_tool("change_node_type", ToolBase.KIND_WRITE,
			"Change a node's class in place, like the Scene dock's Change Type: properties with the same name and type, children, groups, signal connections and a compatible script are kept. Changing the scene root saves and reloads the scene.",
			{
				"path": s_str("Node path relative to the scene root."),
				"new_type": s_str("New class, e.g. \"CharacterBody2D\", or a project class_name."),
			},
			["path", "new_type"], _change_node_type),
		_tool("set_unique_name", ToolBase.KIND_WRITE,
			"Turn 'Access as Unique Name' on or off for a node, so scripts can reach it with %Name.",
			{"path": s_str("Node path."), "enabled": s_bool("true to make the name unique (default true).")},
			["path"], _set_unique_name),
		_tool("set_editable_children", ToolBase.KIND_WRITE,
			"Turn 'Editable Children' on or off for an instanced sub-scene, so its internal nodes can be changed in this scene.",
			{"path": s_str("Path of the instanced scene node."), "enabled": s_bool("Default true.")},
			["path"], _set_editable_children),
		_tool("make_instance_local", ToolBase.KIND_WRITE,
			"Turn an instanced sub-scene into ordinary nodes owned by the edited scene (Scene dock > Make Local). The link to the source .tscn is removed.",
			{"path": s_str("Path of the instanced scene node.")},
			["path"], _make_instance_local),
		_tool("set_node_metadata", ToolBase.KIND_WRITE,
			"Set (or remove with value null) a metadata entry on a node. Metadata is saved with the scene.",
			{
				"path": s_str("Node path."),
				"key": s_str("Metadata name (letters, digits, _)."),
				"value": s_any("JSON value to store; null removes the entry."),
			},
			["path", "key"], _set_node_metadata),
		_tool("get_node_metadata", ToolBase.KIND_READ,
			"List the metadata entries stored on a node.",
			{"path": s_str("Node path.")},
			["path"], _get_node_metadata),
		_tool("set_editor_lock", ToolBase.KIND_WRITE,
			"Lock or unlock 2D/3D/UI nodes in the viewport so they cannot be selected or moved with the mouse (the editor's Lock button).",
			{"paths": s_arr("Node paths."), "locked": s_bool("Default true.")},
			["paths"], _set_editor_lock),
		_tool("set_select_as_group", ToolBase.KIND_WRITE,
			"Make clicking a node's children in the 2D/3D viewport select the node itself (the editor's 'Make selected node's children not selectable' / Group button).",
			{"paths": s_arr("Node paths."), "enabled": s_bool("Default true.")},
			["paths"], _set_select_as_group),
		_tool("group_nodes", ToolBase.KIND_WRITE,
			"Wrap sibling nodes in a new parent node placed where the first of them was. Positions on screen do not change.",
			{
				"paths": s_arr("Paths of sibling nodes to wrap."),
				"parent_type": s_str("Class of the new parent (default: Control for Controls, Node2D for 2D, Node3D for 3D, otherwise Node)."),
				"name": s_str("Name of the new parent (default \"Group\")."),
			},
			["paths"], _group_nodes),
		_tool("copy_nodes_to_scene", ToolBase.KIND_WRITE,
			"Copy node branches from the edited scene into another saved .tscn (which must not be open), or into another parent of the edited scene when target_scene is omitted.",
			{
				"paths": s_arr("Paths of the nodes to copy (each with its children)."),
				"target_scene": s_str("res:// path of the destination .tscn (default: the edited scene)."),
				"target_parent": s_str("Parent path inside the destination scene (default \".\", its root)."),
			},
			["paths"], _copy_nodes_to_scene),
		_tool("list_open_scenes", ToolBase.KIND_READ,
			"List the scenes open in editor tabs and which one is being edited.",
			{}, [], _list_open_scenes),
		_tool("close_scene", ToolBase.KIND_WRITE,
			"Close a scene tab (default: the edited scene). Refuses when it has unsaved changes unless save or discard is true. Needs Godot 4.4+. Closing cannot be undone.",
			{
				"path": s_str("res:// path of an open scene (default: the edited scene)."),
				"save": s_bool("Save before closing (default false)."),
				"discard": s_bool("Close even if there are unsaved changes, losing them (default false)."),
			},
			[], _close_scene),
	]


# ---------------------------------------------------------------- helpers

## Fails unless `node` is a node of the edited scene that the scene itself owns.
func _editable(node: Node, root: Node) -> String:
	if node != root and node.owner != root:
		return "%s belongs to an instanced scene; enable editable children or edit that scene instead." % node.name
	return ""


func _resolve(paths: Variant) -> Variant:
	if typeof(paths) != TYPE_ARRAY or (paths as Array).is_empty():
		return fail("paths must be a non-empty array")
	var nodes: Array[Node] = []
	for p in paths:
		var n := find_node(str(p))
		if n == null:
			return node_not_found(str(p))
		nodes.append(n)
	return nodes


## Re-applies owners after nodes were removed and re-added (removal clears owners).
static func _set_owners(nodes: Array, root: Node) -> void:
	for n: Node in nodes:
		if is_instance_valid(n) and n != root:
			n.owner = root


# ---------------------------------------------------------------- change type

func _change_node_type(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	var new_type := str(args.new_type).strip_edges()
	if not JsonConvert.class_inherits(new_type, "Node"):
		return fail("'%s' is not a Node class. Use search_classes to check the name." % new_type)
	if new_type == node.get_class() and node.get_script() == null:
		return fail("%s is already a %s" % [node.name, new_type])
	var err := _editable(node, root)
	if err != "":
		return fail(err)
	if node != root and node.scene_file_path != "":
		return fail("%s is an instanced scene; change the type inside %s instead." % [node.name, node.scene_file_path])
	if node == root:
		return _change_root_type(root, new_type)
	var obj: Object = JsonConvert.instantiate_class(new_type)
	if obj == null or not obj is Node:
		if obj != null and not obj is RefCounted:
			obj.free()
		return fail("Cannot instantiate '%s' (abstract class?)" % new_type)
	var fresh: Node = obj
	fresh.name = node.name
	var kept_script := ""
	var old_script: Script = node.get_script()
	if old_script != null and fresh.get_script() == null:
		if fresh.is_class(old_script.get_instance_base_type()):
			fresh.set_script(old_script)
			kept_script = old_script.resource_path
	var fresh_props := {}
	for p in fresh.get_property_list():
		fresh_props[p.name] = p.type
	var dropped: Array = []
	for p in node.get_property_list():
		var pname: String = p.name
		if not (p.usage & PROPERTY_USAGE_STORAGE) or pname in SKIP_COPY:
			continue
		var value: Variant = node.get(pname)
		if pname.begins_with("metadata/"):
			fresh.set(pname, value)
			continue
		if fresh_props.has(pname) and fresh_props[pname] == p.type:
			if not JsonConvert.values_equal(fresh.get(pname), value):
				fresh.set(pname, value)
		elif not JsonConvert.values_equal(value, default_value(node, pname)):
			dropped.append(pname)
	for g in node.get_groups():
		if not str(g).begins_with("_"):
			fresh.add_to_group(g, true)
	# Outgoing saved connections move to the new node when it has the same signal.
	for s in node.get_signal_list():
		for c in node.get_signal_connection_list(s.name):
			if c.flags & CONNECT_PERSIST and fresh.has_signal(s.name):
				fresh.connect(s.name, c.callable, c.flags)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Change type of %s to %s" % [node.name, new_type], UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(self, "_swap_nodes", node, fresh, root)
	ur.add_undo_method(self, "_swap_nodes", fresh, node, root)
	# Incoming saved connections are re-targeted to the new node.
	for c in node.get_incoming_connections():
		var cb: Callable = c.callable
		if not (c.flags & CONNECT_PERSIST) or cb.get_object() != node:
			continue
		var sig: Signal = c["signal"]
		var moved := Callable(fresh, cb.get_method())
		ur.add_do_method(sig.get_object(), "disconnect", sig.get_name(), cb)
		ur.add_do_method(sig.get_object(), "connect", sig.get_name(), moved, c.flags)
		ur.add_undo_method(sig.get_object(), "disconnect", sig.get_name(), moved)
		ur.add_undo_method(sig.get_object(), "connect", sig.get_name(), cb, c.flags)
	ur.add_do_reference(fresh)
	ur.add_undo_reference(node)
	EditorInterface.get_selection().remove_node(node)
	ur.commit_action()
	var result := {"path": node_path(fresh), "type": fresh.get_class(), "children_moved": fresh.get_child_count()}
	if old_script != null:
		result["script"] = kept_script if kept_script != "" else "removed (it extends %s)" % old_script.get_instance_base_type()
	if not dropped.is_empty():
		result["dropped_properties"] = dropped
	return ok(result)


## Undo/redo target: puts `to` where `from` is, moving all children across.
func _swap_nodes(from: Node, to: Node, root: Node) -> void:
	var parent := from.get_parent()
	if parent == null:
		return
	var index := from.get_index()
	var owned := owned_subtree(from, root)
	owned.erase(from)
	var kids := from.get_children()
	parent.remove_child(from)
	for c in kids:
		from.remove_child(c)
		to.add_child(c)
	parent.add_child(to)
	parent.move_child(to, index)
	to.owner = root
	_set_owners(owned, root)


## The root cannot be swapped in the live tree, so its type is changed in the saved file.
func _change_root_type(root: Node, new_type: String) -> Dictionary:
	var path := root.scene_file_path
	if path == "" or path.get_extension() != "tscn":
		return fail("Save the scene as a .tscn first; the root's type is changed in the saved file.")
	if not ClassDB.class_exists(new_type):
		return fail("The scene root can only become a built-in class; attach the script afterwards.")
	var script: Script = root.get_script()
	if script != null and not ClassDB.is_parent_class(new_type, script.get_instance_base_type()):
		return fail("The root's script extends %s, which %s is not. Detach or change the script first." % [script.get_instance_base_type(), new_type])
	var save_err := EditorInterface.save_scene()
	if save_err != OK:
		return fail("Saving the scene first failed: " + error_string(save_err))
	var text := read_text(path)
	var re := RegEx.create_from_string("(?m)^\\[node name=\"[^\"]*\"([^\\]]*)\\]")
	var m := re.search(text)
	if m == null:
		return fail("Could not find the root node in " + path)
	var header := m.get_string(0)
	if header.contains("instance="):
		return fail("This is an inherited scene; its root type comes from the base scene.")
	var type_re := RegEx.create_from_string("type=\"[^\"]*\"")
	var new_header := type_re.sub(header, "type=\"%s\"" % new_type)
	var new_text := text.substr(0, m.get_start()) + new_header + text.substr(m.get_end())
	var old_type := root.get_class()
	var werr := write_text_undoable(path, new_text, "Change root type to " + new_type)
	if werr != OK:
		return fail("Writing %s failed: %s" % [path, error_string(werr)])
	var now := scene_root()
	return ok({"path": ".", "type": now.get_class() if now != null else new_type, "previous_type": old_type, "note": "The scene was saved and reloaded; undo with editor_undo history=global."})


# ---------------------------------------------------------------- simple flags

func _set_unique_name(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	if node == root:
		return fail("The scene root does not need a unique name; use get_owner() or the root itself.")
	var err := _editable(node, root)
	if err != "":
		return fail(err)
	var enabled: bool = args.get("enabled", true)
	if enabled and not node.unique_name_in_owner:
		var other := root.get_node_or_null("%" + str(node.name))
		if other != null and other != node:
			return fail("Another node (%s) already uses the unique name %%%s" % [node_path(other), node.name])
	var ur := undo_redo()
	ur.create_action("GodotPilot: Unique name for %s" % node.name, UndoRedo.MERGE_DISABLE, root)
	ur.add_do_property(node, "unique_name_in_owner", enabled)
	ur.add_undo_property(node, "unique_name_in_owner", node.unique_name_in_owner)
	ur.commit_action()
	return ok({"path": node_path(node), "unique": node.unique_name_in_owner, "access": "%" + str(node.name) if enabled else ""})


func _set_editable_children(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	if node == root or node.scene_file_path == "":
		return fail("%s is not an instanced scene" % node.name)
	var enabled: bool = args.get("enabled", true)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Editable children of %s" % node.name, UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(root, "set_editable_instance", node, enabled)
	ur.add_undo_method(root, "set_editable_instance", node, root.is_editable_instance(node))
	ur.commit_action()
	return ok({"path": node_path(node), "editable_children": root.is_editable_instance(node)})


func _make_instance_local(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	if node == root or node.scene_file_path == "":
		return fail("%s is not an instanced scene" % node.name)
	var err := _editable(node, root)
	if err != "":
		return fail(err)
	var source := node.scene_file_path
	var inner: Array[Node] = []
	_collect_owned_by(node, node, inner)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Make %s local" % node.name, UndoRedo.MERGE_DISABLE, root)
	if root.is_editable_instance(node):
		ur.add_do_method(root, "set_editable_instance", node, false)
		ur.add_undo_method(root, "set_editable_instance", node, true)
	ur.add_do_property(node, "scene_file_path", "")
	ur.add_undo_property(node, "scene_file_path", source)
	for n in inner:
		ur.add_do_method(n, "set_owner", root)
		ur.add_undo_method(n, "set_owner", node)
	ur.commit_action()
	return ok({"path": node_path(node), "was_instance_of": source, "nodes_made_local": inner.size()})


## Descendants of `n` owned by `owner_node` (nested instances keep their own internals).
static func _collect_owned_by(n: Node, owner_node: Node, out: Array[Node]) -> void:
	for c in n.get_children():
		if c.owner == owner_node:
			out.append(c)
		_collect_owned_by(c, owner_node, out)


# ---------------------------------------------------------------- metadata

func _set_node_metadata(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	var key := str(args.key).strip_edges()
	if not key.is_valid_identifier():
		return fail("Metadata name must be a valid identifier (letters, digits, _), got '%s'" % key)
	var value: Variant = args.get("value")
	var had := node.has_meta(key)
	if value == null and not had:
		return fail("%s has no metadata '%s'" % [node.name, key])
	var ur := undo_redo()
	ur.create_action("GodotPilot: Metadata %s on %s" % [key, node.name], UndoRedo.MERGE_DISABLE, root)
	if value == null:
		ur.add_do_method(node, "remove_meta", key)
	else:
		ur.add_do_method(node, "set_meta", key, value)
	if had:
		ur.add_undo_method(node, "set_meta", key, node.get_meta(key))
	else:
		ur.add_undo_method(node, "remove_meta", key)
	ur.commit_action()
	var now: Variant = node.get_meta(key) if node.has_meta(key) else null
	return ok({"path": node_path(node), "key": key, "removed": value == null, "value": JsonConvert.to_json(now, 2)})


func _get_node_metadata(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	var out := {}
	for k in node.get_meta_list():
		out[str(k)] = JsonConvert.to_json(node.get_meta(k), 2)
	return ok({"path": node_path(node), "metadata": out})


# ---------------------------------------------------------------- editor lock / group

func _set_editor_lock(args: Dictionary) -> Dictionary:
	return _set_edit_meta(args, "_edit_lock_", args.get("locked", true), "Lock")


func _set_select_as_group(args: Dictionary) -> Dictionary:
	return _set_edit_meta(args, "_edit_group_", args.get("enabled", true), "Group")


func _set_edit_meta(args: Dictionary, key: String, on: bool, label: String) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var found: Variant = _resolve(args.get("paths"))
	if typeof(found) == TYPE_DICTIONARY:
		return found
	for n: Node in found:
		if not (n is CanvasItem or n is Node3D):
			return fail("%s (%s) is not a 2D, 3D or UI node" % [n.name, n.get_class()])
	var ur := undo_redo()
	ur.create_action("GodotPilot: %s %d node(s)" % [label if on else "Un" + label.to_lower(), (found as Array).size()], UndoRedo.MERGE_DISABLE, root)
	var changed: Array = []
	for n: Node in found:
		if n.has_meta(key) == on:
			continue
		if on:
			ur.add_do_method(n, "set_meta", key, true)
			ur.add_undo_method(n, "remove_meta", key)
		else:
			ur.add_do_method(n, "remove_meta", key)
			ur.add_undo_method(n, "set_meta", key, n.get_meta(key))
		changed.append(node_path(n))
	ur.commit_action()
	return ok({"changed": changed, "enabled": on})


# ---------------------------------------------------------------- group into a new parent

func _group_nodes(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var found: Variant = _resolve(args.get("paths"))
	if typeof(found) == TYPE_DICTIONARY:
		return found
	var nodes: Array[Node] = found
	var parent := nodes[0].get_parent()
	for n in nodes:
		if n == root:
			return fail("The scene root cannot be grouped")
		if n.get_parent() != parent:
			return fail("All nodes must have the same parent (%s is under %s)" % [node_path(n), node_path(n.get_parent())])
		var err := _editable(n, root)
		if err != "":
			return fail(err)
	if parent != root and parent.owner != root:
		return fail("Cannot add a parent inside an instanced scene")
	var type := str(args.get("parent_type", ""))
	if type == "":
		type = _common_type(nodes)
	if not JsonConvert.class_inherits(type, "Node"):
		return fail("'%s' is not a Node class" % type)
	var obj: Object = JsonConvert.instantiate_class(type)
	if obj == null or not obj is Node:
		return fail("Cannot instantiate '%s'" % type)
	var group: Node = obj
	var group_name := str(args.get("name", "Group"))
	if group_name == "" or group_name.validate_node_name() != group_name:
		group.free()
		return fail("Invalid node name '%s'" % group_name)
	var existing := parent.get_node_or_null(NodePath(group_name))
	if existing != null and not existing in nodes:
		group.free()
		return fail("%s already has a child named '%s'" % [parent.name, group_name])
	group.name = group_name
	if group is Control:
		# Fill the old parent so anchored children keep their layout.
		(group as Control).set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		(group as Control).mouse_filter = Control.MOUSE_FILTER_IGNORE
	nodes.sort_custom(func(a: Node, b: Node) -> bool: return a.get_index() < b.get_index())
	var first := nodes[0].get_index()
	var ur := undo_redo()
	ur.create_action("GodotPilot: Group %d node(s) under %s" % [nodes.size(), group_name], UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(self, "_wrap", parent, group, nodes, first, root)
	ur.add_undo_method(self, "_unwrap", parent, group, nodes, nodes.map(func(n: Node) -> int: return n.get_index()), root)
	ur.add_do_reference(group)
	ur.commit_action()
	return ok({"path": node_path(group), "type": group.get_class(), "children": nodes.map(func(n: Node) -> String: return node_path(n))})


static func _common_type(nodes: Array[Node]) -> String:
	for type in ["Control", "Node2D", "Node3D"]:
		if nodes.all(func(n: Node) -> bool: return n.is_class(type)):
			return type
	return "Node"


func _wrap(parent: Node, group: Node, nodes: Array, index: int, root: Node) -> void:
	var owned: Array = []
	for n: Node in nodes:
		owned.append_array(owned_subtree(n, root))
	parent.add_child(group)
	parent.move_child(group, index)
	group.owner = root
	for n: Node in nodes:
		parent.remove_child(n)
		group.add_child(n)
	_set_owners(owned, root)


func _unwrap(parent: Node, group: Node, nodes: Array, indices: Array, root: Node) -> void:
	var owned: Array = []
	for n: Node in nodes:
		owned.append_array(owned_subtree(n, root))
	parent.remove_child(group)
	for i in nodes.size():
		var n: Node = nodes[i]
		group.remove_child(n)
		parent.add_child(n)
		parent.move_child(n, indices[i])
	_set_owners(owned, root)


# ---------------------------------------------------------------- copy branches

func _copy_nodes_to_scene(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var found: Variant = _resolve(args.get("paths"))
	if typeof(found) == TYPE_DICTIONARY:
		return found
	var nodes: Array[Node] = found
	for n in nodes:
		if n == root:
			return fail("The scene root cannot be copied; use save_scene with a new path instead.")
	var target := str(args.get("target_scene", ""))
	var parent_path := str(args.get("target_parent", "."))
	if target == "" or target == root.scene_file_path:
		return _copy_within(nodes, parent_path, root)
	var err := check_path(target, true)
	if err != "":
		return fail(err)
	if target.get_extension() != "tscn":
		return fail("target_scene must be a .tscn file")
	if not FileAccess.file_exists(target):
		return fail("Scene not found: " + target)
	if target in EditorInterface.get_open_scenes():
		return fail("%s is open in the editor. Switch to it (open_scene) and copy there, or close it first." % target)
	var packed := ResourceLoader.load(target, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null:
		return fail("Could not load " + target)
	var dest_root := packed.instantiate(PackedScene.GEN_EDIT_STATE_MAIN)
	if dest_root == null:
		return fail("Could not instantiate " + target)
	var dest_parent := dest_root if parent_path in ["", "."] else dest_root.get_node_or_null(NodePath(parent_path))
	if dest_parent == null:
		dest_root.free()
		return fail("Node '%s' not found in %s" % [parent_path, target])
	if dest_parent != dest_root and dest_parent.owner != dest_root:
		dest_root.free()
		return fail("Cannot add nodes inside an instanced scene in " + target)
	var added: Array = []
	for n in nodes:
		var copy := _branch_copy(n, root)
		_drop_outside_connections(copy, copy)
		dest_parent.add_child(copy, true)
		copy.owner = dest_root
		_reown(copy, dest_root)
		added.append(str(dest_root.get_path_to(copy)))
	var out := PackedScene.new()
	var perr := out.pack(dest_root)
	dest_root.free()
	if perr != OK:
		return fail("Packing %s failed: %s" % [target, error_string(perr)])
	var before := snapshot([target])
	var serr := ResourceSaver.save(out, target)
	if serr != OK:
		return fail("Saving %s failed: %s" % [target, error_string(serr)])
	refresh_file(target)
	record_files("Copy nodes to " + target.get_file(), before)
	return ok({"target_scene": target, "added": added})


## Copy of `node` whose own nodes are marked as the copy's (owner = copy root placeholder).
func _branch_copy(node: Node, root: Node) -> Node:
	var flags := Node.DUPLICATE_SIGNALS | Node.DUPLICATE_GROUPS | Node.DUPLICATE_SCRIPTS | Node.DUPLICATE_USE_INSTANTIATION
	var copy := node.duplicate(flags)
	# Mark nodes the edited scene owned so the destination scene can own them too.
	for original in owned_subtree(node, root):
		var twin := copy if original == node else copy.get_node_or_null(node.get_path_to(original))
		if twin != null:
			twin.set_meta("__gp_owned", true)
	return copy


static func _reown(n: Node, dest_root: Node) -> void:
	for c in n.get_children():
		if c.has_meta("__gp_owned"):
			c.owner = dest_root
		_reown(c, dest_root)
	if n.has_meta("__gp_owned"):
		n.remove_meta("__gp_owned")


## Connections to nodes outside the copied branch cannot exist in the destination scene.
static func _drop_outside_connections(n: Node, branch: Node) -> void:
	for s in n.get_signal_list():
		for c in n.get_signal_connection_list(s.name):
			var target := (c.callable as Callable).get_object() as Node
			if target != null and target != branch and not branch.is_ancestor_of(target):
				n.disconnect(s.name, c.callable)
	for child in n.get_children():
		_drop_outside_connections(child, branch)


func _copy_within(nodes: Array[Node], parent_path: String, root: Node) -> Dictionary:
	var parent := find_node(parent_path)
	if parent == null:
		return node_not_found(parent_path)
	if parent != root and (parent.owner != root or parent.scene_file_path != ""):
		return fail("Cannot add children inside an instanced scene")
	for n in nodes:
		if n == parent or n.is_ancestor_of(parent):
			return fail("Cannot copy %s into itself" % n.name)
	var copies: Array[Node] = []
	var owned: Array = []  # [copy root, [nodes to own]] pairs
	for n in nodes:
		var flags := Node.DUPLICATE_SIGNALS | Node.DUPLICATE_GROUPS | Node.DUPLICATE_SCRIPTS | Node.DUPLICATE_USE_INSTANTIATION
		var dup := n.duplicate(flags)
		var own: Array = []
		for o in owned_subtree(n, root):
			var twin := dup if o == n else dup.get_node_or_null(n.get_path_to(o))
			if twin != null:
				own.append(twin)
		copies.append(dup)
		owned.append(own)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Copy %d node(s) to %s" % [nodes.size(), parent.name], UndoRedo.MERGE_DISABLE, root)
	for i in copies.size():
		ur.add_do_method(parent, "add_child", copies[i], true)
		for o: Node in owned[i]:
			ur.add_do_method(o, "set_owner", root)
		ur.add_do_reference(copies[i])
		ur.add_undo_method(parent, "remove_child", copies[i])
	ur.commit_action()
	return ok({"target_scene": root.scene_file_path, "added": copies.map(func(c: Node) -> String: return node_path(c))})


# ---------------------------------------------------------------- open scenes

func _list_open_scenes(_args: Dictionary) -> Dictionary:
	var root := scene_root()
	var current := root.scene_file_path if root != null else ""
	var out: Array = []
	for p in EditorInterface.get_open_scenes():
		out.append({"path": p, "current": p == current})
	var result := {"scenes": out, "current": current}
	var dirty := _current_tab_dirty()
	if dirty >= 0:
		result["current_unsaved"] = dirty == 1
	return ok(result)


## 1 when the edited scene's tab shows unsaved changes, 0 when not, -1 when unknown.
static func _current_tab_dirty() -> int:
	var base := EditorInterface.get_base_control()
	if base == null:
		return -1
	for holder in base.find_children("*", "EditorSceneTabs", true, false):
		for bar in holder.find_children("*", "TabBar", true, false):
			var tabs := bar as TabBar
			if tabs.tab_count == 0 or tabs.current_tab < 0:
				continue
			return 1 if tabs.get_tab_title(tabs.current_tab).contains("(*)") else 0
	return -1


func _close_scene(args: Dictionary) -> Dictionary:
	if not EditorInterface.has_method("close_scene"):
		return fail("Closing scenes needs Godot 4.4 or newer.")
	var path := str(args.get("path", ""))
	var root := scene_root()
	if path != "":
		var err := check_path(path)
		if err != "":
			return fail(err)
		if not path in EditorInterface.get_open_scenes():
			return fail("%s is not open. Open scenes: %s" % [path, ", ".join(EditorInterface.get_open_scenes())])
		if root == null or root.scene_file_path != path:
			EditorInterface.open_scene_from_path(path)
			root = scene_root()
	if root == null:
		return no_scene_error()
	var closing := root.scene_file_path
	for i in 2:
		await plugin.get_tree().process_frame
	if args.get("save", false):
		if closing == "":
			return fail("This scene was never saved; use save_scene with a path first.")
		var serr := EditorInterface.save_scene()
		if serr != OK:
			return fail("Saving failed: " + error_string(serr))
	elif not args.get("discard", false):
		var dirty := _current_tab_dirty()
		if dirty != 0:
			return fail("%s has unsaved changes%s. Pass save=true or discard=true." % [closing if closing != "" else "The scene", "" if dirty == 1 else " (or they could not be checked)"])
	var cerr: int = EditorInterface.call("close_scene")
	if cerr != OK:
		return fail("Closing failed: " + error_string(cerr))
	var now := scene_root()
	return ok({"closed": closing, "current": now.scene_file_path if now != null else ""})


func group_title() -> String:
	return "More node operations"


## Occasional operations: not listed by default, reachable through find_tools.
func is_relevant(_project_classes: Dictionary) -> bool:
	return false
