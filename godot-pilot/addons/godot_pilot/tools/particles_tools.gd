@tool
extends "tool_group.gd"
## Particles: creating GPU/CPU particle emitters from presets (fire, smoke, sparks...), tuning
## their parameters with one set of names for every particle node type, and converting between
## GPU and CPU particles. Undoable.

## Presets in 3D units (meters, y up). 2D emitters scale them by PX_PER_M and flip y.
const PRESETS := {
	"fire": {"amount": 40, "lifetime": 1.0, "direction": [0, 1, 0], "spread": 15.0, "velocity": [0.8, 1.5], "gravity": [0, 1.0, 0],
		"size": [0.3, 0.5], "curve": "shrink", "ramp": ["#fff3b0", "#ffb030", "#ff4010c0", "#40100000"], "shape": "sphere", "radius": 0.15},
	"smoke": {"amount": 24, "lifetime": 2.5, "direction": [0, 1, 0], "spread": 20.0, "velocity": [0.4, 0.8], "gravity": [0, 0.3, 0],
		"size": [0.4, 0.8], "curve": "grow", "ramp": ["#6e6e6eb0", "#9a9a9a60", "#c0c0c000"], "shape": "sphere", "radius": 0.2},
	"sparks": {"amount": 30, "lifetime": 0.6, "direction": [0, 1, 0], "spread": 60.0, "velocity": [3.0, 6.0], "gravity": [0, -9.8, 0],
		"size": [0.05, 0.1], "curve": "shrink", "ramp": ["#ffffe0", "#ffd040", "#ff600000"], "shape": "point"},
	"rain": {"amount": 200, "lifetime": 1.2, "direction": [0, -1, 0], "spread": 2.0, "velocity": [8.0, 10.0], "gravity": [0, -9.8, 0],
		"size": [0.03, 0.05], "curve": "flat", "ramp": ["#a0c8ffc0", "#a0c8ff80"], "shape": "box", "extents": [5.0, 0.1, 5.0]},
	"snow": {"amount": 150, "lifetime": 5.0, "direction": [0, -1, 0], "spread": 30.0, "velocity": [0.3, 0.6], "gravity": [0, -0.5, 0],
		"size": [0.05, 0.12], "curve": "flat", "ramp": ["#ffffff", "#ffffffe0", "#ffffff00"], "shape": "box", "extents": [5.0, 0.1, 5.0]},
	"explosion": {"amount": 60, "lifetime": 0.8, "one_shot": true, "explosiveness": 1.0, "direction": [0, 1, 0], "spread": 180.0, "velocity": [3.0, 6.0],
		"gravity": [0, -2.0, 0], "size": [0.2, 0.5], "curve": "shrink", "ramp": ["#ffffff", "#ffd060", "#ff5020", "#30303000"], "shape": "sphere", "radius": 0.1},
	"magic": {"amount": 40, "lifetime": 1.5, "direction": [0, 1, 0], "spread": 180.0, "velocity": [0.2, 0.6], "gravity": [0, 0.5, 0],
		"size": [0.05, 0.15], "curve": "pulse", "ramp": ["#e0b0ff", "#a060ff", "#4020ff00"], "shape": "sphere_surface", "radius": 0.5},
	"dust": {"amount": 16, "lifetime": 1.2, "direction": [0, 1, 0], "spread": 70.0, "velocity": [0.3, 0.8], "gravity": [0, -0.5, 0],
		"size": [0.1, 0.25], "curve": "grow", "ramp": ["#b09a7ca0", "#b09a7c00"], "shape": "box", "extents": [0.3, 0.05, 0.3]},
	"confetti": {"amount": 80, "lifetime": 3.0, "direction": [0, 1, 0], "spread": 45.0, "velocity": [4.0, 7.0], "gravity": [0, -4.0, 0],
		"size": [0.06, 0.1], "curve": "flat", "ramp": ["#ffffff", "#ffffff", "#ffffff00"], "initial_ramp": ["#ff4040", "#ffd040", "#40ff60", "#40a0ff", "#ff40ff"],
		"shape": "box", "extents": [0.3, 0.05, 0.3]},
}
const PX_PER_M := 100.0
## Size of the generated soft-dot texture used by 2D presets, in pixels.
const DOT_PX := 32
const CURVES := {"shrink": [1.0, 0.0], "grow": [0.3, 1.0], "flat": [1.0, 1.0], "pulse": [0.0, 1.0, 0.0]}
const SHAPES := ["point", "sphere", "sphere_surface", "box"]
const NODE_PROPS := ["amount", "lifetime", "one_shot", "explosiveness", "emitting", "preprocess", "speed_scale", "randomness"]
const PARAM_KEYS := ["direction", "spread", "initial_velocity", "gravity", "scale", "scale_curve", "color", "color_ramp",
	"color_initial_ramp", "hue_variation", "emission_shape", "emission_radius", "emission_extents", "texture"]
