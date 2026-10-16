@tool
extends "tool_group.gd"
## AnimationTree: creating trees, editing state machines (states, transitions, start state),
## blend space points, and reading or setting tree parameters. Undoable.
##
## Nodes inside a tree are addressed by a slash path from the tree root: "" is the root,
## "Movement" a state of the root state machine, "Movement/Walk" a state inside that one.
## A leading "parameters/" is accepted and ignored, so paths from animtree_info work as-is.

const ROOT_TYPES := {
	"state_machine": "AnimationNodeStateMachine",
	"blend_tree": "AnimationNodeBlendTree",
	"blend_space_1d": "AnimationNodeBlendSpace1D",
	"blend_space_2d": "AnimationNodeBlendSpace2D",
}
const SWITCH_MODES := ["immediate", "sync", "at_end"]
const ADVANCE_MODES := ["disabled", "enabled", "auto"]


func get_tools() -> Array:
	var tree := s_str("AnimationTree node path.")
	var machine := s_str("Path of the state machine inside the tree: \"\" for the root (default), \"Movement\" for a nested one.")
	return [
		_tool("create_animation_tree", ToolBase.KIND_WRITE,
			"Add an AnimationTree wired to an AnimationPlayer, with a state machine, blend tree or blend space as its root.",
			{
				"parent": s_str("Parent node path (default: scene root)."),
				"anim_player": s_str("AnimationPlayer node path (default: the first AnimationPlayer under the parent)."),
				"root": s_enum("Root node type (default state_machine).", ROOT_TYPES.keys()),
				"name": s_str("Node name (default AnimationTree)."),
				"active": s_bool("Active (default true)."),
			},
			[], _create_tree),
		_tool("animtree_add_state", ToolBase.KIND_WRITE,
			"Add a state to a state machine (or a node to a blend tree): an animation, or a nested state_machine / blend_space_1d / blend_space_2d / blend_tree.",
			{
				"path": tree,
				"state_machine": machine,
				"name": s_str("State name, e.g. \"Idle\"."),
				"animation": s_str("Animation to play (for an animation state), e.g. \"idle\"."),
				"type": s_str("animation (default when animation is given), state_machine, blend_space_1d, blend_space_2d, blend_tree, or an AnimationNode class name."),
				"position": s_arr("Graph position [x, y] (default: next free spot).", {"type": "number"}),
			},
			["path", "name"], _add_state),
		_tool("animtree_add_transition", ToolBase.KIND_WRITE,
			"Add a transition between two states (or update an existing one). Use from \"Start\" to set the start state and to \"End\" to finish a nested machine. advance_condition creates the bool parameter parameters/conditions/<name>.",
			{
				"path": tree.duplicate(),
				"state_machine": machine.duplicate(),
				"from": s_str("Source state (\"Start\" for the start state)."),
				"to": s_str("Target state."),
				"switch_mode": s_enum("When to switch (default immediate).", SWITCH_MODES),
				"advance_mode": s_enum("disabled, enabled (travel only) or auto. Default: auto when a condition/expression is given or from Start, else enabled.", ADVANCE_MODES),
				"advance_condition": s_str("Condition name, e.g. \"is_running\"."),
				"advance_expression": s_str("Expression, e.g. \"velocity.length() > 10\"."),
				"xfade_time": s_num("Cross-fade seconds (default 0)."),
				"reset": s_bool("Restart the target animation (default true)."),
				"priority": s_int("Priority for travel paths (default 1)."),
			},
			["path", "from", "to"], _add_transition),
		_tool("animtree_remove_state", ToolBase.KIND_WRITE,
			"Remove a state (and its transitions) from a state machine, or a node from a blend tree.",
			{"path": tree.duplicate(), "state_machine": machine.duplicate(), "name": s_str("State name.")},
			["path", "name"], _remove_state),
		_tool("animtree_remove_transition", ToolBase.KIND_WRITE,
			"Remove the transition between two states.",
			{"path": tree.duplicate(), "state_machine": machine.duplicate(), "from": s_str("Source state."), "to": s_str("Target state.")},
			["path", "from", "to"], _remove_transition),
		_tool("animtree_set_blend_point", ToolBase.KIND_WRITE,
			"Add, move or remove an animation point in a BlendSpace1D (position: number) or BlendSpace2D (position: [x, y]). The blend range grows to fit.",
			{
				"path": tree.duplicate(),
				"blend_space": s_str("Path of the blend space inside the tree (\"\" if it is the root, e.g. \"Movement\")."),
				"animation": s_str("Animation name."),
				"position": s_any("Number (1D) or [x, y] (2D)."),
				"remove": s_bool("Remove this animation's point instead (default false)."),
			},
			["path", "animation"], _set_blend_point),
		_tool("animtree_info", ToolBase.KIND_READ,
			"Describe an AnimationTree: nested states, transitions with conditions, blend points, and every parameter with its current value.",
			{"path": tree.duplicate()},
			["path"], _info),
		_tool("animtree_set_parameter", ToolBase.KIND_WRITE,
			"Set a tree parameter, e.g. \"parameters/conditions/is_running\" = true or \"parameters/Movement/blend_position\" = [0.5, 0].",
			{"path": tree.duplicate(), "parameter": s_str("Parameter name (see animtree_info)."), "value": s_any("New value.")},
			["path", "parameter", "value"], _set_parameter),
	]


