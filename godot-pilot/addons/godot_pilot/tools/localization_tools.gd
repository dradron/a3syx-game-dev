@tool
extends "tool_group.gd"
## Localization: translation CSV files (keys x locales), their registration in Project Settings,
## locale test/fallback settings and POT generation from scripts and scenes.
## CSV edits import the file and register the generated translations in one undoable step.

const TRANSLATIONS := "internationalization/locale/translations"
const POT_FILES := "internationalization/locale/translations_pot_files"
const LOCALE_TEST := "internationalization/locale/test"
const LOCALE_FALLBACK := "internationalization/locale/fallback"
const MAX_KEYS := 200
const SCAN_MAX_FILES := 3000
const RELEVANCE_TTL_MS := 10000
## Control properties collected from scenes by generate_pot.
const SCENE_PROPS := ["text", "tooltip_text", "placeholder_text"]

var _relevant_at := -RELEVANCE_TTL_MS
var _relevant := false


func get_tools() -> Array:
	var csv := s_str("res:// path of the translation .csv (first column \"keys\", one column per locale).")
	return [
		_tool("list_translations", ToolBase.KIND_READ,
			"List registered translations (with locale and message count), translation CSV files with their keys and locales, .po files, and the test/fallback locale settings.",
			{"csv": s_str("Only this CSV, with all its rows and values.")},
			[], _list_translations),
		_tool("set_translation", ToolBase.KIND_WRITE,
			"Add or change one translation key in a CSV (created with a \"keys\" header if missing; new locales become new columns), import it and register its translations in Project Settings. remove=true deletes the key.",
			{
				"csv": csv,
				"key": s_str("Translation key, e.g. \"MENU_START\"."),
				"values": s_obj("Text per locale, e.g. {\"en\": \"Start\", \"fr\": \"Commencer\"}. Locales not given keep their text."),
				"remove": s_bool("Delete the key's row instead (default false)."),
			},
			["csv", "key"], _set_translation),
		_tool("add_locale", ToolBase.KIND_WRITE,
			"Add a locale column to a translation CSV (empty, or copied from another locale), then import and register it.",
			{"csv": csv.duplicate(), "locale": s_str("Locale code, e.g. \"de\" or \"pt_BR\"."), "copy_from": s_str("Fill the new column with this locale's text.")},
			["csv", "locale"], _add_locale),
		_tool("generate_pot", ToolBase.KIND_WRITE,
			"Write a .pot template with every translatable string: tr()/tr_n()/atr()/TranslationServer.translate() literals in .gd files and text/tooltip_text/placeholder_text of Controls in .tscn files (addons excluded).",
			{
				"path": s_str("Output res:// path ending in .pot (default res://translations/messages.pot)."),
				"register_sources": s_bool("Also list the source files in Project Settings > Localization > POT Generation (default false)."),
			},
			[], _generate_pot),
		_tool("set_locale_settings", ToolBase.KIND_WRITE,
			"Set the locale the project runs in for testing (internationalization/locale/test; \"\" = system locale) and/or the fallback locale.",
			{"test_locale": s_str("Locale to force when running, e.g. \"fr\"; \"\" clears it."), "fallback": s_str("Fallback locale, e.g. \"en\".")},
			[], _set_locale_settings),
	]


func group_title() -> String:
	return "Localization"


## Relevant when translations are registered or the project has .csv/.po/.translation files.
func is_relevant(_project_classes: Dictionary) -> bool:
	if Time.get_ticks_msec() - _relevant_at < RELEVANCE_TTL_MS:
		return _relevant
	_relevant_at = Time.get_ticks_msec()
	_relevant = not PackedStringArray(ProjectSettings.get_setting(TRANSLATIONS, PackedStringArray())).is_empty() \
		or str(ProjectSettings.get_setting(LOCALE_TEST, "")) != ""
	if not _relevant:
		var files: Array = []
		_collect("res://", ["csv", "po", "translation"], files, 1)
		_relevant = not files.is_empty()
	return _relevant


