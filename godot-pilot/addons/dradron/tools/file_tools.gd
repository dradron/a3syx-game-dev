@tool
extends "tool_group.gd"
## Listing, reading, writing and editing text files under res://.
## Any text file works (scripts, scenes, configs, .gitignore, README, ...); binary files and
## Godot's own metadata (.import / .uid) are refused.

## Extensions that are never text. Everything else is read and checked for NUL bytes.
const BINARY_EXTENSIONS := [
	"png", "jpg", "jpeg", "webp", "bmp", "tga", "exr", "hdr", "ktx", "dds", "ico", "psd",
	"ogg", "wav", "mp3", "flac", "ogv", "webm", "mp4",
	"ttf", "otf", "woff", "woff2", "fnt",
	"glb", "gltf.bin", "bin", "fbx", "blend", "obj.bin", "res", "scn", "ctex", "mesh",
	"zip", "7z", "rar", "gz", "pck", "exe", "dll", "so", "dylib", "a", "lib", "pdb", "apk", "aab",
]
## Never written: Godot regenerates these and a bad edit breaks imports.
const PROTECTED_EXTENSIONS := ["import", "uid"]
const MAX_READ_BYTES := 512 * 1024
const NUL_PROBE_BYTES := 8192


func get_tools() -> Array:
	return [
		_tool("list_files", ToolBase.KIND_READ,
			"List files under a res:// folder (including dotfiles such as .gitignore), optionally filtered by extension or glob. Skips .git, .godot and (unless asked) addons/.",
			{
				"dir": s_str("Folder to list (default \"res://\")."),
				"extensions": s_arr("Only these extensions, e.g. [\"gd\", \"tscn\"]."),
				"glob": s_str("Glob on the full path, e.g. \"res://scenes/*.tscn\" or \"*player*\"."),
				"recursive": s_bool("Descend into sub-folders (default true)."),
				"include_addons": s_bool("Include res://addons (default false)."),
				"max_results": s_int("Maximum number of paths (default 500)."),
			},
			[], _list_files),
		_tool("read_file", ToolBase.KIND_READ,
			"Read any text file in the project: scripts, scenes, resources, shaders, configs, .gitignore, README, etc. Returns numbered lines when a line range is given.",
			{
				"path": s_str("res:// path."),
				"start_line": s_int("First line to return, 1-based (optional)."),
				"end_line": s_int("Last line to return, inclusive (optional)."),
			},
			["path"], _read_file),
		_tool("write_file", ToolBase.KIND_WRITE,
			"Create a text file, or replace a whole file with new content. For small changes to an existing file use edit_file instead. Prefer node tools for editing an open scene. After writing a .gd file, call validate_script.",
			{"path": s_str("res:// path."), "content": s_str("Complete file content.")},
			["path", "content"], _write_file),
		_tool("refresh_filesystem", ToolBase.KIND_READ,
			"Make the editor see files changed outside it and import new or changed assets (images, sounds, fonts, models). Pass the paths of the new or changed files: they are then imported a few at a time, which is faster and much gentler on the editor than a full rescan (without paths the whole project is rescanned). The result says whether each file can now be loaded. Use this instead of asking the user to reload the project.",
			{"paths": s_arr("res:// paths of the new or changed files, e.g. [\"res://assets/ui/guitar.svg\"]. Recommended; without it the whole project is rescanned.")},
			[], _refresh_filesystem),
		_tool("edit_file", ToolBase.KIND_WRITE,
			"Make a targeted change to a text file without rewriting it: replace old_text with new_text (old_text must match exactly, including whitespace, and be unique unless replace_all is true), or pass append to add text at the end (the file is created if missing). Example: add a line to .gitignore with {\"path\": \"res://.gitignore\", \"append\": \"addons/foo/\"}.",
			{
				"path": s_str("res:// path."),
				"old_text": s_str("Exact text to find."),
				"new_text": s_str("Replacement text (empty string deletes old_text)."),
				"replace_all": s_bool("Replace every occurrence (default false)."),
				"append": s_str("Text to add at the end of the file, on its own line."),
			},
			["path"], _edit_file),
	]