# ---------------------------------------------------------------- lookup helpers

func _tree(path: String) -> Variant:
	if scene_root() == null:
		return no_scene_error()
	var n := find_node(path)
	if n == null:
		return node_not_found(path)
	if not n is AnimationTree:
		return fail("%s is a %s, not an AnimationTree" % [n.name, n.get_class()])
	if (n as AnimationTree).tree_root == null:
		return fail("%s has no tree_root; recreate it with create_animation_tree" % n.name)
	return n


## "parameters/Movement/" -> "Movement".
static func _clean(path: String) -> String:
	var p := path.strip_edges()
	if p.begins_with("parameters/"):
		p = p.substr(11)
	elif p == "parameters":
		p = ""
	return p.trim_prefix("/").trim_suffix("/")


## Walks a slash path from the tree root. Returns the AnimationNode or null.
static func _resolve(tree: AnimationTree, path: String) -> AnimationNode:
	var node: AnimationNode = tree.tree_root
	var p := _clean(path)
	if p == "":
		return node
	for part in p.split("/"):
		if not (node is AnimationNodeStateMachine or node is AnimationNodeBlendTree):
			return null
		if not node.call("has_node", StringName(part)):
			return null
		node = node.call("get_node", StringName(part))
	return node


## Container (state machine or blend tree) at `path`, or a fail() Dictionary.
func _container(tree: AnimationTree, path: String) -> Variant:
	var node := _resolve(tree, path)
	if node == null:
		return fail("No node '%s' in the tree (see animtree_info)" % path)
	if not (node is AnimationNodeStateMachine or node is AnimationNodeBlendTree):
		return fail("'%s' is a %s, not a state machine or blend tree" % [path, node.get_class()])
	return node


func _machine(tree: AnimationTree, path: String) -> Variant:
	var c: Variant = _container(tree, path)
	if typeof(c) == TYPE_DICTIONARY:
		return c
	if not c is AnimationNodeStateMachine:
		return fail("'%s' is a %s, not a state machine" % [path, (c as Object).get_class()])
	return c


## Child names of a state machine or blend tree (4.3 has no get_node_list, so read properties).
static func _child_names(container: AnimationNode) -> Array:
	var prefix := "states/" if container is AnimationNodeStateMachine else "nodes/"
	var out: Array = []
	for p in container.get_property_list():
		var n: String = p.name
		if n.begins_with(prefix) and n.ends_with("/position"):
			out.append(n.substr(prefix.length(), n.length() - prefix.length() - 9))
	return out


static func _child_position(container: AnimationNode, child: String) -> Vector2:
	return container.call("get_node_position", StringName(child))


static func _type_name(node: AnimationNode) -> String:
	if node is AnimationNodeAnimation:
		return "animation"
	for k: String in ROOT_TYPES:
		if node.get_class() == ROOT_TYPES[k]:
			return k
	return node.get_class()


