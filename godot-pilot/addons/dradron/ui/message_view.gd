@tool
extends VBoxContainer
## The chat transcript, styled like a modern chat app:
## - your messages: a rounded bubble on the right, sized to the text
## - replies: plain full-width text (markdown-ish rendering), no box
## - tool calls: compact one-line rows with a status icon; click to see arguments and result
## - approvals: a slim inline prompt under the tool row

const Markdown = preload("markdown.gd")
const Icons = preload("icons.gd")
const ImagePreview = preload("image_preview.gd")

const ARG_PREVIEW_CHARS := 4000
const RESULT_PREVIEW_CHARS := 6000
const TEXT_COLOR := Color(0.88, 0.89, 0.92)
const MUTED := Color(0.58, 0.62, 0.7)

var _scale := 1.0
var _editor_scale := 1.0
var _text_factor := 1.0
var _working: WorkingRow = null


func _ready() -> void:
	if Engine.is_editor_hint() and EditorInterface.get_base_control() != null:
		_editor_scale = EditorInterface.get_editor_scale()
	_scale = _editor_scale * _text_factor
	add_theme_constant_override("separation", int(16 * _scale))


## Chat text size in pixels (14 = default). Rescales what is already on screen too.
func set_text_size(px: int) -> void:
	var factor := clampf(px / 14.0, 0.5, 2.0)
	var new_scale := _editor_scale * factor
	var ratio := new_scale / _scale if _scale > 0.0 else 1.0
	_text_factor = factor
	_scale = new_scale
	if absf(ratio - 1.0) > 0.001:
		rescale_fonts(self, ratio)
	add_theme_constant_override("separation", int(16 * _scale))


const FONT_SIZE_KEYS := ["font_size", "normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size", "mono_font_size"]


## Multiplies every font size override below node by ratio.
static func rescale_fonts(node: Node, ratio: float) -> void:
	for c in node.get_children():
		if c is Control:
			for key: String in FONT_SIZE_KEYS:
				if (c as Control).has_theme_font_size_override(key):
					(c as Control).add_theme_font_size_override(key, maxi(6, roundi((c as Control).get_theme_font_size(key) * ratio)))
		rescale_fonts(c, ratio)


func clear_messages() -> void:
	for c in get_children():
		remove_child(c)
		c.queue_free()
	_working = null


# ---------------------------------------------------------------- timeline
# Like the Claude Code panel in VS Code: the agent's side of the chat hangs off a thin
# vertical line with a dot per step (text, tool call, notice). Dot colours show tool status.

## Width of the timeline gutter on the left (unscaled px); the dots sit in its middle.
const GUTTER := 22.0
const DOT_X := 9.0
const TL_LINE := Color(1, 1, 1, 0.1)
const TL_TEXT := Color(0.7, 0.72, 0.78)
const TL_DIM := Color(0.5, 0.52, 0.58)
const TL_STATUS := {
	"done": Color(0.38, 0.78, 0.52), "failed": Color(0.95, 0.45, 0.45),
	"running": Color(0.5, 0.72, 1.0), "awaiting approval": Color(1.0, 0.7, 0.3),
	"rejected": Color(0.55, 0.58, 0.65), "pending": Color(0.55, 0.58, 0.65),
}


func _notification(what: int) -> void:
	if what == NOTIFICATION_SORT_CHILDREN:
		# Runs after VBoxContainer has laid the rows out: the agent's items move right of the
		# timeline gutter; top-level tool rows show their status as the timeline dot instead.
		var gutter := GUTTER * _scale
		for c in get_children():
			var cc := c as Control
			if cc == null or not cc.visible or c is UserBubble or c is WorkingRow:
				continue
			if c is ToolCard or c is ToolGroup:
				c.status_label.visible = false
			fit_child_in_rect(cc, Rect2(gutter, cc.position.y, maxf(0.0, size.x - gutter), cc.size.y))
		queue_redraw()


func _process(_delta: float) -> void:
	queue_redraw()  # only while a running tool's dot pulses (see _draw)


## {y, color} for an item's timeline dot (y relative to the item), or {} for no dot.
func _tl_info(c: Control) -> Dictionary:
	if c is UserBubble or c is WorkingRow:
		return {}
	if c is ToolCard or c is ToolGroup:
		var h: Control = c.header
		var st: String = c.status_label.state
		return {"y": h.global_position.y - c.global_position.y + float(h.call("first_line_center")), "color": TL_STATUS.get(st, TL_TEXT), "state": st}
	var color: Color = c.get_meta("tl_color", TL_TEXT)
	# Centre on the first line of the first text in the item.
	var text_node: Control = c if (c is RichTextLabel or c is Label) else null
	if text_node == null:
		for k in c.find_children("*", "RichTextLabel", true, false) + c.find_children("*", "Label", true, false):
			if (k as Control).is_visible_in_tree():
				text_node = k
				break
	if text_node == null:
		return {"y": 10.0 * _scale, "color": color}
	var font: Font
	var fs: int
	if text_node is RichTextLabel:
		font = text_node.get_theme_font("normal_font")
		fs = text_node.get_theme_font_size("normal_font_size")
	else:
		font = text_node.get_theme_font("font")
		fs = text_node.get_theme_font_size("font_size")
	return {"y": text_node.global_position.y - c.global_position.y + font.get_ascent(fs) - 0.35 * fs, "color": color}


func _draw() -> void:
	var x := roundf(DOT_X * _scale) + 0.5
	var r := 3.5 * _scale
	var prev_y := -1.0
	var animating := false
	for c in get_children():
		var cc := c as Control
		if cc == null or not cc.visible:
			continue
		if c is UserBubble:
			prev_y = -1.0  # the line restarts after each of the user's messages
			continue
		var y: float
		if c is WorkingRow:
			y = cc.position.y + cc.size.y * 0.5
		else:
			var info := _tl_info(cc)
			if info.is_empty():
				continue
			y = roundf(cc.position.y + float(info.y))
			var col: Color = info.color
			if str(info.get("state", "")) == "running":
				animating = true
				col.a = 0.45 + 0.55 * absf(sin(Time.get_ticks_msec() / 300.0))
			if prev_y >= 0.0:
				draw_line(Vector2(x, prev_y + r + 3.0 * _scale), Vector2(x, y - r - 3.0 * _scale), TL_LINE, 1.0)
			if Engine.get_version_info().hex >= 0x040400:
				call("draw_circle", Vector2(x, y), r, col, true, -1.0, true)
			else:
				draw_circle(Vector2(x, y), r, col)
			prev_y = y
			continue
		if prev_y >= 0.0:
			draw_line(Vector2(x, prev_y + r + 3.0 * _scale), Vector2(x, y - 8.0 * _scale), TL_LINE, 1.0)
	set_process(animating)


## "Thought for 4s": how long the model thought before answering or acting.
func add_thought(seconds: float) -> void:
	var l := Label.new()
	l.text = "Thought for %ds" % maxi(1, int(round(seconds)))
	l.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	l.add_theme_font_size_override("font_size", int(13 * _scale))
	l.add_theme_color_override("font_color", TL_DIM)
	l.set_meta("tl_color", TL_DIM)
	_append(l)


func _append(node: Control) -> void:
	add_child(node)
	if _working != null:
		move_child(_working, -1)


## Animated "Working…" line at the bottom of the chat while the agent is busy.
func set_working(on: bool, text: String = "Working…") -> void:
	if on:
		if _working == null:
			_working = WorkingRow.new()
			_working.setup(_scale)
			add_child(_working)
		_working.set_text(text)
		move_child(_working, -1)
	elif _working != null:
		_working.queue_free()
		_working = null


## A small line under the agent's last reply: "✓ Done in 1m 23s · 3.2k tokens".
func add_run_summary(text: String, ok: bool) -> void:
	var row := HBoxContainer.new()
	row.set_meta("tl_color", TL_STATUS.done if ok else Color(0.85, 0.6, 0.45))
	var l := Label.new()
	l.text = text
	l.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	l.add_theme_font_size_override("font_size", int(12 * _scale))
	l.add_theme_color_override("font_color", MUTED)
	row.add_child(l)
	_append(row)


func set_working_text(text: String, meta: String = "") -> void:
	if _working != null:
		_working.set_text(text)
		_working.set_meta_text(meta)


func add_user(text: String, attachments: Array = [], images: Array = []) -> UserBubble:
	var b := UserBubble.new()
	b.setup(text, attachments, _scale, images)
	_append(b)
	return b