# ---------------------------------------------------------------- listing

func _list_files(args: Dictionary) -> Dictionary:
	var dir := str(args.get("dir", "res://"))
	if not dir.ends_with("/"):
		dir += "/"
	var err := check_path(dir)
	if err != "":
		return fail(err)
	if not DirAccess.dir_exists_absolute(dir):
		return fail("Folder not found: " + dir)
	var exts: Array = []
	for e in args.get("extensions", []):
		exts.append(str(e).trim_prefix(".").to_lower())
	var opts := {
		"exts": exts,
		"glob": str(args.get("glob", "")),
		"recursive": args.get("recursive", true),
		"addons": args.get("include_addons", false),
		"max": int(args.get("max_results", 500)),
	}
	var out: Array = []
	var truncated := _walk(dir, opts, out)
	return ok({"files": out, "count": out.size(), "truncated": truncated})


func _walk(dir: String, opts: Dictionary, out: Array) -> bool:
	var da := DirAccess.open(dir)
	if da == null:
		return false
	da.include_hidden = true
	for f in da.get_files():
		var path := dir + f
		var ext := f.get_extension().to_lower()
		if ext in PROTECTED_EXTENSIONS and not ext in opts.exts:
			continue
		if not opts.exts.is_empty() and not ext in opts.exts:
			continue
		if opts.glob != "" and not path.matchn(opts.glob) and not f.matchn(opts.glob):
			continue
		if out.size() >= opts.max:
			return true
		out.append(path)
	if not opts.recursive:
		return false
	for sub in da.get_directories():
		if sub.begins_with("."):
			continue  # .git, .godot, .vscode, ...
		var sub_path := dir + sub + "/"
		if sub_path == "res://addons/" and not opts.addons:
			continue
		if FileAccess.file_exists(sub_path + ".gdignore"):
			continue
		if _walk(sub_path, opts, out):
			return true
	return false


# ---------------------------------------------------------------- reading

## "" if `path` can be treated as text, otherwise the reason it cannot.
static func _text_check(path: String) -> String:
	var ext := path.get_extension().to_lower()
	if ext in BINARY_EXTENSIONS:
		return "%s is a binary .%s file. For images use capture_viewport; for scenes use get_open_scene." % [path, ext]
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var probe := f.get_buffer(mini(f.get_length(), NUL_PROBE_BYTES))
	if probe.find(0) != -1:
		return "%s looks like a binary file, so it cannot be read as text." % path
	return ""


func _read_file(args: Dictionary) -> Dictionary:
	var path: String = args.path
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not FileAccess.file_exists(path):
		return fail("File not found: " + path)
	var why := _text_check(path)
	if why != "":
		return fail(why)
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return fail("Cannot open %s: %s" % [path, error_string(FileAccess.get_open_error())])
	var size := f.get_length()
	var text := f.get_buffer(mini(size, MAX_READ_BYTES)).get_string_from_utf8()
	var result := {"path": path, "size_bytes": size}
	if size > MAX_READ_BYTES:
		result["note"] = "File is larger than %d KB; only the beginning is shown." % (MAX_READ_BYTES / 1024)
	if args.has("start_line") or args.has("end_line"):
		var lines := text.split("\n")
		var start := clampi(int(args.get("start_line", 1)), 1, maxi(lines.size(), 1))
		var end := clampi(int(args.get("end_line", lines.size())), start, lines.size())
		var numbered := PackedStringArray()
		for i in range(start - 1, end):
			numbered.append("%d: %s" % [i + 1, lines[i]])
		result["lines"] = "%d-%d of %d" % [start, end, lines.size()]
		result["content"] = "\n".join(numbered)
	else:
		result["content"] = text
	return ok(result)


# ---------------------------------------------------------------- writing

