@tool
extends "tool_group.gd"
## The official Godot Asset Library (godotengine.org/asset-library): searching, reading asset
## details and installing add-ons into res://addons/. Uses the library's public JSON API.
## Needs the "Web access" setting. Installing downloads third-party code, so it always asks.

const Settings = preload("../settings.gd")
const HttpBase = preload("../agent/providers/provider_base.gd")
const WebTools = preload("web_tools.gd")

const API := "https://godotengine.org/asset-library/api"
const ASSET_PAGE := "https://godotengine.org/asset-library/asset/"
const MAX_JSON_BYTES := 4 * 1024 * 1024
const MAX_ZIP_BYTES := 200 * 1024 * 1024
const MAX_FILES := 5000
const MAX_REDIRECTS := 6
const SNIPPET := 300

## Category ids used by the API's "category" filter.
const CATEGORIES := {
	"2d_tools": 1, "3d_tools": 2, "shaders": 3, "materials": 4, "tools": 5, "scripts": 6,
	"misc": 7, "templates": 8, "projects": 9, "demos": 10,
}
const SORTS := ["updated", "rating", "name", "cost"]


func get_tools() -> Array:
	return [
		_tool("search_asset_library", ToolBase.KIND_READ,
			"Search the official Godot Asset Library for add-ons. Returns id, title, author, version, category, license, url (and a description snippet when the API provides one). Use get_asset_info for details and install_asset to install.",
			{
				"query": s_str("Search text, e.g. \"dialogue\" or \"terrain\" (may be empty to browse)."),
				"category": s_enum("Optional category filter.", CATEGORIES.keys()),
				"godot_version": s_str("Godot version the asset must support, e.g. \"4.3\" (default: this editor's major.minor; \"any\" for no filter)."),
				"sort": s_enum("Sort order (default updated).", SORTS),
				"page": s_int("Result page, starting at 0 (default 0)."),
			},
			[], _search),
		_tool("get_asset_info", ToolBase.KIND_READ,
			"Get an Asset Library asset's details: description, version, license, Godot version, download_url and browse_url (its repository).",
			{"id": s_int("Asset id from search_asset_library.")},
			["id"], _get_info),
		dangerous(_tool("install_asset", ToolBase.KIND_WRITE,
			"Download an Asset Library add-on and install its addons/<name>/ folder into res://addons/ (only addons/** is extracted). Fails if files exist unless overwrite=true. Undoable with editor undo. Pass enable=true to turn on the editor plugin it contains.",
			{
				"id": s_int("Asset id from search_asset_library."),
				"overwrite": s_bool("Replace files that already exist (default false)."),
				"enable": s_bool("Enable the add-on's editor plugin (plugin.cfg) after installing (default false)."),
			},
			["id"], _install)),
	]


# ---------------------------------------------------------------- HTTP

static func _web_off() -> bool:
	return not bool(Settings.get_value("web_access"))


static func _is_local_host(host: String) -> bool:
	var h := host.to_lower()
	return h in ["localhost", "127.0.0.1", "::1", "0.0.0.0"] or h.begins_with("192.168.") or h.begins_with("10.") \
		or h.begins_with("127.") or h.ends_with(".local")


## GET following redirects. Returns { ok, status, body: PackedByteArray, url, error }.
func _http_get(url: String, max_bytes: int, accept: String) -> Dictionary:
	var tree := plugin.get_tree()
	for hop in MAX_REDIRECTS + 1:
		var u := HttpBase.parse_url(url)
		if u.is_empty():
			return {"ok": false, "error": "Not an http(s) URL: " + url}
		if _is_local_host(str(u.host)):
			return {"ok": false, "error": "Local network addresses are not fetched."}
		var buf := PackedByteArray()
		var too_big := [false]
		var on_chunk := func(chunk: PackedByteArray) -> void:
			if buf.size() + chunk.size() > max_bytes:
				too_big[0] = true
			else:
				buf.append_array(chunk)
		var headers := PackedStringArray(["User-Agent: GodotPilot (Godot editor plugin)", "Accept: " + accept])
		var http := HttpBase.new()
		var r: Dictionary = await http.http_stream(tree, HTTPClient.METHOD_GET, url, headers, "", on_chunk)
		var status := int(r.status)
		if status in [301, 302, 303, 307, 308] and r.headers.has("location"):
			url = WebTools._resolve(url, str(r.headers.location))
			continue
		if too_big[0]:
			return {"ok": false, "error": "The download is larger than %d MB." % (max_bytes / 1024 / 1024)}
		if not r.ok:
			return {"ok": false, "status": status, "error": str(r.error) if str(r.error) != "" else "HTTP %d" % status}
		return {"ok": true, "status": status, "body": buf, "url": url, "error": ""}
	return {"ok": false, "error": "Too many redirects."}


