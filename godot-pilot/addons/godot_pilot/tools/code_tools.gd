@tool
extends "tool_group.gd"
## Code navigation and refactoring for GDScript: list global classes, find where a symbol is
## defined and used, rename it across scripts and scenes, read/replace/add single functions,
## and list TODO comments. Every edit is checked to compile and is one undoable action.

const FilesystemTools = preload("filesystem_tools.gd")

const MAX_RESULTS := 400
const TODO_TAGS := "TODO|FIXME|HACK|XXX"

const KEYWORDS := [
	"if", "elif", "else", "for", "while", "match", "when", "break", "continue", "pass", "return",
	"class", "class_name", "extends", "is", "in", "as", "self", "super", "signal", "func", "static",
	"const", "enum", "var", "breakpoint", "preload", "await", "yield", "assert", "void", "PI", "TAU",
	"INF", "NAN", "true", "false", "null", "and", "or", "not", "trait", "namespace",
]
## Global functions a rename must not shadow (not exhaustive; built-in classes are checked too).
const GLOBAL_FUNCS := [
	"print", "prints", "printt", "printerr", "print_rich", "push_error", "push_warning", "str",
	"len", "range", "load", "abs", "min", "max", "clamp", "lerp", "randf", "randi", "sin", "cos",
	"sqrt", "pow", "floor", "ceil", "round", "sign", "typeof", "is_instance_valid", "type_exists",
	"get_stack", "inst_to_dict", "dict_to_inst", "char", "ord", "convert", "weakref", "instance_from_id",
]


func get_tools() -> Array:
	return [
		_tool("list_script_classes", ToolBase.KIND_READ,
			"List every global class (class_name) in the project with its base class, script path, and whether it is a @tool script or has an @icon.",
			{"include_addons": s_bool("Include classes under res://addons (default false).")},
			[], _list_script_classes),
		_tool("find_symbol_usages", ToolBase.KIND_READ,
			"Find where a GDScript identifier (function, variable, signal, class...) is defined and used: whole-word matches in .gd files plus signal connections and property overrides in .tscn/.tres, as file:line with the line text.",
			{
				"name": s_str("Identifier to look for, e.g. \"take_damage\"."),
				"kind": s_enum("Which definitions to report (usages are always every whole-word match).", ["any", "function", "variable", "signal", "class"]),
				"include_addons": s_bool("Also search res://addons (default false)."),
			},
			["name"], _find_symbol_usages),
		_tool("rename_symbol", ToolBase.KIND_WRITE,
			"Rename an identifier everywhere: whole-word in .gd files, plus connection method/signal names, property overrides and script_class in .tscn/.tres. Refuses names that are keywords, built-in classes or already used. Use dry_run to preview.",
			{
				"old_name": s_str("Current identifier."),
				"new_name": s_str("New identifier."),
				"scope": s_str("\"project\" (default) or a res:// file or folder to limit the rename to."),
				"dry_run": s_bool("Only report what would change (default false)."),
				"include_addons": s_bool("Also rename inside res://addons (default false)."),
			},
			["old_name", "new_name"], _rename_symbol),
		_tool("get_function_source", ToolBase.KIND_READ,
			"Return one function's full source with line numbers. Use \"Inner.func_name\" for a function of an inner class.",
			{"path": s_str("res:// path of the .gd file."), "function": s_str("Function name.")},
			["path", "function"], _get_function_source),
		_tool("replace_function", ToolBase.KIND_WRITE,
			"Replace one function (signature and body, including annotations above it) with new source. Indentation is converted to the file's style. The edited script must still compile.",
			{
				"path": s_str("res:// path of the .gd file."),
				"function": s_str("Name of the function to replace (\"Inner.name\" for inner classes)."),
				"new_source": s_str("Complete new function text starting with func (or an annotation)."),
			},
			["path", "function", "new_source"], _replace_function),
		_tool("add_function", ToolBase.KIND_WRITE,
			"Add a new function to a script, at the end or after an existing function. Indentation is converted to the file's style. The edited script must still compile.",
			{
				"path": s_str("res:// path of the .gd file."),
				"source": s_str("Complete function text starting with func (or an annotation)."),
				"after": s_str("Insert after this function (\"Inner.name\" to add it to an inner class). Default: end of file."),
			},
			["path", "source"], _add_function),
		_tool("list_todos", ToolBase.KIND_READ,
			"List TODO, FIXME, HACK and XXX comments in scripts and shaders with file:line.",
			{"include_addons": s_bool("Include res://addons (default false).")},
			[], _list_todos),
	]