## "" if a text file may be written at `path`, otherwise the reason not.
static func _writable(path: String) -> String:
	var err := check_path(path, true)
	if err != "":
		return err
	var rel := path.substr(6)
	if rel == ".git" or rel.begins_with(".git/"):
		return "Writing inside .git is not allowed"
	var ext := path.get_extension().to_lower()
	if ext in BINARY_EXTENSIONS:
		return "Cannot write binary .%s files as text" % ext
	if ext in PROTECTED_EXTENSIONS:
		return ".%s files are generated by Godot; edit the source asset or its import settings instead" % ext
	if path.ends_with("/"):
		return "Path is a folder, not a file"
	return ""


func _write_file(args: Dictionary) -> Dictionary:
	var path: String = args.path
	var err := _writable(path)
	if err != "":
		return fail(err)
	if FileAccess.file_exists(path):
		var why := _text_check(path)
		if why != "":
			return fail(why)
	var content := str(args.content)
	var existed := FileAccess.file_exists(path)
	var werr := write_text_undoable(path, content, "Write " + path.get_file())
	if werr != OK:
		return fail("Writing %s failed: %s" % [path, error_string(werr)])
	return ok(_write_result(path, content, not existed))


func _edit_file(args: Dictionary) -> Dictionary:
	var path: String = args.path
	var err := _writable(path)
	if err != "":
		return fail(err)
	var exists := FileAccess.file_exists(path)
	if exists:
		var why := _text_check(path)
		if why != "":
			return fail(why)
	var text := read_text(path) if exists else ""
	var updated := text
	var action := ""
	if args.has("append") and str(args.append) != "":
		var add := str(args.append)
		if updated != "" and not updated.ends_with("\n"):
			updated += "\n"
		updated += add if add.ends_with("\n") else add + "\n"
		action = "append"
	elif args.has("old_text"):
		if not exists:
			return fail("File not found: %s (use append or write_file to create it)" % path)
		var old := str(args.old_text)
		if old == "":
			return fail("old_text is empty; pass the exact text to replace, or use append")
		var count := text.count(old)
		if count == 0:
			return fail("old_text was not found in %s. Read the file and copy the text exactly, including spaces and tabs." % path)
		if count > 1 and not args.get("replace_all", false):
			return fail("old_text appears %d times in %s; include more surrounding text to make it unique, or set replace_all." % [count, path])
		var replacement := str(args.get("new_text", ""))
		updated = text.replace(old, replacement) if args.get("replace_all", false) else text.substr(0, text.find(old)) + replacement + text.substr(text.find(old) + old.length())
		action = "replace (%d)" % (count if args.get("replace_all", false) else 1)
	else:
		return fail("Pass old_text + new_text to replace, or append to add text at the end.")
	if updated == text:
		return ok({"path": path, "changed": false, "note": "The file already had this content."})
	var werr := write_text_undoable(path, updated, "Edit " + path.get_file())
	if werr != OK:
		return fail("Writing %s failed: %s" % [path, error_string(werr)])
	var result := _write_result(path, updated, not exists)
	result["edit"] = action
	return ok(result)


