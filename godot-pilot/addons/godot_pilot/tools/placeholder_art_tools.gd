@tool
extends "tool_group.gd"
## Placeholder art: simple shape textures and animated sprite sheets drawn pixel by pixel,
## noise and gradient textures, and synthesized retro sound effects. Files are imported right
## away and every write is undoable (undo restores or deletes the files).

const SHAPES := ["rect", "rounded_rect", "circle", "triangle", "diamond", "star", "capsule", "arrow"]
const SOUNDS := ["beep", "jump", "coin", "hit", "explosion", "laser", "powerup", "click"]
const NOISE_TYPES := {
	"simplex": FastNoiseLite.TYPE_SIMPLEX,
	"simplex_smooth": FastNoiseLite.TYPE_SIMPLEX_SMOOTH,
	"perlin": FastNoiseLite.TYPE_PERLIN,
	"cellular": FastNoiseLite.TYPE_CELLULAR,
	"value": FastNoiseLite.TYPE_VALUE,
	"value_cubic": FastNoiseLite.TYPE_VALUE_CUBIC,
}
const SHEET_ANIMATIONS := ["pulse", "spin", "bounce", "hue"]
const MAX_SIZE := 2048
## Pixels drawn per call; drawing is done in GDScript, so keep placeholders small.
const MAX_PIXELS := 1048576
const MIX_RATE := 44100
const DEFAULT_DURATION := {"beep": 0.15, "jump": 0.3, "coin": 0.35, "hit": 0.2, "explosion": 0.8, "laser": 0.25, "powerup": 0.6, "click": 0.04}


func get_tools() -> Array:
	var shape := s_enum("Shape (default rect).", SHAPES)
	return [
		_tool("generate_texture", ToolBase.KIND_WRITE,
			"Draw a placeholder PNG: an anti-aliased shape with a fill color (or vertical gradient) and optional outline on a transparent background, then import it.",
			{
				"path": s_str("res:// path ending in .png."),
				"width": s_int("Width in pixels (default 64)."),
				"height": s_int("Height in pixels (default: width)."),
				"shape": shape,
				"fill": s_str("Fill color, e.g. \"#4c9aff\" (default white)."),
				"gradient": s_arr("Vertical gradient [top, bottom] colors instead of fill."),
				"outline_color": s_str("Outline color (default black)."),
				"outline_width": s_num("Outline width in pixels (default 0 = none)."),
				"corner_radius": s_num("Corner radius for rounded_rect (default 20% of the smaller side)."),
				"overwrite": s_bool("Replace an existing file (default false)."),
			},
			["path"], _generate_texture),
		_tool("generate_sprite_sheet", ToolBase.KIND_WRITE,
			"Draw an animated placeholder sprite sheet PNG (frames in a grid) that pulses, spins, bounces or cycles colors. Returns hframes/vframes for setup_animated_sprite or Sprite2D.",
			{
				"path": s_str("res:// path ending in .png."),
				"frame_width": s_int("Frame width in pixels (default 32)."),
				"frame_height": s_int("Frame height (default: frame_width)."),
				"frames": s_int("Number of frames (default 8)."),
				"columns": s_int("Frames per row (default: all in one row up to 8)."),
				"shape": shape.duplicate(),
				"animation": s_enum("Motion (default pulse).", SHEET_ANIMATIONS),
				"colors": s_arr("Fill colors cycled per frame (default one color)."),
				"hue_shift": s_num("Hue change per frame, 0-1 (default 0; hue animation: 1/frames)."),
				"outline_color": s_str("Outline color (default black)."),
				"outline_width": s_num("Outline width in pixels (default 1)."),
				"overwrite": s_bool("Replace an existing file (default false)."),
			},
			["path"], _generate_sprite_sheet),
		_tool("generate_noise_texture", ToolBase.KIND_WRITE,
			"Create a NoiseTexture2D resource (.tres) using FastNoiseLite: clouds, terrain or dissolve masks, optionally seamless, as a normal map or colored by a ramp.",
			{
				"path": s_str("res:// path ending in .tres."),
				"noise_type": s_enum("Noise (default simplex_smooth).", NOISE_TYPES.keys()),
				"frequency": s_num("Noise frequency (default 0.01; higher = smaller features)."),
				"octaves": s_int("Fractal octaves (default 5)."),
				"seed": s_int("Noise seed (default 0)."),
				"width": s_int("Width (default 256)."),
				"height": s_int("Height (default: width)."),
				"seamless": s_bool("Tileable (default false)."),
				"as_normal_map": s_bool("Generate a normal map (default false)."),
				"color_ramp": s_arr("Colors mapped from dark to bright, e.g. [\"#003\", \"#38f\", \"#fff\"]."),
				"overwrite": s_bool("Replace an existing file (default false)."),
			},
			["path"], _generate_noise_texture),
		_tool("generate_gradient_texture", ToolBase.KIND_WRITE,
			"Create a GradientTexture2D resource (.tres) from colors: linear (horizontal, vertical or diagonal), radial or square.",
			{
				"path": s_str("res:// path ending in .tres."),
				"colors": s_arr("Two or more colors, e.g. [\"#000\", \"#fff\"]."),
				"offsets": s_arr("Stop positions 0-1, one per color (default evenly spaced).", {"type": "number"}),
				"fill": s_enum("Fill (default linear).", ["linear", "radial", "square"]),
				"direction": s_enum("Linear direction (default horizontal).", ["horizontal", "vertical", "diagonal"]),
				"width": s_int("Width (default 256)."),
				"height": s_int("Height (default: width)."),
				"overwrite": s_bool("Replace an existing file (default false)."),
			},
			["path", "colors"], _generate_gradient_texture),
		_tool("generate_sound", ToolBase.KIND_WRITE,
			"Synthesize a retro sound effect (16-bit mono WAV): beep, jump, coin, hit, explosion, laser, powerup or click, then import it.",
			{
				"path": s_str("res:// path ending in .wav."),
				"kind": s_enum("Sound kind.", SOUNDS),
				"duration": s_num("Length in seconds (default depends on kind; max 5)."),
				"volume": s_num("Peak volume 0-1 (default 0.6)."),
				"pitch": s_num("Pitch multiplier (default 1.0)."),
				"seed": s_int("Random seed for noise and variation (default 0)."),
				"overwrite": s_bool("Replace an existing file (default false)."),
			},
			["path", "kind"], _generate_sound),
	]


