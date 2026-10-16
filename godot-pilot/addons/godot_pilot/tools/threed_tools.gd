@tool
extends "tool_group.gd"
## 3D scene building: primitive meshes, StandardMaterial3D materials, lights, the
## WorldEnvironment, CSG shapes, collision from meshes, aiming nodes, and moving the editor's
## 3D/2D view. Scene changes are one undo step each; editor view changes are not undoable.

const SHAPES := ["box", "sphere", "capsule", "cylinder", "plane", "prism", "torus", "quad"]
const CSG_TYPES := {
	"box": "CSGBox3D", "sphere": "CSGSphere3D", "cylinder": "CSGCylinder3D",
	"torus": "CSGTorus3D", "polygon": "CSGPolygon3D", "combiner": "CSGCombiner3D",
}
const CSG_OPERATIONS := {"union": 0, "intersection": 1, "subtraction": 2}
const LIGHT_TYPES := {"directional": "DirectionalLight3D", "omni": "OmniLight3D", "spot": "SpotLight3D"}
const TONEMAPS := ["linear", "reinhard", "filmic", "aces", "agx"]
## Item ids of the 3D viewport's View menu and the 2D editor's View menu. They are the same in
## Godot 4.3 through 4.7; _find_menu checks every id is present before using them.
const VIEW_IDS := {"top": 0, "bottom": 1, "left": 2, "right": 3, "front": 4, "back": 5, "perspective": 10, "orthogonal": 12}
const VIEW_FOCUS_SELECTION := 7
const VIEW_2D_FRAME_SELECTION := 36
const VIEW_2D_CENTER_SELECTION := 35


