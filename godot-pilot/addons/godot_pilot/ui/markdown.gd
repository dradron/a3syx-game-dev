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


## Splits Markdown into prose and fenced code: [{type: "text", text}, {type: "code", lang, code}].
## An unterminated fence (while a reply is still streaming) is returned as code too.
static func split_blocks(md: String) -> Array:
	var out: Array = []
	var prose := PackedStringArray()
	var code := PackedStringArray()
	var lang := ""
	var in_code := false
	for line in md.split("\n"):
		var t := line.strip_edges()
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
	var text := line
	if heading > 0 and heading <= 6 and line.length() > heading and line[heading] == " ":
		text = line.substr(heading + 1)
	else:
		heading = 0
		var stripped := line.strip_edges(true, false)
		var indent := line.length() - stripped.length()
		if stripped.begins_with("- ") or stripped.begins_with("* ") or stripped.begins_with("+ "):
			prefix = "  ".repeat(indent / 2 + 1) + "• "
			text = stripped.substr(2)
	# Pull out inline code and links first so their contents are not formatted.
	var tokens: Array = []
	var re_code := RegEx.create_from_string("`([^`]+)`")
	var re_link := RegEx.create_from_string("\\[([^\\]]+)\\]\\((https?://[^)\\s]+)\\)")
	for m in re_code.search_all(text):
		tokens.append("[bgcolor=#ffffff14][code]%s[/code][/bgcolor]" % escape_bbcode(m.get_string(1)))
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
	return prefix + text


static func _replace_first(s: String, what: String, with: String) -> String:
	var i := s.find(what)
	return s if i == -1 else s.substr(0, i) + with + s.substr(i + what.length())
