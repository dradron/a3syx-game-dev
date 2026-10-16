@tool
extends Control
## Chat history popover, opened from the top bar's clock button: a search box and the saved
## chats grouped by day (Today, Yesterday, Previous 7 days, Older), newest first, each with a
## relative time. The open chat is marked; hovering a row shows a delete button that asks for
## a second click. Same look as the model picker's popover, with the arrow pointing up at the
## button.

signal chosen(path: String)
signal delete_requested(path: String)
signal dismissed()

const Icons = preload("icons.gd")
const BG := Color(0.13, 0.14, 0.17)
const BORDER := Color(1, 1, 1, 0.14)
const HOVER := Color(1, 1, 1, 0.07)
const MUTED := Color(1, 1, 1, 0.45)
const ACCENT := Color(0.55, 0.75, 1.0)
const DANGER := Color(1.0, 0.45, 0.45)
const ARROW := 8.0
const WIDTH := 340.0
const MAX_HEIGHT := 440.0

var anchor: Control
var s := 1.0
var _entries: Array = []  # {path, title, time, current}
var _search: LineEdit
var _list: VBoxContainer
var _scroll: ScrollContainer
var _empty: Label
var _panel_rect := Rect2()
var _arrow_x := 0.0


## `entries`: [{path, title, time (unix), current (bool)}], newest first.
func setup(p_anchor: Control, entries: Array, scale: float) -> void:
	anchor = p_anchor
	_entries = entries
	s = scale
	set_meta("godot_pilot_ui", true)  # chat_dock.gd gives its buttons the pointing-hand cursor
	if preload("fonts.gd").chat_theme() != null:
		theme = preload("fonts.gd").chat_theme()  # Roboto, like the dock
	top_level = true
	z_index = 100
	mouse_filter = Control.MOUSE_FILTER_STOP
	var box := VBoxContainer.new()
	box.name = "Box"
	box.add_theme_constant_override("separation", int(6 * s))
	add_child(box)

	var head := HBoxContainer.new()
	box.add_child(head)
	var title := Label.new()
	title.text = "Recent chats"
	title.add_theme_font_size_override("font_size", int(13 * s))
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	var count := Label.new()
	count.text = str(entries.size()) if not entries.is_empty() else ""
	count.add_theme_font_size_override("font_size", int(11 * s))
	count.add_theme_color_override("font_color", MUTED)
	head.add_child(count)

	_search = LineEdit.new()
	_search.placeholder_text = "Search chats"
	_search.right_icon = Icons.get_icon("search", int(roundf(16.0 * scale)))
	_search.clear_button_enabled = true
	_search.add_theme_font_size_override("font_size", int(12 * s))
	var field := StyleBoxFlat.new()
	field.bg_color = Color(1, 1, 1, 0.05)
	field.border_color = Color(1, 1, 1, 0.1)
	field.set_border_width_all(1)
	field.set_corner_radius_all(int(6 * s))
	field.set_content_margin_all(6 * s)
	_search.add_theme_stylebox_override("normal", field)
	var focus := field.duplicate() as StyleBoxFlat
	focus.border_color = Color(ACCENT, 0.6)
	_search.add_theme_stylebox_override("focus", focus)
	_search.text_changed.connect(func(_t: String) -> void: _rebuild(); place())
	_search.text_submitted.connect(func(_t: String) -> void: _open_first())
	_search.visible = entries.size() > 5
	box.add_child(_search)

	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(_scroll)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", int(1 * s))
	_scroll.add_child(_list)

	_empty = Label.new()
	_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty.add_theme_color_override("font_color", MUTED)
	_empty.add_theme_font_size_override("font_size", int(12 * s))
	box.add_child(_empty)
	_rebuild()


func _ready() -> void:
	if _search != null and _search.visible:
		_search.grab_focus.call_deferred()


# ---------------------------------------------------------------- list

