@tool
extends "tool_group.gd"
## Physics setup in 2D and 3D: building a body with its collision shape and a placeholder
## visual in one call, joints between bodies, physics materials, and fitting collision shapes
## to the visuals they belong to. Each change is one undo step.

const ThreeD = preload("threed_tools.gd")

const BODY_TYPES := {
	"character": "CharacterBody", "rigid": "RigidBody", "static": "StaticBody",
	"area": "Area", "animatable": "AnimatableBody",
}
const SHAPE_KINDS := ["box", "circle", "sphere", "capsule", "cylinder"]
const JOINTS_2D := {"pin": "PinJoint2D", "groove": "GrooveJoint2D", "damped_spring": "DampedSpringJoint2D"}
const JOINTS_3D := {
	"pin": "PinJoint3D", "hinge": "HingeJoint3D", "slider": "SliderJoint3D",
	"cone_twist": "ConeTwistJoint3D", "generic_6dof": "Generic6DOFJoint3D",
}


func get_tools() -> Array:
	return [
		_tool("create_physics_body", ToolBase.KIND_WRITE,
			"Create a physics body (character, rigid, static, area or animatable; 2D or 3D) with a CollisionShape child and a placeholder visual in one step. The shape is sized from size/radius/height, or fitted to an existing Sprite2D/MeshInstance3D given as fit_to.",
			{
				"dimension": s_enum("2d or 3d (default: from the parent or fit_to node).", ["2d", "3d"]),
				"type": s_enum("Body type.", BODY_TYPES.keys()),
				"name": s_str("Body node name (default: the class name)."),
				"parent": s_str("Parent node path (default: scene root)."),
				"shape": s_enum("Collision shape (default: capsule for character, box otherwise). circle and sphere are the same; cylinder is 3D only.", SHAPE_KINDS),
				"size": s_arr("Full extents: box [w, h] / [x, y, z]. Defaults: 2D 32 px, 3D 1 m.", {"type": "number"}),
				"radius": s_num("circle/sphere/capsule/cylinder radius."),
				"height": s_num("capsule/cylinder total height."),
				"fit_to": s_str("Path of a Sprite2D, AnimatedSprite2D, Polygon2D, Control or MeshInstance3D whose bounds size and place the shape (no placeholder visual is added)."),
				"move_visual": s_bool("With fit_to: also move that node under the new body, keeping its global transform (default false)."),
				"position": s_arr("Body position relative to the parent (default: the fit_to node's position, else the origin).", {"type": "number"}),
				"visual": s_bool("Add a placeholder visual (Polygon2D / MeshInstance3D) matching the shape (default true)."),
				"color": s_any("Placeholder color (default light blue)."),
			},
			["type"], _create_physics_body),
		_tool("add_joint", ToolBase.KIND_WRITE,
			"Add a physics joint between two bodies with node_a/node_b set correctly relative to the joint. 2D: pin, groove, damped_spring; 3D: pin, hinge, slider, cone_twist, generic_6dof.",
			{
				"type": s_str("Joint type (see above)."),
				"node_a": s_str("First physics body path."),
				"node_b": s_str("Second physics body path (omit to attach node_a to the world)."),
				"dimension": s_enum("2d or 3d (default: from node_a).", ["2d", "3d"]),
				"parent": s_str("Parent for the joint (default: node_a's parent)."),
				"name": s_str("Joint node name (default: the class name)."),
				"position": s_arr("Global joint position (default: midway between the bodies).", {"type": "number"}),
				"properties": s_obj("Other joint properties, e.g. {\"length\": 50, \"stiffness\": 20} or {\"rotation_degrees\": [0, 90, 0]}."),
			},
			["type", "node_a"], _add_joint),
		_tool("set_physics_material", ToolBase.KIND_WRITE,
			"Set friction, bounce, rough and absorbent on a static or rigid body's PhysicsMaterial (physics_material_override), creating it if needed. A material saved in its own .tres is edited and re-saved.",
			{
				"path": s_str("StaticBody2D/3D or RigidBody2D/3D path."),
				"friction": s_num("0 (no friction) to 1 (default 1)."),
				"bounce": s_num("0 (no bounce) to 1 (full bounce)."),
				"rough": s_bool("Use the higher friction of two touching bodies instead of the lower."),
				"absorbent": s_bool("Subtract this bounce from the other body's instead of adding."),
				"save_path": s_str("Also save the material as this .tres."),
			},
			["path"], _set_physics_material),
		_tool("fit_collision_shape", ToolBase.KIND_WRITE,
			"Resize and re-center a CollisionShape2D/3D to the bounds of a visual node (Sprite2D, AnimatedSprite2D, Polygon2D, MeshInstance3D...), keeping its shape type unless shape is given.",
			{
				"path": s_str("CollisionShape2D or CollisionShape3D path."),
				"to": s_str("Visual node to fit (default: the first sibling with visible bounds)."),
				"shape": s_enum("Change the shape type while fitting.", SHAPE_KINDS),
			},
			["path"], _fit_collision_shape),
	]