# ---------------------------------------------------------------- helpers

static func _scripts(include_addons: bool) -> Array:
	return FilesystemTools.project_files("res://", ["gd"], include_addons)


## Text with Windows line endings removed; `crlf` tells whether to put them back on write.
static func _load_lines(path: String) -> Dictionary:
	var raw := read_text(path)
	return {"text": raw.replace("\r\n", "\n"), "crlf": raw.contains("\r\n")}


static func _restore_endings(text: String, crlf: bool) -> String:
	return text.replace("\n", "\r\n") if crlf else text


static func _word_regex(word: String) -> RegEx:
	return RegEx.create_from_string("(?<![A-Za-z0-9_])" + word + "(?![A-Za-z0-9_])")


## Writes several text files as one undoable action (undo restores every file).
func _write_texts_undoable(changes: Dictionary, action: String) -> void:
	var before := {}
	for p: String in changes:
		before[p] = read_text(p)
	var ur := undo_redo()
	ur.create_action("GodotPilot: " + action)
	ur.add_do_method(self, "_apply_texts", changes, before)
	ur.add_undo_method(self, "_apply_texts", before, changes)
	ur.commit_action()


func _apply_texts(state: Dictionary, previous: Dictionary) -> void:
	for p: String in state:
		_store_text(p, state[p])
		var w := sync_after_write(p, state[p], previous.get(p, ""))
		if w != "":
			last_write_warning = w
	request_scan()


# ---------------------------------------------------------------- classes

func _list_script_classes(args: Dictionary) -> Dictionary:
	var include_addons: bool = args.get("include_addons", false)
	var out: Array = []
	for c in ProjectSettings.get_global_class_list():
		var path := str(c.get("path", ""))
		if not include_addons and path.begins_with("res://addons/"):
			continue
		var source := read_text(path) if path.get_extension() == "gd" else ""
		var icon := str(c.get("icon", ""))
		out.append({
			"class": str(c["class"]),
			"base": str(c.get("base", "")),
			"path": path,
			"tool": RegEx.create_from_string("(?m)^@tool\\b").search(source) != null,
			"icon": icon if icon != "" else ("yes" if source.contains("@icon(") else ""),
		})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["class"] < b["class"])
	return ok({"classes": out, "count": out.size()})


# ---------------------------------------------------------------- usages

static func _definition_patterns(word: String) -> Dictionary:
	return {
		"function": "^\\s*(static\\s+)?func\\s+" + word + "\\b",
		"variable": "^\\s*(@[\\w.]+(\\([^)]*\\))?\\s+)*(static\\s+)?(var|const)\\s+" + word + "\\b",
		"signal": "^\\s*signal\\s+" + word + "\\b",
		"class": "^\\s*(class_name|class|enum)\\s+" + word + "\\b",
	}


func _find_symbol_usages(args: Dictionary) -> Dictionary:
	var word := str(args.name).strip_edges()
	if not word.is_valid_identifier():
		return fail("'%s' is not a valid identifier" % word)
	var kind := str(args.get("kind", "any"))
	var patterns := _definition_patterns(word)
	var defs_re := {}
	for k: String in patterns:
		if kind == "any" or kind == k:
			defs_re[k] = RegEx.create_from_string(patterns[k])
	var word_re := _word_regex(word)
	var include_addons: bool = args.get("include_addons", false)
	var definitions: Array = []
	var usages: Array = []
	var truncated := false
	for f: String in FilesystemTools.project_files("res://", ["gd", "tscn", "tres"], include_addons):
		var text := read_text(f).replace("\r\n", "\n")
		if word_re.search(text) == null:
			continue
		var is_gd := f.get_extension() == "gd"
		var lines := text.split("\n")
		for i in lines.size():
			var line := lines[i]
			if word_re.search(line) == null:
				continue
			if not is_gd and not _scene_reference(line, word):
				continue
			var entry := {"file": f, "line": i + 1, "text": line.strip_edges().left(200)}
			var def_kind := ""
			if is_gd:
				for k: String in defs_re:
					if (defs_re[k] as RegEx).search(line) != null:
						def_kind = k
			if def_kind != "":
				entry["kind"] = def_kind
				definitions.append(entry)
			else:
				usages.append(entry)
			if usages.size() >= MAX_RESULTS:
				truncated = true
				break
		if truncated:
			break
	return ok({"name": word, "definitions": definitions, "usages": usages, "count": usages.size(), "truncated": truncated})