## Project files with one of `exts` (addons, hidden and .gdignore folders skipped).
static func _collect(dir: String, exts: Array, out: Array, limit: int = SCAN_MAX_FILES) -> void:
	if out.size() >= limit:
		return
	var da := DirAccess.open(dir)
	if da == null:
		return
	for f in da.get_files():
		if f.get_extension().to_lower() in exts:
			out.append(dir.path_join(f))
			if out.size() >= limit:
				return
	for sub in da.get_directories():
		var p := dir.path_join(sub)
		if sub.begins_with(".") or p == "res://addons" or FileAccess.file_exists(p.path_join(".gdignore")):
			continue
		_collect(p, exts, out, limit)


# ---------------------------------------------------------------- CSV

## Parses CSV text (RFC 4180 quoting, quoted newlines allowed) into rows of strings.
static func parse_csv(text: String) -> Array:
	var rows: Array = []
	var row: Array = []
	var field := ""
	var quoted := false
	var at_start := true
	var i := 0
	var n := text.length()
	while i < n:
		var c := text[i]
		if quoted:
			if c == "\"":
				if i + 1 < n and text[i + 1] == "\"":
					field += "\""
					i += 1
				else:
					quoted = false
			else:
				field += c
		elif c == "\"" and at_start:
			quoted = true
			at_start = false
		elif c == ",":
			row.append(field)
			field = ""
			at_start = true
		elif c == "\n" or c == "\r":
			if c == "\r" and i + 1 < n and text[i + 1] == "\n":
				i += 1
			row.append(field)
			rows.append(row)
			row = []
			field = ""
			at_start = true
		else:
			field += c
			at_start = false
		i += 1
	if field != "" or not row.is_empty():
		row.append(field)
		rows.append(row)
	# Drop fully empty lines.
	return rows.filter(func(r: Array) -> bool: return not (r.size() == 1 and r[0] == ""))


static func _csv_field(s: String) -> String:
	if s.contains(",") or s.contains("\"") or s.contains("\n") or s.contains("\r") or s != s.strip_edges():
		return "\"" + s.replace("\"", "\"\"") + "\""
	return s


static func to_csv(rows: Array) -> String:
	var lines := PackedStringArray()
	for r in rows:
		var cells := PackedStringArray()
		for c in r:
			cells.append(_csv_field(str(c)))
		lines.append(",".join(cells))
	return "\n".join(lines) + "\n"


## Locale columns of a header row: index -> locale (columns starting with "_" are comments).
static func _locale_columns(header: Array) -> Dictionary:
	var out := {}
	for i in range(1, header.size()):
		var loc := str(header[i]).strip_edges()
		if loc != "" and not loc.begins_with("_"):
			out[i] = loc
	return out


static func valid_locale(locale: String) -> bool:
	return RegEx.create_from_string("^[a-zA-Z]{2,3}([_-][a-zA-Z0-9]{2,8})*$").search(locale) != null


func _csv_check(path: String) -> String:
	var err := check_path(path, true)
	if err != "":
		return err
	if path.get_extension().to_lower() != "csv":
		return "Translation files must be .csv"
	return ""


## Rows of an existing CSV, or a fresh header when the file is missing.
static func _read_rows(path: String) -> Array:
	if not FileAccess.file_exists(path):
		return [["keys"]]
	var rows := parse_csv(read_text(path))
	if rows.is_empty():
		rows.append(["keys"])
	return rows


static func _pad(rows: Array) -> void:
	var width: int = (rows[0] as Array).size()
	for r: Array in rows:
		while r.size() < width:
			r.append("")


# ---------------------------------------------------------------- import + register

## Imports `paths` right away (after any running scan) so generated files exist.
func _import_now(paths: Array) -> void:
	var efs := EditorInterface.get_resource_filesystem()
	if efs == null:
		return
	var tree := plugin.get_tree()
	var deadline := Time.get_ticks_msec() + 30000
	while efs.is_scanning() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	# A scan picks up new files; wait until the editor knows each one, then (re)import them.
	var known := PackedStringArray()
	while Time.get_ticks_msec() < deadline:
		await tree.process_frame
		known.clear()
		for p in paths:
			if efs.get_file_type(str(p)) != "":
				known.append(str(p))
		if efs.is_scanning():
			continue
		if known.size() == paths.size():
			break
		# scan() is ignored while a previous scan is still finishing, so ask again.
		efs.scan()
	if not known.is_empty():
		efs.reimport_files(known)
	await tree.process_frame