## Returns an object with append(text) / set_model() / finish() for a streaming reply.
func add_assistant() -> AssistantBubble:
	var b := AssistantBubble.new()
	b.setup(_scale)
	_append(b.panel)
	return b


func add_notice(text: String, is_error: bool = false) -> Control:
	var label := Widgets.rich(("[color=#ff8a8a]%s[/color]" if is_error else "[color=#9aa3b2]%s[/color]") % escape_bbcode(text), _scale)
	label.add_theme_font_size_override("normal_font_size", int(12 * _scale))
	label.set_meta("tl_color", TL_STATUS.failed if is_error else TL_DIM)
	_append(label)
	return label


## A notice with a button, e.g. "Godot closed while working… [Continue]". The button removes
## itself after one press. Returns the row.
func add_action_notice(text: String, button_text: String, action: Callable, is_error: bool = false) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", int(4 * _scale))
	box.set_meta("tl_color", TL_STATUS.failed if is_error else TL_DIM)
	var label := Widgets.rich(("[color=#ff8a8a]%s[/color]" if is_error else "[color=#9aa3b2]%s[/color]") % escape_bbcode(text), _scale)
	label.add_theme_font_size_override("normal_font_size", int(12 * _scale))
	box.add_child(label)
	var b := _notice_button(button_text)
	var on_press := func() -> void:
		b.queue_free()
		action.call()
	b.pressed.connect(on_press)
	box.add_child(b)
	_append(box)
	return box


## A notice with several buttons, `choices` = [[text, callable], ...]. Pressing one removes all
## of them. Returns the row (set_notice_text and remove_notice_button work on it).
func add_choice_notice(text: String, choices: Array, is_error: bool = false) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", int(4 * _scale))
	box.set_meta("tl_color", TL_STATUS.failed if is_error else TL_DIM)
	var label := Widgets.rich(("[color=#ff8a8a]%s[/color]" if is_error else "[color=#9aa3b2]%s[/color]") % escape_bbcode(text), _scale)
	label.add_theme_font_size_override("normal_font_size", int(12 * _scale))
	box.add_child(label)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", int(6 * _scale))
	for choice: Array in choices:
		var b := _notice_button(str(choice[0]))
		var action: Callable = choice[1]
		var on_press := func() -> void:
			row.queue_free()
			action.call()
		b.pressed.connect(on_press)
		row.add_child(b)
	box.add_child(row)
	_append(box)
	return box


func _notice_button(button_text: String) -> Button:
	var b := Button.new()
	b.text = button_text
	b.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	b.add_theme_font_size_override("font_size", int(12 * _scale))
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, 0.08)
	sb.border_color = Color(1, 1, 1, 0.16)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(int(6 * _scale))
	sb.content_margin_left = 12 * _scale
	sb.content_margin_right = 12 * _scale
	sb.content_margin_top = 4 * _scale
	sb.content_margin_bottom = 4 * _scale
	var hover := sb.duplicate() as StyleBoxFlat
	hover.bg_color = Color(1, 1, 1, 0.14)
	b.add_theme_stylebox_override("normal", sb)
	b.add_theme_stylebox_override("hover", hover)
	b.add_theme_stylebox_override("pressed", hover)
	b.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	return b


## Changes the text of a row made by add_action_notice (e.g. a countdown).
func set_notice_text(row: Control, text: String, is_error: bool = false) -> void:
	if is_instance_valid(row) and row.get_child_count() > 0 and row.get_child(0) is RichTextLabel:
		(row.get_child(0) as RichTextLabel).text = ("[color=#ff8a8a]%s[/color]" if is_error else "[color=#9aa3b2]%s[/color]") % escape_bbcode(text)


## Removes the button of a row made by add_action_notice.
func remove_notice_button(row: Control) -> void:
	if is_instance_valid(row) and row.get_child_count() > 1:
		row.get_child(1).queue_free()


## Adds a tool call row. Consecutive calls (no reply text in between) are folded into one
## collapsible group line such as "list_files ×13" so long runs don't flood the chat.
func add_tool_card(call_id: String, tool_name: String, source: String = "chat") -> ToolCard:
	var card := ToolCard.new()
	card.setup(call_id, tool_name, source, _scale)
	card.status_changed.connect(func(_st: String) -> void: queue_redraw())
	var last := _last_visible_child()
	if last is ToolGroup:
		(last as ToolGroup).add_card(card)
	elif last is ToolCard:
		var group := ToolGroup.new()
		group.setup(_scale)
		_append(group)
		move_child(group, last.get_index())
		remove_child(last)
		group.add_card(last)
		group.add_card(card)
	else:
		_append(card)
	return card


## The last row that is on screen; hidden (still empty) reply bubbles don't break a group.
func _last_visible_child() -> Node:
	for i in range(get_child_count() - 1, -1, -1):
		var c := get_child(i)
		if c == _working:
			continue
		if c is Control and (c as Control).visible:
			return c
	return null


static func escape_bbcode(s: String) -> String:
	return Markdown.escape_bbcode(s)


static func markdown_to_bbcode(md: String) -> String:
	return Markdown.to_bbcode(md)


# ---------------------------------------------------------------- your message

## Right-aligned rounded bubble that shrinks to short text and wraps long text at ~85% width.
class UserBubble:
	extends HBoxContainer
	## Long messages are clamped to this many lines, with a chevron to expand or collapse.
	const COLLAPSED_LINES := 5
	var _label: RichTextLabel
	var _plain := ""
	var _scale := 1.0
	var _collapsed := true
	var _toggle: ChevronButton

	func setup(text: String, attachments: Array, scale: float, images: Array = []) -> void:
		_scale = scale
		_plain = text
		var spacer := Control.new()
		spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		add_child(spacer)
		var panel := PanelContainer.new()
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(1, 1, 1, 0.08)
		sb.set_corner_radius_all(int(14 * scale))
		sb.content_margin_left = 12 * scale
		sb.content_margin_right = 12 * scale
		sb.content_margin_top = 8 * scale
		sb.content_margin_bottom = 8 * scale
		panel.add_theme_stylebox_override("panel", sb)
		panel.size_flags_horizontal = Control.SIZE_SHRINK_END
		add_child(panel)
		var col := VBoxContainer.new()
		panel.add_child(col)
		if not images.is_empty():
			var row := HFlowContainer.new()
			col.add_child(row)
			for tex in images:
				var t := TextureRect.new()
				t.texture = tex
				t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				t.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				t.custom_minimum_size = Vector2(120, 80) * scale
				ImagePreview.make_clickable(t, "Attached image")
				row.add_child(t)
			if _plain.length() < 20:
				_plain = "x".repeat(20)  # keep the bubble wide enough for the pictures
		_label = Widgets.rich(Markdown.to_bbcode(text), scale)
		_label.size_flags_horizontal = Control.SIZE_FILL
		# The label's height includes the line spacing below its last line; take it off the
		# bubble's bottom padding so the text sits in the middle.
		sb.content_margin_bottom = maxf(2.0 * scale, sb.content_margin_bottom - _label.get_theme_constant("line_separation"))
		_label.visible = text != ""
		col.add_child(_label)
		if not attachments.is_empty():
			var att := Label.new()
			att.text = "+ " + ", ".join(attachments)
			att.add_theme_font_size_override("font_size", int(11 * scale))
			att.add_theme_color_override("font_color", Color(0.6, 0.66, 0.76))
			col.add_child(att)
		# Expand / collapse chevron, bottom right, only shown for long messages.
		var bar := HBoxContainer.new()
		col.add_child(bar)
		var push := Control.new()
		push.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bar.add_child(push)
		_toggle = ChevronButton.new()
		_toggle.setup(scale)
		_toggle.visible = false
		_toggle.pressed.connect(func() -> void: set_collapsed(not _collapsed))
		bar.add_child(_toggle)
		resized.connect(_fit)
		_label.resized.connect(_apply_collapse)

	## Width = the text's natural width, capped at 85% of the transcript.
	func _fit() -> void:
		if size.x <= 0:
			return
		var font := _label.get_theme_font("normal_font")
		var fs := _label.get_theme_font_size("normal_font_size")
		var widest := 0.0
		for line in _plain.split("\n"):
			widest = maxf(widest, font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x)
		var w := minf(widest + 6 * _scale, size.x * 0.85 - 24 * _scale)
		if absf(_label.custom_minimum_size.x - w) > 1.0:
			_label.custom_minimum_size.x = w
		_apply_collapse.call_deferred()

	func set_collapsed(on: bool) -> void:
		_collapsed = on
		_apply_collapse()

	func is_collapsed() -> bool:
		return _collapsed and _toggle.visible

	## Clamps the text to COLLAPSED_LINES when it is longer, otherwise shows it all.
	func _apply_collapse() -> void:
		if _label == null or not _label.visible:
			return
		var font := _label.get_theme_font("normal_font")
		var fs := _label.get_theme_font_size("normal_font_size")
		var line := font.get_height(fs) + _label.get_theme_constant("line_separation")
		var limit := roundf(line * COLLAPSED_LINES)
		# Cut exactly where the next visual line starts, so no half line peeks out.
		if _label.get_line_count() > COLLAPSED_LINES:
			limit = roundf(_label.get_line_offset(COLLAPSED_LINES))
		var full := float(_label.get_content_height())
		var long := full > limit + line * 0.5
		_toggle.visible = long
		_toggle.get_parent().visible = long  # an empty row would still add spacing below the text
		_toggle.expanded = not _collapsed
		_toggle.tooltip_text = "Show less" if not _collapsed else "Show more"
		var clamped := long and _collapsed
		if _label.fit_content == clamped or (clamped and absf(_label.custom_minimum_size.y - limit) > 0.5):
			_label.fit_content = not clamped
			_label.clip_contents = clamped
			_label.custom_minimum_size.y = limit if clamped else 0.0