# ---------------------------------------------------------------- bounds

## Bounds of a 2D node in its own local space, or null when it has none.
static func local_bounds_2d(n: Node) -> Variant:
	if n is Sprite2D:
		return (n as Sprite2D).get_rect()
	if n is AnimatedSprite2D:
		var a := n as AnimatedSprite2D
		if a.sprite_frames == null or not a.sprite_frames.has_animation(a.animation) or a.sprite_frames.get_frame_count(a.animation) == 0:
			return null
		var tex := a.sprite_frames.get_frame_texture(a.animation, clampi(a.frame, 0, a.sprite_frames.get_frame_count(a.animation) - 1))
		if tex == null:
			return null
		var size := tex.get_size()
		var pos := -size / 2.0 if a.centered else Vector2.ZERO
		return Rect2(pos + a.offset, size)
	if n is Polygon2D or n is CollisionPolygon2D:
		var pts: PackedVector2Array = n.get("polygon")
		if pts.is_empty():
			return null
		var r := Rect2(pts[0], Vector2.ZERO)
		for p in pts:
			r = r.expand(p)
		if n is Polygon2D:
			r.position += (n as Polygon2D).offset
		return r
	if n is Control:
		return Rect2(Vector2.ZERO, (n as Control).size)
	if n is CollisionShape2D and (n as CollisionShape2D).shape != null:
		return (n as CollisionShape2D).shape.get_rect()
	return null


## Bounds of a 3D node in its own local space, or null when it has none.
static func local_bounds_3d(n: Node) -> Variant:
	if n is GeometryInstance3D:
		var aabb := (n as GeometryInstance3D).get_aabb()
		if aabb.size.length() > 0.0:
			return aabb
	return null


static func _global_2d(n: Node) -> Transform2D:
	return (n as CanvasItem).get_global_transform() if n is CanvasItem else Transform2D.IDENTITY


static func _global_3d(n: Node) -> Transform3D:
	return (n as Node3D).global_transform if n is Node3D and (n as Node3D).is_inside_tree() else Transform3D.IDENTITY


## Bounds of `visual` expressed in the space whose global transform is `space` (Rect2 or AABB).
static func bounds_in(visual: Node, space: Variant) -> Variant:
	if visual is Node3D:
		var b3: Variant = local_bounds_3d(visual)
		if b3 == null:
			return null
		return ((space as Transform3D).affine_inverse() * _global_3d(visual)) * (b3 as AABB)
	var b2: Variant = local_bounds_2d(visual)
	if b2 == null:
		return null
	return ((space as Transform2D).affine_inverse() * _global_2d(visual)) * (b2 as Rect2)