func _get_json(url: String) -> Dictionary:
	var r: Dictionary = await _http_get(url, MAX_JSON_BYTES, "application/json")
	if not r.ok:
		return {"ok": false, "error": "Could not reach the Asset Library: " + str(r.error)}
	var data: Variant = JSON.parse_string((r.body as PackedByteArray).get_string_from_utf8())
	if typeof(data) != TYPE_DICTIONARY:
		return {"ok": false, "error": "The Asset Library returned an unexpected response."}
	return {"ok": true, "data": data}


static func _default_version() -> String:
	var v := Engine.get_version_info()
	return "%d.%d" % [v.major, v.minor]


# ---------------------------------------------------------------- search / info

func _search(args: Dictionary) -> Dictionary:
	if _web_off():
		return fail("Web access is turned off in GodotPilot settings.")
	var query := str(args.get("query", "")).strip_edges()
	var params := PackedStringArray(["type=addon", "max_results=20"])
	if query != "":
		params.append("filter=" + query.uri_encode())
	var version := str(args.get("godot_version", _default_version())).strip_edges()
	if version != "" and version != "any":
		if not RegEx.create_from_string("^\\d+\\.\\d+$").search(version):
			return fail("godot_version must look like \"4.3\" (or \"any\").")
		params.append("godot_version=" + version)
	var category := str(args.get("category", ""))
	if category != "":
		if not CATEGORIES.has(category):
			return fail("Unknown category '%s'. Use one of: %s" % [category, ", ".join(PackedStringArray(CATEGORIES.keys()))])
		params.append("category=%d" % CATEGORIES[category])
	var sort := str(args.get("sort", "updated"))
	if not sort in SORTS:
		return fail("sort must be one of: " + ", ".join(PackedStringArray(SORTS)))
	params.append("sort=" + sort)
	var page := int(args.get("page", 0))
	if page < 0:
		return fail("page must be 0 or more.")
	params.append("page=%d" % page)
	var r: Dictionary = await _get_json(API + "/asset?" + "&".join(params))
	if not r.ok:
		return fail(r.error)
	var data: Dictionary = r.data
	var items: Array = []
	for a in data.get("result", []):
		if typeof(a) != TYPE_DICTIONARY:
			continue
		items.append(_summary(a))
	return ok({
		"assets": items,
		"page": int(data.get("page", page)),
		"pages": int(data.get("pages", 0)),
		"total": int(data.get("total_items", items.size())),
		"godot_version": version,
	})


static func _summary(a: Dictionary) -> Dictionary:
	var id := str(a.get("asset_id", ""))
	var out := {
		"id": int(id) if id.is_valid_int() else id,
		"title": str(a.get("title", "")),
		"author": str(a.get("author", "")),
		"version": str(a.get("version_string", a.get("version", ""))),
		"category": str(a.get("category", "")),
		"license": str(a.get("cost", "")),
		"godot_version": str(a.get("godot_version", "")),
		"url": ASSET_PAGE + id,
	}
	var desc := str(a.get("description", "")).strip_edges()
	if desc != "":
		out["description"] = desc.left(SNIPPET) + ("..." if desc.length() > SNIPPET else "")
	return out


