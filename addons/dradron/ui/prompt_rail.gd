@tool
extends Control
## The chat's scrollbar: a slim rail beside the chat whose band shows the part on screen (drag
## it, click the rail or use the wheel to scroll), with one mark per message the user sent. The
## mark of the prompt being read is highlighted; hovering a mark shows that prompt in a small
## card and clicking it scrolls there. The ScrollContainer's own scrollbar is hidden.

const BG := Color(0.13, 0.14, 0.17)
const BORDER := Color(1, 1, 1, 0.14)
const MUTED := Color(0.58, 0.62, 0.7)
const ACCENT := Color(0.55, 0.75, 1.0)
const PAD := 8.0          # space above the first and below the last mark
const HIT := 7.0          # how close (px) the mouse must be to a mark to pick it
const CARD_W := 230.0

var scroll: ScrollContainer
var messages: Control
var s := 1.0
var _marks: Array = []    # [{frac: float, node: Control, text: String}]
var _hover := -1
var _current := -1
var _card: PanelContainer
var _card_text: Label
var _tween: Tween
## Eases rail clicks, mark jumps and wheel turns (smooth_scroll.gd); null = jump directly.
var smooth: Node = null
var _dragging := false
var _drag_offset := 0.0   # where in the band the drag started (px)
var _band_hot := false


func setup(p_scroll: ScrollContainer, p_messages: Control, scale: float) -> void:
	scroll = p_scroll
	messages = p_messages
	s = scale
	custom_minimum_size.x = 16 * scale
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	messages.child_entered_tree.connect(func(_n: Node) -> void: _refresh.call_deferred())
	messages.child_exiting_tree.connect(func(_n: Node) -> void: _refresh.call_deferred())
	messages.resized.connect(_refresh)
	scroll.get_v_scroll_bar().value_changed.connect(func(_v: float) -> void: _update_current())
	scroll.resized.connect(_refresh)
	mouse_exited.connect(_unhover)
	_build_card()


func _build_card() -> void:
	_card = PanelContainer.new()
	_card.top_level = true
	_card.z_index = 60
	_card.visible = false
	_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := StyleBoxFlat.new()
	sb.bg_color = BG
	sb.border_color = BORDER
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(int(10 * s))
	sb.content_margin_left = 12 * s
	sb.content_margin_right = 12 * s
	sb.content_margin_top = 8 * s
	sb.content_margin_bottom = 9 * s
	_card.add_theme_stylebox_override("panel", sb)
	var col := VBoxContainer.new()
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_theme_constant_override("separation", int(3 * s))
	_card.add_child(col)
	var title := Label.new()
	title.text = "You"
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	title.add_theme_font_size_override("font_size", int(11 * s))
	title.add_theme_color_override("font_color", ACCENT)
	col.add_child(title)
	_card_text = Label.new()
	_card_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_card_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_card_text.max_lines_visible = 4
	_card_text.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_card_text.custom_minimum_size.x = (CARD_W - 24) * s
	_card_text.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	_card_text.add_theme_font_size_override("font_size", int(12 * s))
	_card_text.add_theme_color_override("font_color", Color(0.88, 0.89, 0.92))
	col.add_child(_card_text)
	_card.draw.connect(_draw_card_arrow)
	add_child(_card)


## Arrow on the card's right edge, pointing at the hovered mark.
func _draw_card_arrow() -> void:
	var half := 6.0 * s
	var mid := _card.size.y * 0.5
	var x := _card.size.x - 1.0
	var tri := PackedVector2Array([Vector2(x, mid - half), Vector2(x + half, mid), Vector2(x, mid + half)])
	_card.draw_colored_polygon(tri, BG)
	_card.draw_polyline(PackedVector2Array([tri[0], tri[1], tri[2]]), BORDER, 1.0, true)


# ---------------------------------------------------------------- marks

func _refresh() -> void:
	_marks.clear()
	var total := maxf(1.0, messages.size.y)
	for c in messages.get_children():
		# User bubbles are the ones holding the plain prompt text.
		if c is Control and "_plain" in c and c.has_method("set_collapsed") and (c as Control).visible:
			_marks.append({"frac": clampf((c as Control).position.y / total, 0.0, 1.0), "node": c, "text": str(c.get("_plain"))})
	visible = messages.size.y > scroll.size.y + 4.0
	_update_current()


func _y_of(frac: float) -> float:
	return roundf(PAD * s + frac * maxf(1.0, size.y - 2.0 * PAD * s))


## The prompt whose answer is being read: the last one starting above the middle of the view.
func _update_current() -> void:
	var total := maxf(1.0, messages.size.y)
	var focus := (scroll.scroll_vertical + scroll.size.y * 0.35) / total
	_current = -1
	for i in _marks.size():
		if _marks[i].frac <= focus:
			_current = i
	queue_redraw()