func _refresh_filesystem(args: Dictionary) -> Dictionary:
	var efs := EditorInterface.get_resource_filesystem()
	var tree := plugin.get_tree()
	var paths: Array = []
	for p in args.get("paths", []):
		var err := check_path(str(p))
		if err != "":
			return fail(err)
		paths.append(str(p))
	var deadline := Time.get_ticks_msec() + 120000
	while efs.is_scanning() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	# A full rescan imports everything new at once. Twice the editor crashed inside Godot's
	# importer right after a large batch of assets (dozens of models, large textures) was
	# copied in and rescanned in one go. With paths, only those files are registered and
	# imported, IMPORT_BATCH at a time, with the editor running normally in between.
	var pending := _needs_import(paths) if not paths.is_empty() else _unimported_assets("res://", LARGE_IMPORT + 1)
	# Hundreds of new assets at once (a whole asset pack copied in): Godot's import of that
	# many files inside a running editor stalled for 50 minutes once, blocking the editor and
	# the agent; the same files imported fine while the editor started. So the user is
	# offered an editor restart instead of starting that import here.
	if pending.size() > LARGE_IMPORT:
		var how_many := str(pending.size()) if not paths.is_empty() else "More than %d" % LARGE_IMPORT
		var dock: Variant = plugin.get("dock")
		if dock != null and dock.has_method("offer_import_restart"):
			dock.offer_import_restart.call_deferred(how_many)
		return ok({"scanned": false, "not_imported": how_many, "files_listed": paths.size(),
			"note": "%s new or changed assets are too many to import safely while the editor runs. The user has been offered a 'Restart editor' button in the chat; Godot imports them while it starts, and the chat continues afterwards. Tell the user this, and only continue with work that does not need these assets." % how_many})
	var dirs_known := true
	for p in pending:
		if efs.get_filesystem_path(p.get_base_dir()) == null:
			dirs_known = false  # a folder the editor has not seen yet: only a scan finds it
	if paths.is_empty() or not dirs_known:
		efs.scan()
		await tree.process_frame
		while efs.is_scanning() and Time.get_ticks_msec() < deadline:
			await tree.process_frame
		pending = _needs_import(paths)
	else:
		for p in paths:
			if FileAccess.file_exists(p) and not needs_import(p):
				efs.update_file(p)  # scripts, scenes, resources: just let the editor know
	for i in range(0, pending.size(), IMPORT_BATCH):
		if Time.get_ticks_msec() >= deadline:
			break
		await import_assets(Array(pending.slice(i, i + IMPORT_BATCH)))
	var report: Array = []
	for p in paths:
		var entry := {"path": p, "exists": FileAccess.file_exists(p)}
		if entry.exists:
			entry["loadable"] = ResourceLoader.exists(p)
			if needs_import(p):
				entry["imported"] = FileAccess.file_exists(p + ".import")
				# The type comes from the .import file: loading the resource just to name its
				# type would upload every texture to the GPU again.
				entry["type"] = imported_type(p)
		report.append(entry)
	return ok({"scanned": true, "files": report})


## Assets imported per step by refresh_filesystem.
const IMPORT_BATCH := 8
## More new assets than this are left for an editor restart (see _refresh_filesystem).
const LARGE_IMPORT := 60


## Asset files under `dir` that have no .import file yet (stops after `limit`). Used when no
## paths are given, to tell a small rescan from one that would import hundreds of files.
static func _unimported_assets(dir: String, limit: int) -> PackedStringArray:
	var out := PackedStringArray()
	var stack: Array[String] = [dir]
	while not stack.is_empty() and out.size() < limit:
		var d: String = stack.pop_back()
		if FileAccess.file_exists(d.path_join(".gdignore")):
			continue
		for sub in DirAccess.get_directories_at(d):
			if not sub.begins_with("."):
				stack.append(d.path_join(sub))
		for f in DirAccess.get_files_at(d):
			if needs_import(f) and not FileAccess.file_exists(d.path_join(f) + ".import"):
				out.append(d.path_join(f))
				if out.size() >= limit:
					break
	return out


## The given assets that are new (no .import yet) or changed since they were last imported.
static func _needs_import(paths: Array) -> PackedStringArray:
	var out := PackedStringArray()
	for p in paths:
		if not FileAccess.file_exists(p) or not needs_import(p):
			continue
		var imp := str(p) + ".import"
		if not FileAccess.file_exists(imp) or FileAccess.get_modified_time(p) > FileAccess.get_modified_time(imp):
			out.append(p)
	return out


## The resource type an imported asset loads as (from its .import file), or "".
static func imported_type(path: String) -> String:
	var cfg := ConfigFile.new()
	if cfg.load(path + ".import") != OK:
		return ""
	return str(cfg.get_value("remap", "type", ""))


func _write_result(path: String, content: String, created: bool) -> Dictionary:
	var result := {"path": path, "created": created, "bytes": content.to_utf8_buffer().size()}
	if last_write_warning != "":
		result["warning"] = last_write_warning
	if path.get_extension() == "gd":
		result["hint"] = "Call validate_script to check it for errors."
	elif needs_import(path):
		result["hint"] = "Asset import started. Call refresh_filesystem with this path to confirm it loads before using it."
	return result


func group_title() -> String:
	return "Text files"


func is_core() -> bool:
	return true
