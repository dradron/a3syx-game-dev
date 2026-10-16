@tool
extends "tool_group.gd"
## Navigation: creating 2D/3D navigation regions, baking their navigation polygon or mesh,
## adding navigation agents and summarizing what a scene has. Baking keeps the same
## resource and is one undo step that restores the previous polygons.

const BAKE_TIMEOUT_MS := 60000


func get_tools() -> Array:
	var dim := s_enum("2d or 3d (default: from the parent node's type).", ["2d", "3d"])
	return [
		_tool("setup_navigation_region", ToolBase.KIND_WRITE,
			"Add a NavigationRegion2D (with a NavigationPolygon from an outline) or NavigationRegion3D (with a NavigationMesh baked from its children's geometry), and bake it.",
			{
				"dimension": dim,
				"parent": s_str("Parent node path (default: scene root)."),
				"name": s_str("Node name (default NavigationRegion2D/3D)."),
				"outline": s_arr("2D: walkable area outline as [[x, y], ...] (at least 3 points). Required for 2D.", {}),
				"geometry": s_enum("3D: what the bake reads from children: meshes, colliders or both (default both).", ["meshes", "colliders", "both"]),
				"agent_radius": s_num("Agent radius the bake keeps away from edges (default 2D 10, 3D 0.5)."),
				"cell_size": s_num("Rasterization cell size (default 2D 1, 3D 0.25)."),
				"bake": s_bool("Bake right away (default true)."),
			},
			[], _setup_region),
		_tool("bake_navigation", ToolBase.KIND_WRITE,
			"Bake a NavigationRegion2D or NavigationRegion3D from its outline/children and report polygon and vertex counts. Undo restores the previous polygons.",
			{
				"path": s_str("NavigationRegion2D/3D node path."),
			},
			["path"], _bake),
		_tool("add_navigation_agent", ToolBase.KIND_WRITE,
			"Add a NavigationAgent2D or NavigationAgent3D under a character/node, with path-following and avoidance settings.",
			{
				"parent": s_str("Node that will move (usually a CharacterBody)."),
				"dimension": dim.duplicate(),
				"name": s_str("Node name (default NavigationAgent2D/3D)."),
				"radius": s_num("Avoidance radius."),
				"target_desired_distance": s_num("Distance at which the target counts as reached."),
				"path_desired_distance": s_num("Distance at which a path point counts as reached."),
				"avoidance_enabled": s_bool("Enable RVO avoidance (default false)."),
				"max_speed": s_num("Maximum speed for avoidance."),
			},
			["parent"], _add_agent),
		_tool("navigation_info", ToolBase.KIND_READ,
			"List navigation regions (polygon/vertex counts, baked or not), agents, obstacles and links in the scene or under one node.",
			{"path": s_str("Only this node and its children (default: whole scene).")},
			[], _navigation_info),
	]


# ---------------------------------------------------------------- resource data

static func _nav_resource(region: Node) -> Resource:
	if region is NavigationRegion2D:
		return (region as NavigationRegion2D).navigation_polygon
	if region is NavigationRegion3D:
		return (region as NavigationRegion3D).navigation_mesh
	return null


## Baked data of a NavigationPolygon or NavigationMesh: {vertices, polygons}.
static func _nav_data(res: Resource) -> Dictionary:
	var polys: Array = []
	if res == null:
		return {"vertices": null, "polygons": polys}
	for i in res.call("get_polygon_count"):
		polys.append(res.call("get_polygon", i))
	return {"vertices": res.call("get_vertices"), "polygons": polys}


## Undo/redo target: puts baked data back into the resource and refreshes the region.
func _apply_nav_data(region: Node, res: Resource, data: Dictionary) -> void:
	res.call("clear_polygons")
	res.call("set_vertices", data.vertices)
	for p in data.polygons:
		res.call("add_polygon", p)
	res.emit_changed()
	if region is NavigationRegion2D:
		(region as NavigationRegion2D).navigation_polygon = res
	elif region is NavigationRegion3D:
		(region as NavigationRegion3D).navigation_mesh = res


static func _counts(res: Resource) -> Dictionary:
	if res == null:
		return {"polygons": 0, "vertices": 0}
	var verts: Variant = res.call("get_vertices")
	return {"polygons": int(res.call("get_polygon_count")), "vertices": verts.size()}


