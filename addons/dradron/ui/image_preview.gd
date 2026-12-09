@tool
extends RefCounted
## Click-to-enlarge for images in the chat (sent pictures, attachments, tool screenshots): a
## large preview over the editor. Esc, a click outside it or the close button close it.

const Icons = preload("icons.gd")


## Makes `rect` open the preview when clicked.
static func make_clickable(rect: Control, label: String = "") -> void:
	rect.mouse_filter = Control.MOUSE_FILTER_STOP
	rect.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	if rect.tooltip_text == "":
		rect.tooltip_text = "Click to enlarge"
	rect.gui_input.connect(_on_thumb_input.bind(rect, label))


static func _on_thumb_input(event: InputEvent, rect: Control, label: String) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		var tex: Texture2D = rect.get("texture")
		if tex == null:
			for c in rect.find_children("*", "TextureRect", true, false):
				tex = (c as TextureRect).texture
				break
		if tex != null:
			open(tex, label)
			rect.accept_event()


## Shows `tex` large, at most 90% of the editor window, never enlarged past its own size.
static func open(tex: Texture2D, label: String = "") -> PopupPanel:
	var base := EditorInterface.get_base_control()
	var s := EditorInterface.get_editor_scale()
	var popup := PopupPanel.new()
	popup.set_meta("dradron_ui", true)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.09, 0.095, 0.11, 0.98)
	sb.border_color = Color(1, 1, 1, 0.14)
	sb.set_border_width_all(maxi(1, int(s)))
	sb.set_corner_radius_all(int(10 * s))
	sb.set_content_margin_all(10 * s)
	popup.add_theme_stylebox_override("panel", sb)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", int(8 * s))
	popup.add_child(col)
	var top := HBoxContainer.new()
	col.add_child(top)
	var caption := Label.new()
	var size := tex.get_size()
	caption.text = ("%s  ·  " % label if label != "" else "") + "%d × %d" % [size.x, size.y]
	caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	caption.clip_text = true
	caption.add_theme_color_override("font_color", Color(1, 1, 1, 0.7))
	caption.add_theme_font_size_override("font_size", int(12 * s))
	top.add_child(caption)
	var close := Button.new()
	close.flat = true
	close.text = "×"
	close.tooltip_text = "Close (Esc)"
	close.focus_mode = Control.FOCUS_NONE
	close.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	close.add_theme_font_size_override("font_size", int(18 * s))
	close.pressed.connect(popup.hide)
	top.add_child(close)
	var view := TextureRect.new()
	view.texture = tex
	view.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	view.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	view.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	view.mouse_filter = Control.MOUSE_FILTER_IGNORE
	view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	# Fit inside 90% of the editor window, keeping the aspect ratio; small images stay sharp.
	var room := Vector2(base.get_viewport_rect().size) * 0.9 - Vector2(20, 60) * s
	var fit := minf(1.0, minf(room.x / maxf(1.0, size.x), room.y / maxf(1.0, size.y)))
	view.custom_minimum_size = (size * fit).floor()
	col.add_child(view)
	popup.popup_hide.connect(popup.queue_free)
	base.add_child(popup)
	popup.popup_centered()
	return popup
