@tool
extends RefCounted
## In-editor tests for the 3D and Physics tool groups. Run with:
##   node scripts/godot-test.mjs threed_physics_tests.gd

const MAT_PATH := "res://t3/" + "red.tres"
const PHYS_PATH := "res://t3/" + "bouncy.tres"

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
	print("\n=== GodotPilot 3D/physics tool tests (Godot %s) ===" % Engine.get_version_info().string)
	await _test_registry()
	await _test_meshes()
	await _test_materials()
	await _test_lights()
	await _test_environment()
	await _test_csg()
	await _test_collision_from_mesh()
	await _test_look_at()
	await _test_editor_view()
	await _test_bodies_3d()
	await _test_bodies_2d()
	await _test_joints()
	await _test_physics_material()
	await _test_fit_shape()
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


func bad(r: Dictionary, what: String) -> void:
	check(not r.get("ok", true) and str(r.get("error", "")) != "", what, r)


func root() -> Node:
	return EditorInterface.get_edited_scene_root()


func node(path: String) -> Node:
	return root().get_node_or_null(path) if root() != null else null


func undo() -> void:
	await t("editor_undo", {"history": "scene"})


func redo() -> void:
	await t("editor_redo", {"history": "scene"})


static func near(a: Variant, b: Variant, eps: float = 0.01) -> bool:
	if a is float or a is int:
		return absf(float(a) - float(b)) < eps
	return (a - b).length() < eps


# ---------------------------------------------------------------- registry

func _test_registry() -> void:
	print("\n-- registry")
	var names: Array = plugin.registry.names()
	for n in ["add_mesh", "set_material_3d", "add_light_3d", "setup_environment", "add_csg_shape",
			"create_collision_from_mesh", "look_at_point", "focus_editor_view", "set_editor_3d_view",
			"create_physics_body", "add_joint", "set_physics_material", "fit_collision_shape"]:
		check(n in names, "registered " + n)
	var seen := {}
	for n in names:
		seen[n] = true
	check(seen.size() == names.size(), "tool names are unique")
	ok(await t("create_scene", {"path": "res://t3/world.tscn", "root_type": "Node3D", "root_name": "World"}), "create 3D scene")


# ---------------------------------------------------------------- meshes

func _test_meshes() -> void:
	print("\n-- add_mesh")
	var r: Dictionary = await t("add_mesh", {"shape": "box", "name": "Box", "size": [2, 1, 3], "color": "#ff0000", "position": [1, 0.5, 0], "rotation_degrees": [0, 45, 0]})
	ok(r, "add_mesh box")
	var box := node("Box") as MeshInstance3D
	check(box != null and box.mesh is BoxMesh and near((box.mesh as BoxMesh).size, Vector3(2, 1, 3)), "box mesh sized")
	check(box != null and box.owner == root() and near(box.position, Vector3(1, 0.5, 0)) and near(box.rotation_degrees.y, 45.0), "box placed and owned")
	var mat: Variant = box.get_surface_override_material(0) if box else null
	check(mat is StandardMaterial3D and (mat as StandardMaterial3D).albedo_color == Color.RED, "box colored", mat)
	await undo()
	check(node("Box") == null, "undo removes the mesh")
	await redo()
	check(node("Box") != null, "redo restores it")
	ok(await t("add_mesh", {"shape": "sphere", "radius": 0.25, "position": [-2, 0, 0]}), "add_mesh sphere")
	var sphere := node("Sphere") as MeshInstance3D
	check(sphere != null and sphere.mesh is SphereMesh and near((sphere.mesh as SphereMesh).height, 0.5), "sphere height defaults to the diameter")
	ok(await t("add_mesh", {"shape": "plane", "name": "Floor", "size": [10, 10]}), "add_mesh plane")
	check(node("Floor") != null and near((node("Floor").mesh as PlaneMesh).size, Vector2(10, 10)), "plane sized")
	bad(await t("add_mesh", {"shape": "teapot"}), "unknown shape rejected")
	bad(await t("add_mesh", {"shape": "torus", "inner_radius": 2, "outer_radius": 1}), "bad torus radii rejected")
	bad(await t("add_mesh", {"shape": "box", "parent": "Nope"}), "missing parent rejected")
	bad(await t("add_mesh", {"shape": "box", "color": "notacolor"}), "bad color rejected")