## Small drawn chevron: down = show more, up = show less.
class ChevronButton:
	extends Button
	var expanded := false:
		set(v):
			expanded = v
			queue_redraw()
	var s := 1.0

	func setup(scale: float) -> void:
		s = scale
		flat = true
		text = ""
		focus_mode = Control.FOCUS_NONE
		custom_minimum_size = Vector2(22, 18) * scale
		for state in ["normal", "hover", "pressed", "disabled", "focus", "hover_pressed"]:
			add_theme_stylebox_override(state, StyleBoxEmpty.new())
		mouse_entered.connect(queue_redraw)
		mouse_exited.connect(queue_redraw)

	func _draw() -> void:
		var ink := Color(1, 1, 1, 0.95 if is_hovered() else 0.65)
		Icons.draw(self, "expand_less" if expanded else "expand_more", size * 0.5, int(roundf(20.0 * s)), ink)


# ---------------------------------------------------------------- reply

class AssistantBubble:
	extends RefCounted
	var panel: VBoxContainer
	var label: RichTextLabel  # the first prose block (kept for callers that read it)
	var text := ""
	var model := ""
	var _scale := 1.0
	var _parts: Array = []  # [{type, node, src}] reused between renders so streaming doesn't flicker
	var _render_queued := false

	func setup(scale: float) -> void:
		_scale = scale
		panel = VBoxContainer.new()
		panel.add_theme_constant_override("separation", int(12 * scale))
		label = Widgets.rich("", scale)
		panel.add_child(label)
		_parts.append({"type": "text", "node": label, "src": null})
		panel.visible = false  # appears once text arrives; activity shows in the status line

	## Streamed text arrives in many small pieces; it is rendered at most once per frame.
	func append(delta: String) -> void:
		text += delta
		if not _render_queued:
			_render_queued = true
			_render.call_deferred()

	func set_text(full: String) -> void:
		text = full
		_render()

	## Prose goes in rich text labels; each fenced code block gets its own code box. Blocks whose
	## source did not change keep their label as is (only the growing last block is re-parsed).
	func _render() -> void:
		_render_queued = false
		if not is_instance_valid(panel):
			return
		panel.visible = text.strip_edges() != ""
		var blocks: Array = Markdown.split_blocks(text)
		for i in blocks.size():
			var b: Dictionary = blocks[i]
			if i < _parts.size() and _parts[i].type != b.type:
				for j in range(_parts.size() - 1, i - 1, -1):
					_parts[j].node.queue_free()
					_parts.remove_at(j)
			if i >= _parts.size():
				var node: Control
				if b.type == "code":
					node = CodeBox.new()
					(node as CodeBox).setup(_scale)
				elif b.type == "table":
					node = _table_box()
				else:
					node = Widgets.rich("", _scale)
				panel.add_child(node)
				_parts.append({"type": b.type, "node": node, "src": null})
			var n: Control = _parts[i].node
			if _parts[i].get("src") == b:
				continue
			_parts[i]["src"] = b
			if b.type == "text":
				(n as RichTextLabel).text = Markdown.to_bbcode(b.text)
			elif b.type == "table":
				(n.get_child(0) as RichTextLabel).text = Markdown.table_bbcode(b.rows)
			else:
				(n as CodeBox).set_code(b.code, b.lang)
		for j in range(_parts.size() - 1, blocks.size() - 1, -1):
			if j == 0:
				break  # keep the first label so the reply always has one
			_parts[j].node.queue_free()
			_parts.remove_at(j)
		if not _parts.is_empty() and _parts[0].node is RichTextLabel:
			label = _parts[0].node

	## A table sits in a rounded, bordered card (the grid itself has no square borders), with a
	## small inset so the header row's background never pokes out of the rounded corners.
	func _table_box() -> PanelContainer:
		var box := PanelContainer.new()
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(1, 1, 1, 0.02)
		sb.border_color = TableGrid.LINE
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(int(8 * _scale))
		sb.set_content_margin_all(1)
		box.add_theme_stylebox_override("panel", sb)
		var l := Widgets.rich("", _scale)
		l.add_theme_constant_override("table_h_separation", 0)
		l.add_theme_constant_override("table_v_separation", 0)
		TableGrid.attach(l, _scale, 8.0 * _scale - 1.0)
		box.add_child(l)
		return box

	## Records which model wrote this reply (shown in the status line, not as a tooltip).
	func set_model(p_model: String) -> void:
		model = p_model

	func set_thinking() -> void:
		pass

	func finish() -> void:
		if _render_queued:
			_render()
		if is_instance_valid(panel):
			panel.visible = text.strip_edges() != ""


# ---------------------------------------------------------------- code box

## A fenced code block: dark rounded box, monospace text, language label and a Copy button.
class CodeBox:
	extends PanelContainer
	var _code := ""
	var _lang_label: Label
	var _copy: Button
	var _body: RichTextLabel
	## Copy sits on a layer above the code, so it can stay in view while a long block scrolls.
	var _overlay: Control
	var _scroll: ScrollContainer
	var _stuck_style: StyleBoxFlat
	var _s := 1.0

	func setup(scale: float) -> void:
		_s = scale
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0, 0, 0, 0.35)
		sb.border_color = Color(1, 1, 1, 0.08)
		sb.set_border_width_all(maxi(1, int(scale)))
		sb.set_corner_radius_all(int(8 * scale))
		sb.content_margin_left = 10 * scale
		sb.content_margin_right = 8 * scale
		sb.content_margin_top = 4 * scale
		sb.content_margin_bottom = 8 * scale
		add_theme_stylebox_override("panel", sb)
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", int(2 * scale))
		add_child(col)
		var head := HBoxContainer.new()
		col.add_child(head)
		_lang_label = Label.new()
		_lang_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_lang_label.add_theme_font_size_override("font_size", int(11 * scale))
		_lang_label.add_theme_color_override("font_color", MUTED)
		head.add_child(_lang_label)
		_copy = Button.new()
		_copy.text = "Copy"
		_copy.icon = Icons.get_icon("content_copy", int(roundf(16.0 * scale)))
		for state in ["icon_normal_color", "icon_hover_color", "icon_pressed_color", "icon_focus_color"]:
			_copy.add_theme_color_override(state, MUTED)
		_copy.flat = true
		_copy.focus_mode = Control.FOCUS_NONE
		_copy.tooltip_text = "Copy to clipboard"
		_copy.add_theme_font_size_override("font_size", int(11 * scale))
		_copy.add_theme_color_override("font_color", MUTED)
		_copy.pressed.connect(_on_copy)
		# Background for when the button floats over the code.
		_stuck_style = StyleBoxFlat.new()
		_stuck_style.bg_color = Color(0.11, 0.115, 0.125, 0.96)
		_stuck_style.set_corner_radius_all(int(6 * scale))
		_stuck_style.content_margin_left = 6 * scale
		_stuck_style.content_margin_right = 6 * scale
		for state in ["normal", "hover", "pressed"]:
			_copy.add_theme_stylebox_override(state, _stuck_style)  # drawn only while not flat
		head.custom_minimum_size.y = _copy.get_combined_minimum_size().y
		_body = Widgets.rich("", scale)
		var mono: Font = null
		if mono == null:
			var sys := SystemFont.new()
			sys.font_names = PackedStringArray(["JetBrains Mono", "Cascadia Mono", "Consolas", "SF Mono", "Menlo", "DejaVu Sans Mono", "Liberation Mono", "monospace"])
			mono = sys
		if mono != null:
			_body.add_theme_font_override("normal_font", mono)
			_body.add_theme_font_override("mono_font", mono)
		_body.add_theme_font_size_override("normal_font_size", int(12 * scale))
		_body.add_theme_font_size_override("mono_font_size", int(12 * scale))
		col.add_child(_body)
		_overlay = Control.new()
		_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_overlay)  # last child: drawn above the code
		_overlay.add_child(_copy)
		_overlay.resized.connect(_place_copy)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_ENTER_TREE:
			var n := get_parent()
			while n != null and not n is ScrollContainer:
				n = n.get_parent()
			_scroll = n as ScrollContainer
			# Scrolling moves the scroll container's content; follow that (it also fires for
			# scroll positions set from code, which the scrollbar's signal does not).
			if _content() != null and not _content().item_rect_changed.is_connected(_place_copy):
				_content().item_rect_changed.connect(_place_copy)
			_place_copy.call_deferred()
		elif what == NOTIFICATION_EXIT_TREE:
			if _content() != null and _content().item_rect_changed.is_connected(_place_copy):
				_content().item_rect_changed.disconnect(_place_copy)
			_scroll = null

	func _content() -> Control:
		return _scroll.get_child(0) as Control if _scroll != null and _scroll.get_child_count() > 0 else null

	## Top right of the block; once the block's top scrolls out of view, the button follows the
	## top of the visible area until it reaches the bottom of the block.
	func _place_copy() -> void:
		if _copy == null or _overlay == null:
			return
		var btn := _copy.get_combined_minimum_size()
		var y := 0.0
		if _scroll != null and is_inside_tree():
			var hidden_top := _scroll.get_global_rect().position.y - _overlay.get_global_rect().position.y
			y = clampf(hidden_top + 4.0 * _s, 0.0, maxf(0.0, _overlay.size.y - btn.y))
		_copy.flat = y <= 0.0
		_copy.size = btn
		_copy.position = Vector2(roundf(_overlay.size.x - btn.x), roundf(y))

	func set_code(code: String, lang: String) -> void:
		_code = code
		_lang_label.text = lang if lang != "" else "code"
		_body.text = "[code]%s[/code]" % Markdown.escape_bbcode(code)

	func get_code() -> String:
		return _code

	func _on_copy() -> void:
		DisplayServer.clipboard_set(_code)
		_copy.text = "Copied"
		await get_tree().create_timer(1.5).timeout
		if is_instance_valid(_copy):
			_copy.text = "Copy"


