@tool
extends "tool_group.gd"
## Curves and polygons: setting the points of Path2D/Path3D curves and of Polygon2D,
## CollisionPolygon2D, Line2D, LightOccluder2D and NavigationObstacle2D nodes, reading them
## back, generating preset shapes, and tracing a Sprite2D's opaque pixels into collision,
## occluder or Polygon2D nodes. Every change is one undo step.

const MAX_POINTS := 10000
const POLYGON_CLASSES := ["Polygon2D", "CollisionPolygon2D", "Line2D", "LightOccluder2D", "NavigationObstacle2D"]


func get_tools() -> Array:
	var target := s_str("Node path of a Polygon2D, CollisionPolygon2D, Line2D, LightOccluder2D or NavigationObstacle2D.")
	return [
		_tool("set_curve_points", ToolBase.KIND_WRITE,
			"Replace the points of a Path2D/Path3D curve. Points are [x, y] / [x, y, z] or {position, in, out, tilt} with handles relative to the point. smooth computes Catmull-Rom style handles.",
			{
				"path": s_str("Path2D or Path3D node path."),
				"points": s_arr("Curve points in the node's local space.", {}),
				"closed": s_bool("Close the loop (Curve3D.closed when available, otherwise the first point is repeated at the end). Default false."),
				"smooth": s_bool("Compute smooth in/out handles for points that do not give their own (default false)."),
			},
			["path", "points"], _set_curve_points),
		_tool("set_polygon_points", ToolBase.KIND_WRITE,
			"Replace the points of a polygon-like node. For LightOccluder2D its OccluderPolygon2D is edited (created if missing). Points are [[x, y], ...] in the node's local space.",
			{
				"path": target,
				"points": s_arr("Points as [x, y] pairs.", {}),
				"closed": s_bool("Line2D: connect the last point to the first. LightOccluder2D: closed occluder (default true)."),
			},
			["path", "points"], _set_polygon_points),
		_tool("get_points", ToolBase.KIND_READ,
			"Read the points of a Path2D/Path3D curve (with handles) or of a Polygon2D, CollisionPolygon2D, Line2D, LightOccluder2D or NavigationObstacle2D.",
			{"path": s_str("Node path.")},
			["path"], _get_points),
		_tool("collision_from_sprite", ToolBase.KIND_WRITE,
			"Trace a Sprite2D's opaque pixels into polygons (like the Sprite2D editor menu), honouring region, frames, offset, centered and flip. Creates CollisionPolygon2D nodes (siblings when the sprite is under a physics body, else children), a LightOccluder2D sibling, or a textured Polygon2D sibling.",
			{
				"path": s_str("Sprite2D node path."),
				"target": s_enum("What to create (default collision_polygon).", ["collision_polygon", "occluder", "polygon2d"]),
				"epsilon": s_num("Simplification in pixels; larger means fewer points (default 2)."),
				"grow": s_num("Grow (positive) or shrink (negative) the outline in pixels (default 0)."),
				"alpha_threshold": s_num("Pixels with alpha above this count as solid (default 0.1)."),
			},
			["path"], _collision_from_sprite),
		_tool("make_shape_from_preset", ToolBase.KIND_WRITE,
			"Generate a shape's points on a polygon-like node: circle, rect, rounded_rect, star or arc (an open arc on Line2D, a pie slice elsewhere).",
			{
				"path": target.duplicate(),
				"preset": s_enum("Shape.", ["circle", "rect", "rounded_rect", "star", "arc"]),
				"size": s_any("Diameter/size: a number or [width, height] (default 64)."),
				"segments": s_int("Points on curved parts (default 32; star: number of tips, default 5)."),
				"center": s_arr("Center [x, y] (default [0, 0]).", {"type": "number"}),
				"corner_radius": s_num("rounded_rect corner radius (default 25% of the smaller side)."),
				"inner_ratio": s_num("star inner radius as a fraction of the outer (default 0.5)."),
				"start_angle": s_num("arc start in degrees, 0 = +X, clockwise on screen (default 0)."),
				"end_angle": s_num("arc end in degrees (default 180)."),
			},
			["path", "preset"], _make_shape_from_preset),
	]


