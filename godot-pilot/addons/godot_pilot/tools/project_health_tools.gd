@tool
extends "tool_group.gd"
## Project-wide checks: broken references, scripts that do not compile, missing main scene or
## autoloads, assets nobody uses, and size statistics. Everything here only reads the project.
## The file walker below is shared by the import, export and C# groups.

const MAX_FILES := 20000
const MAX_REPORT := 100
const MAX_SCRIPTS := 300
const MAX_TEXT_BYTES := 4 * 1024 * 1024

## Files whose text can reference other files.
const REFERRER_EXTENSIONS := ["tscn", "tres", "gd", "gdshader", "gdshaderinc", "cfg", "godot", "cs", "json", "gltf", "gdextension"]
## Asset kinds find_unused_assets looks at.
const ASSET_KINDS := {
	"image": ["png", "jpg", "jpeg", "webp", "svg", "bmp", "tga", "exr", "hdr", "ktx", "dds"],
	"audio": ["wav", "ogg", "mp3"],
	"font": ["ttf", "otf", "woff", "woff2", "fnt", "font"],
	"model": ["glb", "gltf", "fbx", "obj", "dae", "blend"],
	"scene": ["tscn", "scn"],
	"resource": ["tres", "res"],
}


func get_tools() -> Array:
	return [
		_tool("check_project_health", ToolBase.KIND_READ,
			"Scan the project for problems: broken res:// paths and unknown uid:// ids in scenes and resources (missing paths written in scripts are listed separately), scripts that fail to compile, a missing main scene, autoloads pointing at missing files, and assets without .import files. Returns problems grouped by category (addons are skipped unless include_addons).",
			{
				"include_addons": s_bool("Also check res://addons (default false)."),
				"check_scripts": s_bool("Compile every GDScript to find errors (default true, up to 300 scripts)."),
			},
			[], _check_project_health),
		_tool("find_unused_assets", ToolBase.KIND_READ,
			"List assets (images, audio, fonts, models, scenes, resources) that no scene, resource, script or project.godot references by path or uid. Addons are excluded. Files loaded through paths built at runtime cannot be detected, so review before deleting.",
			{"kinds": s_arr("Only these kinds: image, audio, font, model, scene, resource (default all).")},
			[], _find_unused_assets),
		_tool("get_project_stats", ToolBase.KIND_READ,
			"Project statistics: file counts by type, total GDScript lines, number of scenes and nodes, and the largest files.",
			{"include_addons": s_bool("Count res://addons too (default false).")},
			[], _get_project_stats),
	]


func group_title() -> String:
	return "Project health"


## Occasional checks: not listed by default, reachable through find_tools.
func is_relevant(_project_classes: Dictionary) -> bool:
	return false


# ---------------------------------------------------------------- shared file walking

## Every file under `dir`, skipping .godot, hidden folders and folders containing .gdignore.
## res://addons is skipped unless include_addons.
static func walk_files(dir: String = "res://", include_addons: bool = false, limit: int = MAX_FILES) -> PackedStringArray:
	var out := PackedStringArray()
	var stack: Array[String] = [dir]
	while not stack.is_empty() and out.size() < limit:
		var d: String = stack.pop_back()
		var da := DirAccess.open(d)
		if da == null or da.file_exists(".gdignore"):
			continue
		for f in da.get_files():
			if out.size() >= limit:
				break
			out.append(d.path_join(f))
		for sub in da.get_directories():
			if sub.begins_with("."):
				continue
			var full := d.path_join(sub)
			if full == "res://addons" and not include_addons:
				continue
			stack.append(full)
	return out


## True when some file under `dir` (addons excluded) satisfies `pred`. Stops at the first match
## or after `budget` files, so it is cheap enough for is_relevant().
static func any_file(pred: Callable, dir: String = "res://", budget: int = 3000) -> bool:
	var stack: Array[String] = [dir]
	var seen := 0
	while not stack.is_empty() and seen < budget:
		var d: String = stack.pop_back()
		var da := DirAccess.open(d)
		if da == null or da.file_exists(".gdignore"):
			continue
		for f in da.get_files():
			seen += 1
			if pred.call(d.path_join(f)):
				return true
		for sub in da.get_directories():
			var full := d.path_join(sub)
			if not sub.begins_with(".") and full != "res://addons":
				stack.append(full)
	return false