func group_title() -> String:
	return "Placeholder art"


## Never offered by default; reachable through find_tools.
func is_relevant(_project_classes: Dictionary) -> bool:
	return false


# ---------------------------------------------------------------- shared helpers

func _out_check(args: Dictionary, ext: String) -> String:
	var path := str(args.path)
	var err := check_path(path, true)
	if err != "":
		return err
	if path.get_extension().to_lower() != ext:
		return "Path must end with .%s" % ext
	if FileAccess.file_exists(path) and not args.get("overwrite", false):
		return "%s already exists. Pass overwrite=true to replace it." % path
	return ""


static func _color(value: Variant, fallback: Color) -> Variant:
	if value == null:
		return fallback
	var r := JsonConvert.from_json(value, {"type": TYPE_COLOR})
	return r.value if r.ok else "Invalid color '%s'" % str(value)


## Parses a list of colors. Returns an Array of Color or an error String.
static func _colors(list: Variant) -> Variant:
	if typeof(list) != TYPE_ARRAY:
		return "colors must be an array"
	var out: Array = []
	for c in list:
		var col: Variant = _color(c, Color.WHITE)
		if typeof(col) == TYPE_STRING:
			return col
		out.append(col)
	return out


## Imports `paths` now (after any running scan) so they are usable as resources right away.
func _import_now(paths: Array) -> void:
	var efs := EditorInterface.get_resource_filesystem()
	if efs == null:
		return
	var tree := plugin.get_tree()
	var deadline := Time.get_ticks_msec() + 30000
	while efs.is_scanning() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	# A scan picks up new files; wait until the editor knows each one, then (re)import them.
	var known := PackedStringArray()
	while Time.get_ticks_msec() < deadline:
		await tree.process_frame
		known.clear()
		for p in paths:
			if efs.get_file_type(str(p)) != "":
				known.append(str(p))
		if efs.is_scanning():
			continue
		if known.size() == paths.size():
			break
		# scan() is ignored while a previous scan is still finishing, so ask again.
		efs.scan()
	if not known.is_empty():
		efs.reimport_files(known)
	await tree.process_frame