## Builds a collision shape of `kind` that fills the extents `ext` (Vector2 or Vector3).
static func make_shape(kind: String, ext: Variant) -> Variant:
	if ext is Vector2:
		var e2: Vector2 = ext
		match kind:
			"box":
				var rs := RectangleShape2D.new()
				rs.size = e2
				return rs
			"circle", "sphere":
				var cs := CircleShape2D.new()
				cs.radius = maxf(e2.x, e2.y) / 2.0
				return cs
			"capsule":
				var cap := CapsuleShape2D.new()
				cap.radius = e2.x / 2.0
				cap.height = maxf(e2.y, e2.x)
				return cap
		return "Shape %s is not available in 2D (use box, circle or capsule)" % kind
	var e3: Vector3 = ext
	var r := maxf(e3.x, e3.z) / 2.0
	match kind:
		"box":
			var bs := BoxShape3D.new()
			bs.size = e3
			return bs
		"circle", "sphere":
			var ss := SphereShape3D.new()
			ss.radius = maxf(r, e3.y / 2.0)
			return ss
		"capsule":
			var cap3 := CapsuleShape3D.new()
			cap3.radius = r
			cap3.height = maxf(e3.y, r * 2.0)
			return cap3
		"cylinder":
			var cyl := CylinderShape3D.new()
			cyl.radius = r
			cyl.height = e3.y
			return cyl
	return "Unknown shape " + kind


## The shape kind of an existing shape resource, or "" when it is not one of SHAPE_KINDS.
static func shape_kind(shape: Resource) -> String:
	if shape is RectangleShape2D or shape is BoxShape3D:
		return "box"
	if shape is CircleShape2D:
		return "circle"
	if shape is SphereShape3D:
		return "sphere"
	if shape is CapsuleShape2D or shape is CapsuleShape3D:
		return "capsule"
	if shape is CylinderShape3D:
		return "cylinder"
	return ""


## Full extents from size / radius / height, with per-dimension defaults. Vector2/3 or error String.
static func extents_from(args: Dictionary, kind: String, is_3d: bool) -> Variant:
	var unit := 1.0 if is_3d else 32.0
	if kind == "box":
		if is_3d:
			var v3: Variant = ThreeD.vec3(args.get("size"), Vector3.ONE * unit)
			return "size: " + v3 if typeof(v3) == TYPE_STRING else v3
		var v2: Variant = ThreeD.vec2(args.get("size"), Vector2.ONE * unit)
		return "size: " + v2 if typeof(v2) == TYPE_STRING else v2
	var r := float(args.get("radius", unit / 2.0))
	var h := float(args.get("height", unit * 2.0 if kind in ["capsule", "cylinder"] else r * 2.0))
	if r <= 0.0 or h <= 0.0:
		return "radius and height must be greater than 0"
	if kind in ["circle", "sphere"]:
		h = r * 2.0
	return Vector3(r * 2.0, h, r * 2.0) if is_3d else Vector2(r * 2.0, h)


static func _center(bounds: Variant) -> Variant:
	if bounds is AABB:
		return (bounds as AABB).get_center()
	return (bounds as Rect2).get_center()


# ---------------------------------------------------------------- create_physics_body