# ---------------------------------------------------------------- tool row

class ToolCard:
	extends VBoxContainer
	signal decided(decision: String)
	signal status_changed(status: String)

	var call_id := ""
	var tool_name := ""
	var source := "chat"
	var header: RowHeader
	var status_label: StatusIcon
	var body: PanelContainer
	var args_label: RichTextLabel
	var result_label: RichTextLabel
	var approval_box: PanelContainer
	var approval_row: HFlowContainer
	var image_rect: TextureRect
	var _status := "pending"
	var _awaiting := false
	var _hint := ""
	var args: Dictionary = {}

	func setup(p_id: String, p_name: String, p_source: String, scale: float) -> void:
		call_id = p_id
		tool_name = p_name
		source = p_source
		add_theme_constant_override("separation", int(3 * scale))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", int(4 * scale))
		add_child(row)
		status_label = StatusIcon.new()
		status_label.setup(scale)
		row.add_child(status_label)
		header = RowHeader.new()
		header.setup(scale)
		header.pressed.connect(_toggle)
		row.add_child(header)

		# Details: arguments and result in a dark code panel.
		body = PanelContainer.new()
		body.visible = false
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0, 0, 0, 0.25)
		sb.border_color = Color(1, 1, 1, 0.08)
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(int(6 * scale))
		sb.set_content_margin_all(8 * scale)
		sb.content_margin_left = 10 * scale
		body.add_theme_stylebox_override("panel", sb)
		add_child(body)
		var details := VBoxContainer.new()
		body.add_child(details)
		args_label = Widgets.rich("", scale)
		args_label.add_theme_font_size_override("normal_font_size", int(12 * scale))
		details.add_child(args_label)
		result_label = Widgets.rich("", scale)
		result_label.add_theme_font_size_override("normal_font_size", int(12 * scale))
		result_label.visible = false
		details.add_child(result_label)
		image_rect = TextureRect.new()
		image_rect.visible = false
		image_rect.expand_mode = TextureRect.EXPAND_FIT_WIDTH_PROPORTIONAL
		image_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT
		image_rect.custom_minimum_size = Vector2(0, 160 * scale)
		ImagePreview.make_clickable(image_rect, "Screenshot")
		details.add_child(image_rect)

		# Approval prompt.
		approval_box = PanelContainer.new()
		approval_box.visible = false
		var ab := StyleBoxFlat.new()
		ab.bg_color = Color(1.0, 0.7, 0.3, 0.08)
		ab.border_color = Color(1.0, 0.7, 0.3, 0.35)
		ab.set_border_width_all(maxi(1, int(scale)))
		ab.set_corner_radius_all(int(8 * scale))
		ab.set_content_margin_all(8 * scale)
		approval_box.add_theme_stylebox_override("panel", ab)
		add_child(approval_box)
		var abox := VBoxContainer.new()
		approval_box.add_child(abox)
		var q := Label.new()
		q.text = "Allow this change?"
		q.add_theme_font_size_override("font_size", int(12 * scale))
		abox.add_child(q)
		approval_row = HFlowContainer.new()
		abox.add_child(approval_row)
		for d in [["Approve", "approve"], ["Reject", "reject"], ["Always allow this session", "always"]]:
			var b := Button.new()
			b.text = d[0]
			b.add_theme_font_size_override("font_size", int(12 * scale))
			var decision: String = d[1]
			b.pressed.connect(func() -> void: resolve(decision))
			approval_row.add_child(b)
		set_status("pending")
		_refresh_header()

	func _ready() -> void:
		status_label.align_to(header)

	func set_arguments(p_args: Variant) -> void:
		# IN: the command for shell tools, otherwise the arguments as compact JSON.
		var s: String
		if typeof(p_args) == TYPE_DICTIONARY and (p_args as Dictionary).has("command"):
			s = str(p_args.command)
		else:
			s = JSON.stringify(p_args)
		if s.length() > ARG_PREVIEW_CHARS:
			s = s.left(ARG_PREVIEW_CHARS) + "\n…"
		args_label.text = "[color=#7d8590]IN [/color]  [code]%s[/code]" % s.replace("[", "[lb]")
		if typeof(p_args) == TYPE_DICTIONARY:
			args = p_args
			for key in ["path", "node_path", "scene_path", "dir", "glob", "type", "class_name", "name", "target"]:
				if p_args.has(key):
					_hint = str(p_args[key])
					break
		_refresh_header()

	func set_status(s: String) -> void:
		_status = s
		status_label.set_state(s)
		status_changed.emit(s)

	func get_status() -> String:
		return _status

	func set_result(r: Dictionary) -> void:
		var ok: bool = r.get("ok", false)
		if _status != "rejected":
			set_status("done" if ok else "failed")
		var text: String
		if ok:
			var res: Variant = r.get("result")
			text = res if typeof(res) == TYPE_STRING else JSON.stringify(res, "  ")
		else:
			text = str(r.get("error", ""))
		if text.length() > RESULT_PREVIEW_CHARS:
			text = text.left(RESULT_PREVIEW_CHARS) + "\n…"
		result_label.text = "[color=%s]OUT[/color]  [code]%s[/code]" % ["#7d8590" if ok else "#ff8a8a", text.replace("[", "[lb]")]
		result_label.visible = true
		var images: Array = r.get("images", [])
		if not images.is_empty():
			var img := Image.new()
			if img.load_png_from_buffer(Marshalls.base64_to_raw(str(images[0].data))) == OK:
				image_rect.texture = ImageTexture.create_from_image(img)
				image_rect.visible = true
		_refresh_header()

	## Shows the approval prompt and waits for a decision ("approve", "reject" or "always").
	func ask_approval() -> String:
		_awaiting = true
		approval_box.visible = true
		body.visible = true
		set_status("awaiting approval")
		_refresh_header()
		var decision: String = await decided
		return decision

	func resolve(decision: String) -> void:
		if not _awaiting:
			return
		_awaiting = false
		approval_box.visible = false
		body.visible = false
		set_status("running" if decision != "reject" else "rejected")
		_refresh_header()
		decided.emit(decision)

	func is_awaiting() -> bool:
		return _awaiting

	func _toggle() -> void:
		body.visible = not body.visible
		_refresh_header()

	func _refresh_header() -> void:
		var origin := "MCP · " if source == "mcp" else ""
		var arrow := "  ⌄" if body.visible else "  ›"
		header.text = "%s%s%s" % [origin, ToolText.describe_bbcode(tool_name, args, _status), arrow]
		header.tooltip_text = "%s (%s). Click to show the arguments and result." % [tool_name, _status]

	## The call in plain words for its status, e.g. "Editing hud.gd".
	func describe() -> String:
		return ToolText.describe(tool_name, args, _status)