# ---------------------------------------------------------------- materials

func _test_materials() -> void:
	print("\n-- set_material_3d")
	var box := node("Box") as MeshInstance3D
	var before: Material = box.get_surface_override_material(0)
	var r: Dictionary = await t("set_material_3d", {"path": "Box", "albedo_color": [0, 1, 0], "metallic": 0.7, "roughness": 0.2, "emission": "#ffff00", "emission_energy": 2})
	ok(r, "set_material_3d surface 0")
	var m := box.get_surface_override_material(0) as StandardMaterial3D
	check(m != null and m != before and m.albedo_color == Color(0, 1, 0) and near(m.metallic, 0.7) and m.emission_enabled and near(m.emission_energy_multiplier, 2.0), "material values set", r.get("result"))
	check((before as StandardMaterial3D).albedo_color == Color.RED, "the old material was not mutated")
	await undo()
	check(box.get_surface_override_material(0) == before, "undo restores the old material")
	await redo()

	ok(await t("set_material_3d", {"path": "Sphere", "surface": "override", "albedo_color": [1, 1, 1, 0.5], "unshaded": true}), "set material_override")
	var mo := (node("Sphere") as MeshInstance3D).material_override as StandardMaterial3D
	check(mo != null and mo.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA and mo.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED, "translucent unshaded override")

	ok(await t("set_material_3d", {"path": "Floor", "albedo_color": "#808080", "save_path": MAT_PATH}), "save material to .tres")
	check(FileAccess.file_exists(MAT_PATH), "material file written")
	var fm := (node("Floor") as MeshInstance3D).get_surface_override_material(0)
	check(fm != null and fm.resource_path == MAT_PATH, "node uses the saved file", fm.resource_path if fm else null)
	# A file-backed material is edited in place and re-saved.
	var r2: Dictionary = await t("set_material_3d", {"path": "Floor", "roughness": 0.1})
	ok(r2, "edit file-backed material")
	check(r2.get("result", {}).get("edited_file_in_place", false) and near((fm as StandardMaterial3D).roughness, 0.1), "edited in place", r2.get("result"))
	check(FileAccess.get_file_as_string(MAT_PATH).contains("roughness = 0.1"), "file re-saved")
	await undo()
	check(near((fm as StandardMaterial3D).roughness, 1.0) and not FileAccess.get_file_as_string(MAT_PATH).contains("roughness = 0.1"), "undo restores values and file")
	await undo()
	check(not FileAccess.file_exists(MAT_PATH), "undo removes the saved file")
	await redo()
	await redo()

	bad(await t("set_material_3d", {"path": ".", "albedo_color": "red"}), "non-geometry node rejected")
	bad(await t("set_material_3d", {"path": "Box", "surface": 3, "albedo_color": "red"}), "bad surface index rejected")
	bad(await t("set_material_3d", {"path": "Box", "transparency": "glassy"}), "bad transparency rejected")
	bad(await t("set_material_3d", {"path": "Box", "save_path": "res://t3/x.png"}), "bad save_path rejected")
	var sm := ShaderMaterial.new()
	(node("Sphere") as MeshInstance3D).material_override = sm
	bad(await t("set_material_3d", {"path": "Sphere", "surface": "override", "albedo_color": "red"}), "ShaderMaterial not replaced without replace=true")
	ok(await t("set_material_3d", {"path": "Sphere", "surface": "override", "albedo_color": "red", "replace": true}), "replace=true swaps it")
	check((node("Sphere") as MeshInstance3D).material_override is StandardMaterial3D, "now a StandardMaterial3D")
	await undo()
	check((node("Sphere") as MeshInstance3D).material_override == sm, "undo brings the ShaderMaterial back")


