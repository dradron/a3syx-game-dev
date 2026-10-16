@tool
extends RefCounted
## Converts the common subset of Markdown that models produce into RichTextLabel BBCode:
## fenced code blocks, inline code, bold, italic, headings, bullet lists and links.


static func escape_bbcode(s: String) -> String:
	return s.replace("[", "[lb]")


static func to_bbcode(md: String) -> String:
	var out := PackedStringArray()
	var in_code := false
	var code_lines := PackedStringArray()
	for line in md.split("\n"):
		if line.strip_edges().begins_with("```"):
			if in_code:
				out.append(_code_block(code_lines))
				code_lines = PackedStringArray()
			in_code = not in_code
			continue
		if in_code:
			code_lines.append(line)
			continue
		out.append(_inline(line))
	if in_code:  # unterminated block while streaming
		out.append(_code_block(code_lines))
	return "\n".join(out)


## Splits Markdown into prose, fenced code and tables:
## [{type: "text", text}, {type: "code", lang, code}, {type: "table", rows: [[cells], ...]}].
## An unterminated fence (while a reply is still streaming) is returned as code too.
static func split_blocks(md: String) -> Array:
	var out: Array = []
	var prose := PackedStringArray()
	var code := PackedStringArray()
	var lang := ""
	var in_code := false
	var lines := md.split("\n")
	var i := -1
	while i < lines.size() - 1:
		i += 1
		var line := lines[i]
		var t := line.strip_edges()
		# A table: a "| a | b |" row followed by a "|---|---|" separator row.
		if not in_code and t.begins_with("|") and i + 1 < lines.size() and is_table_separator(lines[i + 1]):
			if "\n".join(prose).strip_edges() != "":
				out.append({"type": "text", "text": "\n".join(prose).strip_edges()})
			prose = PackedStringArray()
			var rows: Array = [table_cells(t)]
			i += 1
			while i + 1 < lines.size() and lines[i + 1].strip_edges().begins_with("|"):
				i += 1
				rows.append(table_cells(lines[i].strip_edges()))
			out.append({"type": "table", "rows": rows})
			continue
		if t.begins_with("```"):
			if in_code:
				out.append({"type": "code", "lang": lang, "code": "\n".join(code)})
				code = PackedStringArray()
			else:
				if not prose.is_empty() and "\n".join(prose).strip_edges() != "":
					out.append({"type": "text", "text": "\n".join(prose).strip_edges()})
				prose = PackedStringArray()
				lang = t.substr(3).strip_edges()
			in_code = not in_code
			continue
		if in_code:
			code.append(line)
		else:
			prose.append(line)
	if in_code:
		out.append({"type": "code", "lang": lang, "code": "\n".join(code)})
	elif "\n".join(prose).strip_edges() != "":
		out.append({"type": "text", "text": "\n".join(prose).strip_edges()})
	return out


static func _code_block(lines: PackedStringArray) -> String:
	return "[bgcolor=#00000066][code]%s[/code][/bgcolor]" % escape_bbcode("\n".join(lines))