## Records an undo step for an imported asset written after `before` was taken.
func _record_asset(path: String, before: Dictionary, action: String) -> void:
	await _import_now([path])
	record_files(action, before)


# ---------------------------------------------------------------- shape drawing

static func _sd_box(p: Vector2, b: Vector2) -> float:
	var q := p.abs() - b
	return Vector2(maxf(q.x, 0.0), maxf(q.y, 0.0)).length() + minf(maxf(q.x, q.y), 0.0)


static func _sd_ellipse(p: Vector2, ab: Vector2) -> float:
	if absf(ab.x - ab.y) < 0.01:
		return p.length() - ab.x
	var k0 := (p / ab).length()
	var k1 := (p / (ab * ab)).length()
	if k1 < 0.000001:
		return -minf(ab.x, ab.y)
	return k0 * (k0 - 1.0) / k1


## Signed distance to a closed polygon (negative inside).
static func _sd_polygon(p: Vector2, v: PackedVector2Array) -> float:
	var n := v.size()
	var d := (p - v[0]).length_squared()
	var s := 1.0
	var j := n - 1
	for i in n:
		var e := v[j] - v[i]
		var w := p - v[i]
		var b := w - e * clampf(w.dot(e) / e.length_squared(), 0.0, 1.0)
		d = minf(d, b.length_squared())
		var c1 := p.y >= v[i].y
		var c2 := p.y < v[j].y
		var c3 := e.x * w.y > e.y * w.x
		if (c1 and c2 and c3) or (not c1 and not c2 and not c3):
			s = -s
		j = i
	return s * sqrt(d)


## Polygon outline of a shape with half extents h (empty for analytic shapes).
static func _shape_polygon(shape: String, h: Vector2) -> PackedVector2Array:
	match shape:
		"triangle":
			return PackedVector2Array([Vector2(0, -h.y), Vector2(h.x, h.y), Vector2(-h.x, h.y)])
		"diamond":
			return PackedVector2Array([Vector2(0, -h.y), Vector2(h.x, 0), Vector2(0, h.y), Vector2(-h.x, 0)])
		"star":
			var pts := PackedVector2Array()
			for i in 10:
				var a := -PI / 2.0 + i * PI / 5.0
				var r := 1.0 if i % 2 == 0 else 0.45
				pts.append(Vector2(cos(a), sin(a) * 1.05 + 0.08) * r * h)
			return pts
		"arrow":
			return PackedVector2Array([Vector2(-h.x, -0.35 * h.y), Vector2(0.15 * h.x, -0.35 * h.y), Vector2(0.15 * h.x, -h.y),
				Vector2(h.x, 0), Vector2(0.15 * h.x, h.y), Vector2(0.15 * h.x, 0.35 * h.y), Vector2(-h.x, 0.35 * h.y)])
	return PackedVector2Array()


static func _sd_shape(shape: String, p: Vector2, h: Vector2, radius: float, poly: PackedVector2Array) -> float:
	match shape:
		"rect":
			return _sd_box(p, h)
		"rounded_rect":
			var r := clampf(radius, 0.0, minf(h.x, h.y))
			return _sd_box(p, h - Vector2(r, r)) - r
		"capsule":
			var rc := minf(h.x, h.y)
			return _sd_box(p, h - Vector2(rc, rc)) - rc
		"circle":
			return _sd_ellipse(p, h)
	return _sd_polygon(p, poly)


