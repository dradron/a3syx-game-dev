@tool
extends RefCounted
## Material Design Light icons for the chat UI (Pictogrammers, via Iconify; Apache License 2.0,
## see icons/LICENSE.md). Outline style, 24 px artwork.
##
## The SVGs are rendered at the exact pixel size needed (so they stay sharp at any editor
## scale) in white, and tinted where they are drawn. The icons folder has a .gdignore, so
## Godot does not import them into the project.

const DIR := "res://addons/godot_pilot/icons/"

static var _cache := {}  # "name@px" -> ImageTexture
static var _width_re: RegEx = null


## The icon `name` (file name without .svg) as a white texture `px` pixels tall.
static func get_icon(name: String, px: int) -> Texture2D:
	var key := "%s@%d" % [name, px]
	if _cache.has(key):
		return _cache[key]
	var svg := FileAccess.get_file_as_string(DIR + name + ".svg")
	if svg == "":
		return null
	# Paint white for tinting: the paths use currentColor (or no fill at all).
	if svg.contains("currentColor"):
		svg = svg.replace("currentColor", "#ffffff")
	else:
		svg = svg.replace("<path ", "<path fill=\"#ffffff\" ")
	# Scale from the artwork's own size (24 px for this set).
	if _width_re == null:
		_width_re = RegEx.create_from_string("<svg[^>]*\\swidth=\"([0-9.]+)")
	var m := _width_re.search(svg)
	var base := float(m.get_string(1)) if m != null else 24.0
	var img := Image.new()
	if img.load_svg_from_string(svg, float(px) / base) != OK:
		return null
	var tex := ImageTexture.create_from_image(img)
	_cache[key] = tex
	return tex


## Draws icon `name` centred on `center` in `ci`, `px` tall, tinted `color`. Snapped to whole
## pixels so the strokes stay crisp.
static func draw(ci: CanvasItem, name: String, center: Vector2, px: int, color: Color) -> void:
	var tex := get_icon(name, px)
	if tex == null:
		return
	var sz := tex.get_size()
	ci.draw_texture(tex, (center - sz * 0.5).round(), color)
