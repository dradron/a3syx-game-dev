@tool
extends "tool_group.gd"
## Node editing in the edited scene. Every change is one EditorUndoRedoManager action,
## so Ctrl+Z in the editor reverts it.

const MAX_PROPERTY_LIST := 400


func get_tools() -> Array:
	var props_desc := "Initial property values as {\"name\": value}. Vectors are [x, y], colors \"#rrggbb\", resources a res:// path or {\"_type\": \"RectangleShape2D\", \"size\": [32, 32]}."
	return [
		_tool("add_node", ToolBase.KIND_WRITE,
			"Add a new node to the edited scene.",
			{
				"parent": s_str("Parent node path relative to the scene root (\".\" for the root)."),
				"type": s_str("Node class, e.g. \"Sprite2D\", or a project class_name."),
				"name": s_str("Node name (default: the type name)."),
				"properties": s_obj(props_desc),
			},
			["type"], _add_node),
		_tool("remove_node", ToolBase.KIND_WRITE,
			"Delete a node (and its children) from the edited scene.",
			{"path": s_str("Node path relative to the scene root.")},
			["path"], _remove_node),
		_tool("rename_node", ToolBase.KIND_WRITE,
			"Rename a node.",
			{"path": s_str("Node path."), "new_name": s_str("New name.")},
			["path", "new_name"], _rename_node),
		_tool("reparent_node", ToolBase.KIND_WRITE,
			"Move a node under a different parent.",
			{
				"path": s_str("Node to move."),
				"new_parent": s_str("New parent path (\".\" for the root)."),
				"keep_global_transform": s_bool("Keep the node's global position (default true)."),
			},
			["path", "new_parent"], _reparent_node),
		_tool("duplicate_node", ToolBase.KIND_WRITE,
			"Duplicate a node and its children next to the original.",
			{"path": s_str("Node to duplicate."), "new_name": s_str("Name for the copy (optional).")},
			["path"], _duplicate_node),
		_tool("get_node_properties", ToolBase.KIND_READ,
			"List a node's editor-visible properties with their types and current values.",
			{
				"path": s_str("Node path."),
				"filter": s_str("Only properties whose name contains this text."),
				"changed_only": s_bool("Only properties that differ from the default (default false)."),
			},
			["path"], _get_node_properties),
		_tool("set_node_property", ToolBase.KIND_WRITE,
			"Set one or more properties on a node. Values are converted to the property's Godot type. Use \"property\"+\"value\" for one, or \"properties\" for several. Sub-properties like \"position:x\" are allowed.",
			{
				"path": s_str("Node path."),
				"property": s_str("Property name."),
				"value": s_any("New value (JSON)."),
				"properties": s_obj(props_desc),
			},
			["path"], _set_node_property),
		_tool("instance_scene", ToolBase.KIND_WRITE,
			"Instance a PackedScene (.tscn) as a child node in the edited scene.",
			{
				"scene_path": s_str("res:// path of the scene to instance."),
				"parent": s_str("Parent node path (default \".\")."),
				"name": s_str("Name for the instance (optional)."),
				"properties": s_obj(props_desc),
			},
			["scene_path"], _instance_scene),
		_tool("connect_signal", ToolBase.KIND_WRITE,
			"Connect a signal from one node to a method on another (saved with the scene).",
			{
				"source": s_str("Path of the node that emits the signal."),
				"signal": s_str("Signal name, e.g. \"body_entered\"."),
				"target": s_str("Path of the node that receives it."),
				"method": s_str("Method name on the target, e.g. \"_on_area_body_entered\"."),
			},
			["source", "signal", "target", "method"], _connect_signal),
		_tool("get_selection", ToolBase.KIND_READ,
			"Return the nodes currently selected in the editor.",
			{}, [], _get_selection),
		_tool("set_selection", ToolBase.KIND_WRITE,
			"Select nodes in the editor (replaces the current selection).",
			{"paths": s_arr("Node paths to select; empty clears the selection.")},
			["paths"], _set_selection),
	]