func get_tools() -> Array:
	var xform := {
		"position": s_arr("Position [x, y, z] relative to the parent (default [0, 0, 0]).", {"type": "number"}),
		"rotation_degrees": s_arr("Rotation [x, y, z] in degrees.", {"type": "number"}),
	}
	var mesh_props := {
		"parent": s_str("Parent node path (default: scene root)."),
		"name": s_str("Node name (default: from the shape, e.g. \"Box\")."),
		"shape": s_enum("Primitive mesh shape.", SHAPES),
		"size": s_arr("box/prism: [x, y, z]; plane/quad: [width, depth|height]. Defaults 1 (plane 2).", {"type": "number"}),
		"radius": s_num("sphere/capsule/cylinder radius (default 0.5)."),
		"height": s_num("sphere/capsule/cylinder height (default: sphere 2*radius, others 2)."),
		"inner_radius": s_num("torus inner radius (default 0.5)."),
		"outer_radius": s_num("torus outer radius (default 1)."),
		"color": s_any("Albedo color for a new StandardMaterial3D: \"#rrggbb\", a name or [r, g, b(, a)]."),
		"material": s_str("Or: res:// path of an existing Material to use."),
	}
	mesh_props.merge(xform.duplicate(true))
	var light_props := {
		"type": s_enum("Light type.", LIGHT_TYPES.keys()),
		"parent": s_str("Parent node path (default: scene root)."),
		"name": s_str("Node name (default: the class name)."),
		"color": s_any("Light color (default white)."),
		"energy": s_num("light_energy (default 1)."),
		"range": s_num("omni/spot range in meters."),
		"angle": s_num("spot cone angle in degrees."),
		"shadows": s_bool("Cast shadows (default: true for directional, false otherwise)."),
		"look_at": s_arr("Aim the light at this point [x, y, z] (global). Overrides rotation_degrees.", {"type": "number"}),
	}
	light_props.merge(xform.duplicate(true))
	var csg_props := {
		"type": s_enum("CSG node type.", CSG_TYPES.keys()),
		"operation": s_enum("How it combines with its CSG parent/siblings (default union).", CSG_OPERATIONS.keys()),
		"parent": s_str("Parent node path (default: scene root). Put shapes under a CSG node to combine them."),
		"name": s_str("Node name (default: the class name)."),
		"size": s_arr("box: [x, y, z] (default [1, 1, 1]).", {"type": "number"}),
		"radius": s_num("sphere/cylinder radius (default 0.5)."),
		"height": s_num("cylinder height (default 2)."),
		"inner_radius": s_num("torus inner radius (default 0.5)."),
		"outer_radius": s_num("torus outer radius (default 1)."),
		"polygon": s_arr("polygon: outline points [[x, y], ...] (default a unit square).", {}),
		"depth": s_num("polygon extrusion depth (default 1)."),
		"use_collision": s_bool("Generate collision for the CSG (default false)."),
		"color": s_any("Albedo color for a new StandardMaterial3D (not for combiner)."),
	}
	csg_props.merge(xform.duplicate(true))
	return [
		_tool("add_mesh", ToolBase.KIND_WRITE,
			"Add a MeshInstance3D with a primitive mesh (box, sphere, capsule, cylinder, plane, prism, torus, quad), optionally colored with a new StandardMaterial3D or an existing material.",
			mesh_props, ["shape"], _add_mesh),
		_tool("set_material_3d", ToolBase.KIND_WRITE,
			"Create or change the StandardMaterial3D of a MeshInstance3D, CSG shape or other GeometryInstance3D (a surface override, or material_override). Embedded materials are replaced by an edited copy; a material saved in its own .tres is edited and re-saved.",
			{
				"path": s_str("Node path."),
				"surface": s_any("Surface index (default 0), or \"override\" for material_override."),
				"albedo_color": s_any("Albedo color; alpha below 1 turns on alpha transparency."),
				"albedo_texture": s_str("res:// path of a texture (\"\" to clear)."),
				"metallic": s_num("0..1."),
				"roughness": s_num("0..1."),
				"emission": s_any("Emission color (turns emission on; null turns it off)."),
				"emission_energy": s_num("Emission energy multiplier."),
				"transparency": s_any("true/false, or disabled/alpha/alpha_scissor/alpha_hash/depth_prepass."),
				"unshaded": s_bool("Unshaded (no lighting)."),
				"save_path": s_str("Also save the material as this .tres and use the saved file."),
				"replace": s_bool("Replace a non-StandardMaterial3D (e.g. a ShaderMaterial) instead of failing."),
			},
			["path"], _set_material_3d),
		_tool("add_light_3d", ToolBase.KIND_WRITE,
			"Add a DirectionalLight3D, OmniLight3D or SpotLight3D with color, energy, range, cone angle and shadows, placed and aimed.",
			light_props, ["type"], _add_light_3d),
		_tool("setup_environment", ToolBase.KIND_WRITE,
			"Create or update the edited scene's WorldEnvironment: sky (procedural/color/none), sky colors, background, ambient light, fog, glow, SSAO and tonemap, plus a sun DirectionalLight3D when the scene has none. A new environment defaults to a procedural sky, filmic tonemap and glow.",
			{
				"sky": s_enum("Background: procedural sky, flat color or none (clear color).", ["procedural", "color", "none"]),
				"sky_colors": s_obj("Procedural sky colors: {top, horizon, ground_bottom, ground_horizon}."),
				"background_color": s_any("Background color (implies sky=color unless sky is given)."),
				"ambient_color": s_any("Ambient light color (sets the ambient source to color)."),
				"ambient_energy": s_num("Ambient light energy."),
				"fog": s_bool("Enable or disable fog."),
				"fog_color": s_any("Fog light color."),
				"fog_density": s_num("Fog density (e.g. 0.01)."),
				"glow": s_bool("Enable or disable glow."),
				"glow_intensity": s_num("Glow intensity."),
				"ssao": s_bool("Enable or disable screen-space ambient occlusion."),
				"tonemap": s_enum("Tonemapper (agx needs Godot 4.4+).", TONEMAPS),
				"add_sun": s_bool("Add a DirectionalLight3D sun with shadows if the scene has none (default true)."),
				"save_path": s_str("Save the Environment as this .tres."),
			},
			[], _setup_environment),
		_tool("add_csg_shape", ToolBase.KIND_WRITE,
			"Add a CSG node (box, sphere, cylinder, torus, polygon or combiner) for blocking out levels; nest shapes and set operation union/subtraction/intersection to combine them.",
			csg_props, ["type"], _add_csg_shape),
		_tool("create_collision_from_mesh", ToolBase.KIND_WRITE,
			"Generate collision for a MeshInstance3D like the editor's Mesh > Create Collision: a trimesh (exact, static only), convex or simplified convex shape, as a child StaticBody3D or as a sibling CollisionShape3D.",
			{
				"path": s_str("MeshInstance3D path."),
				"mode": s_enum("Shape kind (default trimesh).", ["trimesh", "convex", "simplified_convex"]),
				"as": s_enum("static_body (default): child StaticBody3D with the shape; sibling_shape: CollisionShape3D next to the mesh (for a mesh already under a physics body).", ["static_body", "sibling_shape"]),
			},
			["path"], _create_collision_from_mesh),
		_tool("look_at_point", ToolBase.KIND_WRITE,
			"Rotate a Node3D (camera, light, model...) so its -Z axis faces a target point or node; a Node2D is rotated so +X faces the target.",
			{
				"path": s_str("Node to rotate."),
				"target": s_any("Global point [x, y, z] ([x, y] for 2D) or a node path."),
				"up": s_arr("Up vector (default [0, 1, 0]).", {"type": "number"}),
			},
			["path", "target"], _look_at_point),
		_tool("focus_editor_view", ToolBase.KIND_WRITE,
			"Select a node and frame it in the editor's 3D viewport (Node3D) or 2D canvas (CanvasItem), switching to that main screen. Changes the selection and view only; not undoable.",
			{
				"path": s_str("Node to frame."),
				"viewport": s_int("3D viewport index 0-3 (default 0)."),
			},
			["path"], _focus_editor_view),
		_tool("set_editor_3d_view", ToolBase.KIND_WRITE,
			"Switch the editor's 3D viewport to a preset view (top, bottom, left, right, front, back) or to perspective/orthogonal projection. Changes the view only; not undoable.",
			{
				"view": s_enum("View preset or projection.", VIEW_IDS.keys()),
				"viewport": s_int("3D viewport index 0-3 (default 0)."),
			},
			["view"], _set_editor_3d_view),
	]


# ---------------------------------------------------------------- shared helpers

## Parses a JSON value as Vector3 (or returns `fallback` for null). Returns an error String on failure.
static func vec3(v: Variant, fallback: Vector3) -> Variant:
	if v == null:
		return fallback
	var r := JsonConvert.from_json_like(v, Vector3())
	return r.value if r.ok else "expected [x, y, z], got %s" % str(v)


static func vec2(v: Variant, fallback: Vector2) -> Variant:
	if v == null:
		return fallback
	var r := JsonConvert.from_json_like(v, Vector2())
	return r.value if r.ok else "expected [x, y], got %s" % str(v)


## Parses a color. Returns a Color or an error String.
static func color(v: Variant) -> Variant:
	var r := JsonConvert.from_json_like(v, Color())
	return r.value if r.ok else str(r.error)


## The parent node named by args.parent (default the scene root), or a failure Dictionary.
static func parent_from(args: Dictionary) -> Variant:
	if scene_root() == null:
		return no_scene_error()
	var p := str(args.get("parent", "."))
	var parent := find_node(p)
	if parent == null:
		return node_not_found(p)
	return parent


## Applies args.position / args.rotation_degrees to a new Node3D. Returns "" or an error.
static func apply_xform3d(node: Node3D, args: Dictionary) -> String:
	var pos: Variant = vec3(args.get("position"), node.position)
	if typeof(pos) == TYPE_STRING:
		return "position: " + pos
	var rot: Variant = vec3(args.get("rotation_degrees"), node.rotation_degrees)
	if typeof(rot) == TYPE_STRING:
		return "rotation_degrees: " + rot
	node.position = pos
	node.rotation_degrees = rot
	return ""