## Translation files Godot generated for a CSV (from its .import file).
static func _dest_files(csv: String) -> Array:
	var cfg := ConfigFile.new()
	if cfg.load(csv + ".import") != OK:
		return []
	var out: Array = []
	for d in cfg.get_value("deps", "dest_files", []):
		if str(d).ends_with(".translation"):
			out.append(str(d))
	return out


## Generated translation paths we expect for these locales (used for undo snapshots).
static func _guess_dest(csv: String, locales: Array) -> Array:
	var out: Array = []
	for loc in locales:
		out.append("%s.%s.translation" % [csv.get_basename(), loc])
	return out


## Writes the CSV, imports it, registers its translations; one undo step restores the CSV,
## the generated files and the setting.
func _write_csv(csv: String, rows: Array, action: String, locales_before: Array) -> Dictionary:
	var locales_after: Array = _locale_columns(rows[0]).values()
	var dir_files := PackedStringArray()
	var da := DirAccess.open(csv.get_base_dir())
	if da != null:
		dir_files = da.get_files()
	var watch: Array = [csv, csv + ".import"]
	for p in _guess_dest(csv, locales_before + locales_after) + _dest_files(csv):
		if not p in watch:
			watch.append(p)
	var before := snapshot(watch)
	var old_setting := PackedStringArray(ProjectSettings.get_setting(TRANSLATIONS, PackedStringArray()))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(csv.get_base_dir()))
	var werr := _store_text(csv, to_csv(rows))
	if werr != OK:
		return fail("Writing %s failed: %s" % [csv, error_string(werr)])
	await _import_now([csv])
	var dest := _dest_files(csv)
	for d: String in dest:
		if not before.has(d) and not d.get_file() in dir_files:
			before[d] = null
	# Register the generated translations; drop ones of locales that no longer exist.
	var new_setting := PackedStringArray()
	var stale: Array = _guess_dest(csv, locales_before)
	for p in old_setting:
		if (p in stale or p.begins_with(csv.get_basename() + ".")) and not p in dest:
			continue
		new_setting.append(p)
	for d in dest:
		if not d in new_setting:
			new_setting.append(d)
	ProjectSettings.set_setting(TRANSLATIONS, new_setting)
	ProjectSettings.save()
	var after := snapshot(before.keys())
	var ur := undo_redo()
	ur.create_action("GodotPilot: " + action)
	ur.add_do_method(self, "_restore_files", after)
	ur.add_do_method(ProjectSettings, "set_setting", TRANSLATIONS, new_setting)
	ur.add_do_method(ProjectSettings, "save")
	ur.add_undo_method(self, "_restore_files", before)
	ur.add_undo_method(ProjectSettings, "set_setting", TRANSLATIONS, old_setting)
	ur.add_undo_method(ProjectSettings, "save")
	ur.commit_action(false)
	var result := {"csv": csv, "locales": locales_after, "keys": rows.size() - 1, "registered": Array(dest)}
	if dest.is_empty():
		result["warning"] = "Godot did not generate translations for this CSV; check its Import settings (importer should be \"CSV Translation\")."
	return ok(result)


# ---------------------------------------------------------------- tools