# ---------------------------------------------------------------- helpers

func _find(args: Dictionary) -> Variant:
	if scene_root() == null:
		return no_scene_error()
	var n := find_node(str(args.get("path", "")))
	if n == null:
		return node_not_found(str(args.get("path", "")))
	return n


static func _vec(v: Variant, dims: int) -> Variant:
	if typeof(v) == TYPE_ARRAY and (v as Array).size() >= dims:
		for x in v:
			if not (typeof(x) == TYPE_INT or typeof(x) == TYPE_FLOAT):
				return null
		if dims == 2:
			return Vector2(float(v[0]), float(v[1]))
		return Vector3(float(v[0]), float(v[1]), float(v[2]))
	if typeof(v) == TYPE_DICTIONARY and v.has("x") and v.has("y"):
		if dims == 2:
			return Vector2(float(v.x), float(v.y))
		if v.has("z"):
			return Vector3(float(v.x), float(v.y), float(v.z))
	return null


static func _points2(v: Variant) -> Variant:
	if typeof(v) != TYPE_ARRAY:
		return null
	var out := PackedVector2Array()
	for p in v:
		var q: Variant = _vec(p, 2)
		if q == null:
			return null
		out.append(q)
	return out


static func _to_json_points(points: Variant) -> Array:
	var out: Array = []
	for p in points:
		out.append([p.x, p.y])
	return out


static func _poly_class(n: Node) -> String:
	for c in POLYGON_CLASSES:
		if n.is_class(c):
			return c
	return ""


# ---------------------------------------------------------------- curves

## Curve contents as plain data, for undo: {points: [[pos, in, out, tilt]], closed}.
static func _curve_data(curve: Resource) -> Dictionary:
	var pts: Array = []
	if curve == null:
		return {"points": pts, "closed": false}
	var is3d := curve is Curve3D
	for i in curve.call("get_point_count"):
		pts.append([curve.call("get_point_position", i), curve.call("get_point_in", i), curve.call("get_point_out", i), curve.call("get_point_tilt", i) if is3d else 0.0])
	return {"points": pts, "closed": bool(curve.get("closed")) if "closed" in curve else false}


## Undo/redo target: rebuilds a curve from _curve_data output.
func _apply_curve(curve: Resource, data: Dictionary) -> void:
	curve.call("clear_points")
	var is3d := curve is Curve3D
	for p in data.points:
		curve.call("add_point", p[0], p[1], p[2])
		if is3d:
			curve.call("set_point_tilt", curve.call("get_point_count") - 1, p[3])
	if "closed" in curve:
		curve.set("closed", data.closed)