## Adds the operations that put `node` (and its new children) under `parent` to the open action.
static func add_node_ops(ur: EditorUndoRedoManager, parent: Node, node: Node) -> void:
	var root := scene_root()
	ur.add_do_method(parent, "add_child", node, true)
	for n in owned_subtree(node, root, true):
		ur.add_do_method(n, "set_owner", root)
	ur.add_do_reference(node)
	ur.add_undo_method(parent, "remove_child", node)


static func new_node(cls: String, node_name: String) -> Node:
	var n: Node = ClassDB.instantiate(cls)
	n.name = node_name if node_name != "" else cls
	return n


## True when `res` lives in its own writable resource file (not embedded in a scene).
static func is_file_resource(res: Resource) -> bool:
	if res == null or res.resource_path == "" or res.resource_path.contains("::"):
		return false
	return check_path(res.resource_path, true) == ""


## Adds to the open action (and applies now) an edit of the resource held in obj[prop].
## A resource saved in its own file is changed in place and re-saved (undo restores the file
## and the values); otherwise an edited copy of `current` (or `fresh` when current is null)
## replaces it, so undo can put the untouched old resource back. With save_path the copy is
## saved to that file. Returns {"resource", "saved_to", "in_place"} or {"error"}.
static func edit_resource(group: Object, ur: EditorUndoRedoManager, obj: Object, prop: String, current: Resource, fresh: Resource, changes: Dictionary, save_path: String) -> Dictionary:
	var perr := check_save_path(save_path)
	if perr != "":
		return {"error": perr}
	if is_file_resource(current) and (save_path == "" or save_path == current.resource_path):
		var path := current.resource_path
		var before := snapshot([path])
		var old := {}
		for k: String in changes:
			old[k] = current.get(k)
			current.set(k, changes[k])
		var serr := ResourceSaver.save(current, path)
		if serr != OK:
			for k: String in old:
				current.set(k, old[k])
			return {"error": "Saving %s failed: %s" % [path, error_string(serr)]}
		refresh_file(path)
		var after := snapshot([path])
		for k: String in changes:
			ur.add_do_property(current, k, changes[k])
			ur.add_undo_property(current, k, old[k])
		ur.add_do_method(group, "_restore_files", after)
		ur.add_undo_method(group, "_restore_files", before)
		return {"resource": current, "saved_to": path, "in_place": true}
	var res: Resource = current.duplicate() if current != null else fresh
	for k: String in changes:
		res.set(k, changes[k])
	if save_path != "":
		var before2 := snapshot([save_path])
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(save_path.get_base_dir()))
		var serr2 := ResourceSaver.save(res, save_path)
		if serr2 != OK:
			return {"error": "Saving %s failed: %s" % [save_path, error_string(serr2)]}
		res.take_over_path(save_path)
		refresh_file(save_path)
		ur.add_do_method(group, "_restore_files", snapshot([save_path]))
		ur.add_undo_method(group, "_restore_files", before2)
	ur.add_do_property(obj, prop, res)
	ur.add_undo_property(obj, prop, obj.get(prop))
	return {"resource": res, "saved_to": save_path, "in_place": false}


## "" when `save_path` is empty or a writable .tres/.res path; otherwise the problem.
static func check_save_path(save_path: String) -> String:
	if save_path == "":
		return ""
	var err := check_path(save_path, true)
	if err != "":
		return err
	if not save_path.get_extension() in ["tres", "res"]:
		return "save_path must end with .tres or .res"
	return ""


## A transform at `local_pos` (in the parent's space) whose -Z faces the global point `target`.
static func look_transform(parent: Node, local_pos: Vector3, target: Vector3, up: Vector3) -> Variant:
	var pg := Transform3D.IDENTITY
	if parent is Node3D and (parent as Node3D).is_inside_tree():
		pg = (parent as Node3D).global_transform
	var gpos := pg * local_pos
	var dir := target - gpos
	if dir.length() < 0.0001:
		return "The target is at the node's position"
	var b := Basis.looking_at(dir, safe_up(dir, up))
	return pg.affine_inverse() * Transform3D(b, gpos)


## `up`, or another axis when `dir` is (nearly) parallel to it.
static func safe_up(dir: Vector3, up: Vector3) -> Vector3:
	if up.length() < 0.0001:
		up = Vector3.UP
	if absf(dir.normalized().dot(up.normalized())) > 0.999:
		return Vector3.FORWARD if absf(dir.normalized().dot(Vector3.FORWARD)) < 0.999 else Vector3.RIGHT
	return up


static func color_material(c: Color) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = c
	if c.a < 1.0:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	return mat


# ---------------------------------------------------------------- add_mesh

func _add_mesh(args: Dictionary) -> Dictionary:
	var parent: Variant = parent_from(args)
	if typeof(parent) == TYPE_DICTIONARY:
		return parent
	var shape := str(args.get("shape", ""))
	if not shape in SHAPES:
		return fail("shape must be one of %s" % ", ".join(SHAPES))
	var mesh: Variant = _primitive_mesh(shape, args)
	if typeof(mesh) == TYPE_STRING:
		return fail(mesh)
	var mat: Material = null
	if str(args.get("material", "")) != "":
		var mpath := str(args.material)
		var perr := check_path(mpath)
		if perr != "":
			return fail(perr)
		if not ResourceLoader.exists(mpath):
			return fail("Material not found: " + mpath)
		mat = load(mpath) as Material
		if mat == null:
			return fail("%s is not a Material" % mpath)
	elif args.get("color") != null:
		var c: Variant = color(args.color)
		if typeof(c) == TYPE_STRING:
			return fail("color: " + c)
		mat = color_material(c)
	var mi := new_node("MeshInstance3D", str(args.get("name", shape.capitalize()))) as MeshInstance3D
	mi.mesh = mesh
	var xerr := apply_xform3d(mi, args)
	if xerr != "":
		mi.free()
		return fail(xerr)
	if mat != null:
		mi.set_surface_override_material(0, mat)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add mesh", UndoRedo.MERGE_DISABLE, scene_root())
	add_node_ops(ur, parent, mi)
	ur.commit_action()
	return ok({"path": node_path(mi), "mesh": (mesh as Mesh).get_class(), "material": mat.get_class() if mat else null})