# ---------------------------------------------------------------- lights

func _test_lights() -> void:
	print("\n-- add_light_3d")
	var r: Dictionary = await t("add_light_3d", {"type": "spot", "name": "Spot", "position": [0, 4, 4], "look_at": [0, 0, 0], "range": 12, "angle": 30, "color": "#ffeecc", "energy": 3})
	ok(r, "add spot light")
	var spot := node("Spot") as SpotLight3D
	var fwd := -spot.global_transform.basis.z if spot else Vector3.ZERO
	check(spot != null and near(fwd, Vector3(0, -4, -4).normalized()), "spot aims at the target", fwd)
	check(spot != null and near(spot.spot_range, 12.0) and near(spot.spot_angle, 30.0) and near(spot.light_energy, 3.0) and not spot.shadow_enabled, "spot settings")
	ok(await t("add_light_3d", {"type": "directional"}), "add directional light")
	var sun := node("DirectionalLight3D") as DirectionalLight3D
	check(sun != null and sun.shadow_enabled and sun.rotation_degrees != Vector3.ZERO, "directional has shadows and a default angle")
	await undo()
	check(node("DirectionalLight3D") == null, "undo removes the light")
	ok(await t("add_light_3d", {"type": "omni", "name": "Lamp", "range": 5, "shadows": true, "position": [2, 2, 0]}), "add omni light")
	check(node("Lamp") is OmniLight3D and near((node("Lamp") as OmniLight3D).omni_range, 5.0), "omni range")
	bad(await t("add_light_3d", {"type": "omni", "angle": 20}), "angle on omni rejected")
	bad(await t("add_light_3d", {"type": "laser"}), "unknown light type rejected")
	bad(await t("add_light_3d", {"type": "spot", "position": [1, 1, 1], "look_at": [1, 1, 1]}), "look_at at own position rejected")


# ---------------------------------------------------------------- environment

func _test_environment() -> void:
	print("\n-- setup_environment")
	var r: Dictionary = await t("setup_environment", {"sky_colors": {"top": "#224488"}, "ambient_color": "#404040", "ssao": true})
	ok(r, "setup_environment creates")
	var we := node("WorldEnvironment") as WorldEnvironment
	var env := we.environment if we else null
	check(env != null and env.background_mode == Environment.BG_SKY and env.sky != null and env.sky.sky_material is ProceduralSkyMaterial, "procedural sky", r.get("result"))
	check(env != null and (env.sky.sky_material as ProceduralSkyMaterial).sky_top_color == Color("#224488"), "sky top color")
	check(env != null and env.ssao_enabled and env.glow_enabled and env.tonemap_mode == Environment.TONE_MAPPER_FILMIC and env.ambient_light_source == Environment.AMBIENT_SOURCE_COLOR, "defaults and options")
	check(node("Sun") is DirectionalLight3D, "sun added")
	var r2: Dictionary = await t("setup_environment", {"fog": true, "fog_density": 0.05, "tonemap": "aces"})
	ok(r2, "setup_environment updates")
	var env2 := (node("WorldEnvironment") as WorldEnvironment).environment
	check(env2.fog_enabled and near(env2.fog_density, 0.05) and env2.tonemap_mode == Environment.TONE_MAPPER_ACES and env2.ssao_enabled, "updated keeping earlier settings")
	check(r2.result.get("created") == false and r2.result.get("sun") == null, "no second WorldEnvironment or sun", r2.get("result"))
	await undo()
	check((node("WorldEnvironment") as WorldEnvironment).environment == env and not env.fog_enabled, "undo restores the previous environment")
	await undo()
	check(node("WorldEnvironment") == null and node("Sun") == null, "undo removes the nodes")
	await redo()
	await redo()
	bad(await t("setup_environment", {"tonemap": "sepia"}), "bad tonemap rejected")
	bad(await t("setup_environment", {"sky": "stars"}), "bad sky rejected")
	bad(await t("setup_environment", {"add_sun": false}), "nothing to change rejected")