## Draws one shape into an RGBA8 byte buffer (straight alpha) inside the cell at (ox, oy).
## Coverage comes from the signed distance, which gives smooth anti-aliased edges.
static func draw_shape(data: PackedByteArray, img_w: int, cell: Rect2i, shape: String, top: Color, bottom: Color,
		outline: Color, outline_w: float, radius: float, rot: float = 0.0, scale_f: float = 1.0, offset: Vector2 = Vector2.ZERO) -> void:
	var size := Vector2(cell.size)
	var margin := 0.0 if shape == "rect" and is_equal_approx(scale_f, 1.0) and is_zero_approx(rot) else 1.0
	var h := size / 2.0 - Vector2(margin, margin)
	var poly := _shape_polygon(shape, h)
	var center := size / 2.0 + offset
	var cos_r := cos(-rot)
	var sin_r := sin(-rot)
	for y in cell.size.y:
		var fill := top.lerp(bottom, (y + 0.5) / size.y)
		for x in cell.size.x:
			var p := Vector2(x + 0.5, y + 0.5) - center
			p = Vector2(p.x * cos_r - p.y * sin_r, p.x * sin_r + p.y * cos_r) / scale_f
			var d := _sd_shape(shape, p, h, radius, poly) * scale_f
			var cover := clampf(0.5 - d, 0.0, 1.0)
			if cover <= 0.0:
				continue
			var col := fill
			if outline_w > 0.0:
				var inner := clampf(0.5 - (d + outline_w), 0.0, 1.0)
				col = outline.lerp(fill, inner / cover)
			var i := ((cell.position.y + y) * img_w + cell.position.x + x) * 4
			data[i] = col.r8
			data[i + 1] = col.g8
			data[i + 2] = col.b8
			data[i + 3] = clampi(roundi(col.a * cover * 255.0), 0, 255)


func _save_png(data: PackedByteArray, w: int, h: int, path: String, action: String) -> String:
	var img := Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, data)
	var before := snapshot([path, path + ".import"])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var err := img.save_png(ProjectSettings.globalize_path(path))
	if err != OK:
		return "Saving %s failed: %s" % [path, error_string(err)]
	await _record_asset(path, before, action)
	return ""


func _generate_texture(args: Dictionary) -> Dictionary:
	var err := _out_check(args, "png")
	if err != "":
		return fail(err)
	var w := int(args.get("width", 64))
	var h := int(args.get("height", w))
	if w < 1 or h < 1 or w > MAX_SIZE or h > MAX_SIZE or w * h > MAX_PIXELS:
		return fail("Size must be 1-%d per side and at most %d pixels in total" % [MAX_SIZE, MAX_PIXELS])
	var shape := str(args.get("shape", "rect"))
	if not shape in SHAPES:
		return fail("shape must be one of " + ", ".join(SHAPES))
	var top: Variant = _color(args.get("fill"), Color.WHITE)
	var bottom: Variant = top
	if args.has("gradient") and args.gradient != null:
		var g: Variant = _colors(args.gradient)
		if typeof(g) == TYPE_STRING:
			return fail(g)
		if (g as Array).size() != 2:
			return fail("gradient must be [top, bottom]")
		top = g[0]
		bottom = g[1]
	var outline: Variant = _color(args.get("outline_color"), Color.BLACK)
	for c: Variant in [top, outline]:
		if typeof(c) == TYPE_STRING:
			return fail(c)
	var ow := float(args.get("outline_width", 0.0))
	if ow < 0.0 or ow > minf(w, h) / 2.0:
		return fail("outline_width must be between 0 and half the smaller side")
	var radius := float(args.get("corner_radius", minf(w, h) * 0.2))
	var data := PackedByteArray()
	data.resize(w * h * 4)
	draw_shape(data, w, Rect2i(0, 0, w, h), shape, top, bottom, outline, ow, radius)
	var path := str(args.path)
	var serr: String = await _save_png(data, w, h, path, "Generate " + path.get_file())
	if serr != "":
		return fail(serr)
	return ok({"path": path, "width": w, "height": h, "shape": shape, "imported": FileAccess.file_exists(path + ".import")})