func _set_curve_points(args: Dictionary) -> Dictionary:
	var n: Variant = _find(args)
	if typeof(n) == TYPE_DICTIONARY:
		return n
	var node: Node = n
	if not (node is Path2D or node is Path3D):
		return fail("%s is a %s, not a Path2D or Path3D" % [node.name, node.get_class()])
	var dims := 3 if node is Path3D else 2
	if typeof(args.get("points")) != TYPE_ARRAY:
		return fail("points must be an array")
	var zero: Variant = Vector3.ZERO if dims == 3 else Vector2.ZERO
	var pts: Array = []
	var own_handles: Array = []
	for v in args.points:
		var pos: Variant = _vec(v.get("position") if typeof(v) == TYPE_DICTIONARY and v.has("position") else v, dims)
		if pos == null:
			return fail("Bad point %s; use %s or {position, in, out}" % [str(v), "[x, y, z]" if dims == 3 else "[x, y]"])
		var h_in: Variant = zero
		var h_out: Variant = zero
		var tilt := 0.0
		var has_handles := false
		if typeof(v) == TYPE_DICTIONARY:
			for key in ["in", "out"]:
				if v.has(key):
					var h: Variant = _vec(v[key], dims)
					if h == null:
						return fail("Bad '%s' handle in %s" % [key, str(v)])
					has_handles = true
					if key == "in":
						h_in = h
					else:
						h_out = h
			tilt = float(v.get("tilt", 0.0))
		pts.append([pos, h_in, h_out, tilt])
		own_handles.append(has_handles)
	if pts.size() > MAX_POINTS:
		return fail("Too many points (max %d)" % MAX_POINTS)
	var closed: bool = args.get("closed", false)
	var count := pts.size()
	if args.get("smooth", false) and count >= 2:
		for i in count:
			if own_handles[i]:
				continue
			var has_prev := i > 0 or closed
			var has_next := i < count - 1 or closed
			if not (has_prev and has_next):
				continue
			var prev: Variant = pts[(i - 1 + count) % count][0]
			var next: Variant = pts[(i + 1) % count][0]
			var tangent: Variant = (next - prev) / 6.0
			pts[i][1] = -tangent
			pts[i][2] = tangent
	var curve: Resource = node.get("curve")
	var created := curve == null
	if created:
		curve = Curve3D.new() if dims == 3 else Curve2D.new()
	var native_closed := "closed" in curve
	if closed and not native_closed and count >= 2:
		var first: Array = pts[0]
		pts.append([first[0], first[1], first[2], first[3]])
	var new_data := {"points": pts, "closed": closed and native_closed}
	var ur := undo_redo()
	ur.create_action("GodotPilot: Set curve points", UndoRedo.MERGE_DISABLE, scene_root())
	if created:
		_apply_curve(curve, new_data)
		ur.add_do_property(node, "curve", curve)
		ur.add_undo_property(node, "curve", null)
	else:
		ur.add_do_method(self, "_apply_curve", curve, new_data)
		ur.add_undo_method(self, "_apply_curve", curve, _curve_data(curve))
	ur.commit_action()
	var length := float(curve.call("get_baked_length")) if pts.size() >= 2 else 0.0
	return ok({"path": node_path(node), "point_count": curve.call("get_point_count"), "closed": closed, "length": snappedf(length, 0.001)})


# ---------------------------------------------------------------- polygons

## Records one undo step that sets `points` on a polygon-like node. Returns ok/fail.
func _commit_points(node: Node, points: PackedVector2Array, closed: Variant, action: String) -> Dictionary:
	var cls := _poly_class(node)
	if cls == "":
		return fail("%s is a %s; expected one of %s" % [node.name, node.get_class(), ", ".join(POLYGON_CLASSES)])
	if points.size() > MAX_POINTS:
		return fail("Too many points (max %d)" % MAX_POINTS)
	if cls != "Line2D" and points.size() < 3:
		return fail("A %s needs at least 3 points" % cls)
	if cls == "Line2D" and points.size() < 2:
		return fail("A Line2D needs at least 2 points")
	var ur := undo_redo()
	ur.create_action("GodotPilot: " + action, UndoRedo.MERGE_DISABLE, scene_root())
	match cls:
		"Polygon2D":
			var poly := node as Polygon2D
			ur.add_do_property(poly, "polygon", points)
			ur.add_undo_property(poly, "polygon", poly.polygon)
			# UVs and internal polygons only make sense for the old point list.
			if poly.uv.size() > 0 and poly.uv.size() != points.size():
				ur.add_do_property(poly, "uv", PackedVector2Array())
				ur.add_undo_property(poly, "uv", poly.uv)
			if not poly.polygons.is_empty():
				ur.add_do_property(poly, "polygons", [])
				ur.add_undo_property(poly, "polygons", poly.polygons)
		"CollisionPolygon2D":
			ur.add_do_property(node, "polygon", points)
			ur.add_undo_property(node, "polygon", node.get("polygon"))
		"NavigationObstacle2D":
			ur.add_do_property(node, "vertices", points)
			ur.add_undo_property(node, "vertices", node.get("vertices"))
		"Line2D":
			ur.add_do_property(node, "points", points)
			ur.add_undo_property(node, "points", node.get("points"))
			if closed != null and "closed" in node:
				ur.add_do_property(node, "closed", bool(closed))
				ur.add_undo_property(node, "closed", node.get("closed"))
		"LightOccluder2D":
			var lo := node as LightOccluder2D
			var occ := lo.occluder
			if occ == null:
				occ = OccluderPolygon2D.new()
				occ.polygon = points
				occ.closed = true if closed == null else bool(closed)
				ur.add_do_property(lo, "occluder", occ)
				ur.add_undo_property(lo, "occluder", null)
			else:
				ur.add_do_property(occ, "polygon", points)
				ur.add_undo_property(occ, "polygon", occ.polygon)
				if closed != null:
					ur.add_do_property(occ, "closed", bool(closed))
					ur.add_undo_property(occ, "closed", occ.closed)
	ur.commit_action()
	return ok({"path": node_path(node), "type": cls, "point_count": points.size()})