func _get_info(args: Dictionary) -> Dictionary:
	if _web_off():
		return fail("Web access is turned off in GodotPilot settings.")
	var id := int(args.id)
	if id <= 0:
		return fail("Pass a positive asset id from search_asset_library.")
	var r: Dictionary = await _get_json(API + "/asset/%d" % id)
	if not r.ok:
		return fail(r.error)
	var a: Dictionary = r.data
	if not a.has("title"):
		return fail("No asset with id %d." % id)
	var info := _summary(a)
	info["id"] = id
	info["url"] = ASSET_PAGE + str(id)
	info["description"] = str(a.get("description", "")).strip_edges().left(4000)
	info["type"] = str(a.get("type", ""))
	info["download_url"] = str(a.get("download_url", ""))
	info["browse_url"] = str(a.get("browse_url", ""))
	info["issues_url"] = str(a.get("issues_url", ""))
	info["support_level"] = str(a.get("support_level", ""))
	info["updated"] = str(a.get("modify_date", ""))
	return ok(info)


# ---------------------------------------------------------------- install

func _install(args: Dictionary) -> Dictionary:
	if _web_off():
		return fail("Web access is turned off in GodotPilot settings.")
	var id := int(args.id)
	if id <= 0:
		return fail("Pass a positive asset id from search_asset_library.")
	var info: Dictionary = await _get_info({"id": id})
	if not info.ok:
		return info
	var asset: Dictionary = info.result
	var url := str(asset.download_url)
	if url == "":
		return fail("The asset has no download URL. Get it from " + str(asset.browse_url))
	var dl: Dictionary = await _http_get(url, MAX_ZIP_BYTES, "application/zip,application/octet-stream,*/*")
	if not dl.ok:
		return fail("Download failed: " + str(dl.error))
	var dir := OS.get_cache_dir().path_join("godot_pilot")
	DirAccess.make_dir_recursive_absolute(dir)
	var zip_path := dir.path_join("asset_%d_%d.zip" % [id, Time.get_ticks_usec()])
	var f := FileAccess.open(zip_path, FileAccess.WRITE)
	if f == null:
		return fail("Could not save the download: " + error_string(FileAccess.get_open_error()))
	f.store_buffer(dl.body)
	f.close()
	var r: Dictionary = await install_zip(zip_path, bool(args.get("overwrite", false)), bool(args.get("enable", false)), str(asset.title))
	DirAccess.remove_absolute(zip_path)
	if r.ok:
		r.result["asset"] = {"id": id, "title": asset.title, "version": asset.version, "license": asset.license}
		r.result["note"] = "Review the add-on's license (%s) and code. editor_undo (global) removes the installed files." % asset.license
	return r


## Lists what extracting `zip_path` would write: the addons/ folder inside the archive, wherever
## it sits (archives from GitHub wrap everything in a "<repo>-<branch>/" folder).
## Returns { ok, error, files: { zip_entry: res_path }, addons: [names] }.
static func plan_extraction(zip_path: String) -> Dictionary:
	var zip := ZIPReader.new()
	var err := zip.open(zip_path)
	if err != OK:
		return {"ok": false, "error": "Not a valid zip archive (%s)." % error_string(err)}
	var entries := zip.get_files()
	zip.close()
	# The shallowest ".../addons/" folder decides which part of the archive is the add-on.
	var prefix := ""
	var best := 1 << 30
	for e: String in entries:
		var parts := e.split("/")
		for i in parts.size() - 1:
			if parts[i] == "addons" and i < best:
				best = i
				prefix = "/".join(parts.slice(0, i))
				if prefix != "":
					prefix += "/"
				break
	if best == 1 << 30:
		return {"ok": false, "error": "The archive has no addons/ folder; it is probably a project or template. Download it manually instead."}
	var files := {}
	var addons := {}
	for e: String in entries:
		if not e.begins_with(prefix + "addons/") or e.ends_with("/"):
			continue
		var rel := e.substr(prefix.length())
		if rel.contains("\\") or rel.contains(":") or rel.begins_with("/"):
			return {"ok": false, "error": "Unsafe path in archive: " + e}
		for part in rel.split("/"):
			if part == ".." or part == ".":
				return {"ok": false, "error": "Unsafe path in archive: " + e}
		var parts := rel.split("/")
		if parts.size() < 3:
			continue  # a loose file directly in addons/
		var dest := "res://" + rel
		if dest.begins_with(PLUGIN_DIR) or parts[1] == "godot_pilot":
			return {"ok": false, "error": "The archive contains addons/godot_pilot; GodotPilot does not overwrite itself."}
		var why := check_path(dest, true)
		if why != "":
			return {"ok": false, "error": why + ": " + e}
		files[e] = dest
		addons[parts[1]] = true
	if files.is_empty():
		return {"ok": false, "error": "The archive's addons/ folder is empty."}
	if files.size() > MAX_FILES:
		return {"ok": false, "error": "The add-on has more than %d files." % MAX_FILES}
	return {"ok": true, "error": "", "files": files, "addons": addons.keys()}