const CONVERSIONS := {
	"GPUParticles2D": "CPUParticles2D", "GPUParticles3D": "CPUParticles3D",
	"CPUParticles2D": "GPUParticles2D", "CPUParticles3D": "GPUParticles3D",
}


func get_tools() -> Array:
	return [
		_tool("create_particles", ToolBase.KIND_WRITE,
			"Add a ready-to-use particle emitter from a preset (fire, smoke, sparks, rain, snow, explosion, magic, dust, confetti) with colors, gravity, emission shape and size curve set up. 3D emitters get a billboard quad.",
			{
				"preset": s_enum("Effect preset.", PRESETS.keys()),
				"dimension": s_enum("2d (default) or 3d.", ["2d", "3d"]),
				"gpu": s_bool("GPUParticles (default true) or CPUParticles."),
				"parent": s_str("Parent node path (default: scene root)."),
				"position": s_arr("Position [x, y] or [x, y, z].", {"type": "number"}),
				"name": s_str("Node name (default from the preset, e.g. FireParticles)."),
				"amount": s_int("Particle count (default from the preset)."),
				"one_shot": s_bool("Emit once instead of continuously (default from the preset)."),
			},
			["preset"], _create_particles),
		_tool("set_particles_params", ToolBase.KIND_WRITE,
			"Change particle parameters on GPU or CPU particles with the same names. Node: amount, lifetime, one_shot, explosiveness, emitting, preprocess, speed_scale, randomness. Look: direction [x,y(,z)], spread, initial_velocity [min,max], gravity [x,y(,z)], scale [min,max], scale_curve (shrink/grow/flat/pulse or [numbers]), color, color_ramp [\"#hex\",...], color_initial_ramp, hue_variation [min,max], emission_shape (point/sphere/sphere_surface/box), emission_radius, emission_extents, texture (2D).",
			{
				"path": s_str("GPUParticles2D/3D or CPUParticles2D/3D node path."),
				"params": s_obj("Parameters to set, e.g. {\"amount\": 50, \"color_ramp\": [\"#ffffff\", \"#ff000000\"]}."),
			},
			["path", "params"], _set_params),
		_tool("convert_particles", ToolBase.KIND_WRITE,
			"Replace a particle node with its GPU or CPU counterpart, converting its settings (uses Godot's convert_from_particles). Children, groups and signal connections move over.",
			{
				"path": s_str("Particle node path."),
				"to": s_enum("Target kind.", ["cpu", "gpu"]),
			},
			["path", "to"], _convert),
	]


# ---------------------------------------------------------------- create