func _create_physics_body(args: Dictionary) -> Dictionary:
	var parent: Variant = ThreeD.parent_from(args)
	if typeof(parent) == TYPE_DICTIONARY:
		return parent
	var root := scene_root()
	var type := str(args.get("type", ""))
	if not BODY_TYPES.has(type):
		return fail("type must be one of %s" % ", ".join(BODY_TYPES.keys()))
	var visual: Node = null
	if str(args.get("fit_to", "")) != "":
		visual = find_node(str(args.fit_to))
		if visual == null:
			return node_not_found(str(args.fit_to))
	var dim := str(args.get("dimension", ""))
	if dim == "":
		var probe: Node = visual if visual != null else parent
		dim = "3d" if probe is Node3D else ("2d" if probe is CanvasItem else "")
		if dim == "":
			return fail("Cannot tell whether this is 2D or 3D from the parent; pass dimension")
	if not dim in ["2d", "3d"]:
		return fail("dimension must be 2d or 3d")
	var is_3d := dim == "3d"
	if visual != null and (visual is Node3D) != is_3d:
		return fail("fit_to %s is not a %s node" % [visual.name, dim.to_upper()])
	if is_3d and not (parent is Node3D or parent == root):
		return fail("A 3D body needs a Node3D parent")
	var kind := str(args.get("shape", "capsule" if type == "character" else "box"))
	if not kind in SHAPE_KINDS:
		return fail("shape must be one of %s" % ", ".join(SHAPE_KINDS))
	var cls: String = BODY_TYPES[type] + ("3D" if is_3d else "2D")
	var body := ThreeD.new_node(cls, str(args.get("name", ""))) as Node
	var err := _place_body(body, parent, visual, args, is_3d)
	if err != "":
		body.free()
		return fail(err)
	# Shape extents and the shape's offset inside the body.
	var ext: Variant
	var offset: Variant = Vector3.ZERO if is_3d else Vector2.ZERO
	if visual != null:
		var space: Variant = _global_3d(parent) * (body as Node3D).transform if is_3d else _global_2d(parent) * (body as Node2D).transform
		var b: Variant = bounds_in(visual, space)
		if b == null:
			body.free()
			return fail("%s has no visible bounds to fit (a texture or mesh is needed)" % visual.name)
		ext = b.size
		offset = _center(b)
	else:
		ext = extents_from(args, kind, is_3d)
		if typeof(ext) == TYPE_STRING:
			body.free()
			return fail(ext)
	var shape: Variant = make_shape(kind, ext)
	if typeof(shape) == TYPE_STRING:
		body.free()
		return fail(shape)
	var cs := ThreeD.new_node("CollisionShape3D" if is_3d else "CollisionShape2D", "") as Node
	cs.set("shape", shape)
	cs.set("position", offset)
	body.add_child(cs)
	var placeholder: Node = null
	if visual == null and args.get("visual", true):
		var col := Color(0.55, 0.75, 1.0)
		if args.get("color") != null:
			var c: Variant = ThreeD.color(args.color)
			if typeof(c) == TYPE_STRING:
				body.free()
				return fail("color: " + c)
			col = c
		placeholder = _placeholder_3d(shape, col) if is_3d else _placeholder_2d(shape, col)
		body.add_child(placeholder)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Create " + cls, UndoRedo.MERGE_DISABLE, root)
	ThreeD.add_node_ops(ur, parent, body)
	if visual != null and args.get("move_visual", false) and visual != root:
		_move_visual_ops(ur, visual, body, parent, is_3d)
	ur.commit_action()
	var result := {"path": node_path(body), "type": cls, "shape_path": node_path(cs), "shape": (shape as Resource).get_class()}
	if placeholder != null:
		result["visual_path"] = node_path(placeholder)
	if visual != null:
		result["fitted_to"] = node_path(visual)
	return ok(result)


## Sets the body's position: args.position, else the fit_to node's position. Returns "" or an error.
func _place_body(body: Node, parent: Node, visual: Node, args: Dictionary, is_3d: bool) -> String:
	if args.get("position") != null:
		var p: Variant = ThreeD.vec3(args.position, Vector3.ZERO) if is_3d else ThreeD.vec2(args.position, Vector2.ZERO)
		if typeof(p) == TYPE_STRING:
			return "position: " + p
		body.set("position", p)
	elif visual != null:
		if is_3d:
			(body as Node3D).position = _global_3d(parent).affine_inverse() * _global_3d(visual).origin
		else:
			(body as Node2D).position = _global_2d(parent).affine_inverse() * _global_2d(visual).origin
	return ""