# ---------------------------------------------------------------- row header

## Clickable, wrapping text line used as the header of tool rows. A plain Label with no
## padding, so its first line starts exactly at the top and the status icon beside it can be
## centred on the letters (a Button centres multi-line text unpredictably).
class RowHeader:
	extends PanelContainer
	signal pressed()
	var label: RichTextLabel
	var s := 1.0
	var _plain := ""
	static var _tag_re: RegEx = null
	## BBCode in, plain text out (the plain text is what tests and tooltips read).
	var text: String:
		get:
			return _plain
		set(v):
			label.text = v
			if _tag_re == null:
				_tag_re = RegEx.create_from_string("\\[(?!lb\\])[^\\]]*\\]")
			_plain = _tag_re.sub(v, "", true).replace("[lb]", "[")

	func setup(scale: float) -> void:
		s = scale
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		mouse_filter = Control.MOUSE_FILTER_STOP
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		var pad := StyleBoxEmpty.new()
		pad.content_margin_top = 1 * scale
		pad.content_margin_bottom = 1 * scale
		add_theme_stylebox_override("panel", pad)
		label = RichTextLabel.new()
		label.bbcode_enabled = true
		label.fit_content = true
		label.scroll_active = false
		label.selection_enabled = false
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		label.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
		label.add_theme_constant_override("line_separation", int(2 * scale))
		for key in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size"]:
			label.add_theme_font_size_override(key, int(13 * scale))
		label.add_theme_font_size_override("mono_font_size", int(12 * scale))
		label.add_theme_color_override("default_color", MUTED)
		add_child(label)
		mouse_entered.connect(func() -> void: label.add_theme_color_override("default_color", TEXT_COLOR))
		mouse_exited.connect(func() -> void: label.add_theme_color_override("default_color", MUTED))

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			pressed.emit()
			accept_event()

	## Distance from the top of this header to the visual middle of its first line of text.
	func first_line_center() -> float:
		var font := label.get_theme_font("normal_font")
		var fs := label.get_theme_font_size("normal_font_size")
		var top := get_theme_stylebox("panel").get_margin(SIDE_TOP)
		return top + label.position.y + font.get_ascent(fs) - 0.35 * fs


# ---------------------------------------------------------------- status icon

## Drawn status icon for tool rows: a spinning circular loader while running, a check mark
## when done, ✕ when failed, a dot while waiting for approval, a slash when skipped. Drawn
## rather than font glyphs, so it looks the same with any editor font and scale.
class StatusIcon:
	extends Control
	const COLORS := {
		"pending": Color(0.6, 0.64, 0.72), "awaiting approval": Color(1.0, 0.7, 0.3),
		"running": Color(0.45, 0.68, 1.0), "done": Color(0.45, 0.82, 0.55),
		"failed": Color(1.0, 0.5, 0.5), "rejected": Color(0.75, 0.6, 0.6),
	}
	const GLYPHS := {
		"pending": "○", "awaiting approval": "◐", "running": "◌",
		"done": "✓", "failed": "✕", "rejected": "⊘",
	}
	var state := "pending"
	var s := 1.0
	## Height of the text line the icon sits beside; the icon is centred on it.
	var line_h := 18.0
	## Vertical centre of the visible letters on that line (below the line box's middle,
	## because fonts reserve more room above the baseline than below it).
	var center_y := 9.0
	## The state as a character, for tests and accessibility text.
	var text: String:
		get:
			return GLYPHS.get(state, "•")

	func setup(scale: float) -> void:
		s = scale
		line_h = 18.0 * scale
		center_y = 9.0 * scale
		# As tall as the first text line, so it lines up with it when the text wraps.
		custom_minimum_size = Vector2(16, 18) * scale
		size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		mouse_filter = Control.MOUSE_FILTER_STOP

	var _header: Control = null

	## Follows `header` (a RowHeader): the icon is centred on the letters of its first line.
	func align_to(header: Control) -> void:
		_header = header
		# Redraw whenever the icon or its text moves, resizes or appears (Godot 4.3 keeps the
		# drawing from when a collapsed group's rows were still unlaid out otherwise).
		for sig in [header.item_rect_changed, item_rect_changed, visibility_changed]:
			if not sig.is_connected(queue_redraw):
				sig.connect(queue_redraw)
		queue_redraw()

	func _notification(what: int) -> void:
		if what == NOTIFICATION_VISIBILITY_CHANGED or what == NOTIFICATION_ENTER_TREE:
			queue_redraw()

	func _icon_center_y() -> float:
		if _header == null or not is_instance_valid(_header) or not _header.has_method("first_line_center"):
			return center_y
		return _header.position.y - position.y + float(_header.call("first_line_center"))

	func set_state(st: String) -> void:
		state = st
		tooltip_text = st
		set_process(st == "running")
		queue_redraw()

	func _process(_delta: float) -> void:
		queue_redraw()

	func _draw() -> void:
		var c := Vector2(size.x * 0.5, roundf(_icon_center_y()))
		var col: Color = COLORS.get(state, Color.WHITE)
		var px := int(roundf(16.0 * s))
		match state:
			"running":
				# progress_activity, spinning around its centre.
				var tex := Icons.get_icon("progress_activity", px)
				if tex != null:
					var a := fmod(Time.get_ticks_msec() / 1000.0 * TAU * 1.2, TAU)
					draw_set_transform(c, a, Vector2.ONE)
					draw_texture(tex, -tex.get_size() * 0.5, col)
					draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
			"done":
				Icons.draw(self, "check", c, px, col)
			"failed":
				Icons.draw(self, "close", c, px, col)
			"awaiting approval":
				Icons.draw(self, "pending", c, px, col)
			"rejected":
				Icons.draw(self, "block", c, px, col)
			_:
				draw_arc(c, 4.0 * s, 0.0, TAU, 32, Color(col, 0.6), maxf(1.0, s), true)


# ---------------------------------------------------------------- plain-language tool lines