func _create_particles(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var preset_name := str(args.preset)
	if not PRESETS.has(preset_name):
		return fail("Unknown preset '%s'; use one of %s" % [preset_name, ", ".join(PRESETS.keys())])
	var is3d := str(args.get("dimension", "2d")) == "3d"
	var gpu := bool(args.get("gpu", true))
	var parent := find_node(str(args.get("parent", ".")))
	if parent == null:
		return node_not_found(str(args.get("parent", ".")))
	var cls := ("GPUParticles" if gpu else "CPUParticles") + ("3D" if is3d else "2D")
	var node: Node = ClassDB.instantiate(cls)
	node.name = str(args.get("name", preset_name.capitalize() + "Particles"))
	var p: Dictionary = PRESETS[preset_name]
	var params := _preset_params(p, is3d)
	if args.has("amount"):
		params["amount"] = maxi(1, int(args.amount))
	if args.has("one_shot"):
		params["one_shot"] = bool(args.one_shot)
	var changes: Variant = _collect(node, params)
	if typeof(changes) == TYPE_STRING:
		node.free()
		return fail(changes)
	for c: Array in changes:
		(c[0] as Object).set(c[1], c[2])
	_finish_look(node, p, is3d)
	if args.has("position"):
		var r := JsonConvert.from_json(args.position, {"type": TYPE_VECTOR3 if is3d else TYPE_VECTOR2})
		if not r.ok:
			node.free()
			return fail("position: " + r.error)
		node.set("position", r.value)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add %s particles" % preset_name, UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(parent, "add_child", node, true)
	ur.add_do_method(node, "set_owner", root)
	ur.add_do_reference(node)
	ur.add_undo_method(parent, "remove_child", node)
	ur.commit_action()
	return ok({"path": node_path(node), "type": cls, "preset": preset_name, "amount": node.get("amount"), "lifetime": node.get("lifetime"), "one_shot": node.get("one_shot")})


## Converts a preset to set_particles_params values in the node's units.
static func _preset_params(p: Dictionary, is3d: bool) -> Dictionary:
	var k := 1.0 if is3d else PX_PER_M
	var out := {
		"amount": p.amount, "lifetime": p.lifetime, "one_shot": p.get("one_shot", false),
		"explosiveness": p.get("explosiveness", 0.0), "spread": p.spread,
		"direction": _units(p.direction, 1.0, is3d),
		"gravity": _units(p.gravity, k, is3d),
		"initial_velocity": [p.velocity[0] * k, p.velocity[1] * k],
		# 3D quads are 1 m wide, so scale is the size in meters; 2D scales the soft-dot texture.
		"scale": [p.size[0] * k / (1.0 if is3d else DOT_PX), p.size[1] * k / (1.0 if is3d else DOT_PX)],
		"scale_curve": p.curve,
		"color_ramp": p.ramp,
		"emission_shape": p.shape,
	}
	if p.has("initial_ramp"):
		out["color_initial_ramp"] = p.initial_ramp
	if p.has("radius"):
		out["emission_radius"] = p.radius * k
	if p.has("extents"):
		out["emission_extents"] = _units(p.extents, k, is3d).map(func(v: float) -> float: return absf(v))
	return out


## [x, y, z] in meters -> node units: 3D keeps it, 2D drops z and flips y (2D y points down).
static func _units(v: Array, k: float, is3d: bool) -> Array:
	if is3d:
		return [v[0] * k, v[1] * k, v[2] * k]
	return [v[0] * k, -v[1] * k]


## Texture / draw pass and culling bounds for a freshly created emitter.
func _finish_look(node: Node, p: Dictionary, is3d: bool) -> void:
	var dot := _soft_dot(64 if is3d else DOT_PX)
	if is3d:
		var mesh := QuadMesh.new()
		mesh.size = Vector2.ONE
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		mat.vertex_color_use_as_albedo = true
		mat.albedo_texture = dot
		mesh.material = mat
		node.set("draw_pass_1" if node is GPUParticles3D else "mesh", mesh)
	else:
		node.set("texture", dot)
	if node is GPUParticles2D or node is GPUParticles3D:
		# Rough reach of a particle, so the default culling box does not hide big effects.
		var t: float = p.lifetime
		var g: float = Vector3(p.gravity[0], p.gravity[1], p.gravity[2]).length()
		var ext: Array = p.get("extents", [p.get("radius", 0.0), p.get("radius", 0.0), p.get("radius", 0.0)])
		var reach: float = p.velocity[1] * t + 0.5 * g * t * t + maxf(absf(ext[0]), absf(ext[2])) + p.size[1]
		if is3d:
			node.set("visibility_aabb", AABB(Vector3.ONE * -reach, Vector3.ONE * reach * 2.0))
		else:
			var r := reach * PX_PER_M
			node.set("visibility_rect", Rect2(-r, -r, r * 2.0, r * 2.0))


## A white radial dot that fades to transparent at the edge.
static func _soft_dot(px: int) -> GradientTexture2D:
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.45, 1.0])
	g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.8), Color(1, 1, 1, 0)])
	var tex := GradientTexture2D.new()
	tex.gradient = g
	tex.width = px
	tex.height = px
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(0.5, 0.0)
	return tex


# ---------------------------------------------------------------- parameters

func _set_params(args: Dictionary) -> Dictionary:
	if scene_root() == null:
		return no_scene_error()
	var node := find_node(str(args.path))
	if node == null:
		return node_not_found(str(args.path))
	if not CONVERSIONS.has(node.get_class()):
		return fail("%s is a %s, not a GPU/CPU particles node" % [node.name, node.get_class()])
	if typeof(args.get("params")) != TYPE_DICTIONARY or (args.params as Dictionary).is_empty():
		return fail("params must be a non-empty object")
	var changes: Variant = _collect(node, args.params)
	if typeof(changes) == TYPE_STRING:
		return fail(changes)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Particle params " + str(node.name), UndoRedo.MERGE_DISABLE, scene_root())
	for c: Array in changes:
		var obj: Object = c[0]
		ur.add_do_property(obj, c[1], c[2])
		ur.add_undo_property(obj, c[1], obj.get(c[1]))
		if c[2] is Resource:
			ur.add_do_reference(c[2])
	ur.commit_action()
	return ok({"path": node_path(node), "changed": (args.params as Dictionary).keys()})