## Operations that move `visual` under `body` keeping its global transform.
func _move_visual_ops(ur: EditorUndoRedoManager, visual: Node, body: Node, body_parent: Node, is_3d: bool) -> void:
	var root := scene_root()
	var old_parent := visual.get_parent()
	var old_xform: Variant = visual.get("transform")
	var new_xform: Variant
	if is_3d:
		var body_global := _global_3d(body_parent) * (body as Node3D).transform
		new_xform = body_global.affine_inverse() * _global_3d(visual)
	else:
		var body_global2 := _global_2d(body_parent) * (body as Node2D).transform
		new_xform = body_global2.affine_inverse() * _global_2d(visual)
	ur.add_do_method(old_parent, "remove_child", visual)
	ur.add_do_method(body, "add_child", visual, true)
	ur.add_do_property(visual, "transform", new_xform)
	var subtree := owned_subtree(visual, root)
	for n in subtree:
		ur.add_do_method(n, "set_owner", root)
	ur.add_undo_method(body, "remove_child", visual)
	ur.add_undo_method(old_parent, "add_child", visual)
	ur.add_undo_method(old_parent, "move_child", visual, visual.get_index())
	ur.add_undo_property(visual, "transform", old_xform)
	for n in subtree:
		ur.add_undo_method(n, "set_owner", root)


static func _placeholder_2d(shape: Shape2D, col: Color) -> Polygon2D:
	var poly := Polygon2D.new()
	poly.name = "Visual"
	poly.color = col
	var pts := PackedVector2Array()
	if shape is RectangleShape2D:
		var h := (shape as RectangleShape2D).size / 2.0
		pts = PackedVector2Array([Vector2(-h.x, -h.y), Vector2(h.x, -h.y), Vector2(h.x, h.y), Vector2(-h.x, h.y)])
	elif shape is CircleShape2D:
		var r := (shape as CircleShape2D).radius
		for i in 32:
			pts.append(Vector2.from_angle(TAU * i / 32.0) * r)
	elif shape is CapsuleShape2D:
		var cap := shape as CapsuleShape2D
		var cr := cap.radius
		var half := maxf(cap.height / 2.0 - cr, 0.0)
		for i in 17:  # bottom half circle, then top half circle
			pts.append(Vector2(0, half) + Vector2.from_angle(PI * i / 16.0) * cr)
		for i in 17:
			pts.append(Vector2(0, -half) + Vector2.from_angle(PI + PI * i / 16.0) * cr)
	poly.polygon = pts
	return poly