func _generate_sprite_sheet(args: Dictionary) -> Dictionary:
	var err := _out_check(args, "png")
	if err != "":
		return fail(err)
	var fw := int(args.get("frame_width", 32))
	var fh := int(args.get("frame_height", fw))
	var frames := int(args.get("frames", 8))
	if frames < 1 or frames > 256:
		return fail("frames must be 1-256")
	var cols := int(args.get("columns", mini(frames, 8)))
	if cols < 1:
		return fail("columns must be at least 1")
	cols = mini(cols, frames)
	var rows := ceili(float(frames) / cols)
	var w := fw * cols
	var h := fh * rows
	if fw < 1 or fh < 1 or w > MAX_SIZE or h > MAX_SIZE or w * h > MAX_PIXELS:
		return fail("Sheet would be %dx%d; keep it within %d per side and %d pixels" % [w, h, MAX_SIZE, MAX_PIXELS])
	var shape := str(args.get("shape", "rect"))
	if not shape in SHAPES:
		return fail("shape must be one of " + ", ".join(SHAPES))
	var anim := str(args.get("animation", "pulse"))
	var colors: Variant = _colors(args.get("colors", ["#4c9aff"]))
	if typeof(colors) == TYPE_STRING:
		return fail(colors)
	if (colors as Array).is_empty():
		return fail("colors must not be empty")
	var outline: Variant = _color(args.get("outline_color"), Color.BLACK)
	if typeof(outline) == TYPE_STRING:
		return fail(outline)
	var ow := float(args.get("outline_width", 1.0))
	var hue_shift := float(args.get("hue_shift", 1.0 / frames if anim == "hue" else 0.0))
	var data := PackedByteArray()
	data.resize(w * h * 4)
	for i in frames:
		var t := float(i) / frames
		var col: Color = colors[i % colors.size()]
		if hue_shift != 0.0:
			col = Color.from_hsv(fposmod(col.h + hue_shift * i, 1.0), col.s, col.v, col.a)
		var rot := 0.0
		var scale_f := 1.0
		var offset := Vector2.ZERO
		match anim:
			"pulse":
				scale_f = 0.8 + 0.2 * (0.5 + 0.5 * cos(t * TAU))
			"spin":
				rot = t * TAU
				scale_f = 0.85
			"bounce":
				scale_f = 0.8
				offset = Vector2(0, -absf(sin(t * PI)) * fh * 0.1 + fh * 0.08)
		var cell := Rect2i((i % cols) * fw, (i / cols) * fh, fw, fh)
		draw_shape(data, w, cell, shape, col, col.darkened(0.25), outline, ow, minf(fw, fh) * 0.2, rot, scale_f, offset)
	var path := str(args.path)
	var serr: String = await _save_png(data, w, h, path, "Generate " + path.get_file())
	if serr != "":
		return fail(serr)
	return ok({"path": path, "width": w, "height": h, "frames": frames, "hframes": cols, "vframes": rows,
		"frame_size": [fw, fh], "note": "Use setup_animated_sprite with sheet=%s, hframes=%d, vframes=%d." % [path, cols, rows]})


# ---------------------------------------------------------------- resource textures

func _save_tres(res: Resource, path: String, action: String) -> String:
	var before := snapshot([path])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var err := ResourceSaver.save(res, path)
	if err != OK:
		return "Saving %s failed: %s" % [path, error_string(err)]
	if res.resource_path != path:
		res.take_over_path(path)
	refresh_file(path)
	record_files(action, before)
	return ""


static func _size_args(args: Dictionary, default_size: int) -> Variant:
	var w := int(args.get("width", default_size))
	var h := int(args.get("height", w))
	if w < 1 or h < 1 or w > 4096 or h > 4096:
		return "width and height must be 1-4096"
	return Vector2i(w, h)