# ---------------------------------------------------------------- CSG

func _test_csg() -> void:
	print("\n-- add_csg_shape")
	ok(await t("add_csg_shape", {"type": "combiner", "name": "Room", "use_collision": true}), "add combiner")
	check(node("Room") is CSGCombiner3D and (node("Room") as CSGCombiner3D).use_collision, "combiner with collision")
	ok(await t("add_csg_shape", {"type": "box", "parent": "Room", "name": "Walls", "size": [6, 3, 6], "color": "#c0c0c0"}), "add CSG box")
	var r: Dictionary = await t("add_csg_shape", {"type": "box", "parent": "Room", "name": "Hollow", "size": [5, 2.5, 5], "operation": "subtraction"})
	ok(r, "add subtraction box")
	var hollow := node("Room/Hollow") as CSGBox3D
	check(hollow != null and hollow.operation == CSGShape3D.OPERATION_SUBTRACTION and near(hollow.size, Vector3(5, 2.5, 5)), "subtraction box configured")
	check(node("Room/Walls") != null and (node("Room/Walls") as CSGBox3D).material is StandardMaterial3D, "colored CSG")
	ok(await t("add_csg_shape", {"type": "polygon", "name": "Ramp", "polygon": [[0, 0], [2, 0], [0, 1]], "depth": 2}), "add CSG polygon")
	check(node("Ramp") is CSGPolygon3D and (node("Ramp") as CSGPolygon3D).polygon.size() == 3, "polygon points")
	await undo()
	check(node("Ramp") == null, "undo removes the CSG node")
	bad(await t("add_csg_shape", {"type": "polygon", "polygon": [[0, 0], [1, 1]]}), "2-point polygon rejected")
	bad(await t("add_csg_shape", {"type": "box", "operation": "xor"}), "bad operation rejected")
	bad(await t("add_csg_shape", {"type": "combiner", "color": "red"}), "color on combiner rejected")


# ---------------------------------------------------------------- collision from mesh

func _test_collision_from_mesh() -> void:
	print("\n-- create_collision_from_mesh")
	var r: Dictionary = await t("create_collision_from_mesh", {"path": "Box"})
	ok(r, "trimesh static body")
	var cs := node("Box/StaticBody3D/CollisionShape3D") as CollisionShape3D
	check(cs != null and cs.shape is ConcavePolygonShape3D and cs.owner == root(), "static body with trimesh shape", r.get("result"))
	await undo()
	check(node("Box/StaticBody3D") == null, "undo removes the body")
	var r2: Dictionary = await t("create_collision_from_mesh", {"path": "Box", "mode": "convex", "as": "sibling_shape"})
	ok(r2, "convex sibling shape")
	var sib := node("BoxCollision") as CollisionShape3D
	check(sib != null and sib.shape is ConvexPolygonShape3D and sib.transform.is_equal_approx((node("Box") as Node3D).transform), "sibling has the mesh transform")
	check(r2.get("result", {}).has("warning"), "warns that the parent is not a body")
	await undo()
	check(node("BoxCollision") == null, "undo removes the sibling")
	bad(await t("create_collision_from_mesh", {"path": "Spot"}), "non-mesh rejected")
	bad(await t("create_collision_from_mesh", {"path": "Box", "mode": "magic"}), "bad mode rejected")


# ---------------------------------------------------------------- look_at_point

