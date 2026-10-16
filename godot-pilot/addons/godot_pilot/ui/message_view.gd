@tool
extends VBoxContainer
## The chat transcript, styled like a modern chat app:
## - your messages: a rounded bubble on the right, sized to the text
## - replies: plain full-width text (markdown-ish rendering), no box
## - tool calls: compact one-line rows with a status icon; click to see arguments and result
## - approvals: a slim inline prompt under the tool row

const Markdown = preload("markdown.gd")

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
	add_theme_constant_override("separation", int(10 * _scale))


## Chat text size in pixels (14 = default). Rescales what is already on screen too.
func set_text_size(px: int) -> void:
	var factor := clampf(px / 14.0, 0.5, 2.0)
	var new_scale := _editor_scale * factor
	var ratio := new_scale / _scale if _scale > 0.0 else 1.0
	_text_factor = factor
	_scale = new_scale
	if absf(ratio - 1.0) > 0.001:
		rescale_fonts(self, ratio)
	add_theme_constant_override("separation", int(10 * _scale))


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


func set_working_text(text: String, meta: String = "") -> void:
	if _working != null:
		_working.set_text(text)
		_working.set_meta_text(meta)


func add_user(text: String, attachments: Array = [], images: Array = []) -> void:
	var b := UserBubble.new()
	b.setup(text, attachments, _scale, images)
	_append(b)


## Returns an object with append(text) / set_model() / finish() for a streaming reply.
func add_assistant() -> AssistantBubble:
	var b := AssistantBubble.new()
	b.setup(_scale)
	_append(b.panel)
	return b


func add_notice(text: String, is_error: bool = false) -> void:
	var label := Widgets.rich(("[color=#ff8a8a]%s[/color]" if is_error else "[color=#9aa3b2]%s[/color]") % escape_bbcode(text), _scale)
	label.add_theme_font_size_override("normal_font_size", int(12 * _scale))
	_append(label)


## Adds a tool call row. Consecutive calls (no reply text in between) are folded into one
## collapsible group line such as "list_files ×13" so long runs don't flood the chat.
func add_tool_card(call_id: String, tool_name: String, source: String = "chat") -> ToolCard:
	var card := ToolCard.new()
	card.setup(call_id, tool_name, source, _scale)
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
	var _label: RichTextLabel
	var _plain := ""
	var _scale := 1.0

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
				row.add_child(t)
			if _plain.length() < 20:
				_plain = "x".repeat(20)  # keep the bubble wide enough for the pictures
		_label = Widgets.rich(Markdown.to_bbcode(text), scale)
		_label.size_flags_horizontal = Control.SIZE_FILL
		_label.visible = text != ""
		col.add_child(_label)
		if not attachments.is_empty():
			var att := Label.new()
			att.text = "+ " + ", ".join(attachments)
			att.add_theme_font_size_override("font_size", int(11 * scale))
			att.add_theme_color_override("font_color", Color(0.6, 0.66, 0.76))
			col.add_child(att)
		resized.connect(_fit)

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


# ---------------------------------------------------------------- reply