func _generate_noise_texture(args: Dictionary) -> Dictionary:
	var err := _out_check(args, "tres")
	if err != "":
		return fail(err)
	var size: Variant = _size_args(args, 256)
	if typeof(size) == TYPE_STRING:
		return fail(size)
	var type := str(args.get("noise_type", "simplex_smooth"))
	if not NOISE_TYPES.has(type):
		return fail("noise_type must be one of " + ", ".join(NOISE_TYPES.keys()))
	var noise := FastNoiseLite.new()
	noise.noise_type = NOISE_TYPES[type]
	noise.frequency = float(args.get("frequency", 0.01))
	noise.seed = int(args.get("seed", 0))
	noise.fractal_octaves = clampi(int(args.get("octaves", 5)), 1, 10)
	var tex := NoiseTexture2D.new()
	tex.width = size.x
	tex.height = size.y
	tex.seamless = bool(args.get("seamless", false))
	tex.as_normal_map = bool(args.get("as_normal_map", false))
	tex.noise = noise
	if args.has("color_ramp") and args.color_ramp != null:
		var cols: Variant = _colors(args.color_ramp)
		if typeof(cols) == TYPE_STRING:
			return fail(cols)
		if (cols as Array).size() < 2:
			return fail("color_ramp needs at least two colors")
		tex.color_ramp = _gradient(cols, [])
	var path := str(args.path)
	var serr := _save_tres(tex, path, "Generate " + path.get_file())
	if serr != "":
		return fail(serr)
	return ok({"path": path, "type": "NoiseTexture2D", "noise_type": type, "size": [size.x, size.y]})


static func _gradient(colors: Array, offsets: Array) -> Gradient:
	var g := Gradient.new()
	var offs := PackedFloat32Array()
	for i in colors.size():
		offs.append(float(offsets[i]) if i < offsets.size() else float(i) / maxi(colors.size() - 1, 1))
	g.offsets = offs
	g.colors = PackedColorArray(colors)
	return g


func _generate_gradient_texture(args: Dictionary) -> Dictionary:
	var err := _out_check(args, "tres")
	if err != "":
		return fail(err)
	var size: Variant = _size_args(args, 256)
	if typeof(size) == TYPE_STRING:
		return fail(size)
	var cols: Variant = _colors(args.colors)
	if typeof(cols) == TYPE_STRING:
		return fail(cols)
	if (cols as Array).size() < 2:
		return fail("Pass at least two colors")
	var offsets: Array = args.get("offsets", []) if typeof(args.get("offsets")) == TYPE_ARRAY else []
	if not offsets.is_empty():
		if offsets.size() != (cols as Array).size():
			return fail("offsets needs one value per color")
		for o in offsets:
			if typeof(o) not in [TYPE_INT, TYPE_FLOAT] or float(o) < 0.0 or float(o) > 1.0:
				return fail("offsets must be numbers between 0 and 1")
	var tex := GradientTexture2D.new()
	tex.gradient = _gradient(cols, offsets)
	tex.width = size.x
	tex.height = size.y
	var fill := str(args.get("fill", "linear"))
	match fill:
		"radial", "square":
			tex.fill = GradientTexture2D.FILL_RADIAL if fill == "radial" else GradientTexture2D.FILL_SQUARE
			tex.fill_from = Vector2(0.5, 0.5)
			tex.fill_to = Vector2(1.0, 0.5)
		_:
			tex.fill = GradientTexture2D.FILL_LINEAR
			match str(args.get("direction", "horizontal")):
				"vertical":
					tex.fill_from = Vector2(0, 0)
					tex.fill_to = Vector2(0, 1)
				"diagonal":
					tex.fill_from = Vector2(0, 0)
					tex.fill_to = Vector2(1, 1)
				_:
					tex.fill_from = Vector2(0, 0)
					tex.fill_to = Vector2(1, 0)
	var path := str(args.path)
	var serr := _save_tres(tex, path, "Generate " + path.get_file())
	if serr != "":
		return fail(serr)
	return ok({"path": path, "type": "GradientTexture2D", "fill": fill, "size": [size.x, size.y], "stops": (cols as Array).size()})


# ---------------------------------------------------------------- sound

static func _square(phase: float) -> float:
	return 1.0 if fposmod(phase, 1.0) < 0.5 else -1.0


static func _saw(phase: float) -> float:
	return fposmod(phase, 1.0) * 2.0 - 1.0