func _test_look_at() -> void:
	print("\n-- look_at_point")
	await t("add_node", {"type": "Camera3D", "name": "Cam", "properties": {"position": [0, 5, 5]}})
	var cam := node("Cam") as Camera3D
	var old := cam.transform
	ok(await t("look_at_point", {"path": "Cam", "target": [0, 0, 0]}), "look at a point")
	check(near(-cam.global_transform.basis.z, Vector3(0, -5, -5).normalized()), "camera faces the point", -cam.global_transform.basis.z)
	check(near(cam.position, Vector3(0, 5, 5)), "position unchanged")
	await undo()
	check(cam.transform.is_equal_approx(old), "undo restores the rotation")
	ok(await t("look_at_point", {"path": "Cam", "target": "Box"}), "look at a node")
	var to_box := ((node("Box") as Node3D).global_position - cam.global_position).normalized()
	check(near(-cam.global_transform.basis.z, to_box), "camera faces the node")
	ok(await t("add_node", {"type": "Node3D", "name": "Above", "properties": {"position": [0, 10, 5]}}), "helper node")
	ok(await t("look_at_point", {"path": "Above", "target": [0, 0, 5]}), "straight down picks another up axis")
	check(near(-(node("Above") as Node3D).global_transform.basis.z, Vector3.DOWN), "faces down")
	bad(await t("look_at_point", {"path": "Cam", "target": [0, 5, 5]}), "target at own position rejected")
	bad(await t("look_at_point", {"path": "Cam", "target": "Nope"}), "missing target node rejected")


# ---------------------------------------------------------------- editor view

func _test_editor_view() -> void:
	print("\n-- focus_editor_view / set_editor_3d_view")
	var r: Dictionary = await t("set_editor_3d_view", {"view": "top"})
	ok(r, "top view")
	check(near(Vector3(r.get("result", {}).get("camera_forward", [0, 0, 0])[0], r.result.camera_forward[1], r.result.camera_forward[2]), Vector3.DOWN, 0.05), "camera looks down", r.get("result"))
	var r2: Dictionary = await t("set_editor_3d_view", {"view": "front"})
	ok(r2, "front view")
	var f: Array = r2.get("result", {}).get("camera_forward", [0, 0, 0])
	check(near(Vector3(f[0], f[1], f[2]), Vector3.FORWARD, 0.05), "camera looks along -Z", f)
	var r3: Dictionary = await t("set_editor_3d_view", {"view": "orthogonal"})
	check(r3.get("ok", false) and r3.result.get("orthogonal") == true, "orthogonal projection", r3)
	var r4: Dictionary = await t("set_editor_3d_view", {"view": "perspective"})
	check(r4.get("ok", false) and r4.result.get("orthogonal") == false, "perspective projection", r4)
	bad(await t("set_editor_3d_view", {"view": "isometric"}), "bad view rejected")

	var before: Array = r4.result.camera_position
	var fr: Dictionary = await t("focus_editor_view", {"path": "Lamp"})
	ok(fr, "focus a 3D node")
	check(EditorInterface.get_selection().get_selected_nodes() == [node("Lamp")], "node selected")
	var cp: Array = fr.get("result", {}).get("camera_position", before)
	var cf: Array = fr.get("result", {}).get("camera_forward", [0, 0, 0])
	var to_lamp := ((node("Lamp") as Node3D).global_position - Vector3(cp[0], cp[1], cp[2])).normalized()
	check(cp != before and near(Vector3(cf[0], cf[1], cf[2]), to_lamp, 0.05), "editor camera frames the node", fr.get("result"))
	await t("add_node", {"type": "Node", "name": "Plain"})
	bad(await t("focus_editor_view", {"path": "Plain"}), "plain Node cannot be framed")
	bad(await t("focus_editor_view", {"path": "Nope"}), "missing node rejected")


# ---------------------------------------------------------------- physics bodies