static func _positive(args: Dictionary, key: String, fallback: float) -> Variant:
	var v := float(args.get(key, fallback))
	if v <= 0.0:
		return "%s must be greater than 0" % key
	return v


## Builds the PrimitiveMesh for add_mesh, or returns an error String.
static func _primitive_mesh(shape: String, args: Dictionary) -> Variant:
	var r: Variant = _positive(args, "radius", 0.5)
	if typeof(r) == TYPE_STRING:
		return r
	var h: Variant = _positive(args, "height", float(r) * 2.0 if shape == "sphere" else 2.0)
	if typeof(h) == TYPE_STRING:
		return h
	match shape:
		"box", "prism":
			var size: Variant = vec3(args.get("size"), Vector3.ONE)
			if typeof(size) == TYPE_STRING:
				return "size: " + size
			var m: PrimitiveMesh = BoxMesh.new() if shape == "box" else PrismMesh.new()
			m.set("size", size)
			return m
		"plane", "quad":
			var size2: Variant = vec2(args.get("size"), Vector2(2, 2) if shape == "plane" else Vector2.ONE)
			if typeof(size2) == TYPE_STRING:
				return "size: " + size2
			var m2: PrimitiveMesh = PlaneMesh.new() if shape == "plane" else QuadMesh.new()
			m2.set("size", size2)
			return m2
		"sphere":
			var s := SphereMesh.new()
			s.radius = r
			s.height = h
			return s
		"capsule":
			var c := CapsuleMesh.new()
			c.radius = r
			c.height = maxf(h, float(r) * 2.0)
			return c
		"cylinder":
			var cy := CylinderMesh.new()
			cy.top_radius = r
			cy.bottom_radius = r
			cy.height = h
			return cy
		"torus":
			var t := TorusMesh.new()
			t.inner_radius = float(args.get("inner_radius", 0.5))
			t.outer_radius = float(args.get("outer_radius", 1.0))
			if t.inner_radius <= 0.0 or t.outer_radius <= t.inner_radius:
				return "torus needs 0 < inner_radius < outer_radius"
			return t
	return "Unknown shape " + shape


# ---------------------------------------------------------------- set_material_3d

const TRANSPARENCY_MODES := {
	"disabled": BaseMaterial3D.TRANSPARENCY_DISABLED, "alpha": BaseMaterial3D.TRANSPARENCY_ALPHA,
	"alpha_scissor": BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR, "alpha_hash": BaseMaterial3D.TRANSPARENCY_ALPHA_HASH,
	"depth_prepass": BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS,
}


func _set_material_3d(args: Dictionary) -> Dictionary:
	if scene_root() == null:
		return no_scene_error()
	var node := find_node(str(args.path))
	if node == null:
		return node_not_found(str(args.path))
	if not node is GeometryInstance3D:
		return fail("%s is a %s; materials go on a MeshInstance3D, CSG shape or other GeometryInstance3D" % [node.name, node.get_class()])
	# Which property holds the material.
	var prop := "material_override"
	var surface: Variant = args.get("surface", 0)
	if str(surface) != "override":
		if not (typeof(surface) in [TYPE_INT, TYPE_FLOAT] or str(surface).is_valid_int()):
			return fail("surface must be an index or \"override\"")
		var idx := int(surface)
		if node is MeshInstance3D:
			var mi := node as MeshInstance3D
			if mi.mesh == null:
				return fail("%s has no mesh; use surface=\"override\" or add a mesh first" % node.name)
			if idx < 0 or idx >= mi.get_surface_override_material_count():
				return fail("%s has %d surfaces" % [node.name, mi.get_surface_override_material_count()])
			prop = "surface_material_override/%d" % idx
		elif "material" in node:
			prop = "material"
	var current: Variant = node.get(prop)
	var base: Resource = null
	if current is BaseMaterial3D:
		base = current
	elif current != null and not args.get("replace", false):
		return fail("%s.%s is a %s; pass replace=true to swap it for a StandardMaterial3D" % [node.name, prop, (current as Object).get_class()])
	elif current == null and node is MeshInstance3D and prop.begins_with("surface_material_override/"):
		# Start from the mesh's own surface material so its look is kept.
		var own: Material = (node as MeshInstance3D).mesh.surface_get_material(int(surface))
		if own is BaseMaterial3D:
			base = own.duplicate()
	var changes: Variant = _material_changes(args, base)
	if typeof(changes) == TYPE_STRING:
		return fail(changes)
	var save_path := str(args.get("save_path", ""))
	var serr := check_save_path(save_path)
	if serr != "":
		return fail(serr)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Set material", UndoRedo.MERGE_DISABLE, scene_root())
	var fresh: Resource = base if base != null and base != current else StandardMaterial3D.new()
	var r := edit_resource(self, ur, node, prop, current if current is BaseMaterial3D else null, fresh, changes, save_path)
	ur.commit_action(not r.has("error"))
	if r.has("error"):
		return fail(r.error)
	var mat: BaseMaterial3D = r.resource
	return ok({
		"path": node_path(node), "property": prop, "saved_to": r.saved_to, "edited_file_in_place": r.in_place,
		"albedo_color": mat.albedo_color.to_html(), "metallic": mat.metallic, "roughness": mat.roughness,
		"emission_enabled": mat.emission_enabled, "transparency": mat.transparency,
	})


