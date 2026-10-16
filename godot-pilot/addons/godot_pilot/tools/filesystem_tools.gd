@tool
extends "tool_group.gd"
## File management beyond plain text editing: move/copy/delete (keeping Godot's .import and
## .uid sidecar files and references in step), folders, project-wide search and replace,
## file info and reverse references. Every change is one undoable action.

const FileTools = preload("file_tools.gd")

## Text files whose res:// references are updated when a file moves.
const REFERENCE_EXTENSIONS := ["tscn", "tres", "gd", "gdshader", "gdshaderinc", "cfg", "json", "cs"]
const SIDECARS := [".import", ".uid"]
const MAX_MATCHES := 300
const MAX_SCAN_FILES := 5000


func get_tools() -> Array:
	var exts := s_arr("Only files with these extensions, e.g. [\"gd\", \"tscn\"].")
	return [
		_tool("move_file", ToolBase.KIND_WRITE,
			"Move or rename a file, together with its .import/.uid files, and update res:// references to it in scenes, resources and scripts.",
			{
				"from": s_str("Current res:// path."),
				"to": s_str("New res:// path."),
				"update_references": s_bool("Rewrite references in other files (default true)."),
			},
			["from", "to"], _move_file),
		_tool("copy_file", ToolBase.KIND_WRITE,
			"Copy a file (scenes and resources get a fresh unique ID so both copies can coexist).",
			{"from": s_str("Source res:// path."), "to": s_str("Destination res:// path."), "overwrite": s_bool("Replace an existing destination (default false).")},
			["from", "to"], _copy_file),
		_tool("delete_file", ToolBase.KIND_WRITE,
			"Delete a file (with its .import/.uid files). Undo restores it. Warns about files that still reference it.",
			{"path": s_str("res:// path of the file.")},
			["path"], _delete_file),
		_tool("create_folder", ToolBase.KIND_WRITE,
			"Create a folder (and any missing parent folders).",
			{"path": s_str("res:// folder path.")},
			["path"], _create_folder),
		_tool("search_in_files", ToolBase.KIND_READ,
			"Search the project's text files for text or a regular expression. Returns file, line number and line.",
			{
				"query": s_str("Text to find (or a regex with regex=true)."),
				"regex": s_bool("Treat query as a regular expression (default false)."),
				"case_sensitive": s_bool("Match case (default false)."),
				"extensions": exts,
				"dir": s_str("Folder to search (default res://)."),
				"include_addons": s_bool("Also search res://addons (default false)."),
			},
			["query"], _search_in_files),
		_tool("replace_in_files", ToolBase.KIND_WRITE,
			"Find and replace across the project's text files in one undoable step. Use dry_run first to preview.",
			{
				"find": s_str("Text to find (or a regex with regex=true)."),
				"replace": s_str("Replacement. With regex, $1/$2 insert capture groups."),
				"regex": s_bool("Treat find as a regular expression (default false)."),
				"case_sensitive": s_bool("Match case (default true)."),
				"extensions": exts.duplicate(),
				"dir": s_str("Folder to search (default res://)."),
				"dry_run": s_bool("Only report what would change (default false)."),
			},
			["find", "replace"], _replace_in_files),
		_tool("get_file_info", ToolBase.KIND_READ,
			"File details: size, modified time, resource type, UID, import status and dependencies.",
			{"path": s_str("res:// path.")},
			["path"], _get_file_info),
		_tool("find_references", ToolBase.KIND_READ,
			"Find the scenes, resources and scripts that reference a file (by path or UID).",
			{"path": s_str("res:// path of the file.")},
			["path"], _find_references),
	]


# ---------------------------------------------------------------- walking

## Text files under `dir` (skips hidden folders, .gdignore folders and, unless asked, addons).
static func project_files(dir: String, exts: Array, include_addons: bool) -> Array:
	var out: Array = []
	_walk_files(dir if dir.ends_with("/") else dir + "/", exts, include_addons, out)
	return out


static func _walk_files(dir: String, exts: Array, include_addons: bool, out: Array) -> void:
	var da := DirAccess.open(dir)
	if da == null or out.size() >= MAX_SCAN_FILES:
		return
	da.include_hidden = true
	for f in da.get_files():
		var ext := f.get_extension().to_lower()
		if not exts.is_empty() and not ext in exts:
			continue
		if exts.is_empty() and (ext in FileTools.BINARY_EXTENSIONS or ext in ["import", "uid"]):
			continue
		out.append(dir + f)
	for sub in da.get_directories():
		if sub.begins_with("."):
			continue
		var p := dir + sub + "/"
		if (p == "res://addons/" and not include_addons) or FileAccess.file_exists(p + ".gdignore"):
			continue
		_walk_files(p, exts, include_addons, out)