func _test_bodies_3d() -> void:
	print("\n-- create_physics_body (3D)")
	var r: Dictionary = await t("create_physics_body", {"type": "rigid", "name": "Ball", "shape": "sphere", "radius": 0.25, "position": [0, 3, 0], "color": "orange"})
	ok(r, "rigid sphere")
	var ball := node("Ball") as RigidBody3D
	var cs := node("Ball/CollisionShape3D") as CollisionShape3D
	check(ball != null and near(ball.position, Vector3(0, 3, 0)) and cs != null and cs.shape is SphereShape3D and near((cs.shape as SphereShape3D).radius, 0.25), "body and shape", r.get("result"))
	var vis := node("Ball/Visual") as MeshInstance3D
	check(vis != null and vis.mesh is SphereMesh and vis.owner == root() and cs.owner == root(), "placeholder mesh owned by the scene")
	await undo()
	check(node("Ball") == null, "undo removes the body")
	await redo()
	ok(await t("create_physics_body", {"type": "static", "name": "BoxBody", "fit_to": "Box"}), "static body fitted to a mesh")
	var bcs := node("BoxBody/CollisionShape3D") as CollisionShape3D
	check(bcs != null and bcs.shape is BoxShape3D and near((node("BoxBody") as Node3D).position, Vector3(1, 0.5, 0)), "body at the mesh position")
	# The box is rotated 45 degrees, so its axis-aligned bounds are wider than 2x3.
	check(bcs != null and (bcs.shape as BoxShape3D).size.x > 3.0 and near((bcs.shape as BoxShape3D).size.y, 1.0), "shape covers the mesh bounds", (bcs.shape as BoxShape3D).size if bcs else null)
	check(node("BoxBody/Visual") == null, "no placeholder when fitting")
	ok(await t("create_physics_body", {"type": "character", "name": "Player"}), "character defaults to a capsule")
	check(node("Player") is CharacterBody3D and (node("Player/CollisionShape3D") as CollisionShape3D).shape is CapsuleShape3D, "CharacterBody3D with capsule")
	ok(await t("create_physics_body", {"type": "area", "name": "Zone", "shape": "cylinder", "visual": false}), "area with cylinder, no visual")
	check(node("Zone") is Area3D and node("Zone").get_child_count() == 1, "area has only its shape")
	bad(await t("create_physics_body", {"type": "ghost"}), "bad body type rejected")
	bad(await t("create_physics_body", {"type": "static", "fit_to": "Spot"}), "fit_to without bounds rejected")
	ok(await t("save_scene"), "save 3D scene")


func _test_bodies_2d() -> void:
	print("\n-- create_physics_body (2D)")
	ok(await t("create_scene", {"path": "res://t3/level.tscn", "root_type": "Node2D", "root_name": "Level"}), "create 2D scene")
	var r: Dictionary = await t("create_physics_body", {"type": "character", "name": "Hero", "position": [10, 20]})
	ok(r, "2D character")
	var cs := node("Hero/CollisionShape2D") as CollisionShape2D
	check(node("Hero") is CharacterBody2D and cs != null and cs.shape is CapsuleShape2D and near((cs.shape as CapsuleShape2D).height, 64.0), "capsule 32x64", r.get("result"))
	check(node("Hero/Visual") is Polygon2D and (node("Hero/Visual") as Polygon2D).polygon.size() > 8, "placeholder polygon")
	await t("add_node", {"type": "Sprite2D", "name": "Crate", "properties": {"texture": "res://icon.svg", "position": [100, 50], "scale": [0.5, 0.5]}})
	var r2: Dictionary = await t("create_physics_body", {"type": "static", "name": "CrateBody", "fit_to": "Crate", "move_visual": true})
	ok(r2, "static body fitted to a sprite")
	var body := node("CrateBody") as StaticBody2D
	var bcs := node("CrateBody/CollisionShape2D") as CollisionShape2D
	check(body != null and near(body.position, Vector2(100, 50)), "body at the sprite position")
	check(bcs != null and bcs.shape is RectangleShape2D and near((bcs.shape as RectangleShape2D).size, Vector2(64, 64)) and near(bcs.position, Vector2.ZERO), "rectangle matches the scaled sprite", (bcs.shape as RectangleShape2D).size if bcs else null)
	var crate := node("CrateBody/Crate") as Sprite2D
	check(crate != null and near(crate.global_position, Vector2(100, 50)) and crate.owner == root(), "sprite moved under the body in place")
	await undo()
	check(node("CrateBody") == null and node("Crate") != null and near((node("Crate") as Node2D).position, Vector2(100, 50)), "undo puts the sprite back")
	await redo()
	check(node("CrateBody/Crate") != null, "redo moves it again")
	bad(await t("create_physics_body", {"type": "rigid", "shape": "cylinder"}), "cylinder in 2D rejected")
	bad(await t("create_physics_body", {"type": "rigid", "dimension": "3d", "fit_to": "Hero/Visual"}), "2D fit_to for a 3D body rejected")