## Translates abstract params into [object, property, value] changes for this node type.
## Returns an Array of changes, or an error String.
func _collect(node: Node, params: Dictionary) -> Variant:
	var gpu := node is GPUParticles2D or node is GPUParticles3D
	var is3d := node is GPUParticles3D or node is CPUParticles3D
	var changes: Array = []
	var mat: ParticleProcessMaterial = null
	if gpu:
		var pm: Material = node.get("process_material")
		if pm != null and not pm is ParticleProcessMaterial:
			if params.keys().any(func(k: String) -> bool: return k in PARAM_KEYS and k != "texture"):
				return "%s uses a %s process material; only node properties can be set" % [node.name, pm.get_class()]
		mat = pm as ParticleProcessMaterial
		if mat == null:
			mat = ParticleProcessMaterial.new()
			if not is3d:
				mat.particle_flag_disable_z = true
				mat.gravity = Vector3(0, 98, 0)
			changes.append([node, "process_material", mat])
	# Look parameters live on the process material (GPU) or on the node itself (CPU).
	var target: Object = mat if gpu else node
	var vec_type := TYPE_VECTOR3 if is3d else TYPE_VECTOR2
	for key: String in params:
		var v: Variant = params[key]
		if key in NODE_PROPS:
			var r := JsonConvert.convert_for(node, key, v)
			if not r.ok:
				return "%s: %s" % [key, r.error]
			var val: Variant = r.value
			if key == "amount" and int(val) < 1:
				return "amount must be at least 1"
			if key == "lifetime" and float(val) <= 0.0:
				return "lifetime must be positive"
			changes.append([node, key, val])
			continue
		match key:
			"direction", "gravity":
				var r2 := JsonConvert.from_json(v, {"type": vec_type})
				if not r2.ok:
					return "%s: %s" % [key, r2.error]
				var vec: Variant = r2.value
				if gpu and not is3d:
					vec = Vector3(vec.x, vec.y, 0.0)
				changes.append([target, key, vec])
			"spread":
				changes.append([target, "spread", clampf(float(v), 0.0, 180.0)])
			"initial_velocity", "scale", "hue_variation":
				var pair := _pair(v)
				if pair.is_empty():
					return "%s must be a number or [min, max]" % key
				var prop := key
				if key == "scale" and not gpu:
					prop = "scale_amount"
				changes.append([target, prop + "_min", pair[0]])
				changes.append([target, prop + "_max", pair[1]])
			"scale_curve":
				var curve := _curve(v)
				if curve == null:
					return "scale_curve must be shrink, grow, flat, pulse or an array of numbers"
				if gpu:
					var ct := CurveTexture.new()
					ct.curve = curve
					changes.append([target, "scale_curve", ct])
				else:
					changes.append([target, "scale_amount_curve", curve])
			"color":
				var rc := JsonConvert.from_json(v, {"type": TYPE_COLOR})
				if not rc.ok:
					return "color: " + rc.error
				changes.append([target, "color", rc.value])
			"color_ramp", "color_initial_ramp":
				var grad: Variant = null
				if v != null and not (typeof(v) == TYPE_ARRAY and (v as Array).is_empty()):
					grad = _gradient(v)
					if typeof(grad) == TYPE_STRING:
						return "%s: %s" % [key, grad]
					if gpu:
						var gt := GradientTexture1D.new()
						gt.gradient = grad
						grad = gt
				changes.append([target, key, grad])
			"emission_shape":
				var idx := SHAPES.find(str(v))
				if idx < 0:
					return "emission_shape must be one of " + ", ".join(SHAPES)
				# point, sphere, sphere_surface and box share values 0..3 in every particle class
				# (CPUParticles2D calls the box a rectangle).
				changes.append([target, "emission_shape", idx])
			"emission_radius":
				changes.append([target, "emission_sphere_radius", maxf(0.0, float(v))])
			"emission_extents":
				var re := JsonConvert.from_json(v, {"type": vec_type})
				if not re.ok:
					return "emission_extents: " + re.error
				var ext: Variant = re.value
				if node is CPUParticles2D:
					changes.append([target, "emission_rect_extents", ext])
				else:
					changes.append([target, "emission_box_extents", ext if is3d else Vector3(ext.x, ext.y, 1.0)])
			"texture":
				if is3d:
					return "texture applies to 2D particles; 3D particles draw a mesh (draw_pass_1 / mesh)"
				var tex: Texture2D = null
				if v != null and str(v) != "":
					var perr := check_path(str(v))
					if perr != "" or not ResourceLoader.exists(str(v)):
						return "texture: cannot load %s" % v
					tex = load(str(v)) as Texture2D
					if tex == null:
						return "texture: %s is not a texture" % v
				changes.append([node, "texture", tex])
			_:
				return "Unknown parameter '%s'. Known: %s" % [key, ", ".join(NODE_PROPS + PARAM_KEYS)]
	return changes


