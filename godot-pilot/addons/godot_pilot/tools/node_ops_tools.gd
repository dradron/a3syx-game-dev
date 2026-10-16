@tool
extends "tool_group.gd"
## Searching and organising nodes in the edited scene: find, reorder, groups, signal
## connections, configuration warnings, Control layout presets and collision layers.

const MAX_FIND := 200

const LAYOUT_PRESETS := [
	"top_left", "top_right", "bottom_left", "bottom_right", "center_left", "center_top",
	"center_right", "center_bottom", "center", "left_wide", "top_wide", "right_wide",
	"bottom_wide", "vcenter_wide", "hcenter_wide", "full_rect",
]


func get_tools() -> Array:
	var layers := s_arr("Layer numbers (1-32) or layer names from Project Settings > Layer Names.", {})
	return [
		_tool("find_nodes", ToolBase.KIND_READ,
			"Find nodes in the edited scene by name pattern (* and ? wildcards), class (includes subclasses), group or attached script.",
			{
				"name": s_str("Name pattern, e.g. \"Enemy*\" (case-insensitive)."),
				"type": s_str("Class name, e.g. \"Area2D\"; subclasses match too."),
				"group": s_str("Only nodes in this group."),
				"script": s_str("Only nodes with this script (res:// path)."),
				"root": s_str("Search below this node only (default: whole scene)."),
			},
			[], _find_nodes),
		_tool("move_node", ToolBase.KIND_WRITE,
			"Change a node's position among its siblings (draw order for 2D, tab order for UI).",
			{
				"path": s_str("Node path relative to the scene root."),
				"index": s_int("New index among siblings; 0 is first, -1 is last."),
			},
			["path", "index"], _move_node),
		_tool("add_to_group", ToolBase.KIND_WRITE,
			"Add nodes to a group (saved with the scene).",
			{"paths": s_arr("Node paths."), "group": s_str("Group name.")},
			["paths", "group"], _add_to_group),
		_tool("remove_from_group", ToolBase.KIND_WRITE,
			"Remove nodes from a group.",
			{"paths": s_arr("Node paths."), "group": s_str("Group name.")},
			["paths", "group"], _remove_from_group),
		_tool("list_groups", ToolBase.KIND_READ,
			"List the groups used in the edited scene and which nodes are in each.",
			{}, [], _list_groups),
		_tool("disconnect_signal", ToolBase.KIND_WRITE,
			"Remove a saved signal connection between two nodes of the edited scene.",
			{
				"source": s_str("Node that emits the signal."),
				"signal": s_str("Signal name."),
				"target": s_str("Node that receives it."),
				"method": s_str("Method name on the target."),
			},
			["source", "signal", "target", "method"], _disconnect_signal),
		_tool("list_signal_connections", ToolBase.KIND_READ,
			"List the signal connections saved in the edited scene (optionally only those touching one node).",
			{"path": s_str("Only connections from or to this node.")},
			[], _list_connections),
		_tool("get_node_warnings", ToolBase.KIND_READ,
			"Configuration warnings shown in the Scene dock (e.g. a CollisionShape2D without a shape), for one node or the whole scene.",
			{"path": s_str("Node to check (default: every node in the scene).")},
			[], _get_node_warnings),
		_tool("set_control_layout", ToolBase.KIND_WRITE,
			"Apply an anchor/offset layout preset to a Control, like the editor's Layout menu.",
			{
				"path": s_str("Control node path."),
				"preset": s_enum("Layout preset.", LAYOUT_PRESETS),
				"margin": s_int("Margin in pixels from the anchors (default 0)."),
			},
			["path", "preset"], _set_control_layout),
		_tool("set_collision_layers", ToolBase.KIND_WRITE,
			"Set which physics layers a body/area is on (layers) and which it detects (mask). Replaces the current bits.",
			{
				"path": s_str("CollisionObject2D/3D (or TileMapLayer) node path."),
				"layers": layers,
				"mask": layers.duplicate(),
			},
			["path"], _set_collision_layers),
	]


# ---------------------------------------------------------------- find