# ---------------------------------------------------------------- joints

func _test_joints() -> void:
	print("\n-- add_joint")
	await t("create_physics_body", {"type": "rigid", "name": "A", "position": [0, 0]})
	await t("create_physics_body", {"type": "rigid", "name": "B", "position": [100, 0]})
	await t("add_node", {"type": "Node2D", "name": "Joints"})
	var r: Dictionary = await t("add_joint", {"type": "pin", "node_a": "A", "node_b": "B", "parent": "Joints"})
	ok(r, "2D pin joint")
	var pin := node("Joints/PinJoint2D") as PinJoint2D
	check(pin != null and pin.get_node_or_null(pin.node_a) == node("A") and pin.get_node_or_null(pin.node_b) == node("B"), "node_a/node_b resolve from the joint", r.get("result"))
	check(pin != null and near(pin.global_position, Vector2(50, 0)), "joint midway")
	await undo()
	check(node("Joints/PinJoint2D") == null, "undo removes the joint")
	ok(await t("add_joint", {"type": "damped_spring", "node_a": "A", "node_b": "B", "properties": {"stiffness": 40, "length": 80}}), "damped spring with properties")
	var spring := node("DampedSpringJoint2D") as DampedSpringJoint2D
	check(spring != null and near(spring.stiffness, 40.0) and near(spring.length, 80.0) and spring.get_node_or_null(spring.node_b) == node("B"), "spring configured")
	bad(await t("add_joint", {"type": "hinge", "node_a": "A", "node_b": "B"}), "3D joint type in 2D rejected")
	bad(await t("add_joint", {"type": "pin", "node_a": "A", "node_b": "Joints"}), "non-body rejected")
	ok(await t("save_scene"), "save 2D scene")
	ok(await t("open_scene", {"path": "res://t3/world.tscn"}), "back to the 3D scene")
	var r3: Dictionary = await t("add_joint", {"type": "hinge", "node_a": "Ball", "node_b": "BoxBody", "position": [0, 2, 0]})
	ok(r3, "3D hinge joint")
	var hinge := node("HingeJoint3D") as HingeJoint3D
	check(hinge != null and hinge.get_node_or_null(hinge.node_a) == node("Ball") and hinge.get_node_or_null(hinge.node_b) == node("BoxBody") and near(hinge.global_position, Vector3(0, 2, 0)), "hinge wired and placed", r3.get("result"))
	ok(await t("add_joint", {"type": "generic_6dof", "node_a": "Ball"}), "joint to the world")


# ---------------------------------------------------------------- physics material