static func _inline(line: String) -> String:
	var heading := 0
	while heading < line.length() and line[heading] == "#":
		heading += 1
	var prefix := ""
	var bullet_depth := 0
	var text := line
	if heading > 0 and heading <= 6 and line.length() > heading and line[heading] == " ":
		text = line.substr(heading + 1)
	else:
		heading = 0
		var stripped := line.strip_edges(true, false)
		var indent := line.length() - stripped.length()
		if stripped.begins_with("- ") or stripped.begins_with("* ") or stripped.begins_with("+ "):
			# A real list item, so wrapped lines hang under the text rather than the bullet.
			var depth := indent / 2 + 1
			prefix = "[ul]".repeat(depth)
			text = stripped.substr(2)
			bullet_depth = depth
	# Pull out inline code and links first so their contents are not formatted.
	var tokens: Array = []
	var re_code := RegEx.create_from_string("`([^`]+)`")
	var re_link := RegEx.create_from_string("\\[([^\\]]+)\\]\\((https?://[^)\\s]+)\\)")
	for m in re_code.search_all(text):
		# Rounded box drawn by message_view.gd ChipEffect; the narrow no-break spaces keep
		# room for its padding so it never touches nearby words.
		tokens.append(" [chip][color=#d9dde6][code]%s[/code][/color][/chip] " % escape_bbcode(m.get_string(1)))
	text = re_code.sub(text, "\u0001", true)
	var links: Array = []
	for m in re_link.search_all(text):
		links.append("[url=%s]%s[/url]" % [m.get_string(2), escape_bbcode(m.get_string(1))])
	text = re_link.sub(text, "\u0002", true)
	text = escape_bbcode(text)
	text = RegEx.create_from_string("\\*\\*([^*]+)\\*\\*").sub(text, "[b]$1[/b]", true)
	text = RegEx.create_from_string("__([^_]+)__").sub(text, "[b]$1[/b]", true)
	text = RegEx.create_from_string("(?<![\\w*])\\*([^*\\n]+)\\*(?![\\w*])").sub(text, "[i]$1[/i]", true)
	for t in tokens:
		text = _replace_first(text, "\u0001", t)
	for l in links:
		text = _replace_first(text, "\u0002", l)
	if heading > 0:
		var size: int = [20, 17, 15, 14, 14, 13][heading - 1]
		text = "[font_size=%d][b]%s[/b][/font_size]" % [size, text]
	return prefix + text + "[/ul]".repeat(bullet_depth)


static func _replace_first(s: String, what: String, with: String) -> String:
	var i := s.find(what)
	return s if i == -1 else s.substr(0, i) + with + s.substr(i + what.length())


static func is_table_separator(line: String) -> bool:
	var t := line.strip_edges()
	return t.contains("-") and RegEx.create_from_string("^\\|?\\s*:?-{2,}:?\\s*(\\|\\s*:?-{2,}:?\\s*)*\\|?$").search(t) != null


## "| a | b \| c |" -> ["a", "b | c"]
static func table_cells(row: String) -> Array:
	var t := row.strip_edges().trim_prefix("|").trim_suffix("|").replace("\\|", "\u0003")
	var cells: Array = []
	for c in t.split("|"):
		cells.append(c.strip_edges().replace("\u0003", "|"))
	return cells


## BBCode for a table: bold header row, striped body rows, thin cell borders.
## Cell padding in pixels (Godot 4.4+).
const TABLE_PAD_X := 8
const TABLE_PAD_Y := 6


static func table_bbcode(rows: Array) -> String:
	if rows.is_empty():
		return ""
	var cols := 0
	for r in rows:
		cols = maxi(cols, (r as Array).size())
	var s := "[table=%d]" % cols
	for ri in rows.size():
		var r: Array = rows[ri]
		for ci in cols:
			var cell := _inline(str(r[ci])) if ci < r.size() else ""
			if ri == 0:
				cell = "[b]%s[/b]" % cell
			# [tcell] marks which cell the text is in, so message_view.gd's TableGrid can draw
			# the grid lines and header inside the table's rounded card (Godot's own cell
			# borders are square and would poke out of the corners).
			cell = "[tcell r=%d c=%d]%s[/tcell]" % [ri, ci, cell]
			# Padding inside each cell. Godot 4.3 leaves cell padding out of its column fitting
			# (the table overflows), so there a space on each side stands in for it.
			if Engine.get_version_info().hex >= 0x040400:
				s += "[cell padding=%d,%d,%d,%d]%s[/cell]" % [TABLE_PAD_X, TABLE_PAD_Y, TABLE_PAD_X, TABLE_PAD_Y, cell]
			else:
				s += "[cell] %s [/cell]" % cell
	return s + "[/table]"