class AssistantBubble:
	extends RefCounted
	var panel: VBoxContainer
	var label: RichTextLabel  # the first prose block (kept for callers that read it)
	var text := ""
	var model := ""
	var _scale := 1.0
	var _parts: Array = []  # [{type, node}] reused between renders so streaming doesn't flicker

	func setup(scale: float) -> void:
		_scale = scale
		panel = VBoxContainer.new()
		panel.add_theme_constant_override("separation", int(8 * scale))
		label = Widgets.rich("", scale)
		panel.add_child(label)
		_parts.append({"type": "text", "node": label})
		panel.visible = false  # appears once text arrives; activity shows in the status line

	func append(delta: String) -> void:
		text += delta
		_render()

	func set_text(full: String) -> void:
		text = full
		_render()

	## Prose goes in rich text labels; each fenced code block gets its own code box.
	func _render() -> void:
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
				else:
					node = Widgets.rich("", _scale)  # text and tables are both rich text
				panel.add_child(node)
				_parts.append({"type": b.type, "node": node})
			var n: Control = _parts[i].node
			if b.type == "text":
				(n as RichTextLabel).text = Markdown.to_bbcode(b.text)
			elif b.type == "table":
				(n as RichTextLabel).text = Markdown.table_bbcode(b.rows)
			else:
				(n as CodeBox).set_code(b.code, b.lang)
		for j in range(_parts.size() - 1, blocks.size() - 1, -1):
			if j == 0:
				break  # keep the first label so the reply always has one
			_parts[j].node.queue_free()
			_parts.remove_at(j)
		if not _parts.is_empty() and _parts[0].node is RichTextLabel:
			label = _parts[0].node

	## Records which model wrote this reply (shown in the status line, not as a tooltip).
	func set_model(p_model: String) -> void:
		model = p_model

	func set_thinking() -> void:
		pass

	func finish() -> void:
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

	func setup(scale: float) -> void:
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
		_copy.flat = true
		_copy.focus_mode = Control.FOCUS_NONE
		_copy.tooltip_text = "Copy to clipboard"
		_copy.add_theme_font_size_override("font_size", int(11 * scale))
		_copy.add_theme_color_override("font_color", MUTED)
		_copy.pressed.connect(_on_copy)
		head.add_child(_copy)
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

	const ICONS := {
		"pending": "○", "awaiting approval": "◐", "running": "◌",
		"done": "✓", "failed": "✕", "rejected": "⊘",
	}
	const COLORS := {
		"pending": Color(0.6, 0.64, 0.72), "awaiting approval": Color(1.0, 0.7, 0.3),
		"running": Color(0.45, 0.68, 1.0), "done": Color(0.45, 0.82, 0.55),
		"failed": Color(1.0, 0.5, 0.5), "rejected": Color(0.75, 0.6, 0.6),
	}
	const SPIN := ["◐", "◓", "◑", "◒"]

	var call_id := ""
	var tool_name := ""
	var source := "chat"
	var header: Button
	var status_label: Label
	var body: PanelContainer
	var args_label: RichTextLabel
	var result_label: RichTextLabel
	var approval_box: PanelContainer
	var approval_row: HFlowContainer
	var image_rect: TextureRect
	var _status := "pending"
	var _awaiting := false
	var _hint := ""

	func setup(p_id: String, p_name: String, p_source: String, scale: float) -> void:
		call_id = p_id
		tool_name = p_name
		source = p_source
		add_theme_constant_override("separation", int(3 * scale))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", int(3 * scale))
		add_child(row)
		status_label = Label.new()
		status_label.custom_minimum_size.x = 11 * scale
		status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		status_label.mouse_filter = Control.MOUSE_FILTER_STOP
		row.add_child(status_label)
		header = Button.new()
		header.flat = true
		header.alignment = HORIZONTAL_ALIGNMENT_LEFT
		header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		header.clip_text = true
		header.focus_mode = Control.FOCUS_NONE
		header.add_theme_font_size_override("font_size", int(12 * scale))
		header.add_theme_color_override("font_color", MUTED)
		for state in ["font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
			header.add_theme_color_override(state, TEXT_COLOR)
		var tight := StyleBoxEmpty.new()
		tight.content_margin_top = 1 * scale
		tight.content_margin_bottom = 1 * scale
		for state in ["normal", "hover", "pressed", "focus", "hover_pressed"]:
			header.add_theme_stylebox_override(state, tight)
		header.pressed.connect(_toggle)
		row.add_child(header)

		# Details: arguments and result in a dark code panel.
		body = PanelContainer.new()
		body.visible = false
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0, 0, 0, 0.28)
		sb.set_corner_radius_all(int(8 * scale))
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

	func set_arguments(args: Variant) -> void:
		var s := JSON.stringify(args, "  ")
		if s.length() > ARG_PREVIEW_CHARS:
			s = s.left(ARG_PREVIEW_CHARS) + "\n…"
		args_label.text = "[color=#8e97a8]Arguments[/color]\n[code]%s[/code]" % s.replace("[", "[lb]")
		if typeof(args) == TYPE_DICTIONARY:
			for key in ["path", "node_path", "scene_path", "dir", "glob", "type", "class_name", "name", "target"]:
				if args.has(key):
					_hint = str(args[key])
					break
		_refresh_header()

	func set_status(s: String) -> void:
		_status = s
		status_label.text = ICONS.get(s, "•")
		status_label.add_theme_color_override("font_color", COLORS.get(s, Color.WHITE))
		status_label.tooltip_text = s
		set_process(s == "running")
		status_changed.emit(s)

	func get_status() -> String:
		return _status

	func _process(_delta: float) -> void:
		if _status == "running":
			status_label.text = SPIN[(Time.get_ticks_msec() / 120) % SPIN.size()]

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
		result_label.text = "[color=#8e97a8]%s[/color]\n[code]%s[/code]" % ["Result" if ok else "Error", text.replace("[", "[lb]")]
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
		var hint := ("  " + _hint) if _hint != "" else ""
		var arrow := "  ▾" if body.visible else "  ▸"
		header.text = "%s%s%s%s" % [origin, tool_name, hint, arrow]
		header.tooltip_text = "%s (%s). Click to show the arguments and result." % [tool_name, _status]


# ---------------------------------------------------------------- tool group

