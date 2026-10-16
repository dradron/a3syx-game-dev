@tool
extends RefCounted
## In-editor tests for the GridMap, Navigation and Curves/polygons tool groups. Run with:
##   node scripts/godot-test.mjs grid_nav_shapes_tests.gd

var plugin: EditorPlugin
var passes := 0
var failures: Array[String] = []


func run(p: EditorPlugin) -> void:
	plugin = p
	for i in 10:
		await plugin.get_tree().process_frame
	var efs := EditorInterface.get_resource_filesystem()
	while efs.is_scanning():
		await plugin.get_tree().process_frame
	print("\n=== GodotPilot grid/navigation/shape tool tests (Godot %s) ===" % Engine.get_version_info().string)
	await _test_registry()
	await _test_gridmap()
	await _test_navigation()
	await _test_shapes()
	await _test_sprite_tracing()
	print("\n=== %d passed, %d failed ===" % [passes, failures.size()])
	for f in failures:
		print("FAILED: ", f)
	plugin.get_tree().quit(1 if not failures.is_empty() else 0)


# ---------------------------------------------------------------- helpers

func t(tool_name: String, args: Dictionary = {}) -> Dictionary:
	return await plugin.executor.execute(tool_name, args, "mcp")


func check(cond: bool, what: String, detail: Variant = null) -> void:
	if cond:
		passes += 1
		print("  ok   ", what)
	else:
		failures.append(what + ("" if detail == null else "  -> " + str(detail)))
		print("  FAIL ", what, "" if detail == null else "  -> " + str(detail))


func ok(r: Dictionary, what: String) -> bool:
	check(r.get("ok", false), what, r.get("error"))
	return r.get("ok", false)


func root() -> Node:
	return EditorInterface.get_edited_scene_root()


func node(path: String) -> Node:
	return root().get_node_or_null(path) if root() != null else null


func frames(n: int = 3) -> void:
	for i in n:
		await plugin.get_tree().process_frame


# ---------------------------------------------------------------- registry

func _test_registry() -> void:
	print("\n-- registry")
	var names: Array = plugin.registry.names()
	for n in ["gridmap_info", "gridmap_set_cells", "gridmap_fill_box", "gridmap_erase", "gridmap_get_cells", "create_mesh_library",
			"setup_navigation_region", "bake_navigation", "add_navigation_agent", "navigation_info",
			"set_curve_points", "set_polygon_points", "get_points", "collision_from_sprite", "make_shape_from_preset"]:
		check(n in names, "tool registered: " + n)
	var seen := {}
	for n in names:
		seen[n] = true
	check(seen.size() == names.size(), "tool names are unique")
	var reg: RefCounted = plugin.registry
	check(reg.group_of("gridmap_info") != null and reg.group_of("gridmap_info").group_title() == "GridMap", "gridmap group title")
	check(reg.group_of("set_curve_points").is_relevant({"Line2D": true}) and not reg.group_of("set_curve_points").is_relevant({"Node": true}), "shape group relevance")


# ---------------------------------------------------------------- grid map