## Turns tool calls into short plain sentences for the transcript: "Read player.gd",
## "Editing hud.gd", "Set position on Player", "Searched for "jump"". Tools without a
## special case are phrased from their name (tilemap_set_cells -> "Set tilemap cells").
class ToolText:
	## first word of a tool name -> [base, -ing, past]
	const VERBS := {
		"read": ["Read", "Reading", "Read"], "get": ["Check", "Checking", "Checked"],
		"list": ["List", "Listing", "Listed"], "find": ["Find", "Finding", "Found"],
		"search": ["Search", "Searching", "Searched"], "set": ["Set", "Setting", "Set"],
		"add": ["Add", "Adding", "Added"], "create": ["Create", "Creating", "Created"],
		"remove": ["Remove", "Removing", "Removed"], "delete": ["Delete", "Deleting", "Deleted"],
		"rename": ["Rename", "Renaming", "Renamed"], "move": ["Move", "Moving", "Moved"],
		"copy": ["Copy", "Copying", "Copied"], "duplicate": ["Duplicate", "Duplicating", "Duplicated"],
		"run": ["Run", "Running", "Ran"], "stop": ["Stop", "Stopping", "Stopped"],
		"validate": ["Check", "Checking", "Checked"], "check": ["Check", "Checking", "Checked"],
		"edit": ["Edit", "Editing", "Edited"], "write": ["Write", "Writing", "Wrote"],
		"attach": ["Attach", "Attaching", "Attached"], "connect": ["Connect", "Connecting", "Connected"],
		"disconnect": ["Disconnect", "Disconnecting", "Disconnected"], "save": ["Save", "Saving", "Saved"],
		"open": ["Open", "Opening", "Opened"], "close": ["Close", "Closing", "Closed"],
		"capture": ["Capture", "Capturing", "Captured"], "fetch": ["Fetch", "Fetching", "Fetched"],
		"generate": ["Generate", "Generating", "Generated"], "install": ["Install", "Installing", "Installed"],
		"export": ["Export", "Exporting", "Exported"], "reimport": ["Reimport", "Reimporting", "Reimported"],
		"refresh": ["Refresh", "Refreshing", "Refreshed"], "scaffold": ["Scaffold", "Scaffolding", "Scaffolded"],
		"setup": ["Set up", "Setting up", "Set up"], "make": ["Make", "Making", "Made"],
		"change": ["Change", "Changing", "Changed"], "clear": ["Clear", "Clearing", "Cleared"],
		"build": ["Build", "Building", "Built"], "bake": ["Bake", "Baking", "Baked"],
		"fit": ["Fit", "Fitting", "Fitted"], "focus": ["Focus", "Focusing", "Focused"],
		"look": ["Aim", "Aiming", "Aimed"], "select": ["Select", "Selecting", "Selected"],
		"replace": ["Replace", "Replacing", "Replaced"], "send": ["Send", "Sending", "Sent"],
		"call": ["Call", "Calling", "Called"], "eval": ["Evaluate", "Evaluating", "Evaluated"],
		"wait": ["Wait for", "Waiting for", "Waited for"], "watch": ["Watch", "Watching", "Watched"],
		"pause": ["Pause", "Pausing", "Paused"], "convert": ["Convert", "Converting", "Converted"],
		"group": ["Group", "Grouping", "Grouped"], "fill": ["Fill", "Filling", "Filled"],
		"erase": ["Erase", "Erasing", "Erased"], "paint": ["Paint", "Painting", "Painted"],
		"reload": ["Reload", "Reloading", "Reloaded"], "instance": ["Instance", "Instancing", "Instanced"],
		"reparent": ["Reparent", "Reparenting", "Reparented"], "commit": ["Commit", "Committing", "Committed"],
		"push": ["Push", "Pushing", "Pushed"], "pull": ["Pull", "Pulling", "Pulled"],
	}
	## Objects that the target replaces: "Read player.gd" rather than "Read file player.gd".
	const GENERIC := ["file", "files", "script", "scene", "node", "folder", "resource", "texture", "url", ""]
	const TARGET_KEYS := ["path", "dir", "command", "scene_path", "file", "script", "node_path", "from", "query", "url", "name", "preset", "animation", "action", "group", "type", "target"]

	## The tense to use for a card status.
	static func tense(status: String) -> int:
		match status:
			"running", "pending", "awaiting approval":
				return 1
			"done":
				return 2
		return 0

	## {verb: [base, ing, past], object: String, target: String} for one call.
	static func parts(tool: String, args: Dictionary) -> Dictionary:
		var words := tool.split("_")
		var verb: Array = []
		var rest: Array = []
		if words[0] == "git":
			verb = ["Run", "Running", "Ran"]
			rest = ["git"] + Array(words.slice(1))
		elif words[0] == "game" and words.size() > 1:
			for i in range(1, words.size()):
				if verb.is_empty() and VERBS.has(words[i]):
					verb = VERBS[words[i]]
				else:
					rest.append(words[i])
			rest.append("in the game")
		else:
			for w in words:
				if verb.is_empty() and VERBS.has(w):
					verb = VERBS[w]
				else:
					rest.append(w)
		if verb.is_empty():
			verb = ["Use", "Using", "Used"]
			rest = Array(words)
		# Searches read better by their query: 'Searched for "jump"'.
		if verb[0] == "Search" and typeof(args.get("query")) == TYPE_STRING:
			return {"verb": verb, "object": "", "target": "for \"%s\"" % str(args.query).left(40)}
		return {"verb": verb, "object": " ".join(rest), "target": target_of(args)}

	static func target_of(args: Dictionary) -> String:
		for k in TARGET_KEYS:
			if args.has(k) and typeof(args[k]) == TYPE_STRING and str(args[k]) != "":
				var v := str(args[k])
				if k == "query":
					return "\"%s\"" % v.left(40)
				if v == "res://":
					return "the project"
				if v.begins_with("res://") or v.begins_with("user://"):
					return v.trim_suffix("/").get_file() if v.trim_suffix("/").get_file() != "" else v
				if k in ["node_path", "path"] and (v == "." or v == ""):
					return "the scene root"
				if k in ["node_path", "path"] and v.contains("/"):
					return v.get_file()
				return v.left(48)
		if args.has("paths") and typeof(args.paths) == TYPE_ARRAY and not (args.paths as Array).is_empty():
			var first := str(args.paths[0])
			var name := first.get_file() if first.contains("/") else first
			return name + ("" if args.paths.size() == 1 else " +%d more" % (args.paths.size() - 1))
		return ""

	## One call as a sentence, e.g. "Editing hud.gd", "Couldn't read player.gd".
	static func describe(tool: String, args: Dictionary, status: String) -> String:
		var t := tense(status)
		match tool:
			"set_node_property":
				var props: Array = (args.properties as Dictionary).keys() if typeof(args.get("properties")) == TYPE_DICTIONARY else []
				if args.has("property"):
					props.push_front(str(args.property))
				var what := ", ".join(props.slice(0, 3)) if not props.is_empty() else "properties"
				return _fail_or(t, ["Set", "Setting", "Set"][t] + " %s on %s" % [what, target_of(args) if target_of(args) != "" else "a node"], status)
			"add_node":
				var type := str(args.get("type", "node"))
				var nm := str(args.get("name", ""))
				return _fail_or(t, ["Add", "Adding", "Added"][t] + " " + type + (" \"%s\"" % nm if nm != "" else ""), status)
			"run_current_scene":
				return _fail_or(t, ["Run", "Running", "Ran"][t] + " the current scene", status)
			"run_project":
				return _fail_or(t, ["Run", "Running", "Ran"][t] + " the game", status)
			"get_open_scene":
				return _fail_or(t, ["Check", "Checking", "Checked"][t] + " the open scene", status)
		var p := parts(tool, args)
		var obj: String = p.object
		var target: String = p.target
		var text: String = p.verb[t]
		if target != "" and obj in GENERIC:
			text += " " + target
		elif target != "":
			text += " %s (%s)" % [obj, target]
		elif obj != "":
			text += " " + obj
		return _fail_or(t, text, status)

	## describe() with the verb in bold and the target (file, node, command) in blue.
	static func describe_bbcode(tool: String, args: Dictionary, status: String) -> String:
		var plain := describe(tool, args, status)
		var target := str(parts(tool, args).target)
		var lead_words := 2 if plain.begins_with("Couldn't ") or plain.begins_with("Skipped: ") else 1
		var words := plain.split(" ", true, lead_words)
		var lead := " ".join(words.slice(0, lead_words))
		var rest := words[lead_words] if words.size() > lead_words else ""
		var out := "[color=#e6e8ee][b]%s[/b][/color]" % Markdown.escape_bbcode(lead)
		if rest == "":
			return out
		var esc_rest := Markdown.escape_bbcode(rest)
		var esc_target := Markdown.escape_bbcode(target)
		if target != "" and esc_rest.contains(esc_target):
			var i := esc_rest.rfind(esc_target)
			esc_rest = esc_rest.substr(0, i) + "[color=#79b8ff]" + esc_target + "[/color]" + esc_rest.substr(i + esc_target.length())
		return out + " " + esc_rest

	static func _fail_or(t: int, text: String, status: String) -> String:
		if status == "failed":
			return "Couldn't " + text.substr(0, 1).to_lower() + text.substr(1)
		if status == "rejected":
			return "Skipped: " + text
		return text

	## Nouns used when counting calls in a group header ("read 2 files", "ran 4 commands").
	const NOUNS := {
		"read_file": "file", "edit_file": "file", "write_file": "file", "list_files": "folder",
		"create_script": "script", "validate_script": "script", "attach_script": "script",
		"run_shell_command": "command", "run_gdscript": "editor script", "run_headless_script": "headless script",
		"add_node": "node", "remove_node": "node", "rename_node": "node", "set_node_property": "property",
		"get_node_properties": "node", "move_file": "file", "copy_file": "file", "delete_file": "file",
		"fetch_url": "page", "capture_viewport": "screenshot", "get_class_docs": "class",
	}

	static func _counted(noun: String, n: int) -> String:
		if n == 1:
			return ("an " if noun.substr(0, 1) in ["a", "e", "i", "o", "u"] else "a ") + noun
		var plural := noun + ("es" if noun.ends_with("s") or noun.ends_with("ch") else "s")
		return "%d %s" % [n, plural]

	## A group header like Claude's: "Read 2 files, edited 3 files, ran 4 commands".
	static func summarize_counts(calls: Array) -> String:
		var order: Array = []
		var groups := {}  # key -> {text, count, query}
		for c: Dictionary in calls:
			var tool := str(c.name)
			var args: Dictionary = c.get("args", {})
			var key: String
			var entry: Dictionary
			if tool in ["run_current_scene", "run_project", "get_open_scene"]:
				key = tool
				entry = {"fixed": describe(tool, {}, "done")}
			elif tool == "search_in_files" or tool == "find_symbol_usages":
				key = "search"
				entry = {"search": str(args.get("query", args.get("name", "")))}
			else:
				var p := parts(tool, args)
				var noun: String = NOUNS.get(tool, "")
				key = str(p.verb[2]) + "|" + (noun if noun != "" else str(p.object))
				entry = {"verb": p.verb[2], "noun": noun, "object": p.object}
			if not groups.has(key):
				order.append(key)
				entry["count"] = 0
				groups[key] = entry
			groups[key].count += 1
		var out := PackedStringArray()
		for key in order:
			var g: Dictionary = groups[key]
			var n: int = g.count
			var text: String
			if g.has("fixed"):
				text = str(g.fixed) + ("" if n == 1 else " ×%d" % n)
			elif g.has("search"):
				text = ("Searched for \"%s\"" % str(g.search).left(30)) if n == 1 else "Ran %d searches" % n
			elif str(g.noun) != "":
				text = "%s %s" % [g.verb, _counted(str(g.noun), n)]
			else:
				text = str(g.verb) + (" " + str(g.object) if str(g.object) != "" else "") + ("" if n == 1 else " ×%d" % n)
			out.append(text if out.is_empty() else text.substr(0, 1).to_lower() + text.substr(1))
		return ", ".join(out)

	## A run of calls in one line: "Read player.gd, hud.gd · Edited 8 files · Searched for "jump"".
	static func summarize(calls: Array) -> String:
		var order: Array = []
		var groups := {}  # key -> {verb_past, object, targets: Array, count}
		for c: Dictionary in calls:
			var tool := str(c.name)
			if tool in ["run_current_scene", "run_project", "get_open_scene"]:
				# Fixed phrases ("Ran the current scene"), counted when repeated.
				var phrase := describe(tool, {}, "done")
				if not groups.has(phrase):
					order.append(phrase)
					groups[phrase] = {"verb": phrase, "object": "", "targets": [], "count": 0, "generic": true}
				groups[phrase].count += 1
				continue
			var p := parts(tool, c.get("args", {}))
			var obj: String = p.object if not p.object in GENERIC else ""
			var key: String = p.verb[2] + "|" + obj
			if not groups.has(key):
				order.append(key)
				groups[key] = {"verb": p.verb[2], "object": obj, "targets": [], "count": 0, "generic": p.object in GENERIC}
			var g: Dictionary = groups[key]
			g.count += 1
			if p.target != "" and not p.target in g.targets:
				g.targets.append(p.target)
		var out := PackedStringArray()
		for key in order:
			var g: Dictionary = groups[key]
			var line: String = g.verb
			if g.object != "":
				line += " " + g.object
			var targets: Array = g.targets
			var listed := ""
			if targets.size() > 2:
				listed = "%s, %s +%d more" % [targets[0], targets[1], targets.size() - 2]
			elif not targets.is_empty():
				listed = ", ".join(targets)
			if listed != "":
				line += (" (%s)" % listed) if g.object != "" else " " + listed
			elif g.count > 1:
				line += " ×%d" % g.count
			out.append(line)
		return "  ·  ".join(out)