func _set_polygon_points(args: Dictionary) -> Dictionary:
	var n: Variant = _find(args)
	if typeof(n) == TYPE_DICTIONARY:
		return n
	var points: Variant = _points2(args.get("points"))
	if points == null:
		return fail("points must be an array of [x, y] pairs")
	return _commit_points(n, points, args.get("closed"), "Set polygon points")


func _get_points(args: Dictionary) -> Dictionary:
	var n: Variant = _find(args)
	if typeof(n) == TYPE_DICTIONARY:
		return n
	var node: Node = n
	if node is Path2D or node is Path3D:
		var curve: Resource = node.get("curve")
		var pts: Array = []
		var data := _curve_data(curve)
		for p in data.points:
			var entry := {}
			for k in 3:
				var v: Variant = p[k]
				entry[["position", "in", "out"][k]] = [v.x, v.y, v.z] if v is Vector3 else [v.x, v.y]
			if node is Path3D:
				entry["tilt"] = p[3]
			pts.append(entry)
		return ok({"path": node_path(node), "type": node.get_class(), "points": pts, "point_count": pts.size(), "closed": data.closed,
			"length": snappedf(float(curve.call("get_baked_length")), 0.001) if curve != null and pts.size() >= 2 else 0.0})
	var cls := _poly_class(node)
	var out := {"path": node_path(node), "type": cls}
	match cls:
		"Polygon2D", "CollisionPolygon2D":
			out["points"] = _to_json_points(node.get("polygon"))
		"NavigationObstacle2D":
			out["points"] = _to_json_points(node.get("vertices"))
		"Line2D":
			out["points"] = _to_json_points(node.get("points"))
			out["closed"] = node.get("closed") if "closed" in node else false
		"LightOccluder2D":
			var occ := (node as LightOccluder2D).occluder
			out["points"] = _to_json_points(occ.polygon) if occ != null else []
			out["closed"] = occ.closed if occ != null else false
		_:
			return fail("%s is a %s; get_points reads Path2D, Path3D, %s" % [node.name, node.get_class(), ", ".join(POLYGON_CLASSES)])
	out["point_count"] = (out.points as Array).size()
	return ok(out)


# ---------------------------------------------------------------- presets