static func _placeholder_3d(shape: Shape3D, col: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = "Visual"
	if shape is BoxShape3D:
		var bm := BoxMesh.new()
		bm.size = (shape as BoxShape3D).size
		mi.mesh = bm
	elif shape is SphereShape3D:
		var sm := SphereMesh.new()
		sm.radius = (shape as SphereShape3D).radius
		sm.height = sm.radius * 2.0
		mi.mesh = sm
	elif shape is CapsuleShape3D:
		var cm := CapsuleMesh.new()
		cm.radius = (shape as CapsuleShape3D).radius
		cm.height = (shape as CapsuleShape3D).height
		mi.mesh = cm
	elif shape is CylinderShape3D:
		var cy := CylinderMesh.new()
		cy.top_radius = (shape as CylinderShape3D).radius
		cy.bottom_radius = cy.top_radius
		cy.height = (shape as CylinderShape3D).height
		mi.mesh = cy
	mi.set_surface_override_material(0, ThreeD.color_material(col))
	return mi


# ---------------------------------------------------------------- add_joint

func _add_joint(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var a := find_node(str(args.get("node_a", "")))
	if a == null:
		return node_not_found(str(args.get("node_a", "")))
	var b: Node = null
	if str(args.get("node_b", "")) != "":
		b = find_node(str(args.node_b))
		if b == null:
			return node_not_found(str(args.node_b))
	var dim := str(args.get("dimension", "3d" if a is Node3D else "2d"))
	var is_3d := dim == "3d"
	var table: Dictionary = JOINTS_3D if is_3d else JOINTS_2D
	var type := str(args.get("type", ""))
	if not table.has(type):
		return fail("%s joint type must be one of %s" % [dim.to_upper(), ", ".join(table.keys())])
	for body in [a, b]:
		if body == null:
			continue
		var ok_body: bool = body is PhysicsBody3D if is_3d else body is PhysicsBody2D
		if not ok_body:
			return fail("%s is a %s; joints connect %s physics bodies (rigid, static, character, animatable)" % [body.name, body.get_class(), dim.to_upper()])
	if a == b:
		return fail("node_a and node_b must be different bodies")
	var parent: Node = a.get_parent()
	if str(args.get("parent", "")) != "":
		parent = find_node(str(args.parent))
		if parent == null:
			return node_not_found(str(args.parent))
	if not (owned_subtree(root, root).has(parent)):
		return fail("The joint's parent must be part of the edited scene")
	var joint := ThreeD.new_node(table[type], str(args.get("name", ""))) as Node
	# Global position: given, else midway between the bodies.
	var gpos: Variant
	if args.get("position") != null:
		gpos = ThreeD.vec3(args.position, Vector3.ZERO) if is_3d else ThreeD.vec2(args.position, Vector2.ZERO)
		if typeof(gpos) == TYPE_STRING:
			joint.free()
			return fail("position: " + gpos)
	elif is_3d:
		gpos = (a as Node3D).global_position if b == null else ((a as Node3D).global_position + (b as Node3D).global_position) / 2.0
	else:
		gpos = (a as Node2D).global_position if b == null else ((a as Node2D).global_position + (b as Node2D).global_position) / 2.0
	if is_3d:
		(joint as Node3D).position = _global_3d(parent).affine_inverse() * (gpos as Vector3)
	else:
		(joint as Node2D).position = _global_2d(parent).affine_inverse() * (gpos as Vector2)
	joint.set("node_a", _path_from_child_of(parent, a))
	joint.set("node_b", _path_from_child_of(parent, b) if b != null else NodePath(""))
	var props: Variant = args.get("properties", {})
	if typeof(props) == TYPE_DICTIONARY:
		for key: String in props:
			if key in ["node_a", "node_b"]:
				continue
			var r := JsonConvert.apply_property(joint, key, props[key])
			if not r.ok:
				joint.free()
				return fail("%s: %s" % [key, r.error])
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add joint", UndoRedo.MERGE_DISABLE, root)
	ThreeD.add_node_ops(ur, parent, joint)
	ur.commit_action()
	return ok({
		"path": node_path(joint), "type": joint.get_class(),
		"node_a": str(joint.get("node_a")), "node_b": str(joint.get("node_b")),
		"resolves_to": [node_path(joint.get_node_or_null(joint.get("node_a"))), node_path(joint.get_node_or_null(joint.get("node_b"))) if b != null else null],
	})


## Path from a (future) child of `parent` to `target`, e.g. "../Ball".
static func _path_from_child_of(parent: Node, target: Node) -> NodePath:
	var rel := str(parent.get_path_to(target))
	return NodePath(".." if rel == "." else "../" + rel)


# ---------------------------------------------------------------- set_physics_material

func _set_physics_material(args: Dictionary) -> Dictionary:
	if scene_root() == null:
		return no_scene_error()
	var node := find_node(str(args.path))
	if node == null:
		return node_not_found(str(args.path))
	if not "physics_material_override" in node:
		return fail("%s is a %s; only StaticBody and RigidBody nodes (2D/3D) take a PhysicsMaterial" % [node.name, node.get_class()])
	var ch := {}
	for key in ["friction", "bounce"]:
		if args.has(key):
			var v := float(args[key])
			if v < 0.0 or v > 1.0:
				return fail("%s must be between 0 and 1" % key)
			ch[key] = v
	for key in ["rough", "absorbent"]:
		if args.has(key):
			ch[key] = bool(args[key])
	var save_path := str(args.get("save_path", ""))
	if ch.is_empty() and save_path == "":
		return fail("Pass friction, bounce, rough, absorbent or save_path")
	var serr := ThreeD.check_save_path(save_path)
	if serr != "":
		return fail(serr)
	var current: PhysicsMaterial = node.get("physics_material_override")
	var ur := undo_redo()
	ur.create_action("GodotPilot: Physics material", UndoRedo.MERGE_DISABLE, scene_root())
	var r := ThreeD.edit_resource(self, ur, node, "physics_material_override", current, PhysicsMaterial.new(), ch, save_path)
	ur.commit_action(not r.has("error"))
	if r.has("error"):
		return fail(r.error)
	var mat: PhysicsMaterial = r.resource
	return ok({"path": node_path(node), "friction": mat.friction, "bounce": mat.bounce, "rough": mat.rough, "absorbent": mat.absorbent, "saved_to": r.saved_to})


# ---------------------------------------------------------------- fit_collision_shape

func _fit_collision_shape(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var cs := find_node(str(args.path))
	if cs == null:
		return node_not_found(str(args.path))
	if not (cs is CollisionShape2D or cs is CollisionShape3D):
		return fail("%s is a %s, not a CollisionShape2D/3D" % [cs.name, cs.get_class()])
	var is_3d := cs is CollisionShape3D
	var parent := cs.get_parent()
	var visual: Node = null
	if str(args.get("to", "")) != "":
		visual = find_node(str(args.to))
		if visual == null:
			return node_not_found(str(args.to))
		if (visual is Node3D) != is_3d:
			return fail("%s is not a %s node" % [visual.name, "3D" if is_3d else "2D"])
	else:
		for sib in parent.get_children():
			if sib == cs or sib is CollisionShape2D or sib is CollisionShape3D:
				continue
			if (local_bounds_3d(sib) if is_3d else local_bounds_2d(sib)) != null:
				visual = sib
				break
		if visual == null:
			return fail("No sibling with visible bounds found; pass to")
	var current: Resource = cs.get("shape")
	var kind := str(args.get("shape", shape_kind(current) if current != null else "box"))
	if kind == "":
		return fail("The current %s cannot be fitted; pass shape (box, circle/sphere, capsule%s)" % [current.get_class(), ", cylinder" if is_3d else ""])
	if not kind in SHAPE_KINDS:
		return fail("shape must be one of %s" % ", ".join(SHAPE_KINDS))
	var space: Variant = _global_3d(parent) if is_3d else _global_2d(parent)
	var b: Variant = bounds_in(visual, space)
	if b == null:
		return fail("%s has no visible bounds to fit (a texture or mesh is needed)" % visual.name)
	var shape: Variant = make_shape(kind, b.size)
	if typeof(shape) == TYPE_STRING:
		return fail(shape)
	var new_xform: Variant = Transform3D(Basis(), _center(b)) if is_3d else Transform2D(0.0, _center(b))
	var ur := undo_redo()
	ur.create_action("GodotPilot: Fit collision shape", UndoRedo.MERGE_DISABLE, root)
	ur.add_do_property(cs, "shape", shape)
	ur.add_undo_property(cs, "shape", current)
	ur.add_do_property(cs, "transform", new_xform)
	ur.add_undo_property(cs, "transform", cs.get("transform"))
	ur.commit_action()
	return ok({"path": node_path(cs), "fitted_to": node_path(visual), "shape": (shape as Resource).get_class(), "size": JsonConvert.to_json(b.size), "position": JsonConvert.to_json(_center(b))})


func group_title() -> String:
	return "Physics"


func relevant_classes() -> Array:
	return [
		"CharacterBody2D", "RigidBody2D", "StaticBody2D", "AnimatableBody2D", "Area2D",
		"CharacterBody3D", "RigidBody3D", "StaticBody3D", "AnimatableBody3D", "Area3D",
		"CollisionShape2D", "CollisionShape3D", "CollisionPolygon2D", "CollisionPolygon3D",
		"PinJoint2D", "GrooveJoint2D", "DampedSpringJoint2D", "PinJoint3D", "HingeJoint3D",
	]