## Extracts the addons/** part of a local zip into res://addons/ as one undoable action.
func install_zip(zip_path: String, overwrite: bool, enable: bool, label: String = "") -> Dictionary:
	var plan := plan_extraction(zip_path)
	if not plan.ok:
		return fail(plan.error)
	var files: Dictionary = plan.files
	var existing: Array = []
	for dest: String in files.values():
		if FileAccess.file_exists(dest):
			existing.append(dest)
	if not existing.is_empty() and not overwrite:
		return fail("%d file(s) already exist, e.g. %s. Pass overwrite=true to replace them." % [existing.size(), existing[0]], {"existing": existing.slice(0, 20)})
	var zip := ZIPReader.new()
	if zip.open(zip_path) != OK:
		return fail("Could not open the archive.")
	var before := snapshot(files.values())
	var written: Array = []
	for entry: String in files:
		var dest: String = files[entry]
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dest.get_base_dir()))
		var out := FileAccess.open(dest, FileAccess.WRITE)
		if out == null:
			zip.close()
			_restore_files(before)
			return fail("Could not write %s: %s. Nothing was installed." % [dest, error_string(FileAccess.get_open_error())])
		out.store_buffer(zip.read_file(entry))
		out.close()
		written.append(dest)
	zip.close()
	record_files("Install " + (label if label != "" else "asset"), before)
	for dest: String in written:
		if ResourceLoader.has_cached(dest):
			ResourceLoader.load(dest, "", ResourceLoader.CACHE_MODE_REPLACE)
	# A scan already running may have passed the new folders: wait for it, then scan again.
	var efs := EditorInterface.get_resource_filesystem()
	var deadline := Time.get_ticks_msec() + 15000
	while efs != null and efs.is_scanning() and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().process_frame
	if efs != null:
		efs.scan()
	var result := {
		"addons": plan.addons,
		"files_written": written.size(),
		"files": written.slice(0, 50),
		"replaced": existing.size(),
	}
	var plugins: Array = []
	for name: String in plan.addons:
		if FileAccess.file_exists("res://addons/%s/plugin.cfg" % name):
			plugins.append(name)
	result["plugins"] = plugins
	if enable and not plugins.is_empty():
		var enabled: Array = []
		for name: String in plugins:
			if EditorInterface.is_plugin_enabled(name):
				continue
			var ur := undo_redo()
			ur.create_action("GodotPilot: Enable plugin " + name)
			ur.add_do_method(EditorInterface, "set_plugin_enabled", name, true)
			ur.add_undo_method(EditorInterface, "set_plugin_enabled", name, false)
			ur.commit_action()
			if EditorInterface.is_plugin_enabled(name):
				enabled.append(name)
		result["enabled"] = enabled
	elif not plugins.is_empty():
		result["hint"] = "Enable it with set_plugin_enabled name=%s (or install with enable=true)." % plugins[0]
	return ok(result)


func group_title() -> String:
	return "Asset Library"


func is_relevant(_project_classes: Dictionary) -> bool:
	return false