static func _exts(v: Variant) -> Array:
	var out: Array = []
	if typeof(v) == TYPE_ARRAY:
		for e in v:
			out.append(str(e).trim_prefix(".").to_lower())
	return out


func _check_writable_file(path: String) -> String:
	var err := check_path(path, true)
	if err != "":
		return err
	var rel := path.substr(6)
	if rel == ".git" or rel.begins_with(".git/"):
		return "Changing .git is not allowed"
	if path.get_extension() in ["import", "uid"]:
		return "Move the asset itself; its .%s file follows it" % path.get_extension()
	return ""


# ---------------------------------------------------------------- move / copy / delete

func _move_file(args: Dictionary) -> Dictionary:
	var from := str(args.from)
	var to := str(args.to)
	var err := _check_writable_file(from)
	if err == "":
		err = _check_writable_file(to)
	if err != "":
		return fail(err)
	if DirAccess.dir_exists_absolute(from):
		return fail("%s is a folder; move its files one by one, or use run_shell_command." % from)
	if not FileAccess.file_exists(from):
		return fail("File not found: " + from)
	if FileAccess.file_exists(to):
		return fail("%s already exists" % to)
	var touched: Array = [from, to]
	for s in SIDECARS:
		touched.append(from + s)
		touched.append(to + s)
	var referrers: Array = []
	if args.get("update_references", true):
		for f in project_files("res://", REFERENCE_EXTENSIONS, false):
			if f != from and read_text(f).contains(from):
				referrers.append(f)
		touched.append_array(referrers)
	var before := snapshot(touched)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(to.get_base_dir()))
	var rerr := DirAccess.rename_absolute(ProjectSettings.globalize_path(from), ProjectSettings.globalize_path(to))
	if rerr != OK:
		return fail("Moving failed: " + error_string(rerr))
	for s in SIDECARS:
		if FileAccess.file_exists(from + s):
			DirAccess.rename_absolute(ProjectSettings.globalize_path(from + s), ProjectSettings.globalize_path(to + s))
	var updated: Array = []
	for f: String in referrers:
		var text := read_text(f)
		var new_text := _replace_path(text, from, to)
		if new_text != text:
			_store_text(f, new_text)
			sync_after_write(f, new_text, text)
			updated.append(f)
	if FileAccess.file_exists(to + ".import"):
		_store_text(to + ".import", _replace_path(read_text(to + ".import"), from, to))
	if ResourceLoader.has_cached(from):
		var cached := load(from)
		if cached != null:
			cached.take_over_path(to)
	var efs := EditorInterface.get_resource_filesystem()
	if efs != null:
		efs.update_file(from)
		efs.update_file(to)
	request_scan()
	# Project settings (main scene, autoloads...) are changed in memory, not in project.godot,
	# because the editor would write its in-memory copy back over the file.
	var settings := {}
	for p in ProjectSettings.get_property_list():
		var key := str(p.name)
		var v: Variant = ProjectSettings.get_setting(key)
		if typeof(v) == TYPE_STRING and (v as String).contains(from):
			settings[key] = [v, _replace_path(v, from, to)]
	var after := snapshot(before.keys())
	var ur := undo_redo()
	ur.create_action("GodotPilot: Move %s" % from.get_file())
	ur.add_do_method(self, "_restore_files", after)
	ur.add_undo_method(self, "_restore_files", before)
	for key: String in settings:
		ur.add_do_method(ProjectSettings, "set_setting", key, settings[key][1])
		ur.add_undo_method(ProjectSettings, "set_setting", key, settings[key][0])
	if not settings.is_empty():
		ur.add_do_method(ProjectSettings, "save")
		ur.add_undo_method(ProjectSettings, "save")
		updated.append("res://project.godot")
	ur.commit_action(false)
	for key: String in settings:
		ProjectSettings.set_setting(key, settings[key][1])
	if not settings.is_empty():
		ProjectSettings.save()
	return ok({"from": from, "to": to, "updated_references": updated})


## Replaces references to `from` that are whole paths (not prefixes of longer names).
static func _replace_path(text: String, from: String, to: String) -> String:
	var re := RegEx.create_from_string(_escape_regex(from) + "(?![A-Za-z0-9_])")
	return re.sub(text, to.replace("$", "$$"), true)