func _list_translations(args: Dictionary) -> Dictionary:
	if args.has("csv") and str(args.csv) != "":
		var path := str(args.csv)
		var err := check_path(path)
		if err != "":
			return fail(err)
		if not FileAccess.file_exists(path):
			return fail("File not found: " + path)
		var rows := parse_csv(read_text(path))
		if rows.is_empty():
			return ok({"csv": path, "locales": [], "rows": {}})
		var cols := _locale_columns(rows[0])
		var table := {}
		for r in rows.slice(1, MAX_KEYS * 5 + 1):
			var vals := {}
			for i: int in cols:
				vals[cols[i]] = str(r[i]) if i < r.size() else ""
			table[str(r[0])] = vals
		return ok({"csv": path, "locales": cols.values(), "rows": table, "generated": _dest_files(path)})
	var registered: Array = []
	for p in PackedStringArray(ProjectSettings.get_setting(TRANSLATIONS, PackedStringArray())):
		var entry := {"path": p, "exists": ResourceLoader.exists(p)}
		if entry.exists:
			var tr_res: Resource = load(p)
			if tr_res is Translation:
				entry["locale"] = (tr_res as Translation).locale
				entry["messages"] = (tr_res as Translation).get_message_count()
		registered.append(entry)
	var files: Array = []
	_collect("res://", ["csv", "po"], files)
	var csvs: Array = []
	var pos: Array = []
	for f: String in files:
		if f.ends_with(".po"):
			pos.append(f)
			continue
		var cfg := ConfigFile.new()
		var importer := ""
		if cfg.load(f + ".import") == OK:
			importer = str(cfg.get_value("remap", "importer", ""))
		var rows := parse_csv(read_text(f))
		if rows.is_empty():
			continue
		var header: Array = rows[0]
		if importer != "csv_translation" and not str(header[0]).strip_edges().to_lower() in ["keys", "key", "id"]:
			continue
		var keys: Array = []
		for r in rows.slice(1, MAX_KEYS + 1):
			keys.append(str(r[0]))
		var info := {"path": f, "locales": _locale_columns(header).values(), "key_count": rows.size() - 1, "keys": keys}
		if importer != "" and importer != "csv_translation":
			info["warning"] = "Imported as '%s', not as a translation" % importer
		csvs.append(info)
	return ok({
		"registered": registered,
		"csv_files": csvs,
		"po_files": pos,
		"pot_sources": Array(PackedStringArray(ProjectSettings.get_setting(POT_FILES, PackedStringArray()))),
		"test_locale": str(ProjectSettings.get_setting(LOCALE_TEST, "")),
		"fallback": str(ProjectSettings.get_setting(LOCALE_FALLBACK, "en")),
	})


func _set_translation(args: Dictionary) -> Dictionary:
	var csv := str(args.csv)
	var err := _csv_check(csv)
	if err != "":
		return fail(err)
	var key := str(args.key)
	if key.strip_edges() == "":
		return fail("key must not be empty")
	var values: Dictionary = args.get("values", {}) if typeof(args.get("values")) == TYPE_DICTIONARY else {}
	var remove: bool = args.get("remove", false)
	if not remove and values.is_empty():
		return fail("Pass values, e.g. {\"en\": \"Start\"}, or remove=true")
	for loc: String in values:
		if not valid_locale(loc):
			return fail("'%s' is not a locale code (e.g. \"en\", \"pt_BR\")" % loc)
	var rows := _read_rows(csv)
	var header: Array = rows[0]
	var locales_before: Array = _locale_columns(header).values()
	var row_index := -1
	for i in range(1, rows.size()):
		if str(rows[i][0]) == key:
			row_index = i
			break
	if remove:
		if row_index == -1:
			return fail("Key '%s' not found in %s" % [key, csv])
		rows.remove_at(row_index)
		return await _write_csv(csv, rows, "Remove translation " + key, locales_before)
	# New locales become new columns.
	var ordered: Array = values.keys()
	if "en" in ordered:
		ordered.erase("en")
		ordered.push_front("en")
	for loc: String in ordered:
		if header.find(loc) == -1:
			header.append(loc)
	_pad(rows)
	if row_index == -1:
		var new_row: Array = [key]
		new_row.resize(header.size())
		for i in range(1, new_row.size()):
			new_row[i] = ""
		rows.append(new_row)
		row_index = rows.size() - 1
	for loc: String in values:
		rows[row_index][header.find(loc)] = str(values[loc])
	var r: Dictionary = await _write_csv(csv, rows, "Translation " + key, locales_before)
	if r.ok:
		r.result["key"] = key
	return r


func _add_locale(args: Dictionary) -> Dictionary:
	var csv := str(args.csv)
	var err := _csv_check(csv)
	if err != "":
		return fail(err)
	if not FileAccess.file_exists(csv):
		return fail("File not found: %s (set_translation creates new CSVs)" % csv)
	var locale := str(args.locale).strip_edges()
	if not valid_locale(locale):
		return fail("'%s' is not a locale code (e.g. \"de\", \"pt_BR\")" % locale)
	var rows := _read_rows(csv)
	_pad(rows)
	var header: Array = rows[0]
	var locales_before: Array = _locale_columns(header).values()
	if header.find(locale) != -1:
		return fail("%s already has a '%s' column" % [csv, locale])
	var src := -1
	if args.has("copy_from") and str(args.copy_from) != "":
		src = header.find(str(args.copy_from))
		if src < 1:
			return fail("No '%s' column to copy from" % args.copy_from)
	header.append(locale)
	for i in range(1, rows.size()):
		rows[i].append(str(rows[i][src]) if src > 0 else "")
	return await _write_csv(csv, rows, "Add locale " + locale, locales_before)