# ---------------------------------------------------------------- add / instance

func _add_node(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var parent_path := str(args.get("parent", "."))
	var parent := find_node(parent_path)
	if parent == null:
		return node_not_found(parent_path)
	var type: String = args.type
	if not JsonConvert.class_inherits(type, "Node"):
		return fail("'%s' is not a Node class. Use get_class_docs to check the name." % type)
	var obj: Object = JsonConvert.instantiate_class(type)
	if obj == null or not obj is Node:
		return fail("Cannot instantiate '%s' (abstract class?)" % type)
	var node: Node = obj
	var node_name := str(args.get("name", ""))
	if node_name != "":
		if node_name.validate_node_name() != node_name:
			node.free()
			return fail("Invalid node name '%s'" % node_name)
		node.name = node_name
	else:
		node.name = type
	var prop_err := _apply_initial(node, args.get("properties", {}))
	if prop_err != "":
		node.free()
		return fail(prop_err)
	_commit_add("Add " + str(node.name), parent, node, root)
	return ok({"path": node_path(node), "name": str(node.name), "type": node.get_class()})


func _instance_scene(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var scene_path: String = args.scene_path
	var err := check_path(scene_path)
	if err != "":
		return fail(err)
	if scene_path == root.scene_file_path:
		return fail("A scene cannot instance itself.")
	if not ResourceLoader.exists(scene_path):
		return fail("Scene not found: " + scene_path)
	var packed := load(scene_path) as PackedScene
	if packed == null:
		return fail("%s is not a PackedScene" % scene_path)
	var parent_path := str(args.get("parent", "."))
	var parent := find_node(parent_path)
	if parent == null:
		return node_not_found(parent_path)
	var inst := packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	if inst == null:
		return fail("Instancing %s failed" % scene_path)
	var inst_name := str(args.get("name", ""))
	if inst_name != "":
		inst.name = inst_name
	var prop_err := _apply_initial(inst, args.get("properties", {}))
	if prop_err != "":
		inst.free()
		return fail(prop_err)
	_commit_add("Instance " + scene_path.get_file(), parent, inst, root)
	return ok({"path": node_path(inst), "name": str(inst.name), "instance_of": scene_path})


func _apply_initial(node: Node, props: Variant) -> String:
	if typeof(props) != TYPE_DICTIONARY:
		return "properties must be an object"
	for key: String in props:
		var r := JsonConvert.apply_property(node, key, props[key])
		if not r.ok:
			return "%s: %s" % [key, r.error]
	return ""


func _commit_add(action: String, parent: Node, node: Node, root: Node) -> void:
	var ur := undo_redo()
	ur.create_action("GodotPilot: " + action, UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(parent, "add_child", node, true)
	for n in owned_subtree(node, root, true):
		ur.add_do_method(n, "set_owner", root)
	ur.add_do_reference(node)
	ur.add_undo_method(parent, "remove_child", node)
	ur.commit_action()


# ---------------------------------------------------------------- remove / rename / move

func _remove_node(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	if node == root:
		return fail("Cannot remove the scene root. Create a new scene instead.")
	var parent := node.get_parent()
	var path := node_path(node)
	EditorInterface.get_selection().remove_node(node)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Remove " + str(node.name), UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(parent, "remove_child", node)
	ur.add_undo_method(parent, "add_child", node)
	ur.add_undo_method(parent, "move_child", node, node.get_index())
	for n in owned_subtree(node, root):
		ur.add_undo_method(n, "set_owner", root)
	ur.add_undo_reference(node)
	ur.commit_action()
	return ok({"removed": path})


func _rename_node(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	var new_name: String = args.new_name
	if new_name == "" or new_name.validate_node_name() != new_name:
		return fail("Invalid node name '%s' (avoid . : @ / \" %%)" % new_name)
	var parent := node.get_parent()
	if parent != null and parent.has_node(NodePath(new_name)) and parent.get_node(NodePath(new_name)) != node:
		return fail("A sibling named '%s' already exists" % new_name)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Rename %s to %s" % [node.name, new_name], UndoRedo.MERGE_DISABLE, root)
	ur.add_do_property(node, "name", new_name)
	ur.add_undo_property(node, "name", node.name)
	ur.commit_action()
	return ok({"path": node_path(node), "name": str(node.name)})


func _reparent_node(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	var new_parent := find_node(args.new_parent)
	if new_parent == null:
		return node_not_found(args.new_parent)
	if node == root:
		return fail("Cannot reparent the scene root.")
	if new_parent == node or node.is_ancestor_of(new_parent):
		return fail("Cannot move a node under itself or its own child.")
	if new_parent.scene_file_path != "" and new_parent != root:
		return fail("Cannot add children inside an instanced scene.")
	var old_parent := node.get_parent()
	if old_parent == new_parent:
		return ok({"path": node_path(node), "note": "already a child of that parent"})
	var keep: bool = args.get("keep_global_transform", true)
	var owned := owned_subtree(node, root)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Reparent " + str(node.name), UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(node, "reparent", new_parent, keep)
	for n in owned:
		ur.add_do_method(n, "set_owner", root)
	ur.add_undo_method(node, "reparent", old_parent, keep)
	ur.add_undo_method(old_parent, "move_child", node, node.get_index())
	for n in owned:
		ur.add_undo_method(n, "set_owner", root)
	ur.commit_action()
	return ok({"path": node_path(node)})


func _duplicate_node(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	if node == root:
		return fail("Cannot duplicate the scene root.")
	var flags := Node.DUPLICATE_SIGNALS | Node.DUPLICATE_GROUPS | Node.DUPLICATE_SCRIPTS | Node.DUPLICATE_USE_INSTANTIATION
	var dup := node.duplicate(flags)
	if dup == null:
		return fail("Duplicating failed")
	var new_name := str(args.get("new_name", ""))
	if new_name != "":
		if new_name.validate_node_name() != new_name:
			dup.free()
			return fail("Invalid node name '%s'" % new_name)
		dup.name = new_name
	var parent := node.get_parent()
	# Owners: the copy of every node the original's root owned must be owned by root too.
	var copies: Array[Node] = []
	for n in owned_subtree(node, root):
		var copy := dup if n == node else dup.get_node_or_null(node.get_path_to(n))
		if copy != null:
			copies.append(copy)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Duplicate " + str(node.name), UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(parent, "add_child", dup, true)
	ur.add_do_method(parent, "move_child", dup, node.get_index() + 1)
	for c in copies:
		ur.add_do_method(c, "set_owner", root)
	ur.add_do_reference(dup)
	ur.add_undo_method(parent, "remove_child", dup)
	ur.commit_action()
	return ok({"path": node_path(dup), "name": str(dup.name)})


# ---------------------------------------------------------------- properties

func _get_node_properties(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	var filter := str(args.get("filter", "")).to_lower()
	var changed_only: bool = args.get("changed_only", false)
	var out: Array = []
	var section := ""
	for p in node.get_property_list():
		var usage: int = p.usage
		if usage & PROPERTY_USAGE_CATEGORY:
			section = p.name
			continue
		if usage & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP) or not (usage & PROPERTY_USAGE_EDITOR):
			continue
		var pname: String = p.name
		if filter != "" and not pname.to_lower().contains(filter):
			continue
		var value: Variant = node.get(pname)
		var is_default := JsonConvert.values_equal(value, default_value(node, pname))
		if changed_only and is_default:
			continue
		var entry := {"name": pname, "type": _type_label(p), "value": JsonConvert.to_json(value, 1), "class": section}
		if p.hint in [PROPERTY_HINT_ENUM, PROPERTY_HINT_FLAGS] and p.type == TYPE_INT:
			entry["options"] = p.hint_string
		if not is_default:
			entry["changed"] = true
		out.append(entry)
		if out.size() >= MAX_PROPERTY_LIST:
			break
	return ok({"path": node_path(node), "type": node.get_class(), "properties": out})


static func _type_label(p: Dictionary) -> String:
	if p.type == TYPE_OBJECT:
		return str(p.hint_string) if str(p.hint_string) != "" else str(p.get("class_name", "Object"))
	return type_string(p.type)


func _set_node_property(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	var props := {}
	if args.has("properties") and typeof(args.properties) == TYPE_DICTIONARY:
		props = args.properties.duplicate()
	if args.has("property"):
		if not args.has("value"):
			return fail("'value' is required when 'property' is given")
		props[str(args.property)] = args.value
	if props.is_empty():
		return fail("Pass property+value or a properties object")
	var converted := {}
	for key: String in props:
		var r := JsonConvert.convert_for(node, key, props[key])
		if not r.ok:
			return fail("%s: %s" % [key, r.error])
		converted[key] = r.value
	var ur := undo_redo()
	ur.create_action("GodotPilot: Set %s on %s" % [", ".join(converted.keys()), node.name], UndoRedo.MERGE_DISABLE, root)
	for key: String in converted:
		if key.contains(":"):
			var np := NodePath(key)
			ur.add_do_method(node, "set_indexed", np, converted[key])
			ur.add_undo_method(node, "set_indexed", np, node.get_indexed(np))
		else:
			ur.add_do_property(node, key, converted[key])
			ur.add_undo_property(node, key, node.get(key))
	ur.commit_action()
	var applied := {}
	for key: String in converted:
		var now: Variant = node.get_indexed(NodePath(key)) if key.contains(":") else node.get(key)
		applied[key] = JsonConvert.to_json(now, 1)
	return ok({"path": node_path(node), "values": applied})


# ---------------------------------------------------------------- signals / selection

func _connect_signal(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var source := find_node(args.source)
	if source == null:
		return node_not_found(args.source)
	var target := find_node(args.target)
	if target == null:
		return node_not_found(args.target)
	var sig: String = args["signal"]
	var method: String = args.method
	if not source.has_signal(sig):
		var names: Array = []
		for s in source.get_signal_list():
			names.append(s.name)
		return fail("%s (%s) has no signal '%s'" % [source.name, source.get_class(), sig], {"available": names})
	if not method.is_valid_identifier():
		return fail("'%s' is not a valid method name" % method)
	var callable := Callable(target, method)
	if source.is_connected(sig, callable):
		return fail("Already connected")
	var ur := undo_redo()
	ur.create_action("GodotPilot: Connect %s.%s" % [source.name, sig], UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(source, "connect", sig, callable, Object.CONNECT_PERSIST)
	ur.add_undo_method(source, "disconnect", sig, callable)
	ur.commit_action()
	var result := {"source": node_path(source), "signal": sig, "target": node_path(target), "method": method}
	if not target.has_method(method):
		result["warning"] = "The target has no method '%s' yet; add it to its script or the call will fail at runtime." % method
	return ok(result)


func _get_selection(_args: Dictionary) -> Dictionary:
	var root := scene_root()
	var out: Array = []
	for n in EditorInterface.get_selection().get_selected_nodes():
		if root != null and (n == root or root.is_ancestor_of(n)):
			out.append({"path": node_path(n), "name": str(n.name), "type": n.get_class()})
	return ok({"selected": out})


func _set_selection(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var nodes: Array[Node] = []
	for p in args.paths:
		var n := find_node(str(p))
		if n == null:
			return node_not_found(str(p))
		nodes.append(n)
	var sel := EditorInterface.get_selection()
	sel.clear()
	for n in nodes:
		sel.add_node(n)
	if nodes.size() == 1:
		EditorInterface.edit_node(nodes[0])
	return ok({"selected": args.paths})


func group_title() -> String:
	return "Nodes"


func is_core() -> bool:
	return true