static func _pair(v: Variant) -> Array:
	if typeof(v) in [TYPE_INT, TYPE_FLOAT]:
		return [float(v), float(v)]
	if typeof(v) == TYPE_ARRAY and (v as Array).size() == 2 and typeof(v[0]) in [TYPE_INT, TYPE_FLOAT] and typeof(v[1]) in [TYPE_INT, TYPE_FLOAT]:
		return [minf(v[0], v[1]), maxf(v[0], v[1])]
	return []


static func _curve(v: Variant) -> Curve:
	var pts: Array = []
	if typeof(v) == TYPE_STRING and CURVES.has(v):
		pts = CURVES[v]
	elif typeof(v) == TYPE_ARRAY and (v as Array).size() >= 2:
		for x in v:
			if typeof(x) not in [TYPE_INT, TYPE_FLOAT]:
				return null
			pts.append(float(x))
	else:
		return null
	var curve := Curve.new()
	curve.max_value = maxf(1.0, pts.max())
	for i in pts.size():
		curve.add_point(Vector2(float(i) / (pts.size() - 1), pts[i]))
	return curve


## Evenly spaced gradient from a list of colors, or an error String.
static func _gradient(v: Variant) -> Variant:
	if typeof(v) != TYPE_ARRAY:
		return "expected an array of colors like [\"#ffffff\", \"#ff000000\"]"
	var colors := PackedColorArray()
	var offsets := PackedFloat32Array()
	var n := (v as Array).size()
	for i in n:
		var r := JsonConvert.from_json(v[i], {"type": TYPE_COLOR})
		if not r.ok:
			return r.error
		colors.append(r.value)
		offsets.append(0.0 if n == 1 else float(i) / (n - 1))
	var g := Gradient.new()
	g.offsets = offsets
	g.colors = colors
	return g


# ---------------------------------------------------------------- convert

func _convert(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var old := find_node(str(args.path))
	if old == null:
		return node_not_found(str(args.path))
	var cls := old.get_class()
	if not CONVERSIONS.has(cls):
		return fail("%s is a %s, not a GPU/CPU particles node" % [old.name, cls])
	var to := str(args.to)
	if not to in ["cpu", "gpu"]:
		return fail("to must be cpu or gpu")
	if cls.begins_with("GPU" if to == "gpu" else "CPU"):
		return fail("%s is already a %s" % [old.name, cls])
	if old == root:
		return fail("Cannot convert the scene root")
	if old.get_script() != null:
		return fail("%s has a script attached; converting would drop it" % old.name)
	var target_cls: String = CONVERSIONS[cls]
	var node: Node = ClassDB.instantiate(target_cls)
	if not node.has_method("convert_from_particles"):
		node.free()
		return fail("This Godot version cannot convert to %s" % target_cls)
	node.call("convert_from_particles", old)
	node.name = old.name
	for prop in ["transform", "visible", "modulate", "self_modulate", "z_index", "material", "texture", "material_override", "cast_shadow", "layers"]:
		if not (prop in old and prop in node):
			continue
		var src: Variant = old.get(prop)
		# Keep resources the conversion already produced; copy plain values as they are.
		if typeof(src) != TYPE_OBJECT or node.get(prop) == null:
			node.set(prop, src)
	# 3D: the drawn mesh lives in draw_pass_1 (GPU) or mesh (CPU).
	if old is GPUParticles3D and node.get("mesh") == null:
		node.set("mesh", old.get("draw_pass_1"))
	elif old is CPUParticles3D and node.get("draw_pass_1") == null:
		node.set("draw_pass_1", old.get("mesh"))
	EditorInterface.get_selection().remove_node(old)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Convert %s to %s" % [old.name, target_cls], UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(old, "replace_by", node, true)
	ur.add_undo_method(node, "replace_by", old, true)
	ur.add_do_reference(node)
	ur.add_undo_reference(old)
	ur.commit_action()
	return ok({"path": node_path(node), "type": target_cls, "amount": node.get("amount")})


func group_title() -> String:
	return "Particles"


func relevant_classes() -> Array:
	return ["GPUParticles2D", "GPUParticles3D", "CPUParticles2D", "CPUParticles3D"]