## In scenes/resources only these places refer to script symbols.
static func _scene_reference(line: String, word: String) -> bool:
	var q := "\"" + word + "\""
	if line.begins_with("[connection") and (line.contains("method=" + q) or line.contains("signal=" + q)):
		return true
	if line.begins_with("[gd_resource") and line.contains("script_class=" + q):
		return true
	if line.begins_with(word + " = "):
		return true
	return line.contains("\"method\": &" + q)


# ---------------------------------------------------------------- rename

func _rename_symbol(args: Dictionary) -> Dictionary:
	var old_name := str(args.old_name).strip_edges()
	var new_name := str(args.new_name).strip_edges()
	if not old_name.is_valid_identifier():
		return fail("'%s' is not a valid identifier" % old_name)
	var bad := _bad_new_name(new_name)
	if bad != "":
		return fail(bad)
	if old_name == new_name:
		return fail("old_name and new_name are the same")
	var scope := str(args.get("scope", "project"))
	var include_addons: bool = args.get("include_addons", false)
	var files: Array = []
	if scope in ["", "project"]:
		files = FilesystemTools.project_files("res://", ["gd", "tscn", "tres"], include_addons)
	else:
		var err := check_path(scope)
		if err != "":
			return fail(err)
		if FileAccess.file_exists(scope):
			files = [scope]
		elif DirAccess.dir_exists_absolute(scope):
			files = FilesystemTools.project_files(scope, ["gd", "tscn", "tres"], include_addons)
		else:
			return fail("Scope not found: " + scope)
	var old_re := _word_regex(old_name)
	var new_re := _word_regex(new_name)
	# The new name must not already exist anywhere in the project's scripts.
	for f: String in _scripts(include_addons):
		if new_re.search(read_text(f)) != null:
			return fail("'%s' is already used in %s; pick another name." % [new_name, f])
	var changes := {}
	var counts := {}
	var skipped: Array = []
	for f: String in files:
		var loaded := _load_lines(f)
		var text: String = loaded.text
		if old_re.search(text) == null:
			continue
		var updated: String
		var n := 0
		if f.get_extension() == "gd":
			n = old_re.search_all(text).size()
			updated = old_re.sub(text, new_name, true)
		else:
			var r := _rename_in_scene(text, old_name, new_name)
			updated = r.text
			n = r.count
		if n == 0:
			continue
		if check_path(f, true) != "":
			skipped.append(f)
			continue
		changes[f] = _restore_endings(updated, loaded.crlf)
		counts[f] = n
	if changes.is_empty():
		return fail("No references to '%s' found in scope" % old_name)
	var result := {"old_name": old_name, "new_name": new_name, "files": counts, "dry_run": args.get("dry_run", false)}
	if not skipped.is_empty():
		result["skipped_read_only"] = skipped
	if args.get("dry_run", false):
		return ok(result)
	_write_texts_undoable(changes, "Rename %s to %s" % [old_name, new_name])
	if last_write_warning != "":
		result["warning"] = last_write_warning
	return ok(result)


static func _bad_new_name(n: String) -> String:
	if not n.is_valid_identifier():
		return "'%s' is not a valid identifier" % n
	if n in KEYWORDS or n in GLOBAL_FUNCS:
		return "'%s' is a GDScript keyword or global function" % n
	if ClassDB.class_exists(n) or Engine.has_singleton(n):
		return "'%s' is a built-in class" % n
	for t in TYPE_MAX:
		if type_string(t) == n:
			return "'%s' is a built-in type" % n
	for c in ProjectSettings.get_global_class_list():
		if str(c["class"]) == n:
			return "A global class named '%s' already exists" % n
	return ""