static func _vec2(v: Variant) -> Variant:
	if typeof(v) == TYPE_ARRAY and (v as Array).size() == 2:
		return Vector2(float(v[0]), float(v[1]))
	if typeof(v) == TYPE_DICTIONARY and v.has("x") and v.has("y"):
		return Vector2(float(v.x), float(v.y))
	return null


# ---------------------------------------------------------------- create

func _create_tree(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var parent_path := str(args.get("parent", "."))
	var parent := find_node(parent_path)
	if parent == null:
		return node_not_found(parent_path)
	var player: Node = null
	if str(args.get("anim_player", "")) != "":
		player = find_node(str(args.anim_player))
		if player == null:
			return node_not_found(str(args.anim_player))
		if not player is AnimationPlayer:
			return fail("%s is a %s, not an AnimationPlayer" % [player.name, player.get_class()])
	else:
		for n in owned_subtree(parent, root):
			if n is AnimationPlayer:
				player = n
				break
	var root_type := str(args.get("root", "state_machine"))
	if not ROOT_TYPES.has(root_type):
		return fail("root must be one of " + ", ".join(ROOT_TYPES.keys()))
	var tree := AnimationTree.new()
	tree.name = str(args.get("name", "AnimationTree"))
	tree.tree_root = ClassDB.instantiate(ROOT_TYPES[root_type])
	if player != null:
		# anim_player is relative to the tree, which will be a child of `parent`.
		var rel := str(parent.get_path_to(player))
		tree.anim_player = NodePath(".." if rel == "." else "../" + rel)
	tree.active = bool(args.get("active", true))
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add AnimationTree", UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(parent, "add_child", tree, true)
	ur.add_do_method(tree, "set_owner", root)
	ur.add_do_reference(tree)
	ur.add_undo_method(parent, "remove_child", tree)
	ur.commit_action()
	var out := {"path": node_path(tree), "root": root_type, "anim_player": str(tree.anim_player)}
	if player == null:
		out["warning"] = "No AnimationPlayer found; set anim_player before adding animation states."
	return ok(out)


# ---------------------------------------------------------------- states

func _add_state(args: Dictionary) -> Dictionary:
	var t: Variant = _tree(str(args.path))
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var tree: AnimationTree = t
	var c: Variant = _container(tree, str(args.get("state_machine", "")))
	if typeof(c) == TYPE_DICTIONARY:
		return c
	var container: AnimationNode = c
	var state_name := str(args.name).strip_edges()
	if state_name == "" or state_name.contains("/") or state_name in ["Start", "End", "output"]:
		return fail("Invalid state name '%s'" % state_name)
	if container.call("has_node", StringName(state_name)):
		return fail("'%s' already exists (remove it first or pick another name)" % state_name)
	var anim_name := str(args.get("animation", ""))
	var type := str(args.get("type", "animation" if anim_name != "" else ""))
	var node: AnimationNode
	if type == "animation":
		if anim_name == "":
			return fail("Pass animation (the animation to play) or a type for a nested node")
		var a := AnimationNodeAnimation.new()
		a.animation = StringName(anim_name)
		node = a
	elif ROOT_TYPES.has(type):
		node = ClassDB.instantiate(ROOT_TYPES[type])
	elif type != "" and ClassDB.class_exists(type) and ClassDB.is_parent_class(type, "AnimationNode") and ClassDB.can_instantiate(type):
		node = ClassDB.instantiate(type)
	else:
		return fail("Pass animation, or type: animation, %s or an AnimationNode class" % ", ".join(ROOT_TYPES.keys()))
	var pos: Variant = _vec2(args.get("position"))
	if pos == null:
		pos = _next_position(container)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add state " + state_name, UndoRedo.MERGE_DISABLE, scene_root())
	ur.add_do_method(container, "add_node", StringName(state_name), node, pos)
	ur.add_undo_method(container, "remove_node", StringName(state_name))
	ur.add_do_reference(node)
	ur.commit_action()
	var out := {"state": state_name, "type": _type_name(node), "position": [pos.x, pos.y]}
	var warn := _missing_animation(tree, anim_name)
	if warn != "":
		out["warning"] = warn
	return ok(out)


## Places new states in a row to the right of the existing ones.
static func _next_position(container: AnimationNode) -> Vector2:
	var max_x := 0.0
	var count := 0
	for n: String in _child_names(container):
		if n in ["Start", "End", "output"]:
			continue
		max_x = maxf(max_x, _child_position(container, n).x)
		count += 1
	return Vector2(200.0 if count == 0 else max_x + 180.0, 100.0)


func _missing_animation(tree: AnimationTree, anim_name: String) -> String:
	if anim_name == "":
		return ""
	var player := tree.get_node_or_null(tree.anim_player) as AnimationPlayer
	if player == null:
		return "The tree has no AnimationPlayer, so animation '%s' cannot play yet." % anim_name
	if not player.has_animation(anim_name):
		return "%s has no animation '%s' yet (see list_animations)." % [player.name, anim_name]
	return ""


func _remove_state(args: Dictionary) -> Dictionary:
	var t: Variant = _tree(str(args.path))
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var c: Variant = _container(t, str(args.get("state_machine", "")))
	if typeof(c) == TYPE_DICTIONARY:
		return c
	var container: AnimationNode = c
	var state_name := StringName(str(args.name))
	if str(state_name) in ["Start", "End", "output"]:
		return fail("'%s' is built in and cannot be removed" % state_name)
	if not container.call("has_node", state_name):
		return fail("No state '%s' (see animtree_info)" % state_name)
	var node: AnimationNode = container.call("get_node", state_name)
	var pos := _child_position(container, str(state_name))
	var ur := undo_redo()
	ur.create_action("GodotPilot: Remove state " + str(state_name), UndoRedo.MERGE_DISABLE, scene_root())
	ur.add_do_method(container, "remove_node", state_name)
	ur.add_undo_method(container, "add_node", state_name, node, pos)
	var removed_links := 0
	if container is AnimationNodeStateMachine:
		var sm := container as AnimationNodeStateMachine
		for i in sm.get_transition_count():
			if sm.get_transition_from(i) == state_name or sm.get_transition_to(i) == state_name:
				ur.add_undo_method(sm, "add_transition", sm.get_transition_from(i), sm.get_transition_to(i), sm.get_transition(i))
				ur.add_undo_reference(sm.get_transition(i))
				removed_links += 1
	else:
		var conns: Array = container.get("node_connections")
		for i in range(0, conns.size() - 2, 3):
			if StringName(conns[i]) == state_name or StringName(conns[i + 2]) == state_name:
				ur.add_undo_method(container, "connect_node", StringName(conns[i]), int(conns[i + 1]), StringName(conns[i + 2]))
				removed_links += 1
	ur.add_undo_reference(node)
	ur.commit_action()
	return ok({"removed": str(state_name), "links_removed": removed_links})


# ---------------------------------------------------------------- transitions

func _add_transition(args: Dictionary) -> Dictionary:
	var t: Variant = _tree(str(args.path))
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var m: Variant = _machine(t, str(args.get("state_machine", "")))
	if typeof(m) == TYPE_DICTIONARY:
		return m
	var sm: AnimationNodeStateMachine = m
	var from := StringName(str(args.from))
	var to := StringName(str(args.to))
	for s in [from, to]:
		if not sm.has_node(s):
			return fail("No state '%s' (states: %s)" % [s, ", ".join(_child_names(sm))])
	if from == &"End" or to == &"Start":
		return fail("Transitions cannot leave End or enter Start")
	if from == to and not sm.allow_transition_to_self:
		return fail("A transition to itself needs allow_transition_to_self on the state machine")
	var props := {}
	if args.has("switch_mode"):
		var sw := SWITCH_MODES.find(str(args.switch_mode))
		if sw < 0:
			return fail("switch_mode must be one of " + ", ".join(SWITCH_MODES))
		props["switch_mode"] = sw
	var cond := str(args.get("advance_condition", ""))
	var expr := str(args.get("advance_expression", ""))
	if args.has("advance_condition"):
		if cond.contains("/") or cond.contains(" "):
			return fail("advance_condition must be a plain name like is_running")
		props["advance_condition"] = StringName(cond)
	if args.has("advance_expression"):
		var e := Expression.new()
		if expr != "" and e.parse(expr) != OK:
			return fail("advance_expression does not parse: " + e.get_error_text())
		props["advance_expression"] = expr
	if args.has("advance_mode"):
		var am := ADVANCE_MODES.find(str(args.advance_mode))
		if am < 0:
			return fail("advance_mode must be one of " + ", ".join(ADVANCE_MODES))
		props["advance_mode"] = am
	if args.has("xfade_time"):
		props["xfade_time"] = maxf(0.0, float(args.xfade_time))
	if args.has("reset"):
		props["reset"] = bool(args.reset)
	if args.has("priority"):
		props["priority"] = maxi(0, int(args.priority))

	var ur := undo_redo()
	if sm.has_transition(from, to):
		var existing := _find_transition(sm, from, to)
		ur.create_action("GodotPilot: Edit transition %s -> %s" % [from, to], UndoRedo.MERGE_DISABLE, scene_root())
		for k: String in props:
			ur.add_do_property(existing, k, props[k])
			ur.add_undo_property(existing, k, existing.get(k))
		ur.commit_action()
		return ok({"updated": "%s -> %s" % [from, to], "changed": props.keys()})

	var tr := AnimationNodeStateMachineTransition.new()
	if not props.has("advance_mode"):
		var auto := cond != "" or expr != "" or from == &"Start"
		props["advance_mode"] = AnimationNodeStateMachineTransition.ADVANCE_MODE_AUTO if auto else AnimationNodeStateMachineTransition.ADVANCE_MODE_ENABLED
	for k: String in props:
		tr.set(k, props[k])
	ur.create_action("GodotPilot: Add transition %s -> %s" % [from, to], UndoRedo.MERGE_DISABLE, scene_root())
	ur.add_do_method(sm, "add_transition", from, to, tr)
	ur.add_undo_method(sm, "remove_transition", from, to)
	ur.add_do_reference(tr)
	ur.commit_action()
	var out := _describe_transition(sm, from, to, tr)
	if cond != "":
		var prefix := _clean(str(args.get("state_machine", "")))
		out["condition_parameter"] = "parameters/%sconditions/%s" % ["" if prefix == "" else prefix + "/", cond]
	return ok(out)


static func _find_transition(sm: AnimationNodeStateMachine, from: StringName, to: StringName) -> AnimationNodeStateMachineTransition:
	for i in sm.get_transition_count():
		if sm.get_transition_from(i) == from and sm.get_transition_to(i) == to:
			return sm.get_transition(i)
	return null


static func _describe_transition(_sm: AnimationNodeStateMachine, from: StringName, to: StringName, tr: AnimationNodeStateMachineTransition) -> Dictionary:
	var d := {
		"from": str(from), "to": str(to),
		"switch_mode": SWITCH_MODES[tr.switch_mode],
		"advance_mode": ADVANCE_MODES[tr.advance_mode],
		"xfade_time": tr.xfade_time,
		"reset": tr.reset,
		"priority": tr.priority,
	}
	if str(tr.advance_condition) != "":
		d["advance_condition"] = str(tr.advance_condition)
	if tr.advance_expression != "":
		d["advance_expression"] = tr.advance_expression
	return d


func _remove_transition(args: Dictionary) -> Dictionary:
	var t: Variant = _tree(str(args.path))
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var m: Variant = _machine(t, str(args.get("state_machine", "")))
	if typeof(m) == TYPE_DICTIONARY:
		return m
	var sm: AnimationNodeStateMachine = m
	var from := StringName(str(args.from))
	var to := StringName(str(args.to))
	var tr := _find_transition(sm, from, to)
	if tr == null:
		return fail("No transition %s -> %s" % [from, to])
	var ur := undo_redo()
	ur.create_action("GodotPilot: Remove transition %s -> %s" % [from, to], UndoRedo.MERGE_DISABLE, scene_root())
	ur.add_do_method(sm, "remove_transition", from, to)
	ur.add_undo_method(sm, "add_transition", from, to, tr)
	ur.add_undo_reference(tr)
	ur.commit_action()
	return ok({"removed": "%s -> %s" % [from, to]})


# ---------------------------------------------------------------- blend spaces

func _set_blend_point(args: Dictionary) -> Dictionary:
	var t: Variant = _tree(str(args.path))
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var tree: AnimationTree = t
	var bs_path := _clean(str(args.get("blend_space", ""))).trim_suffix("/blend_position").trim_suffix("blend_position")
	var bs := _resolve(tree, bs_path)
	if bs == null:
		return fail("No node '%s' in the tree" % bs_path)
	var is_2d := bs is AnimationNodeBlendSpace2D
	if not (is_2d or bs is AnimationNodeBlendSpace1D):
		return fail("'%s' is a %s, not a BlendSpace1D/2D" % [bs_path, bs.get_class()])
	var anim_name := str(args.animation)
	var index := -1
	var count: int = bs.call("get_blend_point_count")
	for i in count:
		var pn: AnimationNode = bs.call("get_blend_point_node", i)
		if pn is AnimationNodeAnimation and str((pn as AnimationNodeAnimation).animation) == anim_name:
			index = i
			break
	var ur := undo_redo()
	if args.get("remove", false):
		if index < 0:
			return fail("No blend point plays '%s'" % anim_name)
		ur.create_action("GodotPilot: Remove blend point " + anim_name, UndoRedo.MERGE_DISABLE, scene_root())
		ur.add_do_method(bs, "remove_blend_point", index)
		ur.add_undo_method(bs, "add_blend_point", bs.call("get_blend_point_node", index), bs.call("get_blend_point_position", index), index)
		ur.commit_action()
		return ok({"removed": anim_name, "points": count - 1})

	var pos: Variant
	if is_2d:
		pos = _vec2(args.get("position"))
		if pos == null:
			return fail("A BlendSpace2D point needs position [x, y]")
	else:
		var raw: Variant = args.get("position")
		if typeof(raw) == TYPE_ARRAY and (raw as Array).size() >= 1:
			raw = raw[0]
		if typeof(raw) not in [TYPE_INT, TYPE_FLOAT]:
			return fail("A BlendSpace1D point needs a numeric position")
		pos = float(raw)
	ur.create_action("GodotPilot: Blend point " + anim_name, UndoRedo.MERGE_DISABLE, scene_root())
	# Grow the blend range so the point is inside it.
	var min_space: Variant = bs.get("min_space")
	var max_space: Variant = bs.get("max_space")
	var new_min: Variant
	var new_max: Variant
	if is_2d:
		new_min = Vector2(minf(min_space.x, pos.x), minf(min_space.y, pos.y))
		new_max = Vector2(maxf(max_space.x, pos.x), maxf(max_space.y, pos.y))
	else:
		new_min = minf(min_space, pos)
		new_max = maxf(max_space, pos)
	if new_min != min_space:
		ur.add_do_property(bs, "min_space", new_min)
		ur.add_undo_property(bs, "min_space", min_space)
	if new_max != max_space:
		ur.add_do_property(bs, "max_space", new_max)
		ur.add_undo_property(bs, "max_space", max_space)
	if index >= 0:
		ur.add_do_method(bs, "set_blend_point_position", index, pos)
		ur.add_undo_method(bs, "set_blend_point_position", index, bs.call("get_blend_point_position", index))
	else:
		var node := AnimationNodeAnimation.new()
		node.animation = StringName(anim_name)
		ur.add_do_method(bs, "add_blend_point", node, pos, count)
		ur.add_undo_method(bs, "remove_blend_point", count)
		ur.add_do_reference(node)
	ur.commit_action()
	var out := {"animation": anim_name, "position": JsonConvert.to_json(pos), "moved": index >= 0, "points": bs.call("get_blend_point_count")}
	var warn := _missing_animation(tree, anim_name)
	if warn != "":
		out["warning"] = warn
	return ok(out)


# ---------------------------------------------------------------- info / parameters

func _info(args: Dictionary) -> Dictionary:
	var t: Variant = _tree(str(args.path))
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var tree: AnimationTree = t
	var params := {}
	for p in tree.get_property_list():
		var n: String = p.name
		if not n.begins_with("parameters/"):
			continue
		var v: Variant = tree.get(n)
		params[n] = JsonConvert.to_json(v) if not v is Object else "(%s)" % (v as Object).get_class()
	return ok({
		"path": node_path(tree),
		"active": tree.active,
		"anim_player": str(tree.anim_player),
		"root": _describe(tree.tree_root, 0),
		"parameters": params,
	})


func _describe(node: AnimationNode, depth: int) -> Dictionary:
	var d := {"type": _type_name(node)}
	if node is AnimationNodeAnimation:
		d["animation"] = str((node as AnimationNodeAnimation).animation)
		return d
	if depth > 6:
		return d
	if node is AnimationNodeStateMachine or node is AnimationNodeBlendTree:
		var children := {}
		for n: String in _child_names(node):
			if n == "output":
				children[n] = {"type": "output"}
				continue
			var child: AnimationNode = node.call("get_node", StringName(n))
			var cd := _describe(child, depth + 1)
			var pos := _child_position(node, n)
			cd["position"] = [pos.x, pos.y]
			children[n] = cd
		d["states" if node is AnimationNodeStateMachine else "nodes"] = children
	if node is AnimationNodeStateMachine:
		var sm := node as AnimationNodeStateMachine
		var trs: Array = []
		var start := ""
		for i in sm.get_transition_count():
			trs.append(_describe_transition(sm, sm.get_transition_from(i), sm.get_transition_to(i), sm.get_transition(i)))
			if sm.get_transition_from(i) == &"Start":
				start = str(sm.get_transition_to(i))
		d["transitions"] = trs
		d["start_state"] = start
	elif node is AnimationNodeBlendTree:
		var conns: Array = node.get("node_connections")
		var links: Array = []
		for i in range(0, conns.size() - 2, 3):
			links.append({"to": str(conns[i]), "input": int(conns[i + 1]), "from": str(conns[i + 2])})
		d["connections"] = links
	elif node is AnimationNodeBlendSpace1D or node is AnimationNodeBlendSpace2D:
		d["min_space"] = JsonConvert.to_json(node.get("min_space"))
		d["max_space"] = JsonConvert.to_json(node.get("max_space"))
		var points: Array = []
		for i in int(node.call("get_blend_point_count")):
			var pd := _describe(node.call("get_blend_point_node", i), depth + 1)
			pd["position"] = JsonConvert.to_json(node.call("get_blend_point_position", i))
			points.append(pd)
		d["points"] = points
	return d


func _set_parameter(args: Dictionary) -> Dictionary:
	var t: Variant = _tree(str(args.path))
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var tree: AnimationTree = t
	var param := str(args.parameter).strip_edges()
	if not param.begins_with("parameters/"):
		param = "parameters/" + param
	var prop := {}
	for p in tree.get_property_list():
		if p.name == param:
			prop = p
			break
	if prop.is_empty():
		return fail("Unknown parameter '%s' (see animtree_info for the list)" % param)
	var current: Variant = tree.get(param)
	if current is Object or prop.type == TYPE_OBJECT:
		return fail("%s is an object and cannot be set directly" % param)
	# Prefer the declared type: Godot 4.3 reports some float defaults as int 0.
	var r: Dictionary
	if prop.type != TYPE_NIL:
		r = JsonConvert.from_json(args.get("value"), prop)
	elif current != null:
		r = JsonConvert.from_json_like(args.get("value"), current)
	else:
		r = {"ok": true, "value": args.get("value")}
	if not r.ok:
		return fail("%s: %s" % [param, r.error])
	var ur := undo_redo()
	ur.create_action("GodotPilot: Set " + param, UndoRedo.MERGE_DISABLE, scene_root())
	ur.add_do_property(tree, param, r.value)
	ur.add_undo_property(tree, param, current)
	ur.commit_action()
	return ok({"parameter": param, "value": JsonConvert.to_json(tree.get(param))})


func group_title() -> String:
	return "AnimationTree"


func relevant_classes() -> Array:
	return ["AnimationTree", "AnimationPlayer"]