# ---------------------------------------------------------------- tool group

## One collapsible line for a run of consecutive tool calls: "✓ Read player.gd · Edited 3 files ▸".
## Opens by itself when a call inside needs approval.
class ToolGroup:
	extends VBoxContainer
	var header: RowHeader
	var status_label: StatusIcon
	var list: VBoxContainer
	var cards: Array = []
	var _expanded := false
	var _busy := false

	func setup(scale: float) -> void:
		add_theme_constant_override("separation", int(3 * scale))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", int(4 * scale))
		add_child(row)
		status_label = StatusIcon.new()
		status_label.setup(scale)
		row.add_child(status_label)
		header = RowHeader.new()
		header.setup(scale)
		header.pressed.connect(func() -> void: set_expanded(not _expanded))
		row.add_child(header)
		# The steps, in a rounded box with a thin line between rows (like Claude's activity list).
		var box := PanelContainer.new()
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0, 0, 0, 0)
		sb.border_color = Color(1, 1, 1, 0.12)
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(int(10 * scale))
		sb.content_margin_left = 12 * scale
		sb.content_margin_right = 12 * scale
		sb.content_margin_top = 4 * scale
		sb.content_margin_bottom = 4 * scale
		box.add_theme_stylebox_override("panel", sb)
		add_child(box)
		list = VBoxContainer.new()
		list.add_theme_constant_override("separation", int(12 * scale))
		list.draw.connect(_draw_dividers)
		list.sort_children.connect(list.queue_redraw)
		box.add_child(list)
		_divider_pad = 6 * scale
		set_expanded(false)

	var _divider_pad := 6.0

	## Thin full-width lines between the rows of the box.
	func _draw_dividers() -> void:
		var kids := list.get_children()
		var extend := 12.0 * (_divider_pad / 6.0)
		for i in range(1, kids.size()):
			var k := kids[i] as Control
			if k == null or not k.visible:
				continue
			var y := roundf(k.position.y - list.get_theme_constant("separation") * 0.5) + 0.5
			list.draw_line(Vector2(-extend, y), Vector2(list.size.x + extend, y), Color(1, 1, 1, 0.1), 1.0)

	func _ready() -> void:
		status_label.align_to(header)

	func add_card(card: ToolCard) -> void:
		cards.append(card)
		list.add_child(card)
		card.status_changed.connect(func(_s: String) -> void: _refresh())
		_refresh()

	func set_expanded(on: bool) -> void:
		_expanded = on
		list.get_parent().visible = on
		_refresh()

	func is_expanded() -> bool:
		return _expanded

	func _refresh() -> void:
		var counts := {}
		var order: Array = []
		var failed := 0
		var waiting := false
		_busy = false
		for c in cards:
			var n: String = c.tool_name
			if not counts.has(n):
				order.append(n)
				counts[n] = 0
			counts[n] += 1
			match c.get_status():
				"failed":
					failed += 1
				"awaiting approval":
					waiting = true
				"running", "pending":
					_busy = true
		var calls: Array = []
		var current := ""
		for c in cards:
			calls.append({"name": c.tool_name, "args": c.args})
			if c.get_status() in ["running", "awaiting approval"]:
				current = c.describe()
		var summary := ToolText.summarize_counts(calls)
		if current != "":
			summary = current + "…"
		if failed > 0:
			summary += "  ·  %d failed" % failed
		header.text = "%s  %s" % [summary, "⌃" if _expanded else "⌄"]
		header.tooltip_text = "%d tool calls. Click to %s." % [cards.size(), "collapse" if _expanded else "show them"]
		if waiting:
			status_label.set_state("awaiting approval")
			if not _expanded:
				set_expanded(true)  # the user has to see the Approve buttons
		elif _busy:
			status_label.set_state("running")
		elif failed > 0:
			status_label.set_state("failed")
		else:
			status_label.set_state("done")


# ---------------------------------------------------------------- working indicator

class WorkingRow:
	extends HBoxContainer
	var _star: Star
	var _label: Label
	var _meta: Label  # elapsed time and tokens, dimmer, after the phase

	func setup(scale: float) -> void:
		add_theme_constant_override("separation", 0)
		_star = Star.new()
		_star.s = scale
		_star.custom_minimum_size = Vector2(GUTTER, 18) * scale
		add_child(_star)
		_label = Label.new()
		_label.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
		_label.add_theme_font_size_override("font_size", int(13 * scale))
		_label.add_theme_color_override("font_color", Color(0.85, 0.6, 0.5))
		add_child(_label)
		_meta = Label.new()
		_meta.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
		_meta.add_theme_font_size_override("font_size", int(11 * scale))
		_meta.add_theme_color_override("font_color", Color(MUTED, MUTED.a * 0.7))
		add_child(_meta)

	func set_text(t: String) -> void:
		_label.text = t

	func set_meta_text(t: String) -> void:
		_meta.text = ("  ·  " + t) if t != "" else ""