static func _escape_regex(s: String) -> String:
	var out := ""
	for ch in s:
		out += ("\\" + ch) if ch in ".^$*+?()[]{}|\\/" else ch
	return out


func _copy_file(args: Dictionary) -> Dictionary:
	var from := str(args.from)
	var to := str(args.to)
	var err := check_path(from)
	if err == "":
		err = _check_writable_file(to)
	if err != "":
		return fail(err)
	if not FileAccess.file_exists(from):
		return fail("File not found: " + from)
	if FileAccess.file_exists(to) and not args.get("overwrite", false):
		return fail("%s already exists. Pass overwrite=true to replace it." % to)
	var before := snapshot([to])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(to.get_base_dir()))
	var bytes := FileAccess.get_file_as_bytes(from)
	var ext := from.get_extension().to_lower()
	if ext in ["tscn", "tres"]:
		# The header's uid would clash with the original's; Godot assigns a new one.
		var text := bytes.get_string_from_utf8()
		var first_end := text.find("\n")
		var header := text.substr(0, first_end)
		var uid_re := RegEx.create_from_string(" uid=\"uid://[a-z0-9]+\"")
		text = uid_re.sub(header, "") + text.substr(first_end)
		bytes = text.to_utf8_buffer()
	var f := FileAccess.open(to, FileAccess.WRITE)
	if f == null:
		return fail("Cannot write %s: %s" % [to, error_string(FileAccess.get_open_error())])
	f.store_buffer(bytes)
	f.close()
	refresh_file(to)
	if needs_import(to):
		request_scan()
	record_files("Copy %s" % from.get_file(), before)
	return ok({"from": from, "to": to, "size_bytes": bytes.size()})


func _delete_file(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := _check_writable_file(path)
	if err != "":
		return fail(err)
	if DirAccess.dir_exists_absolute(path):
		var da := DirAccess.open(path)
		da.include_hidden = true
		if not da.get_files().is_empty() or not da.get_directories().is_empty():
			return fail("%s is a folder that is not empty; delete its files first." % path)
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
		var ur := undo_redo()
		ur.create_action("GodotPilot: Delete folder")
		ur.add_do_method(self, "_remove_dir", path)
		ur.add_undo_method(self, "_make_dir", path)
		ur.commit_action(false)
		request_scan()
		return ok({"deleted": path})
	if not FileAccess.file_exists(path):
		return fail("File not found: " + path)
	var refs := _referrers(path)
	if path in EditorInterface.get_open_scenes():
		return fail("%s is open in the editor; close it first." % path)
	var touched: Array = [path]
	for s in SIDECARS:
		touched.append(path + s)
	var before := snapshot(touched)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	for s in SIDECARS:
		if FileAccess.file_exists(path + s):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path + s))
	refresh_file(path)
	request_scan()
	record_files("Delete %s" % path.get_file(), before)
	var result := {"deleted": path}
	if not refs.is_empty():
		result["warning"] = "These files still reference it and will fail to load it: " + ", ".join(refs)
	return ok(result)


func _create_folder(args: Dictionary) -> Dictionary:
	var path := str(args.path).trim_suffix("/")
	var err := check_path(path, true)
	if err != "":
		return fail(err)
	if DirAccess.dir_exists_absolute(path):
		return ok({"path": path, "created": false})
	var ur := undo_redo()
	ur.create_action("GodotPilot: Create folder")
	ur.add_do_method(self, "_make_dir", path)
	ur.add_undo_method(self, "_remove_dir", path)
	ur.commit_action()
	if not DirAccess.dir_exists_absolute(path):
		return fail("Could not create " + path)
	return ok({"path": path, "created": true})


func _make_dir(path: String) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path))
	request_scan()


func _remove_dir(path: String) -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))  # only succeeds when empty
	request_scan()


# ---------------------------------------------------------------- search / replace

func _make_matcher(query: String, is_regex: bool, case_sensitive: bool) -> Variant:
	if is_regex:
		var re := RegEx.new()
		if re.compile(("" if case_sensitive else "(?i)") + query) != OK:
			return "Invalid regular expression: " + query
		return re
	var re2 := RegEx.new()
	re2.compile(("" if case_sensitive else "(?i)") + _escape_regex(query))
	return re2