func _test_gridmap() -> void:
	print("\n-- grid map")
	ok(await t("create_scene", {"path": "res://t3/world.tscn", "root_type": "Node3D", "root_name": "World"}), "create 3D scene")
	await t("add_node", {"type": "Node3D", "name": "Palette"})
	await t("add_node", {"type": "MeshInstance3D", "name": "Crate", "parent": "Palette"})
	await t("add_node", {"type": "MeshInstance3D", "name": "Floor", "parent": "Palette"})
	await t("add_node", {"type": "StaticBody3D", "name": "Body", "parent": "Palette/Crate"})
	await t("add_node", {"type": "CollisionShape3D", "name": "Shape", "parent": "Palette/Crate/Body"})
	(node("Palette/Crate") as MeshInstance3D).mesh = BoxMesh.new()
	(node("Palette/Floor") as MeshInstance3D).mesh = PlaneMesh.new()
	(node("Palette/Crate/Body/Shape") as CollisionShape3D).shape = BoxShape3D.new()
	await t("add_node", {"type": "GridMap", "name": "Grid"})
	await t("add_node", {"type": "Node3D", "name": "Empty"})
	var gm := node("Grid") as GridMap

	var no_lib: Dictionary = await t("gridmap_set_cells", {"path": "Grid", "cells": [[0, 0, 0]]})
	check(not no_lib.ok and "MeshLibrary" in no_lib.error, "set_cells without a library fails cleanly", no_lib.get("error"))
	var no_src: Dictionary = await t("create_mesh_library", {"save_path": "res://t3/lib.tres"})
	check(not no_src.ok, "create_mesh_library needs a source")
	var no_mesh: Dictionary = await t("create_mesh_library", {"source_node": "Empty", "save_path": "res://t3/lib.tres"})
	check(not no_mesh.ok and "MeshInstance3D" in no_mesh.error, "source without meshes rejected")
	var bad_ext: Dictionary = await t("create_mesh_library", {"source_node": "Palette", "save_path": "res://t3/lib.png"})
	check(not bad_ext.ok, "bad save_path extension rejected")

	var lib_path := "res://t3/lib.tres"
	var made: Dictionary = await t("create_mesh_library", {"source_node": "Palette", "save_path": lib_path, "assign_to": "Grid"})
	check(made.ok and made.result.item_count == 2 and FileAccess.file_exists(lib_path), "create_mesh_library", made)
	check(gm.mesh_library != null and gm.mesh_library.resource_path == lib_path, "library assigned to the GridMap")
	if gm.mesh_library == null:
		return
	var crate_id := gm.mesh_library.find_item_by_name("Crate")
	var floor_id := gm.mesh_library.find_item_by_name("Floor")
	check(crate_id >= 0 and floor_id >= 0, "items named after meshes")
	check(gm.mesh_library.get_item_shapes(crate_id).size() == 2 and gm.mesh_library.get_item_shapes(crate_id)[0] is BoxShape3D, "collision taken from StaticBody3D", gm.mesh_library.get_item_shapes(crate_id))
	await t("editor_undo", {"history": "scene"})
	check(gm.mesh_library == null, "undo unassigns the library")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists(lib_path), "global undo removes the library file")
	made = await t("create_mesh_library", {"source_node": "Palette", "save_path": lib_path, "assign_to": "Grid", "with_collision": false})
	check(made.ok and gm.mesh_library != null and gm.mesh_library.get_item_shapes(crate_id).is_empty(), "with_collision false", made.get("error"))

	var info: Dictionary = await t("gridmap_info", {"path": "Grid"})
	check(info.ok and info.result.items.size() == 2 and info.result.used_cells == 0 and info.result.cell_size.size() == 3, "gridmap_info", info.get("result"))
	var not_grid: Dictionary = await t("gridmap_info", {"path": "Palette"})
	check(not not_grid.ok, "gridmap tools reject other nodes")

	var set_r: Dictionary = await t("gridmap_set_cells", {"path": "Grid", "item": "Crate", "cells": [[0, 0, 0], {"x": 1, "y": 0, "z": 0, "item": "Floor", "orientation": "90deg"}]})
	ok(set_r, "gridmap_set_cells")
	check(gm.get_cell_item(Vector3i(0, 0, 0)) == crate_id and gm.get_cell_item(Vector3i(1, 0, 0)) == floor_id, "cells set")
	check(gm.get_cell_item_orientation(Vector3i(1, 0, 0)) == gm.get_orthogonal_index_from_basis(Basis(Vector3.UP, PI / 2)) and gm.get_cell_item_orientation(Vector3i(1, 0, 0)) != 0, "orientation by degrees")
	var bad_item: Dictionary = await t("gridmap_set_cells", {"path": "Grid", "cells": [[0, 0, 0]], "item": "Nope"})
	check(not bad_item.ok, "unknown item rejected")
	var bad_orient: Dictionary = await t("gridmap_set_cells", {"path": "Grid", "cells": [[0, 0, 0]], "orientation": 40})
	check(not bad_orient.ok, "bad orientation rejected")
	await t("editor_undo", {"history": "scene"})
	check(gm.get_used_cells().is_empty(), "undo clears set cells")
	await t("gridmap_set_cells", {"path": "Grid", "item": crate_id, "cells": [[0, 0, 0], {"x": 1, "y": 0, "z": 0, "item": floor_id}]})

	var fill: Dictionary = await t("gridmap_fill_box", {"path": "Grid", "from": [2, 2, 2], "to": [0, 0, 0], "item": "Crate", "hollow": true})
	check(fill.ok and fill.result.used_cells == 26 and fill.result.changed_cells == 25, "fill_box hollow", fill.get("result"))
	var flo: Dictionary = await t("gridmap_fill_box", {"path": "Grid", "from": [5, 0, 5], "to": [7, 3, 7], "item": "Floor", "floor_only": true})
	check(flo.ok and flo.result.changed_cells == 9, "fill_box floor_only", flo.get("result"))
	var bad_box: Dictionary = await t("gridmap_fill_box", {"path": "Grid", "from": [0, 0], "to": [1, 1, 1]})
	check(not bad_box.ok, "fill_box rejects bad corners")
	var cells: Dictionary = await t("gridmap_get_cells", {"path": "Grid", "from": [5, 0, 5], "to": [7, 0, 7]})
	check(cells.ok and cells.result.count == 9 and cells.result.cells[0].name == "Floor", "gridmap_get_cells in box", cells.get("result"))
	var capped: Dictionary = await t("gridmap_get_cells", {"path": "Grid", "max": 5})
	check(capped.ok and capped.result.cells.size() == 5 and capped.result.count == 35 and capped.result.truncated, "gridmap_get_cells max", capped.get("result"))
	ok(await t("gridmap_erase", {"path": "Grid", "from": [5, 0, 5], "to": [7, 0, 7]}), "gridmap_erase box")
	check(gm.get_used_cells().size() == 26, "box erased")
	ok(await t("gridmap_erase", {"path": "Grid", "cells": [[0, 0, 0]]}), "gridmap_erase cells")
	check(gm.get_cell_item(Vector3i(0, 0, 0)) == GridMap.INVALID_CELL_ITEM, "cell erased")
	ok(await t("gridmap_erase", {"path": "Grid", "all": true}), "gridmap_erase all")
	check(gm.get_used_cells().is_empty(), "all erased")
	await t("editor_undo", {"history": "scene"})
	await t("editor_undo", {"history": "scene"})
	await t("editor_undo", {"history": "scene"})
	check(gm.get_used_cells().size() == 35, "undo restores erased cells", gm.get_used_cells().size())
	var nothing: Dictionary = await t("gridmap_erase", {"path": "Grid"})
	check(not nothing.ok, "gridmap_erase needs a selection")
	var info2: Dictionary = await t("gridmap_info", {"path": "Grid"})
	check(info2.ok and info2.result.bounds.from == [0, 0, 0] and info2.result.bounds.to == [7, 2, 7], "bounds reported", info2.get("result"))

	# A library from a scene file, merged into the existing one.
	await t("save_branch_as_scene", {"path": "Palette", "scene_path": "res://t3/palette.tscn", "replace": false})
	if FileAccess.file_exists("res://t3/palette.tscn"):
		var from_scene: Dictionary = await t("create_mesh_library", {"source_scene": "res://t3/palette.tscn", "save_path": "res://t3/lib2.tres"})
		check(from_scene.ok and from_scene.result.item_count == 2, "create_mesh_library from a scene file", from_scene)
	ok(await t("save_scene"), "save 3D scene")