## Synthesizes `kind` as float samples in -1..1.
static func synthesize(kind: String, duration: float, pitch: float, seed_value: int) -> PackedFloat32Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var n := maxi(1, int(duration * MIX_RATE))
	var out := PackedFloat32Array()
	out.resize(n)
	var phase := 0.0
	var phase2 := 0.0
	var low := 0.0
	var vib := rng.randf_range(5.0, 7.0)
	for i in n:
		var t := float(i) / n
		var sec := float(i) / MIX_RATE
		var s := 0.0
		match kind:
			"beep":
				phase += 880.0 * pitch / MIX_RATE
				s = sin(phase * TAU) * 0.7 + _square(phase) * 0.3
				s *= 1.0 if t < 0.7 else (1.0 - t) / 0.3
			"jump":
				phase += (260.0 + 520.0 * pow(t, 0.7)) * pitch / MIX_RATE
				s = _square(phase) * 0.6 * (1.0 - t)
			"coin":
				phase += (988.0 if t < 0.25 else 1319.0) * pitch / MIX_RATE
				s = _square(phase) * 0.5 * (1.0 if t < 0.25 else pow(1.0 - (t - 0.25) / 0.75, 1.5))
			"hit":
				phase += 180.0 * (1.0 - t * 0.6) * pitch / MIX_RATE
				s = (rng.randf_range(-1.0, 1.0) * 0.7 + _square(phase) * 0.4) * exp(-t * 8.0)
			"explosion":
				var cutoff := 0.35 * (1.0 - t) + 0.02
				low += cutoff * (rng.randf_range(-1.0, 1.0) - low)
				s = clampf(low * 2.5, -1.0, 1.0) * exp(-t * 4.0)
			"laser":
				phase += (1400.0 * pow(1.0 - t, 2.0) + 150.0) * pitch / MIX_RATE
				s = _saw(phase) * 0.6 * (1.0 - t)
			"powerup":
				var step := floorf(t * 6.0) / 4.0
				phase += 330.0 * pow(2.0, step) * pitch * (1.0 + 0.01 * sin(sec * TAU * vib)) / MIX_RATE
				s = _square(phase) * 0.45 * sqrt(1.0 - t)
			"click":
				phase2 += 2000.0 * pitch / MIX_RATE
				s = rng.randf_range(-1.0, 1.0) * 0.5 * exp(-t * 30.0) + sin(phase2 * TAU) * exp(-t * 20.0)
		# Short fades at both ends avoid clicks.
		var edge := minf(sec / 0.003, (n - i) / (MIX_RATE * 0.005))
		out[i] = clampf(s * minf(edge, 1.0), -1.0, 1.0)
	return out


func _generate_sound(args: Dictionary) -> Dictionary:
	var err := _out_check(args, "wav")
	if err != "":
		return fail(err)
	var kind := str(args.kind)
	if not kind in SOUNDS:
		return fail("kind must be one of " + ", ".join(SOUNDS))
	var duration := float(args.get("duration", DEFAULT_DURATION[kind]))
	if duration <= 0.0 or duration > 5.0:
		return fail("duration must be between 0 and 5 seconds")
	var volume := clampf(float(args.get("volume", 0.6)), 0.0, 1.0)
	var pitch := float(args.get("pitch", 1.0))
	if pitch <= 0.05 or pitch > 8.0:
		return fail("pitch must be between 0.05 and 8")
	var samples := synthesize(kind, duration, pitch, int(args.get("seed", 0)))
	var bytes := PackedByteArray()
	bytes.resize(samples.size() * 2)
	for i in samples.size():
		bytes.encode_s16(i * 2, roundi(samples[i] * volume * 32767.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = MIX_RATE
	wav.stereo = false
	wav.data = bytes
	var path := str(args.path)
	var before := snapshot([path, path + ".import"])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var serr := wav.save_to_wav(ProjectSettings.globalize_path(path))
	if serr != OK:
		return fail("Saving %s failed: %s" % [path, error_string(serr)])
	await _record_asset(path, before, "Generate " + path.get_file())
	return ok({"path": path, "kind": kind, "duration": snappedf(float(samples.size()) / MIX_RATE, 0.001), "mix_rate": MIX_RATE,
		"imported": FileAccess.file_exists(path + ".import")})