func _find_nodes(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var start := root
	if str(args.get("root", "")) != "":
		start = find_node(args.root)
		if start == null:
			return node_not_found(args.root)
	var name_pat := str(args.get("name", "")).to_lower()
	var type := str(args.get("type", ""))
	var group := str(args.get("group", ""))
	var script := str(args.get("script", ""))
	var out: Array = []
	for n in owned_subtree(start, root):
		if name_pat != "" and not str(n.name).to_lower().matchn(name_pat):
			continue
		if type != "" and not _is_type(n, type):
			continue
		if group != "" and not n.is_in_group(group):
			continue
		if script != "" and (n.get_script() == null or n.get_script().resource_path != script):
			continue
		out.append({"path": node_path(n), "type": n.get_class()})
		if out.size() >= MAX_FIND:
			break
	return ok({"nodes": out, "count": out.size(), "truncated": out.size() >= MAX_FIND})


static func _is_type(n: Node, type: String) -> bool:
	if n.is_class(type):
		return true
	var s: Script = n.get_script()
	while s != null:
		if s.get_global_name() == type:
			return true
		s = s.get_base_script()
	return false


# ---------------------------------------------------------------- order / groups

func _move_node(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	if node == root:
		return fail("The scene root has no siblings")
	var parent := node.get_parent()
	var count := parent.get_child_count()
	var index := int(args.index)
	if index < 0:
		index = count + index
	index = clampi(index, 0, count - 1)
	var old := node.get_index()
	var ur := undo_redo()
	ur.create_action("GodotPilot: Move %s" % node.name, UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(parent, "move_child", node, index)
	ur.add_undo_method(parent, "move_child", node, old)
	ur.commit_action()
	return ok({"path": node_path(node), "index": node.get_index(), "previous_index": old})


func _resolve_all(paths: Array) -> Variant:
	var nodes: Array[Node] = []
	for p in paths:
		var n := find_node(str(p))
		if n == null:
			return node_not_found(str(p))
		nodes.append(n)
	return nodes


func _add_to_group(args: Dictionary) -> Dictionary:
	return _change_group(args, true)


func _remove_from_group(args: Dictionary) -> Dictionary:
	return _change_group(args, false)


func _change_group(args: Dictionary, add: bool) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var group := str(args.group).strip_edges()
	if group == "":
		return fail("Group name is empty")
	var found: Variant = _resolve_all(args.paths)
	if typeof(found) == TYPE_DICTIONARY:
		return found
	var changed: Array = []
	var ur := undo_redo()
	ur.create_action("GodotPilot: %s group %s" % ["Add to" if add else "Remove from", group], UndoRedo.MERGE_DISABLE, root)
	for n: Node in found:
		if n.is_in_group(group) == add:
			continue
		if add:
			ur.add_do_method(n, "add_to_group", group, true)
			ur.add_undo_method(n, "remove_from_group", group)
		else:
			ur.add_do_method(n, "remove_from_group", group)
			ur.add_undo_method(n, "add_to_group", group, true)
		changed.append(node_path(n))
	ur.commit_action()
	return ok({"group": group, "changed": changed})


func _list_groups(_args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var groups := {}
	for n in owned_subtree(root, root):
		for g in n.get_groups():
			var gname := str(g)
			if gname.begins_with("_") or gname.begins_with("__"):
				continue
			if not groups.has(gname):
				groups[gname] = []
			groups[gname].append(node_path(n))
	return ok({"groups": groups})


# ---------------------------------------------------------------- signals

func _disconnect_signal(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var source := find_node(args.source)
	if source == null:
		return node_not_found(args.source)
	var target := find_node(args.target)
	if target == null:
		return node_not_found(args.target)
	var sig := str(args["signal"])
	var callable := Callable(target, str(args.method))
	if not source.has_signal(sig) or not source.is_connected(sig, callable):
		return fail("%s.%s is not connected to %s.%s" % [source.name, sig, target.name, args.method])
	var flags := 0
	for c in source.get_signal_connection_list(sig):
		if c.callable == callable:
			flags = c.flags
	var ur := undo_redo()
	ur.create_action("GodotPilot: Disconnect %s.%s" % [source.name, sig], UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(source, "disconnect", sig, callable)
	ur.add_undo_method(source, "connect", sig, callable, flags)
	ur.commit_action()
	return ok({"disconnected": "%s.%s -> %s.%s" % [node_path(source), sig, node_path(target), args.method]})


func _list_connections(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var only: Node = null
	if str(args.get("path", "")) != "":
		only = find_node(args.path)
		if only == null:
			return node_not_found(args.path)
	var out: Array = []
	for n in owned_subtree(root, root):
		for c in n.get_incoming_connections():
			if not (c.flags & Object.CONNECT_PERSIST):
				continue
			var src: Object = (c["signal"] as Signal).get_object()
			var cb: Callable = c.callable
			if not src is Node or not cb.get_object() is Node:
				continue
			var src_node := src as Node
			if src_node != root and not root.is_ancestor_of(src_node):
				continue
			if only != null and src_node != only and n != only:
				continue
			out.append({
				"source": node_path(src_node),
				"signal": str((c["signal"] as Signal).get_name()),
				"target": node_path(n),
				"method": str(cb.get_method()),
			})
	return ok({"connections": out})


# ---------------------------------------------------------------- warnings / layout / layers

func _get_node_warnings(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var nodes: Array[Node] = []
	if str(args.get("path", "")) != "":
		var n := find_node(args.path)
		if n == null:
			return node_not_found(args.path)
		nodes.append(n)
	else:
		nodes = owned_subtree(root, root)
	for n in nodes:
		n.update_configuration_warnings()
	for i in 3:
		await plugin.get_tree().process_frame
	var shown := _scene_dock_warnings()
	var out: Array = []
	for n in nodes:
		var w: Array = shown.get(n.get_path(), [])
		if w.is_empty() and n.get_script() != null and n.has_method("_get_configuration_warnings"):
			w = Array(n.call("_get_configuration_warnings"))
		if not w.is_empty():
			out.append({"path": node_path(n), "type": n.get_class(), "warnings": w})
	return ok({"warnings": out, "checked": nodes.size()})


## Node.get_configuration_warnings() is not exposed to scripts, so the warnings are read from
## the Scene dock, which shows them in the tooltip of each node's warning button.
static func _scene_dock_warnings() -> Dictionary:
	var out := {}  # NodePath -> Array[String]
	var docks := EditorInterface.get_base_control().find_children("*", "SceneTreeDock", true, false)
	if docks.is_empty():
		return out
	for tree in docks[0].find_children("*", "Tree", true, false):
		var item: TreeItem = (tree as Tree).get_root()
		while item != null:
			var meta: Variant = item.get_metadata(0)
			if typeof(meta) == TYPE_NODE_PATH:
				for b in item.get_button_count(0):
					var tip := item.get_button_tooltip_text(0, b)
					if tip.to_lower().contains("warning"):
						out[meta] = _warning_lines(tip)
			item = item.get_next_in_tree()
	return out


static func _warning_lines(tip: String) -> Array:
	var lines: Array = []
	var header := true
	for l in tip.split("\n"):
		var s := l.strip_edges()
		if s == "":
			continue
		if header and s.to_lower().contains("warning") and s.ends_with(":"):
			header = false
			continue
		header = false
		lines.append(s.trim_prefix("•").trim_prefix("-").strip_edges())
	return lines


func _set_control_layout(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	if not node is Control:
		return fail("%s is a %s, not a Control" % [node.name, node.get_class()])
	var c := node as Control
	var preset := LAYOUT_PRESETS.find(str(args.preset))
	var margin := int(args.get("margin", 0))
	var keys := ["anchor_left", "anchor_top", "anchor_right", "anchor_bottom", "offset_left", "offset_top", "offset_right", "offset_bottom"]
	var ur := undo_redo()
	ur.create_action("GodotPilot: Layout %s" % node.name, UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(c, "set_anchors_and_offsets_preset", preset, Control.PRESET_MODE_MINSIZE, margin)
	for k in keys:
		ur.add_undo_property(c, k, c.get(k))
	ur.commit_action()
	var now := {}
	for k in keys:
		now[k] = c.get(k)
	return ok({"path": node_path(c), "preset": args.preset, "layout": now})


func _set_collision_layers(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(args.path)
	if node == null:
		return node_not_found(args.path)
	if not ("collision_layer" in node and "collision_mask" in node):
		return fail("%s (%s) has no collision layers" % [node.name, node.get_class()])
	var kind := "3d_physics" if node is Node3D else "2d_physics"
	var values := {}
	for key in ["layers", "mask"]:
		if not args.has(key):
			continue
		var bits := 0
		for l in args[key]:
			var n := layer_number(l, kind)
			if n < 1:
				return fail("Unknown layer '%s'. Use 1-32 or a name from list_layer_names." % str(l))
			bits |= 1 << (n - 1)
		values["collision_layer" if key == "layers" else "collision_mask"] = bits
	if values.is_empty():
		return fail("Pass layers and/or mask")
	var ur := undo_redo()
	ur.create_action("GodotPilot: Collision layers of %s" % node.name, UndoRedo.MERGE_DISABLE, root)
	for k: String in values:
		ur.add_do_property(node, k, values[k])
		ur.add_undo_property(node, k, node.get(k))
	ur.commit_action()
	return ok({
		"path": node_path(node),
		"layers": bits_to_layers(node.get("collision_layer")),
		"mask": bits_to_layers(node.get("collision_mask")),
	})


## 1-32 from a number or a layer name in Project Settings (layer_names/<kind>/layer_N).
static func layer_number(value: Variant, kind: String) -> int:
	if typeof(value) in [TYPE_INT, TYPE_FLOAT]:
		var n := int(value)
		return n if n >= 1 and n <= 32 else -1
	var s := str(value).strip_edges()
	if s.is_valid_int():
		return layer_number(s.to_int(), kind)
	for i in range(1, 33):
		if str(ProjectSettings.get_setting("layer_names/%s/layer_%d" % [kind, i], "")).to_lower() == s.to_lower() and s != "":
			return i
	return -1


static func bits_to_layers(bits: int) -> Array:
	var out: Array = []
	for i in 32:
		if bits & (1 << i):
			out.append(i + 1)
	return out


func group_title() -> String:
	return "Node organisation (groups, signals, layout, layers)"


func is_relevant(_project_classes: Dictionary) -> bool:
	return true
