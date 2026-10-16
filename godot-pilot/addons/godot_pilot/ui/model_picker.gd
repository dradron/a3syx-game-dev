@tool
extends Button
## Model picker for the composer: shows the selected model and opens a small popover above
## itself, with an arrow pointing back at the button. Same API as the OptionButton it
## replaces (add_item, set_item_metadata, select, item_selected, ...).

signal item_selected(index: int)

const Icons = preload("icons.gd")

var item_count: int:
	get:
		return _items.size()

var _items: Array = []  # {text, meta, disabled, separator}
var _selected := -1
var _popover: Popover = null
var _scale := 1.0


func _init() -> void:
	flat = true
	alignment = HORIZONTAL_ALIGNMENT_LEFT
	clip_text = true
	focus_mode = Control.FOCUS_NONE
	pressed.connect(_toggle_popover)


func _ready() -> void:
	if Engine.is_editor_hint() and EditorInterface.get_base_control() != null:
		_scale = EditorInterface.get_editor_scale()


# ---------------------------------------------------------------- OptionButton-like API

func clear() -> void:
	_items.clear()
	_selected = -1
	_update_text()


func add_item(label: String, _id: int = -1) -> void:
	_items.append({"text": label, "meta": null, "disabled": false, "separator": false})


func add_separator(_label: String = "") -> void:
	_items.append({"text": "", "meta": null, "disabled": true, "separator": true})


func set_item_metadata(index: int, meta: Variant) -> void:
	if index >= 0 and index < _items.size():
		_items[index].meta = meta


func get_item_metadata(index: int) -> Variant:
	return _items[index].meta if index >= 0 and index < _items.size() else null


func get_item_text(index: int) -> String:
	return str(_items[index].text) if index >= 0 and index < _items.size() else ""


func set_item_disabled(index: int, on: bool) -> void:
	if index >= 0 and index < _items.size():
		_items[index].disabled = on


func select(index: int) -> void:
	_selected = index
	_update_text()


func get_selected() -> int:
	return _selected


func _update_text() -> void:
	text = (get_item_text(_selected) if _selected >= 0 else "Model") + "  ⌄"


func _exit_tree() -> void:
	_close()


# ---------------------------------------------------------------- popover

func _toggle_popover() -> void:
	if _popover != null:
		_close()
		return
	_popover = Popover.new()
	_popover.setup(self, _items, _selected, _scale)
	_popover.chosen.connect(_on_chosen)
	_popover.dismissed.connect(_close)
	# Live in the editor's base control so the popover can extend past the dock's edges.
	EditorInterface.get_base_control().add_child(_popover)
	_popover.place()


func _on_chosen(index: int) -> void:
	_close()
	select(index)
	item_selected.emit(index)


func _close() -> void:
	if _popover != null and is_instance_valid(_popover):
		_popover.queue_free()
	_popover = null


func is_open() -> bool:
	return _popover != null


