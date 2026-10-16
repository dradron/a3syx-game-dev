@tool
extends PanelContainer
## Pinned at the top of the transcript: the last prompt the user scrolled past, so it stays
## clear which question the answer on screen belongs to. Hidden while that prompt itself is
## still in view. Clicking it scrolls back to the prompt. The prompts come from the prompt
## rail (prompt_rail.gd), which already tracks them.

var scroll: ScrollContainer
var rail: Control
var s := 1.0
var _label: Label
var _index := -1


func setup(p_scroll: ScrollContainer, p_rail: Control, scale: float) -> void:
	scroll = p_scroll
	rail = p_rail
	s = scale
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	tooltip_text = "Jump to this message"
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.165, 0.17, 0.185)
	sb.border_color = Color(1, 1, 1, 0.13)
	sb.set_border_width_all(maxi(1, int(scale)))
	sb.set_corner_radius_all(int(8 * scale))
	sb.content_margin_left = 10 * scale
	sb.content_margin_right = 10 * scale
	sb.content_margin_top = 6 * scale
	sb.content_margin_bottom = 6 * scale
	sb.shadow_color = Color(0, 0, 0, 0.25)
	sb.shadow_size = int(4 * scale)
	add_theme_stylebox_override("panel", sb)
	_label = Label.new()
	_label.clip_text = true
	_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.88))
	add_child(_label)
	# Scrolling moves the scroll container's content; this also fires for scrolls set from code.
	(scroll.get_child(0) as Control).item_rect_changed.connect(update)
	scroll.resized.connect(update)


func update() -> void:
	var marks: Array = rail.get("_marks")
	var top := float(scroll.scroll_vertical)
	_index = -1
	for i in marks.size():
		var node: Control = marks[i].node
		if not is_instance_valid(node):
			continue
		if node.position.y >= top:
			break
		if node.position.y + node.size.y < top:
			_index = i
		else:
			_index = -1  # this prompt is still partly on screen: nothing to pin
	visible = _index != -1
	if visible:
		_label.text = str(marks[_index].text).replace("\n", " ").strip_edges()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		rail.jump_to(_index)
		accept_event()