# ---------------------------------------------------------------- navigation

func _test_navigation() -> void:
	print("\n-- navigation")
	# 3D: region over a static floor.
	var r3: Dictionary = await t("setup_navigation_region", {"dimension": "3d", "name": "Nav3D", "bake": false, "agent_radius": 0.4})
	check(r3.ok and node("Nav3D") is NavigationRegion3D and is_equal_approx((node("Nav3D") as NavigationRegion3D).navigation_mesh.agent_radius, 0.4), "setup_navigation_region 3d", r3)
	await t("add_node", {"type": "StaticBody3D", "name": "Ground", "parent": "Nav3D"})
	await t("add_node", {"type": "CollisionShape3D", "name": "Shape", "parent": "Nav3D/Ground"})
	var box := BoxShape3D.new()
	box.size = Vector3(10, 1, 10)
	(node("Nav3D/Ground/Shape") as CollisionShape3D).shape = box
	await frames(2)
	var start := Time.get_ticks_msec()
	var bake3: Dictionary = await t("bake_navigation", {"path": "Nav3D"})
	check(bake3.ok and bake3.result.polygons > 0 and bake3.result.vertices > 0, "bake_navigation 3d", bake3)
	check(Time.get_ticks_msec() - start < 30000, "3D bake finishes quickly")
	var nm := (node("Nav3D") as NavigationRegion3D).navigation_mesh
	await t("editor_undo", {"history": "scene"})
	check(nm.get_polygon_count() == 0 and (node("Nav3D") as NavigationRegion3D).navigation_mesh == nm, "undo restores the unbaked mesh (same resource)")
	await t("editor_redo", {"history": "scene"})
	check(nm.get_polygon_count() > 0, "redo restores the baked mesh")

	# 2D: region from an outline, baked right away.
	var no_outline: Dictionary = await t("setup_navigation_region", {"dimension": "2d"})
	check(not no_outline.ok and "outline" in no_outline.error, "2D region needs an outline")
	var r2: Dictionary = await t("setup_navigation_region", {"dimension": "2d", "name": "Nav2D", "outline": [[0, 0], [200, 0], [200, 200], [0, 200]], "agent_radius": 8})
	check(r2.ok and r2.result.get("polygons", 0) > 0, "setup_navigation_region 2d bakes", r2)
	var np := (node("Nav2D") as NavigationRegion2D).navigation_polygon
	await t("editor_undo", {"history": "scene"})
	check(np.get_polygon_count() == 0 and node("Nav2D") != null, "undo of the bake keeps the region")
	await t("editor_undo", {"history": "scene"})
	check(node("Nav2D") == null, "undo removes the region")
	await t("editor_redo", {"history": "scene"})
	var rebake: Dictionary = await t("bake_navigation", {"path": "Nav2D"})
	check(rebake.ok and rebake.result.polygons > 0, "bake_navigation 2d", rebake)
	var not_region: Dictionary = await t("bake_navigation", {"path": "Palette"})
	check(not not_region.ok, "bake_navigation rejects other nodes")

	# Agents.
	await t("add_node", {"type": "CharacterBody3D", "name": "Mover"})
	var agent: Dictionary = await t("add_navigation_agent", {"parent": "Mover", "radius": 0.75, "target_desired_distance": 0.5, "path_desired_distance": 0.25, "avoidance_enabled": true, "max_speed": 4})
	check(agent.ok and node("Mover/NavigationAgent3D") is NavigationAgent3D, "add_navigation_agent picks 3D from the parent", agent)
	var na := node("Mover/NavigationAgent3D") as NavigationAgent3D
	check(na != null and is_equal_approx(na.radius, 0.75) and na.avoidance_enabled and is_equal_approx(na.max_speed, 4.0), "agent settings applied")
	var bad_agent: Dictionary = await t("add_navigation_agent", {"parent": "Mover", "radius": -1})
	check(not bad_agent.ok and node("Mover").get_child_count() == 1, "negative values rejected")
	var missing: Dictionary = await t("add_navigation_agent", {"parent": "Nope"})
	check(not missing.ok, "missing parent rejected")
	var info: Dictionary = await t("navigation_info")
	check(info.ok and info.result.regions.size() == 2 and info.result.agents.size() == 1 and info.result.regions.any(func(r: Dictionary) -> bool: return r.polygons > 0), "navigation_info", info.get("result"))
	await t("editor_undo", {"history": "scene"})
	check(node("Mover/NavigationAgent3D") == null, "undo removes the agent")
	var sub: Dictionary = await t("navigation_info", {"path": "Nav3D"})
	check(sub.ok and sub.result.regions.size() == 1 and sub.result.agents.is_empty(), "navigation_info under one node", sub.get("result"))
	ok(await t("save_scene"), "save scene with navigation")