static func _dimension(args: Dictionary, parent: Node) -> String:
	var d := str(args.get("dimension", "")).to_lower()
	if d in ["2d", "3d"]:
		return d
	return "3d" if parent is Node3D else "2d"


static func _points2(v: Variant) -> Variant:
	if typeof(v) != TYPE_ARRAY:
		return null
	var out := PackedVector2Array()
	for p in v:
		if typeof(p) == TYPE_ARRAY and (p as Array).size() >= 2:
			out.append(Vector2(float(p[0]), float(p[1])))
		elif typeof(p) == TYPE_DICTIONARY and p.has("x") and p.has("y"):
			out.append(Vector2(float(p.x), float(p.y)))
		else:
			return null
	return out


# ---------------------------------------------------------------- baking

## Bakes in place without blocking the editor (threaded, with a timeout) and records the
## change as one undo step. Returns ok/fail.
func _bake_region(region: Node, record: bool) -> Dictionary:
	var res := _nav_resource(region)
	if res == null:
		return fail("%s has no navigation resource to bake" % region.name)
	if not region.is_inside_tree():
		return fail("%s is not in the scene tree" % region.name)
	var before := _nav_data(res)
	var method := ""
	if region is NavigationRegion2D:
		var np := res as NavigationPolygon
		if np.get_outline_count() == 0:
			return fail("The NavigationPolygon has no outline; set one first (setup_navigation_region outline).")
		if region.has_method("bake_navigation_polygon"):
			method = "bake_navigation_polygon"
		else:
			np.call("make_polygons_from_outlines")
	else:
		method = "bake_navigation_mesh"
	if method != "":
		var state := {"done": false}
		var on_done := func() -> void: state.done = true
		region.connect("bake_finished", on_done, CONNECT_ONE_SHOT)
		region.call(method, true)
		var deadline := Time.get_ticks_msec() + BAKE_TIMEOUT_MS
		var tree := plugin.get_tree()
		var waited := 0
		while not state.done:
			if Time.get_ticks_msec() > deadline:
				return fail("Baking did not finish within %d s; it may still complete in the background." % (BAKE_TIMEOUT_MS / 1000))
			# A bake that failed to start never emits bake_finished; is_baking tells us.
			if waited > 5 and region.has_method("is_baking") and not region.call("is_baking"):
				break
			await tree.process_frame
			waited += 1
	var after := _nav_data(res)
	if record:
		var ur := undo_redo()
		ur.create_action("GodotPilot: Bake navigation", UndoRedo.MERGE_DISABLE, scene_root())
		ur.add_do_method(self, "_apply_nav_data", region, res, after)
		ur.add_undo_method(self, "_apply_nav_data", region, res, before)
		ur.commit_action(false)
	var out := {"path": node_path(region)}
	out.merge(_counts(res))
	if out.polygons == 0:
		out["warning"] = "The bake produced no polygons. 2D: check the outline is larger than agent_radius. 3D: check the region's children have meshes/colliders matching parsed_geometry_type."
	return ok(out)


func _bake(args: Dictionary) -> Dictionary:
	if scene_root() == null:
		return no_scene_error()
	var region := find_node(str(args.get("path", "")))
	if region == null:
		return node_not_found(str(args.get("path", "")))
	if not (region is NavigationRegion2D or region is NavigationRegion3D):
		return fail("%s is a %s, not a NavigationRegion2D/3D" % [region.name, region.get_class()])
	return await _bake_region(region, true)


# ---------------------------------------------------------------- tools