func _test_physics_material() -> void:
	print("\n-- set_physics_material")
	var r: Dictionary = await t("set_physics_material", {"path": "BoxBody", "friction": 0.2, "bounce": 0.6, "rough": true})
	ok(r, "set physics material")
	var pm := (node("BoxBody") as StaticBody3D).physics_material_override
	check(pm != null and near(pm.friction, 0.2) and near(pm.bounce, 0.6) and pm.rough, "values set", r.get("result"))
	ok(await t("set_physics_material", {"path": "BoxBody", "bounce": 0.9}), "change it again")
	var pm2 := (node("BoxBody") as StaticBody3D).physics_material_override
	check(pm2 != pm and near(pm2.bounce, 0.9) and near(pm2.friction, 0.2) and near(pm.bounce, 0.6), "edited copy keeps other values")
	await undo()
	check((node("BoxBody") as StaticBody3D).physics_material_override == pm, "undo restores the previous material")
	await undo()
	check((node("BoxBody") as StaticBody3D).physics_material_override == null, "undo again clears it")
	ok(await t("set_physics_material", {"path": "Ball", "bounce": 1.0, "save_path": PHYS_PATH}), "save to .tres")
	check(FileAccess.file_exists(PHYS_PATH) and (node("Ball") as RigidBody3D).physics_material_override.resource_path == PHYS_PATH, "material file used")
	await undo()
	check(not FileAccess.file_exists(PHYS_PATH), "undo deletes the file")
	bad(await t("set_physics_material", {"path": "Player", "friction": 0.5}), "CharacterBody rejected")
	bad(await t("set_physics_material", {"path": "BoxBody", "bounce": 2}), "out-of-range bounce rejected")
	bad(await t("set_physics_material", {"path": "BoxBody"}), "nothing to change rejected")


# ---------------------------------------------------------------- fit_collision_shape

func _test_fit_shape() -> void:
	print("\n-- fit_collision_shape")
	await t("create_physics_body", {"type": "static", "name": "Crate3D", "shape": "box", "size": [0.2, 0.2, 0.2], "visual": false})
	await t("add_mesh", {"shape": "box", "parent": "Crate3D", "name": "Mesh", "size": [2, 4, 2], "position": [0, 2, 0]})
	var cs := node("Crate3D/CollisionShape3D") as CollisionShape3D
	var old_shape := cs.shape
	var r: Dictionary = await t("fit_collision_shape", {"path": "Crate3D/CollisionShape3D"})
	ok(r, "fit to the sibling mesh")
	check(cs.shape is BoxShape3D and near((cs.shape as BoxShape3D).size, Vector3(2, 4, 2)) and near(cs.position, Vector3(0, 2, 0)), "box resized and centered", r.get("result"))
	ok(await t("fit_collision_shape", {"path": "Crate3D/CollisionShape3D", "to": "Crate3D/Mesh", "shape": "capsule"}), "fit as capsule")
	check(cs.shape is CapsuleShape3D and near((cs.shape as CapsuleShape3D).radius, 1.0) and near((cs.shape as CapsuleShape3D).height, 4.0), "capsule sized")
	await undo()
	await undo()
	check(cs.shape == old_shape and near(cs.position, Vector3.ZERO), "undo restores the original shape")
	bad(await t("fit_collision_shape", {"path": "Crate3D/Mesh"}), "non-shape node rejected")
	bad(await t("fit_collision_shape", {"path": "Ball/CollisionShape3D", "to": "Lamp"}), "visual without bounds rejected")
	ok(await t("save_scene"), "save 3D scene again")
	ok(await t("open_scene", {"path": "res://t3/level.tscn"}), "back to the 2D scene")
	await t("add_node", {"type": "Sprite2D", "name": "Pic", "parent": "Hero", "properties": {"texture": "res://icon.svg", "position": [0, -10]}})
	var r2: Dictionary = await t("fit_collision_shape", {"path": "Hero/CollisionShape2D", "to": "Hero/Pic", "shape": "circle"})
	ok(r2, "fit 2D shape to a sprite")
	var cs2 := node("Hero/CollisionShape2D") as CollisionShape2D
	check(cs2.shape is CircleShape2D and near((cs2.shape as CircleShape2D).radius, 64.0) and near(cs2.position, Vector2(0, -10)), "circle fits the sprite", r2.get("result"))
	var fr: Dictionary = await t("focus_editor_view", {"path": "Hero/Pic"})
	ok(fr, "focus a 2D node")
	check(fr.get("result", {}).get("screen") == "2D", "switched to 2D", fr.get("result"))