# ---------------------------------------------------------------- curves and polygons

func _test_shapes() -> void:
	print("\n-- curves and polygons")
	ok(await t("create_scene", {"path": "res://t3/shapes.tscn", "root_type": "Node2D", "root_name": "Shapes"}), "create 2D scene")
	for pair in [["Path2D", "Path"], ["Path3D", "Path3"], ["Polygon2D", "Poly"], ["CollisionPolygon2D", "Coll"], ["Line2D", "Line"], ["LightOccluder2D", "Occ"], ["NavigationObstacle2D", "Obst"], ["Node2D", "Plain"]]:
		await t("add_node", {"type": pair[0], "name": pair[1]})

	# Path2D
	var sc: Dictionary = await t("set_curve_points", {"path": "Path", "points": [[0, 0], [100, 0], [100, 100]], "smooth": true})
	check(sc.ok and sc.result.point_count == 3 and sc.result.length > 100, "set_curve_points 2D", sc)
	var c2 := (node("Path") as Path2D).curve
	check(c2 != null and c2.get_point_out(1) != Vector2.ZERO and c2.get_point_in(0) == Vector2.ZERO, "smooth handles on inner points only")
	await t("editor_undo", {"history": "scene"})
	check((node("Path") as Path2D).curve == null, "undo removes the created curve")
	await t("set_curve_points", {"path": "Path", "points": [[0, 0], [50, 0]]})
	c2 = (node("Path") as Path2D).curve
	var closed: Dictionary = await t("set_curve_points", {"path": "Path", "points": [[0, 0], {"position": [10, 0], "in": [-2, 0], "out": [2, 0]}, [10, 10]], "closed": true})
	check(closed.ok and (node("Path") as Path2D).curve == c2 and c2.get_point_out(1) == Vector2(2, 0), "existing curve edited in place with handles")
	check(c2.get_point_count() == 4 or bool(c2.get("closed")), "closed curve", c2.get_point_count())
	await t("editor_undo", {"history": "scene"})
	check(c2.get_point_count() == 2 and c2.get_point_position(1) == Vector2(50, 0), "undo restores previous points")
	var bad_pts: Dictionary = await t("set_curve_points", {"path": "Path", "points": [[0, "x"]]})
	check(not bad_pts.ok, "bad curve points rejected")
	var not_path: Dictionary = await t("set_curve_points", {"path": "Poly", "points": [[0, 0]]})
	check(not not_path.ok, "set_curve_points rejects other nodes")
	# Path3D
	var s3: Dictionary = await t("set_curve_points", {"path": "Path3", "points": [[0, 0, 0], {"position": [1, 0, 0], "tilt": 0.5}, [1, 0, 1]], "closed": true, "smooth": true})
	check(s3.ok and (node("Path3") as Path3D).curve is Curve3D and is_equal_approx((node("Path3") as Path3D).curve.get_point_tilt(1), 0.5), "set_curve_points 3D", s3)
	var p3: Dictionary = await t("get_points", {"path": "Path3"})
	check(p3.ok and p3.result.points[0].position.size() == 3 and p3.result.points[1].tilt == 0.5 and p3.result.closed == ("closed" in Curve3D.new()), "get_points on a Path3D", p3.get("result"))
	var p2: Dictionary = await t("get_points", {"path": "Path"})
	check(p2.ok and p2.result.point_count == 2 and p2.result.points[1].position == [50.0, 0.0], "get_points on a Path2D", p2.get("result"))

	# Polygons
	var square := [[0, 0], [10, 0], [10, 10], [0, 10]]
	ok(await t("set_polygon_points", {"path": "Poly", "points": square}), "set_polygon_points Polygon2D")
	check((node("Poly") as Polygon2D).polygon.size() == 4, "polygon set")
	await t("editor_undo", {"history": "scene"})
	check((node("Poly") as Polygon2D).polygon.is_empty(), "undo clears polygon")
	var too_few: Dictionary = await t("set_polygon_points", {"path": "Poly", "points": [[0, 0], [1, 1]]})
	check(not too_few.ok, "polygons need 3 points")
	var bad_node: Dictionary = await t("set_polygon_points", {"path": "Plain", "points": square})
	check(not bad_node.ok, "set_polygon_points rejects other nodes")
	ok(await t("set_polygon_points", {"path": "Coll", "points": square}), "set_polygon_points CollisionPolygon2D")
	check((node("Coll") as CollisionPolygon2D).polygon.size() == 4, "collision polygon set")
	ok(await t("set_polygon_points", {"path": "Line", "points": [[0, 0], [20, 0], [20, 20]], "closed": true}), "set_polygon_points Line2D")
	var lp: Dictionary = await t("get_points", {"path": "Line"})
	check(lp.ok and lp.result.point_count == 3 and lp.result.closed == true, "Line2D points and closed", lp.get("result"))
	ok(await t("set_polygon_points", {"path": "Occ", "points": square}), "set_polygon_points LightOccluder2D")
	var occ := (node("Occ") as LightOccluder2D).occluder
	check(occ != null and occ.polygon.size() == 4 and occ.closed, "occluder polygon created")
	ok(await t("set_polygon_points", {"path": "Occ", "points": [[0, 0], [5, 0], [5, 5]], "closed": false}), "edit existing occluder")
	check((node("Occ") as LightOccluder2D).occluder == occ and occ.polygon.size() == 3 and not occ.closed, "occluder edited in place")
	await t("editor_undo", {"history": "scene"})
	check(occ.polygon.size() == 4 and occ.closed, "undo restores the occluder")
	await t("editor_undo", {"history": "scene"})
	check((node("Occ") as LightOccluder2D).occluder == null, "undo removes the created occluder")
	ok(await t("set_polygon_points", {"path": "Obst", "points": square}), "set_polygon_points NavigationObstacle2D")
	var ob: Dictionary = await t("get_points", {"path": "Obst"})
	check(ob.ok and ob.result.point_count == 4, "get_points on an obstacle", ob.get("result"))
	var gp_bad: Dictionary = await t("get_points", {"path": "Plain"})
	check(not gp_bad.ok, "get_points rejects other nodes")

	# Presets
	var circle: Dictionary = await t("make_shape_from_preset", {"path": "Poly", "preset": "circle", "size": 100, "segments": 16})
	check(circle.ok and circle.result.point_count == 16, "circle preset", circle)
	var poly := (node("Poly") as Polygon2D).polygon
	check(poly.size() == 16 and is_equal_approx(poly[0].x, 50.0), "circle radius from size")
	ok(await t("make_shape_from_preset", {"path": "Poly", "preset": "rect", "size": [40, 20], "center": [10, 10]}), "rect preset")
	check((node("Poly") as Polygon2D).polygon == PackedVector2Array([Vector2(-10, 0), Vector2(30, 0), Vector2(30, 20), Vector2(-10, 20)]), "rect points", (node("Poly") as Polygon2D).polygon)
	await t("editor_undo", {"history": "scene"})
	check((node("Poly") as Polygon2D).polygon.size() == 16, "undo restores the circle")
	var star: Dictionary = await t("make_shape_from_preset", {"path": "Coll", "preset": "star", "size": 50})
	check(star.ok and star.result.point_count == 10, "star preset", star.get("result"))
	var rr: Dictionary = await t("make_shape_from_preset", {"path": "Poly", "preset": "rounded_rect", "size": [60, 40], "segments": 16})
	check(rr.ok and rr.result.point_count >= 16, "rounded_rect preset", rr.get("result"))
	var arc: Dictionary = await t("make_shape_from_preset", {"path": "Line", "preset": "arc", "size": 20, "segments": 8, "start_angle": 0, "end_angle": 90})
	check(arc.ok and arc.result.point_count == 9 and not (node("Line") as Line2D).get("closed"), "arc on a Line2D is open", arc.get("result"))
	var pie: Dictionary = await t("make_shape_from_preset", {"path": "Coll", "preset": "arc", "segments": 8})
	check(pie.ok and pie.result.point_count == 10, "arc on a polygon is a pie slice", pie.get("result"))
	var unknown: Dictionary = await t("make_shape_from_preset", {"path": "Poly", "preset": "blob"})
	check(not unknown.ok, "unknown preset rejected")
	var bad_size: Dictionary = await t("make_shape_from_preset", {"path": "Poly", "preset": "circle", "size": -5})
	check(not bad_size.ok, "negative size rejected")