## One collapsible line for a run of consecutive tool calls: "✓  list_files ×12, read_file  ▸".
## Opens by itself when a call inside needs approval.
class ToolGroup:
	extends VBoxContainer
	const SPIN := ["◐", "◓", "◑", "◒"]

	var header: Button
	var status_label: Label
	var list: VBoxContainer
	var cards: Array = []
	var _expanded := false
	var _busy := false

	func setup(scale: float) -> void:
		add_theme_constant_override("separation", int(3 * scale))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", int(3 * scale))
		add_child(row)
		status_label = Label.new()
		status_label.custom_minimum_size.x = 11 * scale
		status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		row.add_child(status_label)
		header = Button.new()
		header.flat = true
		header.alignment = HORIZONTAL_ALIGNMENT_LEFT
		header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		header.clip_text = true
		header.focus_mode = Control.FOCUS_NONE
		header.add_theme_font_size_override("font_size", int(12 * scale))
		header.add_theme_color_override("font_color", MUTED)
		for state in ["font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
			header.add_theme_color_override(state, TEXT_COLOR)
		var tight := StyleBoxEmpty.new()
		tight.content_margin_top = 1 * scale
		tight.content_margin_bottom = 1 * scale
		for state in ["normal", "hover", "pressed", "focus", "hover_pressed"]:
			header.add_theme_stylebox_override(state, tight)
		header.pressed.connect(func() -> void: set_expanded(not _expanded))
		row.add_child(header)
		# Individual rows, indented under the group line.
		var indent := MarginContainer.new()
		indent.add_theme_constant_override("margin_left", int(14 * scale))
		add_child(indent)
		list = VBoxContainer.new()
		list.add_theme_constant_override("separation", int(3 * scale))
		indent.add_child(list)
		set_expanded(false)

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

	func _process(_delta: float) -> void:
		if _busy:
			status_label.text = SPIN[(Time.get_ticks_msec() / 120) % SPIN.size()]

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
		var parts := PackedStringArray()
		for n in order:
			parts.append(n if counts[n] == 1 else "%s ×%d" % [n, counts[n]])
		var summary := ", ".join(parts)
		if failed > 0:
			summary += "  ·  %d failed" % failed
		header.text = "%s  %s" % [summary, "▾" if _expanded else "▸"]
		header.tooltip_text = "%d tool calls. Click to %s." % [cards.size(), "collapse" if _expanded else "show them"]
		if waiting:
			status_label.text = "◐"
			status_label.add_theme_color_override("font_color", Color(1.0, 0.7, 0.3))
			if not _expanded:
				set_expanded(true)  # the user has to see the Approve buttons
		elif _busy:
			status_label.add_theme_color_override("font_color", Color(0.45, 0.68, 1.0))
		elif failed > 0:
			status_label.text = "✕"
			status_label.add_theme_color_override("font_color", Color(1.0, 0.5, 0.5))
		else:
			status_label.text = "✓"
			status_label.add_theme_color_override("font_color", Color(0.45, 0.82, 0.55))
		set_process(_busy and not waiting)


# ---------------------------------------------------------------- working indicator

class WorkingRow:
	extends HBoxContainer
	const SPIN := ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
	var _spin: Label
	var _label: Label
	var _meta: Label  # elapsed time and tokens, dimmer, after the phase

	func setup(scale: float) -> void:
		add_theme_constant_override("separation", int(4 * scale))
		_spin = Label.new()
		_spin.custom_minimum_size.x = 11 * scale
		_spin.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_spin.add_theme_color_override("font_color", Color(0.45, 0.68, 1.0))
		add_child(_spin)
		_label = Label.new()
		_label.add_theme_font_size_override("font_size", int(12 * scale))
		_label.add_theme_color_override("font_color", MUTED)
		add_child(_label)
		_meta = Label.new()
		_meta.add_theme_font_size_override("font_size", int(11 * scale))
		_meta.add_theme_color_override("font_color", Color(MUTED, MUTED.a * 0.7))
		add_child(_meta)

	func set_text(t: String) -> void:
		_label.text = t

	func set_meta_text(t: String) -> void:
		_meta.text = ("  ·  " + t) if t != "" else ""

	func _process(_delta: float) -> void:
		_spin.text = SPIN[(Time.get_ticks_msec() / 90) % SPIN.size()]


## Shared widget helpers (inner classes cannot call the outer script's static functions).
class Widgets:
	static func rich(bbcode: String, scale: float = 1.0) -> RichTextLabel:
		var l := RichTextLabel.new()
		for key in ["normal_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size", "mono_font_size"]:
			l.add_theme_font_size_override(key, int(14 * scale))
		l.bbcode_enabled = true
		l.fit_content = true
		l.selection_enabled = true
		l.context_menu_enabled = true
		l.scroll_active = false
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.add_theme_constant_override("line_separation", int(3 * scale))
		l.add_theme_color_override("default_color", TEXT_COLOR)
		l.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
		l.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
		l.meta_clicked.connect(func(meta: Variant) -> void: OS.shell_open(str(meta)))
		l.text = bbcode
		return l