## Material property changes from the arguments, or an error String.
static func _material_changes(args: Dictionary, base: Resource) -> Variant:
	var ch := {}
	if args.has("albedo_color"):
		var c: Variant = color(args.albedo_color)
		if typeof(c) == TYPE_STRING:
			return "albedo_color: " + c
		ch["albedo_color"] = c
		if (c as Color).a < 1.0 and not args.has("transparency"):
			ch["transparency"] = BaseMaterial3D.TRANSPARENCY_ALPHA
	if args.has("albedo_texture"):
		var tpath := str(args.albedo_texture) if args.albedo_texture != null else ""
		if tpath == "":
			ch["albedo_texture"] = null
		else:
			var perr := check_path(tpath)
			if perr != "":
				return perr
			if not ResourceLoader.exists(tpath):
				return "Texture not found: " + tpath
			var tex := load(tpath) as Texture2D
			if tex == null:
				return "%s is not a Texture2D" % tpath
			ch["albedo_texture"] = tex
	for key in ["metallic", "roughness"]:
		if args.has(key):
			ch[key] = clampf(float(args[key]), 0.0, 1.0)
	if args.has("emission"):
		if args.emission == null or args.emission is bool and not args.emission:
			ch["emission_enabled"] = false
		else:
			var e: Variant = color(args.emission)
			if typeof(e) == TYPE_STRING:
				return "emission: " + e
			ch["emission_enabled"] = true
			ch["emission"] = e
	if args.has("emission_energy"):
		ch["emission_energy_multiplier"] = float(args.emission_energy)
		if not args.has("emission"):
			ch["emission_enabled"] = true
	if args.has("transparency"):
		var t: Variant = args.transparency
		if typeof(t) == TYPE_BOOL:
			ch["transparency"] = BaseMaterial3D.TRANSPARENCY_ALPHA if t else BaseMaterial3D.TRANSPARENCY_DISABLED
		elif TRANSPARENCY_MODES.has(str(t)):
			ch["transparency"] = TRANSPARENCY_MODES[str(t)]
		else:
			return "transparency must be true/false or one of %s" % ", ".join(TRANSPARENCY_MODES.keys())
	if args.has("unshaded"):
		ch["shading_mode"] = BaseMaterial3D.SHADING_MODE_UNSHADED if args.unshaded else BaseMaterial3D.SHADING_MODE_PER_PIXEL
	if ch.is_empty() and base != null and args.get("save_path", "") == "":
		return "Nothing to change; pass albedo_color, metallic, roughness, emission, transparency, unshaded, albedo_texture or save_path"
	return ch


# ---------------------------------------------------------------- add_light_3d

func _add_light_3d(args: Dictionary) -> Dictionary:
	var parent: Variant = parent_from(args)
	if typeof(parent) == TYPE_DICTIONARY:
		return parent
	var type := str(args.get("type", ""))
	if not LIGHT_TYPES.has(type):
		return fail("type must be directional, omni or spot")
	var light := new_node(LIGHT_TYPES[type], str(args.get("name", ""))) as Light3D
	var err := _configure_light(light, type, args, parent)
	if err != "":
		light.free()
		return fail(err)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add light", UndoRedo.MERGE_DISABLE, scene_root())
	add_node_ops(ur, parent, light)
	ur.commit_action()
	return ok({"path": node_path(light), "type": light.get_class(), "position": JsonConvert.to_json(light.position), "rotation_degrees": JsonConvert.to_json(light.rotation_degrees)})


func _configure_light(light: Light3D, type: String, args: Dictionary, parent: Node) -> String:
	if type == "directional" and args.get("rotation_degrees") == null and args.get("look_at") == null:
		light.rotation_degrees = Vector3(-50, -30, 0)
	var xerr := apply_xform3d(light, args)
	if xerr != "":
		return xerr
	if args.get("color") != null:
		var c: Variant = color(args.color)
		if typeof(c) == TYPE_STRING:
			return "color: " + c
		light.light_color = c
	if args.has("energy"):
		light.light_energy = float(args.energy)
	light.shadow_enabled = bool(args.get("shadows", type == "directional"))
	if args.has("range"):
		if type == "directional":
			return "range only applies to omni and spot lights"
		light.set("omni_range" if type == "omni" else "spot_range", float(args.range))
	if args.has("angle"):
		if type != "spot":
			return "angle only applies to spot lights"
		(light as SpotLight3D).spot_angle = clampf(float(args.angle), 0.1, 180.0)
	if args.get("look_at") != null:
		var target: Variant = vec3(args.look_at, Vector3.ZERO)
		if typeof(target) == TYPE_STRING:
			return "look_at: " + target
		var t: Variant = look_transform(parent, light.position, target, Vector3.UP)
		if typeof(t) == TYPE_STRING:
			return t
		light.transform = t
	return ""


# ---------------------------------------------------------------- setup_environment