func _search_in_files(args: Dictionary) -> Dictionary:
	var dir := str(args.get("dir", "res://"))
	var err := check_path(dir)
	if err != "":
		return fail(err)
	var m: Variant = _make_matcher(str(args.query), args.get("regex", false), args.get("case_sensitive", false))
	if typeof(m) == TYPE_STRING:
		return fail(m)
	var re: RegEx = m
	var matches: Array = []
	var files := project_files(dir, _exts(args.get("extensions")), args.get("include_addons", false))
	var truncated := false
	for f: String in files:
		if f.get_extension().to_lower() in ["import", "uid"]:
			continue
		var text := read_text(f)
		if text == "" or re.search(text) == null:
			continue
		var lines := text.split("\n")
		for i in lines.size():
			if re.search(lines[i]) != null:
				matches.append("%s:%d: %s" % [f, i + 1, lines[i].strip_edges().left(200)])
				if matches.size() >= MAX_MATCHES:
					truncated = true
					break
		if truncated:
			break
	return ok({"matches": matches, "count": matches.size(), "files_searched": files.size(), "truncated": truncated})


func _replace_in_files(args: Dictionary) -> Dictionary:
	var dir := str(args.get("dir", "res://"))
	var err := check_path(dir)
	if err != "":
		return fail(err)
	var find := str(args.find)
	if find == "":
		return fail("'find' is empty")
	var is_regex: bool = args.get("regex", false)
	var m: Variant = _make_matcher(find, is_regex, args.get("case_sensitive", true))
	if typeof(m) == TYPE_STRING:
		return fail(m)
	var re: RegEx = m
	var replacement := str(args.replace)
	if not is_regex:
		replacement = replacement.replace("$", "$$")
	var changes := {}
	for f: String in project_files(dir, _exts(args.get("extensions")), false):
		if FileTools._writable(f) != "":
			continue
		var text := read_text(f)
		var count := re.search_all(text).size()
		if count == 0:
			continue
		changes[f] = {"count": count, "text": re.sub(text, replacement, true)}
	var summary := {}
	for f: String in changes:
		summary[f] = changes[f].count
	if args.get("dry_run", false) or changes.is_empty():
		return ok({"files": summary, "dry_run": args.get("dry_run", false)})
	var before := snapshot(changes.keys())
	for f: String in changes:
		var old := read_text(f)
		_store_text(f, changes[f].text)
		sync_after_write(f, changes[f].text, old)
	record_files("Replace in %d files" % changes.size(), before)
	return ok({"files": summary})


# ---------------------------------------------------------------- info / references

func _get_file_info(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := check_path(path)
	if err != "":
		return fail(err)
	if DirAccess.dir_exists_absolute(path):
		var da := DirAccess.open(path)
		return ok({"path": path, "folder": true, "files": da.get_files().size(), "folders": da.get_directories().size()})
	if not FileAccess.file_exists(path):
		return fail("File not found: " + path)
	var f := FileAccess.open(path, FileAccess.READ)
	var info := {
		"path": path,
		"size_bytes": f.get_length() if f != null else 0,
		"modified": Time.get_datetime_string_from_unix_time(FileAccess.get_modified_time(path), true),
	}
	var efs := EditorInterface.get_resource_filesystem()
	if efs != null:
		var t := efs.get_file_type(path)
		if t != "":
			info["resource_type"] = t
	var uid := ResourceLoader.get_resource_uid(path)
	if uid != ResourceUID.INVALID_ID:
		info["uid"] = ResourceUID.id_to_text(uid)
	if needs_import(path):
		info["imported"] = FileAccess.file_exists(path + ".import")
	if ResourceLoader.exists(path):
		var deps: Array = []
		for d in ResourceLoader.get_dependencies(path):
			deps.append(preload("scene_ops_tools.gd").parse_dependency(d).path)
		if not deps.is_empty():
			info["dependencies"] = deps
	return ok(info)


func _find_references(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := check_path(path)
	if err != "":
		return fail(err)
	return ok({"path": path, "referenced_by": _referrers(path)})


func _referrers(path: String) -> Array:
	var needles: Array = [path]
	var uid := ResourceLoader.get_resource_uid(path)
	if uid != ResourceUID.INVALID_ID:
		needles.append(ResourceUID.id_to_text(uid))
	var out: Array = []
	for f: String in project_files("res://", REFERENCE_EXTENSIONS, false):
		if f == path or f.get_extension() in ["import"]:
			continue
		var text := read_text(f)
		for n: String in needles:
			if text.contains(n):
				out.append(f)
				break
	for p in ProjectSettings.get_property_list():
		var v: Variant = ProjectSettings.get_setting(str(p.name))
		if typeof(v) == TYPE_STRING and (v as String).contains(path):
			out.append("res://project.godot (%s)" % p.name)
	return out


func group_title() -> String:
	return "File management"


func is_core() -> bool:
	return true
