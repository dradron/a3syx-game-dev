@tool
extends RefCounted
## Material Symbols icons for the chat UI (Google, Apache License 2.0; see icons/LICENSE.txt).
## Style: Outlined, Fill 0, Weight 100, Grade -25, Optical size 20 px.
##
## The SVGs are rendered at the exact pixel size needed (so they stay sharp at any editor
## scale) in white, and tinted where they are drawn. The icons folder has a .gdignore, so
## Godot does not import them into the project.

const DIR := "res://addons/godot_pilot/icons/"

static var _cache := {}  # "name@px" -> ImageTexture


## The icon `name` (file name without .svg) as a white texture `px` pixels tall.
static func get_icon(name: String, px: int) -> Texture2D:
	var key := "%s@%d" % [name, px]
	if _cache.has(key):
		return _cache[key]
	var svg := FileAccess.get_file_as_string(DIR + name + ".svg")
	if svg == "":
		return null
	# Material Symbols paths have no fill (black by default); paint them white for tinting.
	svg = svg.replace("<path ", "<path fill=\"#ffffff\" ")
	var img := Image.new()
	if img.load_svg_from_string(svg, float(px) / 20.0) != OK:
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