func _make_shape_from_preset(args: Dictionary) -> Dictionary:
	var n: Variant = _find(args)
	if typeof(n) == TYPE_DICTIONARY:
		return n
	var node: Node = n
	var cls := _poly_class(node)
	if cls == "":
		return fail("%s is a %s; expected one of %s" % [node.name, node.get_class(), ", ".join(POLYGON_CLASSES)])
	var size := Vector2(64, 64)
	var sv: Variant = args.get("size")
	if typeof(sv) == TYPE_INT or typeof(sv) == TYPE_FLOAT:
		size = Vector2(float(sv), float(sv))
	elif sv != null:
		var v2: Variant = _vec(sv, 2)
		if v2 == null:
			return fail("size must be a number or [width, height]")
		size = v2
	if size.x <= 0 or size.y <= 0:
		return fail("size must be positive")
	var center := Vector2.ZERO
	if args.get("center") != null:
		var c: Variant = _vec(args.center, 2)
		if c == null:
			return fail("center must be [x, y]")
		center = c
	var preset := str(args.get("preset", ""))
	var segments := clampi(int(args.get("segments", 5 if preset == "star" else 32)), 3, 1024)
	var half := size / 2.0
	var pts := PackedVector2Array()
	var closed := true
	match preset:
		"circle":
			for i in segments:
				var a := TAU * i / segments
				pts.append(center + Vector2(cos(a), sin(a)) * half)
		"rect":
			pts = PackedVector2Array([center - half, center + Vector2(half.x, -half.y), center + half, center + Vector2(-half.x, half.y)])
		"rounded_rect":
			var r := clampf(float(args.get("corner_radius", minf(size.x, size.y) * 0.25)), 0.0, minf(half.x, half.y))
			var per_corner := maxi(1, segments / 4)
			var corners := [Vector2(half.x - r, half.y - r), Vector2(-half.x + r, half.y - r), Vector2(-half.x + r, -half.y + r), Vector2(half.x - r, -half.y + r)]
			for k in 4:
				var corner: Vector2 = corners[k]
				for i in per_corner + 1:
					var a := PI / 2.0 * (k + float(i) / per_corner)
					var p := center + corner + Vector2(cos(a), sin(a)) * r
					if pts.is_empty() or not pts[pts.size() - 1].is_equal_approx(p):
						pts.append(p)
		"star":
			var ratio := clampf(float(args.get("inner_ratio", 0.5)), 0.01, 1.0)
			for i in segments * 2:
				var a := -PI / 2.0 + PI * i / segments
				var radius := half if i % 2 == 0 else half * ratio
				pts.append(center + Vector2(cos(a), sin(a)) * radius)
		"arc":
			var a0 := deg_to_rad(float(args.get("start_angle", 0.0)))
			var a1 := deg_to_rad(float(args.get("end_angle", 180.0)))
			if is_equal_approx(a0, a1):
				return fail("start_angle and end_angle must differ")
			for i in segments + 1:
				var a := lerpf(a0, a1, float(i) / segments)
				pts.append(center + Vector2(cos(a), sin(a)) * half)
			if cls == "Line2D":
				closed = false
			else:
				pts.append(center)
		_:
			return fail("Unknown preset '%s'; use circle, rect, rounded_rect, star or arc" % preset)
	var r2: Dictionary = _commit_points(node, pts, closed if cls in ["Line2D", "LightOccluder2D"] else null, "Make %s shape" % preset)
	if r2.ok:
		r2.result["preset"] = preset
	return r2


# ---------------------------------------------------------------- sprite tracing

## The sprite's current frame as an Image plus its rect in texture pixels, or an error String.
static func _sprite_image(sprite: Sprite2D) -> Variant:
	var tex := sprite.texture
	if tex == null:
		return "The Sprite2D has no texture"
	var img: Image = tex.get_image()
	if (img == null or img.is_empty()) and tex.resource_path != "" and not tex.resource_path.contains("::"):
		img = Image.load_from_file(tex.resource_path)
	if img == null or img.is_empty():
		return "Could not read the texture's pixels"
	img = img.duplicate()
	if img.is_compressed():
		img.decompress()
	var tex_size := Vector2i(tex.get_size())
	if img.get_size() != tex_size and tex_size.x > 0 and tex_size.y > 0:
		img.resize(tex_size.x, tex_size.y)
	var rect := Rect2(Vector2.ZERO, Vector2(tex_size))
	if sprite.region_enabled:
		rect = sprite.region_rect
	rect.size /= Vector2(sprite.hframes, sprite.vframes)
	rect.position += Vector2(sprite.frame_coords) * rect.size
	var ri := Rect2i(rect).intersection(Rect2i(Vector2i.ZERO, img.get_size()))
	if ri.size.x <= 0 or ri.size.y <= 0:
		return "The sprite's region/frame is outside the texture"
	return [img.get_region(ri), ri]