## Renames only the script-facing references in .tscn/.tres text.
static func _rename_in_scene(text: String, old_name: String, new_name: String) -> Dictionary:
	var lines := text.split("\n")
	var count := 0
	var q_old := "\"" + old_name + "\""
	var q_new := "\"" + new_name + "\""
	for i in lines.size():
		var line := lines[i]
		var changed := line
		if line.begins_with("[connection"):
			changed = changed.replace("method=" + q_old, "method=" + q_new).replace("signal=" + q_old, "signal=" + q_new)
		elif line.begins_with("[gd_resource"):
			changed = changed.replace("script_class=" + q_old, "script_class=" + q_new)
		elif line.begins_with(old_name + " = "):
			changed = new_name + line.substr(old_name.length())
		elif line.contains("\"method\": &" + q_old):
			changed = changed.replace("\"method\": &" + q_old, "\"method\": &" + q_new)
		if changed != line:
			lines[i] = changed
			count += 1
	return {"text": "\n".join(lines), "count": count}


# ---------------------------------------------------------------- functions

static func _indent_of(line: String) -> String:
	var i := 0
	while i < line.length() and (line[i] == "\t" or line[i] == " "):
		i += 1
	return line.substr(0, i)


static func _is_code(line: String) -> bool:
	var s := line.strip_edges()
	return s != "" and not s.begins_with("#")


## Bracket depth change of a line, ignoring strings and comments (approximate).
static func _bracket_delta(line: String) -> int:
	var depth := 0
	var quote := ""
	var i := 0
	while i < line.length():
		var ch := line[i]
		if quote != "":
			if ch == "\\":
				i += 1
			elif ch == quote:
				quote = ""
		elif ch == "\"" or ch == "'":
			quote = ch
		elif ch == "#":
			break
		elif ch in ["(", "[", "{"]:
			depth += 1
		elif ch in [")", "]", "}"]:
			depth -= 1
		i += 1
	return depth


## Index of the last line of the block that starts at `start` (a func/class header).
static func _block_end(lines: PackedStringArray, start: int) -> int:
	var base := _indent_of(lines[start]).length()
	var depth := 0
	var in_string := false
	var last := start
	var i := start
	while i < lines.size():
		var line := lines[i]
		if i > start and not in_string and depth <= 0 and _is_code(line) and _indent_of(line).length() <= base:
			break
		if _is_code(line) or in_string:
			last = i
		if line.count("\"\"\"") % 2 == 1:
			in_string = not in_string
		elif not in_string:
			depth += _bracket_delta(line)
		i += 1
	return last


## Finds `name` or "Inner.name". Returns {start, header, end, indent} (0-based) or {}.
static func find_function(lines: PackedStringArray, qualified: String) -> Dictionary:
	var lo := 0
	var hi := lines.size() - 1
	var level := ""
	var fname := qualified
	if qualified.contains("."):
		var cls := qualified.get_slice(".", 0)
		fname = qualified.get_slice(".", 1)
		var cls_re := RegEx.create_from_string("^\\s*class\\s+" + cls + "\\b")
		var found := false
		for i in lines.size():
			if cls_re.search(lines[i]) != null:
				lo = i + 1
				hi = _block_end(lines, i)
				level = _indent_of(lines[i])
				found = true
				break
		if not found:
			return {}
	if not fname.is_valid_identifier():
		return {}
	var re := RegEx.create_from_string("^(\\s*)(static\\s+)?func\\s+" + fname + "\\s*\\(")
	var best := -1
	for i in range(lo, hi + 1):
		var m := re.search(lines[i])
		if m == null:
			continue
		var ind := m.get_string(1).length()
		# Top-level functions only, or the shallowest match inside the requested inner class.
		if qualified.contains("."):
			if ind > level.length() and (best == -1 or ind < _indent_of(lines[best]).length()):
				best = i
		elif ind == 0:
			best = i
			break
	if best == -1:
		return {}
	var start := best
	var indent := _indent_of(lines[best])
	while start > 0 and lines[start - 1].strip_edges().begins_with("@") and _indent_of(lines[start - 1]) == indent:
		start -= 1
	return {"start": start, "header": best, "end": _block_end(lines, best), "indent": indent}