## The floating list: a rounded panel with an arrow pointing at the button that opened it.
## Also used by the chat dock's + menu. Items: {text, disabled, separator} plus optional
## {checked, tooltip}; a ✓ marks the selected or checked rows.
class Popover:
	extends Control
	signal chosen(index: int)
	signal dismissed()

	const BG := Color(0.13, 0.14, 0.17)
	const BORDER := Color(1, 1, 1, 0.14)
	const HOVER := Color(1, 1, 1, 0.08)
	const MARKED := Color(0.55, 0.75, 1.0)
	const ARROW := 8.0

	var anchor: Control
	var items: Array
	var selected := -1
	var s := 1.0
	var _list: VBoxContainer
	var _rows := {}  # item index -> Button
	var _panel_rect := Rect2()
	var _arrow_x := 0.0

	## Updates a row's ✓ without rebuilding the list (for check items that keep it open).
	func set_marked(index: int, on: bool) -> void:
		var row: Button = _rows.get(index)
		if row == null:
			return
		row.text = ("✓  " if on else "     ") + str(items[index].text)
		if on:
			row.add_theme_color_override("font_color", MARKED)
		else:
			row.remove_theme_color_override("font_color")

	func setup(p_anchor: Control, p_items: Array, p_selected: int, scale: float) -> void:
		anchor = p_anchor
		items = p_items
		selected = p_selected
		s = scale
		set_meta("godot_pilot_ui", true)  # chat_dock.gd gives its buttons the pointing-hand cursor
		if preload("fonts.gd").chat_theme() != null:
			theme = preload("fonts.gd").chat_theme()  # Roboto, like the dock
		top_level = true
		z_index = 100
		mouse_filter = Control.MOUSE_FILTER_STOP
		_list = VBoxContainer.new()
		_list.add_theme_constant_override("separation", int(1 * s))
		add_child(_list)
		for i in items.size():
			var it: Dictionary = items[i]
			if it.separator:
				var sep := HSeparator.new()
				sep.add_theme_constant_override("separation", int(6 * s))
				_list.add_child(sep)
				continue
			var row := Button.new()
			row.flat = true
			row.alignment = HORIZONTAL_ALIGNMENT_LEFT
			row.focus_mode = Control.FOCUS_NONE
			row.disabled = it.disabled
			row.tooltip_text = str(it.get("tooltip", ""))
			if str(it.get("icon", "")) != "":
				row.icon = Icons.get_icon(str(it.icon), int(roundf(18.0 * s)))
				row.add_theme_constant_override("h_separation", int(8 * s))
				for state in ["icon_normal_color", "icon_hover_color", "icon_pressed_color", "icon_hover_pressed_color", "icon_focus_color"]:
					row.add_theme_color_override(state, Color(1, 1, 1, 0.8))
			var marked: bool = i == selected or bool(it.get("checked", false))
			row.text = ("✓  " if marked else "     ") + str(it.text)
			row.add_theme_font_size_override("font_size", int(13 * s))
			var hover := StyleBoxFlat.new()
			hover.bg_color = HOVER
			hover.set_corner_radius_all(int(6 * s))
			hover.set_content_margin_all(5 * s)
			hover.content_margin_left = 8 * s
			hover.content_margin_right = 14 * s
			var plain := hover.duplicate() as StyleBoxFlat
			plain.bg_color = Color(0, 0, 0, 0)
			row.add_theme_stylebox_override("normal", plain)
			row.add_theme_stylebox_override("hover", hover)
			row.add_theme_stylebox_override("pressed", hover)
			row.add_theme_stylebox_override("disabled", plain)
			if marked:
				row.add_theme_color_override("font_color", MARKED)
			var idx := i
			row.pressed.connect(func() -> void: chosen.emit(idx))
			_list.add_child(row)
			_rows[i] = row

	## Sits above the button, centred on it but kept on screen; the arrow points at the button.
	func place() -> void:
		var pad := 6.0 * s
		var content := _list.get_combined_minimum_size()
		var w := maxf(content.x + pad * 2.0, 150.0 * s)
		var h := content.y + pad * 2.0
		var screen: Rect2 = (get_parent() as Control).get_global_rect() if get_parent() is Control else Rect2(Vector2.ZERO, Vector2(4096, 4096))
		var a := anchor.get_global_rect()
		var target_x := a.position.x + minf(a.size.x * 0.35, 60.0 * s)
		var x := clampf(target_x - w * 0.5, screen.position.x + 4.0, screen.end.x - w - 4.0)
		var y := a.position.y - h - ARROW * s - 2.0 * s
		var below: bool = y < screen.position.y + 4.0
		if below:
			y = a.end.y + ARROW * s + 2.0 * s
		global_position = Vector2(x, y - (0.0 if not below else ARROW * s))
		size = Vector2(w, h + ARROW * s)
		_panel_rect = Rect2(Vector2(0, ARROW * s if below else 0.0), Vector2(w, h))
		_arrow_x = clampf(target_x - x, 14.0 * s, w - 14.0 * s)
		_list.position = _panel_rect.position + Vector2(pad, pad)
		_list.size = Vector2(w - pad * 2.0, h - pad * 2.0)
		set_meta("arrow_down", not below)
		queue_redraw()

	func _draw() -> void:
		var r := _panel_rect
		var sb := StyleBoxFlat.new()
		sb.bg_color = BG
		sb.border_color = BORDER
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(int(10 * s))
		draw_style_box(sb, r)
		# Arrow: a triangle on the panel edge, tip pointing at the button.
		var down: bool = get_meta("arrow_down", true)
		var half := ARROW * s
		var base_y := r.end.y - 1.0 if down else r.position.y + 1.0
		var tip_y := base_y + half if down else base_y - half
		var tri := PackedVector2Array([Vector2(_arrow_x - half, base_y), Vector2(_arrow_x + half, base_y), Vector2(_arrow_x, tip_y)])
		draw_colored_polygon(tri, BG)
		draw_polyline(PackedVector2Array([tri[0], tri[2], tri[1]]), BORDER, 1.0, true)

	func _input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed:
			if not get_global_rect().has_point(event.global_position) and not anchor.get_global_rect().has_point(event.global_position):
				dismissed.emit()
		elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
			get_viewport().set_input_as_handled()
			dismissed.emit()