func _collision_from_sprite(args: Dictionary) -> Dictionary:
	var n: Variant = _find(args)
	if typeof(n) == TYPE_DICTIONARY:
		return n
	if not n is Sprite2D:
		return fail("%s is a %s, not a Sprite2D" % [(n as Node).name, (n as Node).get_class()])
	var sprite: Sprite2D = n
	var root := scene_root()
	var target := str(args.get("target", "collision_polygon"))
	if not target in ["collision_polygon", "occluder", "polygon2d"]:
		return fail("target must be collision_polygon, occluder or polygon2d")
	var got: Variant = _sprite_image(sprite)
	if typeof(got) == TYPE_STRING:
		return fail(got)
	var img: Image = got[0]
	var rect: Rect2i = got[1]
	var bm := BitMap.new()
	bm.create_from_image_alpha(img, clampf(float(args.get("alpha_threshold", 0.1)), 0.0, 1.0))
	var epsilon := maxf(float(args.get("epsilon", 2.0)), 0.01)
	var raw: Array = bm.opaque_to_polygons(Rect2i(Vector2i.ZERO, img.get_size()), epsilon)
	var grow := float(args.get("grow", 0.0))
	var polys: Array[PackedVector2Array] = []
	for p in raw:
		if grow != 0.0:
			for g in Geometry2D.offset_polygon(p, grow):
				if not Geometry2D.is_polygon_clockwise(g):
					polys.append(g)
		elif (p as PackedVector2Array).size() >= 3:
			polys.append(p)
	if polys.is_empty():
		return fail("No opaque pixels found (try a lower alpha_threshold)")

	# Pixel coordinates in the frame -> the sprite's local space (as Sprite2D draws it).
	var size := Vector2(rect.size)
	var dest := sprite.offset - (size / 2.0 if sprite.centered else Vector2.ZERO)
	var local_polys: Array[PackedVector2Array] = []
	for p in polys:
		var lp := PackedVector2Array()
		for v in p:
			var q := v
			if sprite.flip_h:
				q.x = size.x - q.x
			if sprite.flip_v:
				q.y = size.y - q.y
			lp.append(q + dest)
		local_polys.append(lp)

	var parent := sprite.get_parent()
	var as_children := sprite == root or parent == null
	if target == "collision_polygon" and not parent is CollisionObject2D:
		as_children = true
	var holder: Node = sprite if as_children else parent
	var xform := Transform2D.IDENTITY if as_children else sprite.transform
	var base := str(sprite.name)
	var created: Array[Node] = []
	match target:
		"collision_polygon":
			for lp in local_polys:
				var cp := CollisionPolygon2D.new()
				cp.name = base + "Collision"
				cp.polygon = lp
				cp.transform = xform
				created.append(cp)
		"occluder":
			for lp in local_polys:
				var lo := LightOccluder2D.new()
				lo.name = base + "Occluder"
				var occ := OccluderPolygon2D.new()
				occ.polygon = lp
				lo.occluder = occ
				lo.transform = xform
				created.append(lo)
		"polygon2d":
			var pg := Polygon2D.new()
			pg.name = base + "Polygon"
			pg.texture = sprite.texture
			var all := PackedVector2Array()
			var uv := PackedVector2Array()
			var index_lists: Array = []
			for i in local_polys.size():
				var idx := PackedInt32Array()
				for k in local_polys[i].size():
					idx.append(all.size())
					all.append(local_polys[i][k])
					uv.append(polys[i][k] + Vector2(rect.position))
				index_lists.append(idx)
			pg.polygon = all
			pg.uv = uv
			if index_lists.size() > 1:
				pg.polygons = index_lists
			pg.transform = xform
			created.append(pg)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Polygons from sprite", UndoRedo.MERGE_DISABLE, root)
	for c in created:
		ur.add_do_method(holder, "add_child", c, true)
		if not as_children:
			ur.add_do_method(holder, "move_child", c, sprite.get_index() + 1)
		ur.add_do_method(c, "set_owner", root)
		ur.add_do_reference(c)
		ur.add_undo_method(holder, "remove_child", c)
	ur.commit_action()
	var paths: Array = []
	var points := 0
	for c in created:
		paths.append(node_path(c))
	for lp in local_polys:
		points += lp.size()
	var out := {"created": paths, "polygons": local_polys.size(), "points": points}
	if target == "collision_polygon" and not parent is CollisionObject2D:
		out["note"] = "The sprite is not under a physics body, so the CollisionPolygon2D nodes were added as its children; move them under a StaticBody2D/CharacterBody2D/Area2D for them to collide."
	return ok(out)


func group_title() -> String:
	return "Curves and polygons"


func relevant_classes() -> Array:
	return ["Path2D", "Path3D", "Line2D", "Polygon2D", "CollisionPolygon2D", "LightOccluder2D"]