## The file's indentation unit ("\t" or N spaces).
static func _indent_unit(lines: PackedStringArray) -> String:
	for l in lines:
		if _is_code(l) and (l.begins_with("\t") or l.begins_with(" ")):
			return "\t" if l.begins_with("\t") else _indent_of(l).replace("\t", "")
	return "\t"


## Re-indents `source` to `unit` per level, prefixed by `base`.
static func reindent(source: String, unit: String, base: String) -> String:
	var lines := source.replace("\r\n", "\n").strip_edges(false, true).split("\n")
	while not lines.is_empty() and lines[0].strip_edges() == "":
		lines.remove_at(0)
	var common := -1
	for l in lines:
		if l.strip_edges() != "":
			var n := _indent_of(l).length()
			common = n if common == -1 else mini(common, n)
	common = maxi(common, 0)
	var dedented := PackedStringArray()
	for l in lines:
		dedented.append(l.substr(common) if l.strip_edges() != "" else "")
	var src_unit := _indent_unit(dedented)
	var out := PackedStringArray()
	for l in dedented:
		if l == "":
			out.append("")
			continue
		var ind := _indent_of(l)
		var spaces_per_level := 4 if src_unit == "\t" else maxi(src_unit.length(), 1)
		var levels := ind.count("\t") + int(ind.count(" ") / float(spaces_per_level))
		out.append(base + unit.repeat(levels) + l.substr(ind.length()))
	return "\n".join(out)


## "" when `text` (the full new script) compiles, otherwise an error message.
static func compile_error(path: String, text: String) -> String:
	var src := RegEx.create_from_string("(?m)^class_name\\s+[A-Za-z_]\\w*[ \\t]*").sub(text, "", true)
	# Relative load paths would resolve against an empty path, so make them absolute.
	var rel := RegEx.create_from_string("((?:pre)?load\\(\\s*\")(?!res://|uid://|user://)([^\"]+)\"")
	var out := src
	for m in rel.search_all(src):
		var abs_path := path.get_base_dir().path_join(m.get_string(2)).simplify_path()
		out = out.replace(m.get_string(0), m.get_string(1) + abs_path + "\"")
	var script := GDScript.new()
	script.source_code = out
	var err := script.reload()
	if err != OK:
		return "The edited script would not compile (%s). Run validate_script with the full source to see the exact error." % error_string(err)
	return ""


func _open_script(path: String) -> Variant:
	var err := check_path(path, true)
	if err != "":
		return fail(err)
	if path.get_extension() != "gd":
		return fail("Only .gd files are supported")
	if not FileAccess.file_exists(path):
		return fail("File not found: " + path)
	return _load_lines(path)