## Resolves a uid:// string to its path, or "" if the id is unknown.
static func uid_path(uid: String) -> String:
	var id := ResourceUID.text_to_id(uid)
	if id == ResourceUID.INVALID_ID or not ResourceUID.has_id(id):
		return ""
	return ResourceUID.get_id_path(id)


static func _read_limited(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_length() > MAX_TEXT_BYTES:
		return ""
	return f.get_as_text()


## Text with GDScript/C# comment lines removed, so paths mentioned in docs are not counted.
static func _strip_comment_lines(text: String, ext: String) -> String:
	if not ext in ["gd", "cs", "gdshader", "gdshaderinc"]:
		return text
	var marker := "#" if ext == "gd" else "//"
	var lines := text.split("\n")
	for i in lines.size():
		if lines[i].strip_edges().begins_with(marker):
			lines[i] = ""
	return "\n".join(lines)


static var _path_re: RegEx
static var _uid_re: RegEx
static var _rel_re: RegEx


static func _regexes() -> void:
	if _path_re != null:
		return
	_path_re = RegEx.create_from_string("res://[^\"'\\s\\)\\]\\}<>,;]*")
	_uid_re = RegEx.create_from_string("uid://[0-9a-z]+")
	# Quoted relative file names such as preload("enemy.tscn") or a glTF "uri": "tex.png".
	_rel_re = RegEx.create_from_string("\"([^\"\\n:/\\\\][^\"\\n:\\\\]*\\.[A-Za-z0-9]{2,5})\"")


## Paths (res://, plus relative names resolved against the file's folder) and uid:// ids
## mentioned in a text file. Returns {paths: Array, uids: Array}.
static func extract_references(file: String, text: String) -> Dictionary:
	_regexes()
	var ext := file.get_extension().to_lower()
	var body := _strip_comment_lines(text, ext)
	var paths: Array = []
	for m in _path_re.search_all(body):
		var p := m.get_string().split("::")[0]
		if p == "res://" or p.contains("%") or p.contains("{") or p.contains("*") or p.contains("$"):
			continue
		paths.append(p)
	if ext in ["gd", "gltf"]:
		var base := file.get_base_dir()
		for m in _rel_re.search_all(body):
			var rel := m.get_string(1)
			if rel.get_extension().to_lower() in REFERRER_EXTENSIONS or needs_import(rel) or rel.get_extension() in ["scn", "res"]:
				paths.append((base if base.ends_with("/") else base + "/") + rel)
	var uids: Array = []
	for m in _uid_re.search_all(body):
		uids.append(m.get_string())
	return {"paths": paths, "uids": uids}


static func _path_exists(p: String) -> bool:
	var clean := p.simplify_path() if not p.ends_with("/") else p
	return FileAccess.file_exists(clean) or DirAccess.dir_exists_absolute(clean) or ResourceLoader.exists(clean)


# ---------------------------------------------------------------- check_project_health

func _check_project_health(args: Dictionary) -> Dictionary:
	var include_addons: bool = args.get("include_addons", false)
	var files := walk_files("res://", include_addons)
	var broken: Array = []
	# Paths written in script strings are reported apart: they may be created at runtime, and
	# there can be many of them, so they must not crowd out real broken scene references.
	var script_paths: Array = []
	var unknown_uids: Array = []
	var missing_import: Array = []
	var scripts: Array = []
	for f in files:
		var ext := f.get_extension().to_lower()
		if ext == "gd":
			scripts.append(f)
		if needs_import(f) and not FileAccess.file_exists(f + ".import"):
			_add_capped(missing_import, f)
		if not ext in ["tscn", "tres", "gd"]:
			continue
		var refs := extract_references(f, _read_limited(f))
		var reported := {}
		for p: String in refs.paths:
			if p.ends_with("/") or reported.has(p) or _path_exists(p):
				continue
			reported[p] = true
			_add_capped(script_paths if ext == "gd" else broken, {"file": f, "path": p})
		for u: String in refs.uids:
			if not reported.has(u) and uid_path(u) == "":
				reported[u] = true
				_add_capped(unknown_uids, {"file": f, "uid": u})

	var result := {
		"broken_references": broken,
		"missing_paths_in_scripts": script_paths,
		"unknown_uids": unknown_uids,
		"assets_without_import": missing_import,
		"main_scene": _main_scene_problem(),
		"missing_autoloads": _missing_autoloads(),
	}
	if args.get("check_scripts", true):
		var failing: Array = []
		var checked := 0
		for s: String in scripts:
			if checked >= MAX_SCRIPTS:
				result["scripts_not_checked"] = scripts.size() - checked
				break
			checked += 1
			if not compiles(s):
				_add_capped(failing, s)
		result["scripts_with_errors"] = failing
		result["scripts_checked"] = checked
	var total := 0
	for k in ["broken_references", "unknown_uids", "assets_without_import", "missing_autoloads", "scripts_with_errors"]:
		total += (result.get(k, []) as Array).size()
	if str(result.main_scene) != "":
		total += 1
	result["problem_count"] = total
	if not (result.get("scripts_with_errors", []) as Array).is_empty():
		result["hint"] = "Call validate_script on a failing script to see its error messages."
	if not script_paths.is_empty():
		result["script_paths_note"] = "missing_paths_in_scripts are res:// strings in scripts with no file behind them; some may be created at runtime, so they are not counted as problems."
	if not unknown_uids.is_empty():
		result["uid_note"] = "Scenes with an unknown uid still load when their res:// path is valid; re-saving the scene fixes the uid."
	return ok(result)


static func _add_capped(list: Array, item: Variant) -> void:
	if list.size() < MAX_REPORT:
		list.append(item)


## "" when the main scene is fine, otherwise what is wrong with it.
static func _main_scene_problem() -> String:
	var main := str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if main == "":
		return "No main scene is set (Project Settings > Application > Run > Main Scene)."
	var path := uid_path(main) if main.begins_with("uid://") else main
	if path == "" or not FileAccess.file_exists(path):
		return "The main scene %s does not exist." % main
	return ""


static func _missing_autoloads() -> Array:
	var out: Array = []
	for p in ProjectSettings.get_property_list():
		var key := str(p.name)
		if not key.begins_with("autoload/"):
			continue
		var target := str(ProjectSettings.get_setting(key, "")).trim_prefix("*")
		var path := uid_path(target) if target.begins_with("uid://") else target
		if path == "" or not FileAccess.file_exists(path):
			out.append({"name": key.substr(9), "path": target})
	return out


static var _class_name_re: RegEx
static var _tool_re: RegEx
static var _load_rel_re: RegEx


## Compiles a copy of the script (not the loaded one, so running @tool scripts are untouched).
## class_name and @tool are removed from the copy and relative paths made absolute.
static func compiles(path: String) -> bool:
	if _class_name_re == null:
		_class_name_re = RegEx.create_from_string("(?m)^class_name\\s+[A-Za-z_][A-Za-z0-9_]*")
		_tool_re = RegEx.create_from_string("(?m)^@tool\\b")
		_load_rel_re = RegEx.create_from_string("\"([^\"\\n:/\\\\][^\"\\n:\\\\]*\\.(?:gd|tscn|scn|tres|res|gdshader|gdshaderinc|json|png|svg|jpg|jpeg|webp|wav|ogg|mp3|ttf|otf|glb|gltf))\"")
	var src := FileAccess.get_file_as_string(path)
	src = _class_name_re.sub(src, "", true)
	src = _tool_re.sub(src, "", true)
	var base := path.get_base_dir()
	var prefix := base if base.ends_with("/") else base + "/"
	src = _load_rel_re.sub(src, "\"" + prefix + "$1\"", true)
	var copy := GDScript.new()
	copy.source_code = src
	return copy.reload() == OK


# ---------------------------------------------------------------- find_unused_assets

func _find_unused_assets(args: Dictionary) -> Dictionary:
	var kinds: Array = args.get("kinds", []) if typeof(args.get("kinds")) == TYPE_ARRAY else []
	for k in kinds:
		if not ASSET_KINDS.has(str(k)):
			return fail("Unknown kind '%s'. Use: %s" % [k, ", ".join(ASSET_KINDS.keys())])
	if kinds.is_empty():
		kinds = ASSET_KINDS.keys()
	var ext_kind := {}
	for k in kinds:
		for e in ASSET_KINDS[k]:
			ext_kind[e] = k
	var files := walk_files("res://", false)
	var referenced := {}
	# Referrers include addons (they may use project assets), and project.godot.
	var referrers := Array(files)
	referrers.append_array(Array(walk_files("res://addons", true)))
	referrers.append("res://project.godot")
	var header_uid := RegEx.create_from_string("^\\[[^\\n]*uid=\"(uid://[0-9a-z]+)\"")
	for f: String in referrers:
		var ext := f.get_extension().to_lower()
		if not ext in REFERRER_EXTENSIONS:
			continue
		var text := _read_limited(f)
		var own_uid := ""
		var hm := header_uid.search(text)
		if hm != null:
			own_uid = hm.get_string(1)
		var refs := extract_references(f, text)
		for p: String in refs.paths:
			var clean := p.simplify_path()
			if clean != f:
				referenced[clean] = true
		for u: String in refs.uids:
			if u != own_uid:
				var up := uid_path(u)
				if up != "":
					referenced[up] = true
	var unused: Array = []
	var total_size := 0
	for f: String in files:
		var ext := f.get_extension().to_lower()
		if not ext_kind.has(ext) or referenced.has(f) or f == "res://project.godot":
			continue
		var size := 0
		var fa := FileAccess.open(f, FileAccess.READ)
		if fa != null:
			size = fa.get_length()
		total_size += size
		if unused.size() < MAX_REPORT * 3:
			unused.append({"path": f, "kind": ext_kind[ext], "bytes": size})
	return ok({
		"unused": unused,
		"count": unused.size(),
		"total_bytes": total_size,
		"note": "Assets loaded by paths built at runtime (string concatenation, directory listing) look unused here. Check before deleting.",
	})


# ---------------------------------------------------------------- get_project_stats

func _get_project_stats(args: Dictionary) -> Dictionary:
	var files := walk_files("res://", bool(args.get("include_addons", false)))
	var by_ext := {}
	var gd_lines := 0
	var gd_files := 0
	var scenes := 0
	var nodes := 0
	var sizes: Array = []
	var total_bytes := 0
	for f in files:
		var ext := f.get_extension().to_lower()
		if ext == "import" or ext == "uid":
			continue
		by_ext[ext if ext != "" else "(none)"] = int(by_ext.get(ext if ext != "" else "(none)", 0)) + 1
		var fa := FileAccess.open(f, FileAccess.READ)
		var size := fa.get_length() if fa != null else 0
		total_bytes += size
		sizes.append([size, f])
		if ext == "gd" and fa != null:
			gd_files += 1
			gd_lines += fa.get_as_text().count("\n") + 1
		elif ext in ["tscn", "scn"]:
			scenes += 1
			if ext == "tscn" and fa != null:
				var text := fa.get_as_text()
				nodes += text.count("\n[node ") + (1 if text.begins_with("[node ") else 0)
	sizes.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var largest: Array = []
	for i in mini(10, sizes.size()):
		largest.append({"path": sizes[i][1], "bytes": sizes[i][0]})
	var keys := by_ext.keys()
	keys.sort_custom(func(a: String, b: String) -> bool: return by_ext[a] > by_ext[b])
	var counts := {}
	for k in keys:
		counts[k] = by_ext[k]
	return ok({
		"files": sizes.size(),
		"total_bytes": total_bytes,
		"by_extension": counts,
		"gdscript_files": gd_files,
		"gdscript_lines": gd_lines,
		"scenes": scenes,
		"nodes_in_text_scenes": nodes,
		"largest_files": largest,
	})