func _set_locale_settings(args: Dictionary) -> Dictionary:
	var changes := {}
	if args.has("test_locale"):
		var t := str(args.test_locale).strip_edges() if args.test_locale != null else ""
		if t != "" and not valid_locale(t):
			return fail("'%s' is not a locale code" % t)
		changes[LOCALE_TEST] = t
	if args.has("fallback"):
		var f := str(args.fallback).strip_edges()
		if not valid_locale(f):
			return fail("'%s' is not a locale code" % f)
		changes[LOCALE_FALLBACK] = f
	if changes.is_empty():
		return fail("Pass test_locale and/or fallback")
	var ur := undo_redo()
	ur.create_action("GodotPilot: Locale settings")
	for k: String in changes:
		ur.add_do_method(ProjectSettings, "set_setting", k, changes[k])
		ur.add_undo_method(ProjectSettings, "set_setting", k, ProjectSettings.get_setting(k, ""))
	ur.add_do_method(ProjectSettings, "save")
	ur.add_undo_method(ProjectSettings, "save")
	ur.commit_action()
	return ok({"test_locale": str(ProjectSettings.get_setting(LOCALE_TEST, "")), "fallback": str(ProjectSettings.get_setting(LOCALE_FALLBACK, "en"))})


# ---------------------------------------------------------------- POT

const _STR := "(\"(?:[^\"\\\\\\n]|\\\\.)*\"|'(?:[^'\\\\\\n]|\\\\.)*')"


## Unquotes a GDScript string literal.
static func _literal(lit: String) -> String:
	return lit.substr(1, lit.length() - 2).c_unescape()


static func _po_escape(s: String) -> String:
	return s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\t", "\\t")


## Adds one message: entries is keyed by context + "\u0004" + msgid.
static func _add_msg(entries: Dictionary, order: Array, msgid: String, plural: String, ctx: String, where: String) -> void:
	if msgid == "":
		return
	var k := ctx + "\u0004" + msgid
	if not entries.has(k):
		entries[k] = {"id": msgid, "plural": plural, "ctx": ctx, "refs": []}
		order.append(k)
	var e: Dictionary = entries[k]
	if plural != "" and e.plural == "":
		e.plural = plural
	if not where in e.refs:
		e.refs.append(where)


## True if any message was found in file `f`.
static func _refs_file(entries: Dictionary, f: String) -> bool:
	for e: Dictionary in entries.values():
		for r: String in e.refs:
			if r.begins_with(f + ":"):
				return true
	return false


static func _line_of(text: String, pos: int) -> int:
	return text.substr(0, pos).count("\n") + 1