func _get_function_source(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not FileAccess.file_exists(path):
		return fail("File not found: " + path)
	var lines := read_text(path).replace("\r\n", "\n").split("\n")
	var f := find_function(lines, str(args.function))
	if f.is_empty():
		return fail("Function '%s' not found in %s" % [args.function, path])
	var numbered := PackedStringArray()
	var plain := PackedStringArray()
	for i in range(f.start, f.end + 1):
		numbered.append("%d\t%s" % [i + 1, lines[i]])
		plain.append(lines[i])
	return ok({"path": path, "function": args.function, "start_line": f.start + 1, "end_line": f.end + 1, "numbered": "\n".join(numbered), "source": "\n".join(plain)})


static func _check_function_text(source: String) -> String:
	var first := ""
	for l in source.split("\n"):
		if _is_code(l) and not l.strip_edges().begins_with("@"):
			first = l.strip_edges()
			break
	if not (first.begins_with("func ") or first.begins_with("static func ")):
		return "The source must be a function definition starting with func (annotations above it are fine)."
	return ""


func _replace_function(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var loaded: Variant = _open_script(path)
	if loaded.has("ok"):
		return loaded
	var bad := _check_function_text(str(args.new_source))
	if bad != "":
		return fail(bad)
	var lines: PackedStringArray = (loaded.text as String).split("\n")
	var f := find_function(lines, str(args.function))
	if f.is_empty():
		return fail("Function '%s' not found in %s" % [args.function, path])
	var body := reindent(str(args.new_source), _indent_unit(lines), f.indent)
	var head := lines.slice(0, f.start)
	var tail := lines.slice(f.end + 1)
	var new_text := "\n".join(head + body.split("\n") + tail)
	return _commit_script(path, new_text, loaded.crlf, "Replace function %s" % args.function, f.start + 1)


func _add_function(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var loaded: Variant = _open_script(path)
	if loaded.has("ok"):
		return loaded
	var src := str(args.source)
	var bad := _check_function_text(src)
	if bad != "":
		return fail(bad)
	var lines: PackedStringArray = (loaded.text as String).split("\n")
	var name_m := RegEx.create_from_string("func\\s+([A-Za-z_]\\w*)").search(src)
	var after := str(args.get("after", ""))
	var insert_at := lines.size()
	var indent := ""
	if after != "":
		var f := find_function(lines, after)
		if f.is_empty():
			return fail("Function '%s' not found in %s" % [after, path])
		insert_at = f.end + 1
		indent = f.indent
	if name_m != null:
		var qualified := name_m.get_string(1) if not after.contains(".") else after.get_slice(".", 0) + "." + name_m.get_string(1)
		if not find_function(lines, qualified).is_empty():
			return fail("%s already has a function named %s; use replace_function." % [path, name_m.get_string(1)])
	var body := reindent(src, _indent_unit(lines), indent).split("\n")
	var head := lines.slice(0, insert_at)
	var tail := lines.slice(insert_at)
	# Keep two blank lines between functions; drop trailing blank lines at the insertion point.
	while not head.is_empty() and head[head.size() - 1].strip_edges() == "":
		head.remove_at(head.size() - 1)
	var block := PackedStringArray(["", ""]) + body
	var tail_has_code := false
	for l in tail:
		if l.strip_edges() != "":
			tail_has_code = true
	if tail_has_code:
		while not tail.is_empty() and tail[0].strip_edges() == "":
			tail.remove_at(0)
		block += PackedStringArray(["", ""])
	else:
		tail = PackedStringArray([""])
	var new_text := "\n".join(head + block + tail)
	return _commit_script(path, new_text, loaded.crlf, "Add function", head.size() + 3)


func _commit_script(path: String, new_text: String, crlf: bool, action: String, line: int) -> Dictionary:
	var cerr := compile_error(path, new_text)
	if cerr != "":
		return fail(cerr + " The file was not changed.")
	var werr := write_text_undoable(path, _restore_endings(new_text, crlf), action)
	if werr != OK:
		return fail("Writing %s failed: %s" % [path, error_string(werr)])
	var result := {"path": path, "line": line}
	if last_write_warning != "":
		result["warning"] = last_write_warning
	return ok(result)


# ---------------------------------------------------------------- todos

func _list_todos(args: Dictionary) -> Dictionary:
	var re := RegEx.create_from_string("(#|//).*?\\b(" + TODO_TAGS + ")\\b:?\\s*(.*)$")
	var out: Array = []
	for f: String in FilesystemTools.project_files("res://", ["gd", "gdshader", "gdshaderinc"], args.get("include_addons", false)):
		var lines := read_text(f).replace("\r\n", "\n").split("\n")
		for i in lines.size():
			var m := re.search(lines[i])
			if m == null:
				continue
			out.append({"file": f, "line": i + 1, "tag": m.get_string(2), "text": m.get_string(3).strip_edges().left(200)})
			if out.size() >= MAX_RESULTS:
				return ok({"todos": out, "count": out.size(), "truncated": true})
	return ok({"todos": out, "count": out.size(), "truncated": false})


func group_title() -> String:
	return "Code navigation and refactoring"


func is_relevant(_project_classes: Dictionary) -> bool:
	return _has_scripts("res://", 0)


static func _has_scripts(dir: String, depth: int) -> bool:
	var da := DirAccess.open(dir)
	if da == null or depth > 8:
		return false
	for f in da.get_files():
		if f.ends_with(".gd"):
			return true
	for sub in da.get_directories():
		var p := dir.path_join(sub)
		if sub.begins_with(".") or p == "res://addons":
			continue
		if _has_scripts(p, depth + 1):
			return true
	return false