func _setup_environment(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var we: WorldEnvironment = null
	for n in owned_subtree(root, root):
		if n is WorldEnvironment:
			we = n
			break
	var created := we == null
	var current: Environment = we.environment if we != null else null
	var is_new_env := current == null
	var ch: Variant = _environment_changes(args, current, is_new_env)
	if typeof(ch) == TYPE_STRING:
		return fail(ch)
	var save_path := str(args.get("save_path", ""))
	var serr := check_save_path(save_path)
	if serr != "":
		return fail(serr)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Setup environment", UndoRedo.MERGE_DISABLE, root)
	if created:
		we = new_node("WorldEnvironment", "WorldEnvironment") as WorldEnvironment
		add_node_ops(ur, root, we)
	var r := edit_resource(self, ur, we, "environment", current, Environment.new(), ch, save_path)
	if r.has("error"):
		ur.commit_action(false)  # only a rare save failure gets here
		return fail(r.error)
	var sun: DirectionalLight3D = null
	if args.get("add_sun", true):
		var has_sun := false
		for n in owned_subtree(root, root):
			if n is DirectionalLight3D:
				has_sun = true
				break
		if not has_sun:
			sun = new_node("DirectionalLight3D", "Sun") as DirectionalLight3D
			sun.rotation_degrees = Vector3(-60, 150, 0)
			sun.shadow_enabled = true
			add_node_ops(ur, root, sun)
	ur.commit_action()
	var env: Environment = r.resource
	return ok({
		"world_environment": node_path(we), "created": created, "sun": node_path(sun) if sun else null,
		"saved_to": r.saved_to, "background_mode": env.background_mode, "tonemap_mode": env.tonemap_mode,
		"glow": env.glow_enabled, "fog": env.fog_enabled, "ssao": env.ssao_enabled,
	})


## Environment property changes, or an error String.
static func _environment_changes(args: Dictionary, current: Environment, is_new: bool) -> Variant:
	var ch := {}
	var sky := str(args.get("sky", "procedural" if is_new else ""))
	if args.has("background_color"):
		var bc: Variant = color(args.background_color)
		if typeof(bc) == TYPE_STRING:
			return "background_color: " + bc
		ch["background_color"] = bc
		if not args.has("sky"):
			sky = "color"
	var sky_colors: Dictionary = args.get("sky_colors", {}) if typeof(args.get("sky_colors")) == TYPE_DICTIONARY else {}
	if not sky_colors.is_empty() and sky == "":
		sky = "procedural"
	match sky:
		"procedural":
			var mat := ProceduralSkyMaterial.new()
			if current != null and current.sky != null and current.sky.sky_material is ProceduralSkyMaterial:
				mat = current.sky.sky_material.duplicate()
			var keys := {"top": "sky_top_color", "horizon": "sky_horizon_color", "ground_bottom": "ground_bottom_color", "ground_horizon": "ground_horizon_color"}
			for k: String in sky_colors:
				if not keys.has(k):
					return "sky_colors keys are top, horizon, ground_bottom, ground_horizon"
				var c: Variant = color(sky_colors[k])
				if typeof(c) == TYPE_STRING:
					return "sky_colors.%s: %s" % [k, c]
				mat.set(keys[k], c)
			var new_sky := Sky.new()
			new_sky.sky_material = mat
			ch["sky"] = new_sky
			ch["background_mode"] = Environment.BG_SKY
		"color":
			ch["background_mode"] = Environment.BG_COLOR
		"none":
			ch["background_mode"] = Environment.BG_CLEAR_COLOR
		"":
			pass
		_:
			return "sky must be procedural, color or none"
	if args.has("ambient_color"):
		var ac: Variant = color(args.ambient_color)
		if typeof(ac) == TYPE_STRING:
			return "ambient_color: " + ac
		ch["ambient_light_source"] = Environment.AMBIENT_SOURCE_COLOR
		ch["ambient_light_color"] = ac
	if args.has("ambient_energy"):
		ch["ambient_light_energy"] = float(args.ambient_energy)
	if args.has("fog"):
		ch["fog_enabled"] = bool(args.fog)
	if args.has("fog_color"):
		var fc: Variant = color(args.fog_color)
		if typeof(fc) == TYPE_STRING:
			return "fog_color: " + fc
		ch["fog_light_color"] = fc
	if args.has("fog_density"):
		ch["fog_density"] = float(args.fog_density)
	if args.has("glow"):
		ch["glow_enabled"] = bool(args.glow)
	elif is_new:
		ch["glow_enabled"] = true
	if args.has("glow_intensity"):
		ch["glow_intensity"] = float(args.glow_intensity)
	if args.has("ssao"):
		ch["ssao_enabled"] = bool(args.ssao)
	var tm := str(args.get("tonemap", "filmic" if is_new else ""))
	if tm != "":
		var idx := TONEMAPS.find(tm)
		if idx < 0:
			return "tonemap must be one of %s" % ", ".join(TONEMAPS)
		if tm == "agx" and not ClassDB.class_has_integer_constant("Environment", "TONE_MAPPER_AGX"):
			return "The agx tonemapper needs Godot 4.4 or later"
		ch["tonemap_mode"] = idx
	if ch.is_empty() and args.get("save_path", "") == "":
		return "Nothing to change; pass sky, background_color, ambient_*, fog*, glow*, ssao or tonemap"
	return ch


# ---------------------------------------------------------------- add_csg_shape

func _add_csg_shape(args: Dictionary) -> Dictionary:
	var parent: Variant = parent_from(args)
	if typeof(parent) == TYPE_DICTIONARY:
		return parent
	var type := str(args.get("type", ""))
	if not CSG_TYPES.has(type):
		return fail("type must be one of %s" % ", ".join(CSG_TYPES.keys()))
	var op := str(args.get("operation", "union"))
	if not CSG_OPERATIONS.has(op):
		return fail("operation must be union, subtraction or intersection")
	if not ClassDB.class_exists(CSG_TYPES[type]):
		return fail("CSG nodes are not available in this Godot build")
	var csg := new_node(CSG_TYPES[type], str(args.get("name", ""))) as Node3D
	var err := _configure_csg(csg, type, args)
	if err == "":
		err = apply_xform3d(csg, args)
	if err != "":
		csg.free()
		return fail(err)
	csg.set("operation", CSG_OPERATIONS[op])
	csg.set("use_collision", bool(args.get("use_collision", false)))
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add CSG shape", UndoRedo.MERGE_DISABLE, scene_root())
	add_node_ops(ur, parent, csg)
	ur.commit_action()
	var result := {"path": node_path(csg), "type": csg.get_class(), "operation": op}
	if not parent.is_class("CSGShape3D"):
		result["note"] = "The operation only matters for shapes under another CSG node."
	return ok(result)


func _configure_csg(csg: Node3D, type: String, args: Dictionary) -> String:
	var r := float(args.get("radius", 0.5))
	match type:
		"box":
			var size: Variant = vec3(args.get("size"), Vector3.ONE)
			if typeof(size) == TYPE_STRING:
				return "size: " + size
			csg.set("size", size)
		"sphere":
			csg.set("radius", r)
		"cylinder":
			csg.set("radius", r)
			csg.set("height", float(args.get("height", 2.0)))
		"torus":
			var inner := float(args.get("inner_radius", 0.5))
			var outer := float(args.get("outer_radius", 1.0))
			if inner <= 0.0 or outer <= inner:
				return "torus needs 0 < inner_radius < outer_radius"
			csg.set("inner_radius", inner)
			csg.set("outer_radius", outer)
		"polygon":
			if args.get("polygon") != null:
				var pts := PackedVector2Array()
				if typeof(args.polygon) != TYPE_ARRAY:
					return "polygon must be [[x, y], ...]"
				for p in args.polygon:
					var v: Variant = vec2(p, Vector2.ZERO)
					if typeof(v) == TYPE_STRING:
						return "polygon: " + v
					pts.append(v)
				if pts.size() < 3:
					return "polygon needs at least 3 points"
				csg.set("polygon", pts)
			csg.set("depth", float(args.get("depth", 1.0)))
	if r <= 0.0:
		return "radius must be greater than 0"
	if args.get("color") != null:
		if type == "combiner":
			return "A combiner has no material; color its child shapes"
		var c: Variant = color(args.color)
		if typeof(c) == TYPE_STRING:
			return "color: " + c
		csg.set("material", color_material(c))
	return ""


# ---------------------------------------------------------------- create_collision_from_mesh

func _create_collision_from_mesh(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var mi := find_node(str(args.path)) as MeshInstance3D
	if mi == null:
		return fail("%s is not a MeshInstance3D in the edited scene" % str(args.path))
	if mi.mesh == null or mi.mesh.get_surface_count() == 0:
		return fail("%s has no mesh with surfaces" % mi.name)
	var mode := str(args.get("mode", "trimesh"))
	var shape: Shape3D
	match mode:
		"trimesh":
			shape = mi.mesh.create_trimesh_shape()
		"convex":
			shape = mi.mesh.create_convex_shape(true, false)
		"simplified_convex":
			shape = mi.mesh.create_convex_shape(true, true)
		_:
			return fail("mode must be trimesh, convex or simplified_convex")
	if shape == null:
		return fail("Godot could not build a %s shape from this mesh" % mode)
	var as_kind := str(args.get("as", "static_body"))
	if not as_kind in ["static_body", "sibling_shape"]:
		return fail("as must be static_body or sibling_shape")
	if as_kind == "sibling_shape" and mi == root:
		return fail("The scene root has no parent to hold a sibling shape")
	var cs := new_node("CollisionShape3D", "CollisionShape3D") as CollisionShape3D
	cs.shape = shape
	var ur := undo_redo()
	ur.create_action("GodotPilot: Create collision", UndoRedo.MERGE_DISABLE, root)
	var result := {"mode": mode, "shape": shape.get_class()}
	if as_kind == "static_body":
		var body := new_node("StaticBody3D", "StaticBody3D")
		body.add_child(cs)
		add_node_ops(ur, mi, body)
		ur.commit_action()
		result["body"] = node_path(body)
	else:
		var parent := mi.get_parent()
		cs.transform = mi.transform
		cs.name = str(mi.name) + "Collision"
		add_node_ops(ur, parent, cs)
		ur.commit_action()
		if not parent is CollisionObject3D:
			result["warning"] = "The parent is not a physics body or area, so this shape has no effect until it is moved under one."
	result["shape_path"] = node_path(cs)
	return ok(result)


# ---------------------------------------------------------------- look_at_point

func _look_at_point(args: Dictionary) -> Dictionary:
	if scene_root() == null:
		return no_scene_error()
	var node := find_node(str(args.path))
	if node == null:
		return node_not_found(str(args.path))
	if not (node is Node3D or node is Node2D):
		return fail("%s is a %s; look_at_point needs a Node3D or Node2D" % [node.name, node.get_class()])
	var target_v: Variant = args.get("target")
	var target_node: Node = null
	if typeof(target_v) == TYPE_STRING:
		target_node = find_node(target_v)
		if target_node == null:
			return node_not_found(target_v)
	var ur := undo_redo()
	if node is Node3D:
		var n3 := node as Node3D
		var target := Vector3.ZERO
		if target_node != null:
			if not target_node is Node3D:
				return fail("Target %s is not a Node3D" % target_node.name)
			target = (target_node as Node3D).global_position
		else:
			var tv: Variant = vec3(target_v, Vector3.ZERO)
			if typeof(tv) == TYPE_STRING:
				return fail("target: " + tv)
			target = tv
		var up: Variant = vec3(args.get("up"), Vector3.UP)
		if typeof(up) == TYPE_STRING:
			return fail("up: " + up)
		var dir := target - n3.global_position
		if dir.length() < 0.0001:
			return fail("The target is at the node's position")
		var old := n3.transform
		n3.look_at(target, safe_up(dir, up))
		var new_t := n3.transform
		n3.transform = old
		ur.create_action("GodotPilot: Look at", UndoRedo.MERGE_DISABLE, scene_root())
		ur.add_do_property(n3, "transform", new_t)
		ur.add_undo_property(n3, "transform", old)
		ur.commit_action()
		return ok({"path": node_path(n3), "rotation_degrees": JsonConvert.to_json(n3.rotation_degrees), "target": JsonConvert.to_json(target)})
	var n2 := node as Node2D
	var target2 := Vector2.ZERO
	if target_node != null:
		if not target_node is Node2D:
			return fail("Target %s is not a Node2D" % target_node.name)
		target2 = (target_node as Node2D).global_position
	else:
		var tv2: Variant = vec2(target_v, Vector2.ZERO)
		if typeof(tv2) == TYPE_STRING:
			return fail("target: " + tv2)
		target2 = tv2
	var old_rot := n2.rotation
	n2.look_at(target2)
	var new_rot := n2.rotation
	n2.rotation = old_rot
	ur.create_action("GodotPilot: Look at", UndoRedo.MERGE_DISABLE, scene_root())
	ur.add_do_property(n2, "rotation", new_rot)
	ur.add_undo_property(n2, "rotation", old_rot)
	ur.commit_action()
	return ok({"path": node_path(n2), "rotation_degrees": n2.rotation_degrees})


# ---------------------------------------------------------------- editor view

## The PopupMenu of a MenuButton under `from` whose items include every id in `ids`.
static func _find_menu(from: Node, ids: Array) -> PopupMenu:
	if from is MenuButton:
		var pm := (from as MenuButton).get_popup()
		var found := true
		for id in ids:
			if pm.get_item_index(id) < 0:
				found = false
				break
		if found:
			return pm
	for c in from.get_children(true):
		var r := _find_menu(c, ids)
		if r != null:
			return r
	return null


## The 3D View menu of viewport `index`, or null when this Godot version's menu is not recognized.
static func _view_menu_3d(index: int) -> PopupMenu:
	var vp := EditorInterface.get_editor_viewport_3d(index)
	if vp == null:
		return null
	var n: Node = vp
	while n != null and n.get_class() != "Node3DEditorViewport":
		n = n.get_parent()
	if n == null:
		return null
	var ids: Array = VIEW_IDS.values()
	ids.append(VIEW_FOCUS_SELECTION)
	return _find_menu(n, ids)


func _frames(count: int) -> void:
	for i in count:
		await plugin.get_tree().process_frame


## Waits until the editor camera of viewport `index` stops moving (it animates toward a new view).
func _settle_camera(index: int) -> void:
	var vp := EditorInterface.get_editor_viewport_3d(index)
	var cam := vp.get_camera_3d() if vp != null else null
	if cam == null:
		await _frames(3)
		return
	var last := cam.global_transform
	var still := 0
	for i in 120:
		await plugin.get_tree().process_frame
		if cam.global_transform.is_equal_approx(last):
			still += 1
			if still >= 3:
				return
		else:
			still = 0
			last = cam.global_transform


static func _camera_info(index: int) -> Dictionary:
	var vp := EditorInterface.get_editor_viewport_3d(index)
	var cam := vp.get_camera_3d() if vp != null else null
	if cam == null:
		return {}
	return {
		"camera_position": JsonConvert.to_json(cam.global_position),
		"camera_forward": JsonConvert.to_json(-cam.global_transform.basis.z),
		"orthogonal": cam.projection == Camera3D.PROJECTION_ORTHOGONAL,
	}


func _focus_editor_view(args: Dictionary) -> Dictionary:
	if scene_root() == null:
		return no_scene_error()
	var node := find_node(str(args.path))
	if node == null:
		return node_not_found(str(args.path))
	var sel := EditorInterface.get_selection()
	if node is Node3D:
		var index := clampi(int(args.get("viewport", 0)), 0, 3)
		var menu := _view_menu_3d(index)
		if menu == null:
			return fail("The 3D viewport menu of this Godot version is not recognized; cannot focus.")
		EditorInterface.set_main_screen_editor("3D")
		sel.clear()
		sel.add_node(node)
		await _frames(2)
		menu.id_pressed.emit(VIEW_FOCUS_SELECTION)
		await _settle_camera(index)
		var info := _camera_info(index)
		info["path"] = node_path(node)
		info["screen"] = "3D"
		return ok(info)
	if node is CanvasItem:
		var cie: Node = null
		for c in EditorInterface.get_editor_main_screen().get_children():
			if c.get_class() == "CanvasItemEditor":
				cie = c
		EditorInterface.set_main_screen_editor("2D")
		sel.clear()
		sel.add_node(node)
		await _frames(2)
		var menu2: PopupMenu = null
		if cie != null:
			menu2 = _find_menu(cie, [VIEW_2D_CENTER_SELECTION, VIEW_2D_FRAME_SELECTION])
		var how := "frame_selection"
		if menu2 != null:
			menu2.id_pressed.emit(VIEW_2D_FRAME_SELECTION)
		elif cie != null and cie.has_method("center_at") and node is Node2D:
			cie.call("center_at", (node as Node2D).global_position)
			how = "center_at"
		else:
			return fail("The 2D editor of this Godot version is not recognized; cannot focus.")
		await _frames(3)
		return ok({"path": node_path(node), "screen": "2D", "method": how})
	return fail("%s is a %s; only Node3D and CanvasItem nodes can be framed" % [node.name, node.get_class()])


func _set_editor_3d_view(args: Dictionary) -> Dictionary:
	var view := str(args.get("view", ""))
	if not VIEW_IDS.has(view):
		return fail("view must be one of %s" % ", ".join(VIEW_IDS.keys()))
	var index := clampi(int(args.get("viewport", 0)), 0, 3)
	var menu := _view_menu_3d(index)
	if menu == null:
		return fail("The 3D viewport menu of this Godot version is not recognized.")
	EditorInterface.set_main_screen_editor("3D")
	menu.id_pressed.emit(VIEW_IDS[view])
	await _settle_camera(index)
	var info := _camera_info(index)
	info["view"] = view
	return ok(info)


func group_title() -> String:
	return "3D"


func relevant_classes() -> Array:
	return [
		"Node3D", "MeshInstance3D", "Camera3D", "CharacterBody3D", "RigidBody3D", "StaticBody3D",
		"Area3D", "WorldEnvironment", "DirectionalLight3D", "OmniLight3D", "SpotLight3D",
		"CSGBox3D", "CSGCombiner3D", "CSGSphere3D", "CSGCylinder3D", "CSGPolygon3D", "CSGMesh3D",
		"CSGTorus3D", "GridMap", "MultiMeshInstance3D", "GPUParticles3D", "CollisionShape3D",
	]