func _test_sprite_tracing() -> void:
	print("\n-- sprite tracing")
	var img := Image.create(32, 32, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	img.fill_rect(Rect2i(8, 8, 16, 16), Color.WHITE)
	var tex := ImageTexture.create_from_image(img)
	await t("add_node", {"type": "StaticBody2D", "name": "Body"})
	await t("add_node", {"type": "Sprite2D", "name": "Spr", "parent": "Body", "properties": {"position": [50, 0]}})
	await t("add_node", {"type": "Sprite2D", "name": "Loose"})
	await t("add_node", {"type": "Sprite2D", "name": "Blank"})
	(node("Body/Spr") as Sprite2D).texture = tex
	(node("Loose") as Sprite2D).texture = tex

	var r: Dictionary = await t("collision_from_sprite", {"path": "Body/Spr"})
	check(r.ok and r.result.polygons == 1 and node("Body").get_child_count() == 2, "collision_from_sprite adds a sibling under the body", r)
	var cp := node("Body").get_child(1) as CollisionPolygon2D
	if cp != null:
		var bounds := Rect2(cp.polygon[0], Vector2.ZERO)
		for v in cp.polygon:
			bounds = bounds.expand(v)
		check(bounds.position.is_equal_approx(Vector2(-8, -8)) and bounds.size.is_equal_approx(Vector2(16, 16)) and cp.position == Vector2(50, 0), "polygon matches the opaque square (centered, sprite transform)", [bounds, cp.position])
	await t("editor_undo", {"history": "scene"})
	check(node("Body").get_child_count() == 1, "undo removes the traced polygons")

	var occ: Dictionary = await t("collision_from_sprite", {"path": "Loose", "target": "occluder"})
	check(occ.ok and node("LooseOccluder") is LightOccluder2D and (node("LooseOccluder") as LightOccluder2D).occluder.polygon.size() >= 4, "occluder target", occ)
	(node("Loose") as Sprite2D).centered = false
	(node("Loose") as Sprite2D).flip_h = true
	var pg: Dictionary = await t("collision_from_sprite", {"path": "Loose", "target": "polygon2d"})
	var p2d := node("LoosePolygon") as Polygon2D
	check(pg.ok and p2d != null and p2d.texture == tex and p2d.uv.size() == p2d.polygon.size(), "polygon2d target with uv", pg)
	if p2d != null and not p2d.polygon.is_empty():
		var minx := INF
		for v in p2d.polygon:
			minx = minf(minx, v.x)
		check(is_equal_approx(minx, 8.0), "uncentered + flipped placement", p2d.polygon)
	var loose_coll: Dictionary = await t("collision_from_sprite", {"path": "Loose"})
	check(loose_coll.ok and loose_coll.result.has("note") and node("Loose").get_child_count() == 1, "outside a body the polygons become children", loose_coll.get("result"))
	var blank: Dictionary = await t("collision_from_sprite", {"path": "Blank"})
	check(not blank.ok and "texture" in blank.error, "sprite without texture fails cleanly")
	var not_sprite: Dictionary = await t("collision_from_sprite", {"path": "Body"})
	check(not not_sprite.ok, "collision_from_sprite rejects other nodes")
	var bad_target: Dictionary = await t("collision_from_sprite", {"path": "Loose", "target": "mesh"})
	check(not bad_target.ok, "bad target rejected")
	ok(await t("save_scene"), "save 2D scene")