func _generate_pot(args: Dictionary) -> Dictionary:
	var out_path := str(args.get("path", "res://translations/messages.pot"))
	var err := check_path(out_path, true)
	if err != "":
		return fail(err)
	if out_path.get_extension().to_lower() != "pot":
		return fail("Output path must end with .pot")
	var files: Array = []
	_collect("res://", ["gd", "tscn"], files)
	var entries := {}
	var order: Array = []
	var sources: Array = []
	var re_tr := RegEx.create_from_string("\\b(?:tr|atr|TranslationServer\\.translate)\\(\\s*" + _STR + "(?:\\s*,\\s*" + _STR + ")?\\s*\\)")
	var re_trn := RegEx.create_from_string("\\b(?:tr_n|atr_n|TranslationServer\\.translate_plural)\\(\\s*" + _STR + "\\s*,\\s*" + _STR + "\\s*,[^,()]*(?:,\\s*" + _STR + ")?\\s*\\)")
	var re_section := RegEx.create_from_string("(?m)^\\[node ([^\\]]*)\\]")
	var re_type := RegEx.create_from_string("\\btype=\"([A-Za-z0-9_]+)\"")
	var re_prop := RegEx.create_from_string("(?m)^(" + "|".join(SCENE_PROPS) + ") = (\"(?:[^\"\\\\]|\\\\.)*\")")
	for f: String in files:
		var text := read_text(f)
		if f.ends_with(".gd"):
			for m in re_tr.search_all(text):
				_add_msg(entries, order, _literal(m.get_string(1)), "", _literal(m.get_string(2)) if m.get_string(2) != "" else "", "%s:%d" % [f, _line_of(text, m.get_start())])
			for m in re_trn.search_all(text):
				_add_msg(entries, order, _literal(m.get_string(1)), _literal(m.get_string(2)), _literal(m.get_string(3)) if m.get_string(3) != "" else "", "%s:%d" % [f, _line_of(text, m.get_start())])
		else:
			var sections := re_section.search_all(text)
			for i in sections.size():
				var sec: RegExMatch = sections[i]
				var tm := re_type.search(sec.get_string(1))
				if tm == null or not ClassDB.class_exists(tm.get_string(1)) or not ClassDB.is_parent_class(tm.get_string(1), "Control"):
					continue
				var end: int = sections[i + 1].get_start() if i + 1 < sections.size() else text.length()
				var body := text.substr(sec.get_end(), end - sec.get_end())
				var next_bracket := RegEx.create_from_string("(?m)^\\[").search(body)
				if next_bracket != null:
					body = body.substr(0, next_bracket.get_start())
				if body.contains("auto_translate_mode = 2") or body.contains("auto_translate = false"):
					continue
				for m in re_prop.search_all(body):
					var value: Variant = str_to_var(m.get_string(2))
					if typeof(value) == TYPE_STRING:
						_add_msg(entries, order, value, "", "", "%s:%d" % [f, _line_of(text, sec.get_end() + m.get_start())])
		if _refs_file(entries, f):
			sources.append(f)
	var lines := PackedStringArray([
		"# Translation template for %s." % ProjectSettings.get_setting("application/config/name", "this project"),
		"# Generated by GodotPilot.",
		"msgid \"\"",
		"msgstr \"\"",
		"\"Content-Type: text/plain; charset=UTF-8\\n\"",
		"\"Content-Transfer-Encoding: 8-bit\\n\"",
		"",
	])
	for k in order:
		var e: Dictionary = entries[k]
		lines.append("#: " + " ".join(PackedStringArray(e.refs)))
		if e.ctx != "":
			lines.append("msgctxt \"%s\"" % _po_escape(e.ctx))
		lines.append("msgid \"%s\"" % _po_escape(e.id))
		if e.plural != "":
			lines.append("msgid_plural \"%s\"" % _po_escape(e.plural))
			lines.append("msgstr[0] \"\"")
			lines.append("msgstr[1] \"\"")
		else:
			lines.append("msgstr \"\"")
		lines.append("")
	var before := snapshot([out_path])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(out_path.get_base_dir()))
	var werr := _store_text(out_path, "\n".join(lines))
	if werr != OK:
		return fail("Writing %s failed: %s" % [out_path, error_string(werr)])
	refresh_file(out_path)
	var old_pot := PackedStringArray(ProjectSettings.get_setting(POT_FILES, PackedStringArray()))
	var new_pot := old_pot.duplicate()
	if args.get("register_sources", false):
		for s in sources:
			if not s in new_pot:
				new_pot.append(s)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Generate " + out_path.get_file())
	ur.add_do_method(self, "_restore_files", snapshot([out_path]))
	ur.add_undo_method(self, "_restore_files", before)
	if new_pot != old_pot:
		ur.add_do_method(ProjectSettings, "set_setting", POT_FILES, new_pot)
		ur.add_do_method(ProjectSettings, "save")
		ur.add_undo_method(ProjectSettings, "set_setting", POT_FILES, old_pot)
		ur.add_undo_method(ProjectSettings, "save")
	ur.commit_action()
	var preview: Array = []
	for k in order.slice(0, 50):
		preview.append(entries[k].id)
	return ok({"path": out_path, "messages": order.size(), "sources": sources, "preview": preview})