func _draw() -> void:
	var x := roundf(size.x * 0.5)
	var top := PAD * s
	var bottom := size.y - PAD * s
	draw_line(Vector2(x + 0.5, top), Vector2(x + 0.5, bottom), Color(1, 1, 1, 0.06), 1.0)
	# The part of the chat on screen.
	var total := maxf(1.0, messages.size.y)
	var a := _y_of(scroll.scroll_vertical / total)
	var b := _y_of(minf(1.0, (scroll.scroll_vertical + scroll.size.y) / total))
	var band := StyleBoxFlat.new()
	band.bg_color = Color(1, 1, 1, 0.16 if _dragging else (0.11 if _band_hot else 0.07))
	band.set_corner_radius_all(int(4 * s))
	draw_style_box(band, _band_rect())
	for i in _marks.size():
		var y := _y_of(_marks[i].frac)
		var hot := i == _hover
		var w := (10.0 if hot or i == _current else 7.0) * s
		var h := maxf(2.0, roundf((3.0 if hot else 2.0) * s))
		var col := Color(1, 1, 1, 0.9) if hot else (ACCENT if i == _current else Color(1, 1, 1, 0.32))
		var mark := StyleBoxFlat.new()
		mark.bg_color = col
		mark.set_corner_radius_all(int(h))
		draw_style_box(mark, Rect2(roundf(x - w * 0.5), y - floorf(h * 0.5), w, h))


# ---------------------------------------------------------------- hover and click

func _nearest(y: float) -> int:
	var best := -1
	var best_d := HIT * s
	for i in _marks.size():
		var d := absf(_y_of(_marks[i].frac) - y)
		if d <= best_d:
			best_d = d
			best = i
	return best


## The band (part of the chat on screen) in rail coordinates.
func _band_rect() -> Rect2:
	var total := maxf(1.0, messages.size.y)
	var x := roundf(size.x * 0.5)
	var a := _y_of(scroll.scroll_vertical / total)
	var b := _y_of(minf(1.0, (scroll.scroll_vertical + scroll.size.y) / total))
	return Rect2(x - 5.0 * s, a, 10.0 * s, maxf(12.0 * s, b - a))


## Like _scroll_band_to, but eased.
func _glide_band_to(y: float) -> void:
	var track := maxf(1.0, size.y - 2.0 * PAD * s)
	var frac := clampf((y - PAD * s) / track, 0.0, 1.0)
	var target := clampf(frac * messages.size.y, 0.0, maxf(0.0, messages.size.y - scroll.size.y))
	if smooth != null:
		smooth.scroll_to(target)
	else:
		scroll.scroll_vertical = int(target)


## Scrolls so the band's top sits at rail position `y`.
func _scroll_band_to(y: float) -> void:
	var track := maxf(1.0, size.y - 2.0 * PAD * s)
	var frac := clampf((y - PAD * s) / track, 0.0, 1.0)
	var max_scroll := maxf(0.0, messages.size.y - scroll.size.y)
	scroll.scroll_vertical = int(clampf(frac * messages.size.y, 0.0, max_scroll))


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		if _dragging:
			_scroll_band_to(event.position.y - _drag_offset)
			accept_event()
			return
		var i := _nearest(event.position.y)
		var on_band := _band_rect().grow(2.0 * s).has_point(event.position)
		if i != _hover or on_band != _band_hot:
			_hover = i
			_band_hot = on_band
			mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if i != -1 else Control.CURSOR_ARROW
			_show_card()
			queue_redraw()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			var i := _nearest(event.position.y)
			if i != -1:
				jump_to(i)
			else:
				# Drag the band; a click elsewhere on the rail first centres the band there.
				var band := _band_rect()
				if not band.grow(2.0 * s).has_point(event.position):
					# Click on the track: glide so the band centres there.
					_glide_band_to(event.position.y - band.size.y * 0.5)
				else:
					if smooth != null:
						smooth.stop()
					_dragging = true
					_drag_offset = event.position.y - band.position.y
		else:
			_dragging = false
		queue_redraw()
		accept_event()
	elif event is InputEventMouseButton and event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		var step := 90.0 * s * (-1.0 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0)
		if smooth != null:
			smooth.scroll_by(step)
		else:
			scroll.scroll_vertical = int(clampf(scroll.scroll_vertical + step, 0.0, maxf(0.0, messages.size.y - scroll.size.y)))
		accept_event()


func _unhover() -> void:
	_hover = -1
	_band_hot = false
	_card.visible = false
	queue_redraw()


func _show_card() -> void:
	if _hover == -1:
		_card.visible = false
		return
	var text := str(_marks[_hover].text).strip_edges().replace("\n\n", "\n")
	_card_text.text = text if text != "" else "(image or attached context)"
	_card.reset_size()
	_card.visible = true
	var csize := _card.get_combined_minimum_size()
	var gy := global_position.y + _y_of(_marks[_hover].frac) - csize.y * 0.5
	var view := get_viewport_rect()
	gy = clampf(gy, 4.0, view.size.y - csize.y - 4.0)
	_card.global_position = Vector2(global_position.x - csize.x - 4.0 * s, gy)
	_card.queue_redraw()


## Scrolls the chat so prompt `i` sits near the top.
func jump_to(i: int) -> void:
	if i < 0 or i >= _marks.size():
		return
	var node: Control = _marks[i].node
	var target := clampf(node.position.y - 8.0 * s, 0.0, maxf(0.0, messages.size.y - scroll.size.y))
	if smooth != null:
		smooth.scroll_to(target)
		return
	if _tween != null and _tween.is_valid():
		_tween.kill()
	_tween = create_tween()
	_tween.tween_property(scroll, "scroll_vertical", int(target), 0.25).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