## Coral asterisk that turns and breathes while the agent works.
class Star:
	extends Control
	const CORAL := Color(0.86, 0.47, 0.34)
	var s := 1.0

	func _process(_delta: float) -> void:
		queue_redraw()

	func _draw() -> void:
		var c := Vector2(roundf(DOT_X * s) + 0.5, size.y * 0.5)
		var t := Time.get_ticks_msec() / 1000.0
		var r := (4.5 + 0.8 * sin(t * 3.0)) * s
		var a := t * 1.2
		var w := maxf(1.5, 1.6 * s)
		for i in 3:
			var d := Vector2(cos(a + i * PI / 3.0), sin(a + i * PI / 3.0)) * r
			draw_line(c - d, c + d, CORAL, w, true)


## Shared widget helpers (inner classes cannot call the outer script's static functions).
class Widgets:
	static func rich(bbcode: String, scale: float = 1.0) -> RichTextLabel:
		var l := RichTextLabel.new()
		for key in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size"]:
			l.add_theme_font_size_override(key, int(15 * scale))
		l.add_theme_font_size_override("mono_font_size", int(13 * scale))
		l.bbcode_enabled = true
		l.fit_content = true
		l.selection_enabled = true
		l.context_menu_enabled = true
		l.scroll_active = false
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.add_theme_constant_override("line_separation", int(6 * scale))
		# Padding around highlighted inline code (Godot can't round its corners).
		l.add_theme_constant_override("text_highlight_h_padding", int(4 * scale))
		l.add_theme_constant_override("text_highlight_v_padding", int(1 * scale))
		l.add_theme_color_override("default_color", TEXT_COLOR)
		l.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
		l.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
		l.meta_clicked.connect(func(meta: Variant) -> void: OS.shell_open(str(meta)))
		ChipEffect.attach(l, scale)
		l.text = bbcode
		return l


## Grid lines and header background for a table inside its rounded card. Each cell's text is
## wrapped in [tcell r=.. c=..]; this effect records where the cells' glyphs are drawn, and a
## layer behind the text draws the header (rounded top corners) and the lines between rows
## and columns, so nothing square pokes out of the card's corners.
class TableGrid:
	extends RichTextEffect
	const LINE := Color(1, 1, 1, 0.13)
	const HEADER := Color(1, 1, 1, 0.06)
	var bbcode := "tcell"
	var label: RichTextLabel
	var layer: Control
	var s := 1.0
	var radius := 7.0
	var _frame := -1
	var _current := {}  # Vector2i(row, col) -> Vector3(min x, min baseline, max baseline)
	var _drawn := {}

	static func attach(l: RichTextLabel, scale: float, corner_radius: float) -> void:
		var fx := TableGrid.new()
		fx.label = l
		fx.s = scale
		fx.radius = corner_radius
		var layer := Control.new()
		layer.show_behind_parent = true
		layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		layer.set_anchors_preset(Control.PRESET_FULL_RECT)
		layer.draw.connect(fx._draw_grid)
		l.add_child(layer)
		fx.layer = layer
		l.install_effect(fx)

	func _process_custom_fx(char_fx: CharFXTransform) -> bool:
		var f := Engine.get_frames_drawn()
		if f != _frame:
			_finish_pass()
			_frame = f
		var key := Vector2i(int(str(char_fx.env.get("r", 0))), int(str(char_fx.env.get("c", 0))))
		var o := char_fx.transform.origin
		if _current.has(key):
			var v: Vector3 = _current[key]
			_current[key] = Vector3(minf(v.x, o.x), minf(v.y, o.y), maxf(v.z, o.y))
		else:
			_current[key] = Vector3(o.x, o.y, o.y)
		return true

	func _finish_pass() -> void:
		if _current.is_empty():
			return
		if _current != _drawn:
			_drawn = _current
			layer.queue_redraw()
		_current = {}

	func _draw_grid() -> void:
		_finish_pass()
		if _drawn.is_empty():
			return
		var font := label.get_theme_font("normal_font")
		var fs := label.get_theme_font_size("normal_font_size")
		var asc := font.get_ascent(fs)
		var pad := Vector2(8, 6) if Engine.get_version_info().hex >= 0x040400 else Vector2(font.get_char_size(32, fs).x, 2)
		var desc := font.get_descent(fs)
		var col_x := {}
		var row_top := {}
		var row_bottom := {}
		for key: Vector2i in _drawn:
			var v: Vector3 = _drawn[key]
			col_x[key.y] = minf(col_x.get(key.y, INF), v.x)
			row_top[key.x] = minf(row_top.get(key.x, INF), v.y - asc)
			row_bottom[key.x] = maxf(row_bottom.get(key.x, -INF), v.z + desc)
		# A row line sits halfway between the text of the row above and the row below.
		var row_line := {}
		for r in row_top:
			if row_bottom.has(int(r) - 1):
				row_line[r] = roundf((float(row_bottom[int(r) - 1]) + float(row_top[r])) * 0.5)
		var w := layer.size.x
		var h := layer.size.y
		# Header row: tinted, with the card's rounded top corners.
		if row_line.has(1):
			var header := StyleBoxFlat.new()
			header.bg_color = HEADER
			header.corner_radius_top_left = int(radius)
			header.corner_radius_top_right = int(radius)
			header.anti_aliasing = true
			layer.draw_style_box(header, Rect2(0, 0, w, float(row_line[1])))
		for r in row_line:
			var y := float(row_line[r]) + 0.5
			layer.draw_line(Vector2(0, y), Vector2(w, y), LINE, 1.0)
		for c in col_x:
			if int(c) == 0:
				continue
			var x := roundf(float(col_x[c]) - pad.x) + 0.5
			layer.draw_line(Vector2(x, 0), Vector2(x, h), LINE, 1.0)


## Rounded backgrounds for inline code. RichTextLabel can only draw square [bgcolor] boxes,
## so inline code is wrapped in [chip]: this effect records where each of its glyphs is
## drawn (glyph origin = x and baseline in the label), and a layer behind the text draws a
## rounded box per code span, one per line when a span wraps.
class ChipEffect:
	extends RichTextEffect
	var bbcode := "chip"
	var label: RichTextLabel
	var layer: Control
	var s := 1.0
	var _frame := -1
	var _current := {}  # char index -> glyph origin, for the pass being drawn
	var _drawn := {}    # the last complete pass

	static func attach(l: RichTextLabel, scale: float) -> void:
		var fx := ChipEffect.new()
		fx.label = l
		fx.s = scale
		var layer := Control.new()
		layer.show_behind_parent = true  # drawn before (under) the label's text
		layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		layer.set_anchors_preset(Control.PRESET_FULL_RECT)
		layer.draw.connect(fx._draw_chips)
		l.add_child(layer)
		fx.layer = layer
		l.install_effect(fx)

	func _process_custom_fx(char_fx: CharFXTransform) -> bool:
		var f := Engine.get_frames_drawn()
		if f != _frame:
			_finish_pass()
			_frame = f
		if not _current.has(char_fx.range.x):
			_current[char_fx.range.x] = char_fx.transform.origin
		return true

	## A new draw pass started: keep the previous one and redraw the boxes if they moved.
	func _finish_pass() -> void:
		if _current.is_empty():
			return
		if _current != _drawn:
			_drawn = _current
			layer.queue_redraw()
		_current = {}

	func _draw_chips() -> void:
		_finish_pass()
		if _drawn.is_empty():
			return
		var font := label.get_theme_font("mono_font")
		var fs := label.get_theme_font_size("mono_font_size")
		var adv := font.get_char_size(77, fs).x  # monospace: every glyph is as wide as "M"
		var asc := font.get_ascent(fs)
		var desc := font.get_descent(fs)
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(1, 1, 1, 0.09)
		sb.set_corner_radius_all(int(roundf(4.0 * s)))
		sb.anti_aliasing = true
		var keys: Array = _drawn.keys()
		keys.sort()
		var start: Vector2 = _drawn[keys[0]]
		var last: Vector2 = start
		var prev_i: int = keys[0]
		for k in range(1, keys.size() + 1):
			var done := k == keys.size()
			var pos := Vector2.ZERO
			if not done:
				pos = _drawn[keys[k]]
			# A box ends at a gap in the characters (next span) or a line change (wrap).
			if done or int(keys[k]) != prev_i + 1 or absf(pos.y - start.y) > 0.5:
				var pad := Vector2(3.0, 1.0) * s
				var r := Rect2(Vector2(start.x - pad.x, start.y - asc - pad.y), Vector2(last.x + adv - start.x + pad.x * 2.0, asc + desc + pad.y * 2.0))
				layer.draw_style_box(sb, r)
				if not done:
					start = pos
			if not done:
				last = pos
				prev_i = keys[k]