func _rebuild() -> void:
	for c in _list.get_children():
		_list.remove_child(c)  # removed now, so place() measures only the new rows
		c.queue_free()
	var q := _search.text.strip_edges().to_lower() if _search != null else ""
	var now := int(Time.get_unix_time_from_system())
	var last_group := ""
	var shown := 0
	for e: Dictionary in _entries:
		if q != "" and not str(e.title).to_lower().contains(q):
			continue
		var group := day_group(int(e.time), now)
		if group != last_group:
			_list.add_child(_group_label(group, shown == 0))
			last_group = group
		_list.add_child(_row(e, now))
		shown += 1
	_empty.visible = shown == 0
	_empty.text = "No saved chats yet." if _entries.is_empty() else "No chats match \"%s\"." % _search.text.strip_edges()
	_scroll.visible = shown > 0


func _group_label(text: String, first: bool) -> Control:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", int(11 * s))
	l.add_theme_color_override("font_color", MUTED)
	var m := MarginContainer.new()
	m.add_theme_constant_override("margin_left", int(8 * s))
	m.add_theme_constant_override("margin_top", int((2 if first else 8) * s))
	m.add_theme_constant_override("margin_bottom", int(2 * s))
	m.add_child(l)
	return m


func _row(e: Dictionary, now: int) -> Control:
	var row := Button.new()
	row.flat = true
	row.focus_mode = Control.FOCUS_NONE
	row.custom_minimum_size = Vector2(0, 30 * s)
	row.tooltip_text = str(e.title)
	var plain := StyleBoxFlat.new()
	plain.bg_color = Color(0, 0, 0, 0)
	plain.set_corner_radius_all(int(6 * s))
	var hover := plain.duplicate() as StyleBoxFlat
	hover.bg_color = HOVER
	if e.get("current", false):
		plain.bg_color = Color(ACCENT, 0.1)
		hover.bg_color = Color(ACCENT, 0.16)
	for state in ["normal", "disabled", "focus"]:
		row.add_theme_stylebox_override(state, plain)
	for state in ["hover", "pressed", "hover_pressed"]:
		row.add_theme_stylebox_override(state, hover)

	var line := HBoxContainer.new()
	line.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	line.offset_left = 8 * s
	line.offset_right = -4 * s
	line.add_theme_constant_override("separation", int(8 * s))
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(line)
	var title := Label.new()
	title.text = str(e.title)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title.clip_text = true
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title.add_theme_font_size_override("font_size", int(13 * s))
	if e.get("current", false):
		title.add_theme_color_override("font_color", ACCENT)
	line.add_child(title)
	var when := Label.new()
	when.text = relative_time(int(e.time), now)
	when.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	when.mouse_filter = Control.MOUSE_FILTER_IGNORE
	when.add_theme_font_size_override("font_size", int(11 * s))
	when.add_theme_color_override("font_color", MUTED)
	line.add_child(when)
	var del := Button.new()
	del.text = ""
	del.icon = Icons.get_icon("delete", int(roundf(16.0 * s)))
	del.flat = true
	del.focus_mode = Control.FOCUS_NONE
	del.tooltip_text = "Delete this chat"
	del.add_theme_font_size_override("font_size", int(11 * s))
	del.add_theme_color_override("font_color", MUTED)
	del.add_theme_color_override("font_hover_color", DANGER)
	del.modulate.a = 0.0
	line.add_child(del)
	# The delete button only shows on hover; the first click asks, the second deletes.
	var on_exit := func() -> void:
		if not row.get_global_rect().has_point(row.get_global_mouse_position()):
			del.modulate.a = 0.0
			del.text = ""
			del.add_theme_color_override("font_color", MUTED)
	row.mouse_entered.connect(func() -> void: del.modulate.a = 1.0)
	row.mouse_exited.connect(on_exit)
	del.mouse_exited.connect(on_exit)
	var path := str(e.path)
	var on_delete := func() -> void:
		if del.text != "Delete":
			del.text = "Delete"
			del.add_theme_color_override("font_color", DANGER)
			return
		_entries = _entries.filter(func(x: Dictionary) -> bool: return x.path != path)
		delete_requested.emit(path)
		_rebuild()
		place()
	del.pressed.connect(on_delete)
	row.pressed.connect(func() -> void: chosen.emit(path))
	return row