func _setup_region(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var parent_path := str(args.get("parent", "."))
	var parent := find_node(parent_path)
	if parent == null:
		return node_not_found(parent_path)
	var dim := _dimension(args, parent)
	var region: Node
	if dim == "2d":
		var outline: Variant = _points2(args.get("outline"))
		if outline == null or (outline as PackedVector2Array).size() < 3:
			return fail("2D regions need an outline of at least 3 [x, y] points")
		var np := NavigationPolygon.new()
		np.add_outline(outline)
		np.agent_radius = float(args.get("agent_radius", 10.0))
		if "cell_size" in np:
			np.set("cell_size", float(args.get("cell_size", 1.0)))
		var r2 := NavigationRegion2D.new()
		r2.navigation_polygon = np
		region = r2
	else:
		var nm := NavigationMesh.new()
		nm.agent_radius = float(args.get("agent_radius", 0.5))
		nm.cell_size = float(args.get("cell_size", 0.25))
		var geo := str(args.get("geometry", "both"))
		nm.geometry_parsed_geometry_type = {"meshes": NavigationMesh.PARSED_GEOMETRY_MESH_INSTANCES, "colliders": NavigationMesh.PARSED_GEOMETRY_STATIC_COLLIDERS}.get(geo, NavigationMesh.PARSED_GEOMETRY_BOTH)
		var r3 := NavigationRegion3D.new()
		r3.navigation_mesh = nm
		region = r3
	var nm_name := str(args.get("name", ""))
	region.name = nm_name if nm_name != "" else ("NavigationRegion2D" if dim == "2d" else "NavigationRegion3D")
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add navigation region", UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(parent, "add_child", region, true)
	ur.add_do_method(region, "set_owner", root)
	ur.add_do_reference(region)
	ur.add_undo_method(parent, "remove_child", region)
	ur.commit_action()
	var result := {"path": node_path(region), "type": region.get_class()}
	if args.get("bake", true):
		var baked: Dictionary = await _bake_region(region, true)
		if not baked.ok:
			result["bake_error"] = baked.error
		else:
			result.merge(baked.result, false)
			if dim == "3d" and region.get_child_count() == 0:
				result["note"] = "The region has no children yet: add meshes or static bodies under it, then call bake_navigation."
	return ok(result)


func _add_agent(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var parent_path := str(args.get("parent", ""))
	var parent := find_node(parent_path)
	if parent == null:
		return node_not_found(parent_path)
	var dim := _dimension(args, parent)
	var agent: Node = NavigationAgent2D.new() if dim == "2d" else NavigationAgent3D.new()
	var agent_name := str(args.get("name", ""))
	agent.name = agent_name if agent_name != "" else agent.get_class()
	for key in ["radius", "target_desired_distance", "path_desired_distance", "max_speed"]:
		if args.has(key):
			var value := float(args[key])
			if value < 0.0:
				agent.free()
				return fail("%s must not be negative" % key)
			agent.set(key, value)
	if args.has("avoidance_enabled"):
		agent.set("avoidance_enabled", bool(args.avoidance_enabled))
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add navigation agent", UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(parent, "add_child", agent, true)
	ur.add_do_method(agent, "set_owner", root)
	ur.add_do_reference(agent)
	ur.add_undo_method(parent, "remove_child", agent)
	ur.commit_action()
	var out := {"path": node_path(agent), "type": agent.get_class()}
	for key in ["radius", "target_desired_distance", "path_desired_distance", "max_speed", "avoidance_enabled"]:
		out[key] = agent.get(key)
	return ok(out)


func _navigation_info(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var start := root
	if str(args.get("path", "")) != "":
		start = find_node(str(args.path))
		if start == null:
			return node_not_found(str(args.path))
	var regions: Array = []
	var agents: Array = []
	var others: Array = []
	var stack: Array[Node] = [start]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is NavigationRegion2D or n is NavigationRegion3D:
			var res := _nav_resource(n)
			var entry := {"path": node_path(n), "type": n.get_class(), "enabled": n.get("enabled"), "resource": null}
			if res != null:
				entry["resource"] = res.resource_path if res.resource_path != "" else res.get_class()
				entry.merge(_counts(res))
				entry["agent_radius"] = res.get("agent_radius")
				if res is NavigationPolygon:
					entry["outlines"] = (res as NavigationPolygon).get_outline_count()
			regions.append(entry)
		elif n is NavigationAgent2D or n is NavigationAgent3D:
			var a := {"path": node_path(n), "type": n.get_class()}
			for key in ["radius", "target_desired_distance", "path_desired_distance", "max_speed", "avoidance_enabled"]:
				a[key] = n.get(key)
			agents.append(a)
		elif n.get_class().begins_with("NavigationObstacle") or n.get_class().begins_with("NavigationLink"):
			others.append({"path": node_path(n), "type": n.get_class()})
		for c in n.get_children():
			stack.append(c)
	return ok({"regions": regions, "agents": agents, "obstacles_and_links": others})


func group_title() -> String:
	return "Navigation"


func relevant_classes() -> Array:
	return ["NavigationRegion2D", "NavigationRegion3D", "NavigationAgent2D", "NavigationAgent3D"]