func _open_first() -> void:
	for c in _list.get_children():
		if c is Button:
			(c as Button).pressed.emit()
			return


# ---------------------------------------------------------------- time labels

## Local calendar day number (days since the epoch) for a unix time.
static func _local_day(unix: int) -> int:
	var bias := int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	return int(floor(float(unix + bias) / 86400.0))


static func day_group(unix: int, now: int) -> String:
	var days := _local_day(now) - _local_day(unix)
	if days <= 0:
		return "Today"
	if days == 1:
		return "Yesterday"
	if days < 7:
		return "Previous 7 days"
	return "Older"


## "Just now", "12 min ago", "3 h ago", "Yesterday", "Mon", or a date for older chats.
static func relative_time(unix: int, now: int) -> String:
	var secs := now - unix
	var days := _local_day(now) - _local_day(unix)
	if secs < 60:
		return "Just now"
	if days <= 0:
		if secs < 3600:
			return "%d min ago" % (secs / 60)
		return "%d h ago" % (secs / 3600)
	if days == 1:
		return "Yesterday"
	var bias := int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	var d := Time.get_datetime_dict_from_unix_time(unix + bias)
	if days < 7:
		return ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][int(d.weekday)]
	var months := ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
	var label := "%s %d" % [months[int(d.month) - 1], int(d.day)]
	var this_year := Time.get_datetime_dict_from_unix_time(now + bias)
	if int(d.year) != int(this_year.year):
		label += ", %d" % int(d.year)
	return label


# ---------------------------------------------------------------- placement and drawing

## Opens below the button (the top bar has no room above), kept on screen, arrow pointing up.
func place() -> void:
	var pad := 8.0 * s
	var box := get_node("Box") as Control
	var w := WIDTH * s
	var content_h := 0.0
	for c in box.get_children():
		if (c as Control).visible and c != _scroll:
			content_h += (c as Control).get_combined_minimum_size().y + 6.0 * s
	var list_h := _list.get_combined_minimum_size().y if _scroll.visible else 0.0
	var screen: Rect2 = (get_parent() as Control).get_global_rect() if get_parent() is Control else Rect2(Vector2.ZERO, Vector2(4096, 4096))
	var a := anchor.get_global_rect()
	var max_h := minf(MAX_HEIGHT * s, screen.end.y - a.end.y - ARROW * s - 12.0 * s)
	var h := minf(content_h + list_h + pad * 2.0, max_h)
	var target_x := a.get_center().x
	var x := clampf(target_x - w + 40.0 * s, screen.position.x + 4.0, screen.end.x - w - 4.0)
	var y := a.end.y + 2.0 * s
	global_position = Vector2(x, y)
	size = Vector2(w, h + ARROW * s)
	_panel_rect = Rect2(Vector2(0, ARROW * s), Vector2(w, h))
	_arrow_x = clampf(target_x - x, 14.0 * s, w - 14.0 * s)
	box.position = _panel_rect.position + Vector2(pad, pad)
	box.size = Vector2(w - pad * 2.0, h - pad * 2.0)
	queue_redraw()


func _draw() -> void:
	var r := _panel_rect
	var sb := StyleBoxFlat.new()
	sb.bg_color = BG
	sb.border_color = BORDER
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(int(10 * s))
	draw_style_box(sb, r)
	var half := ARROW * s
	var base_y := r.position.y + 1.0
	var tri := PackedVector2Array([Vector2(_arrow_x - half, base_y), Vector2(_arrow_x + half, base_y), Vector2(_arrow_x, base_y - half)])
	draw_colored_polygon(tri, BG)
	draw_polyline(PackedVector2Array([tri[0], tri[2], tri[1]]), BORDER, 1.0, true)


func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		if not get_global_rect().has_point(event.global_position) and not anchor.get_global_rect().has_point(event.global_position):
			dismissed.emit()
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		dismissed.emit()
