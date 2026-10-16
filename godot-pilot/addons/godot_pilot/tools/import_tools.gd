@tool
extends "tool_group.gd"
## Import settings of assets (textures, audio, 3D scenes, fonts): reading and changing the
## [params] of their .import files, reimporting, and a one-step pixel-art setup. Changes are
## undoable: undo restores the .import files and reimports the assets.

const Health = preload("project_health_tools.gd")

const PIXEL_FILTER_SETTING := "rendering/textures/canvas_textures/default_texture_filter"
const PIXEL_SNAP_SETTING := "rendering/2d/snap/snap_2d_transforms_to_pixel"

## Short explanations of common options, keyed by "importer:option".
const HINTS := {
	"texture:compress/mode": "0 Lossless, 1 Lossy, 2 VRAM Compressed, 3 VRAM Uncompressed, 4 Basis Universal",
	"texture:mipmaps/generate": "true to generate mipmaps (3D / scaled-down textures)",
	"texture:process/fix_alpha_border": "bleed colors into transparent pixels to avoid dark outlines",
	"texture:process/size_limit": "max width/height in pixels, 0 = no limit",
	"texture:detect_3d/compress_to": "0 Disabled, 1 VRAM Compressed, 2 Basis Universal",
	"wav:edit/loop_mode": "0 Detect from WAV, 1 Disabled, 2 Forward, 3 Ping-Pong, 4 Backward",
	"wav:compress/mode": "0 PCM (uncompressed), 1 IMA ADPCM, 2 Quite OK Audio",
	"wav:force/mono": "true to mix down to mono",
	"oggvorbisstr:loop": "true to loop",
	"mp3:loop": "true to loop",
	"scene:nodes/root_type": "class of the root node, e.g. \"CharacterBody3D\" (\"\" = default Node3D)",
	"scene:nodes/root_name": "name of the root node",
	"scene:meshes/generate_lods": "true to generate LOD meshes",
	"scene:animation/import": "true to import animations",
}

var _relevant_cache := false
var _relevant_at := -100000


func get_tools() -> Array:
	return [
		_tool("get_import_settings", ToolBase.KIND_READ,
			"Read how an asset is imported: the importer, resource type and every import option from its .import file, with hints for common options.",
			{"path": s_str("res:// path of the asset, e.g. \"res://art/player.png\".")},
			["path"], _get_import_settings),
		_tool("set_import_settings", ToolBase.KIND_WRITE,
			"Change import options of one or more assets and reimport them, e.g. {\"compress/mode\": 0, \"mipmaps/generate\": false} for textures, {\"edit/loop_mode\": 2} for WAV, {\"loop\": true} for OGG/MP3, {\"nodes/root_type\": \"CharacterBody3D\"} for 3D scenes. Option names are those listed by get_import_settings. Undoable.",
			{
				"path": s_str("res:// path of the asset."),
				"paths": s_arr("Several assets with the same importer (instead of path)."),
				"params": s_obj("Options to change: {\"option\": value}."),
			},
			["params"], _set_import_settings),
		_tool("reimport_files", ToolBase.KIND_WRITE,
			"Force assets to be reimported with their current import settings.",
			{"paths": s_arr("res:// paths of the assets.")},
			["paths"], _reimport_files),
		_tool("setup_pixel_art", ToolBase.KIND_WRITE,
			"Configure the project for pixel art: default canvas texture filter Nearest, optional pixel snapping of 2D transforms, and texture imports without mipmaps or lossy compression (reimported). Reports what changed. Undoable.",
			{
				"reimport_textures": s_bool("Fix texture import settings and reimport (default true)."),
				"snap_2d_transforms": s_bool("Turn on rendering/2d/snap/snap_2d_transforms_to_pixel (default true)."),
			},
			[], _setup_pixel_art),
	]


func group_title() -> String:
	return "Import settings"


## Relevant when the project has imported assets outside addons. Cached briefly because the
## registry asks often.
func is_relevant(_project_classes: Dictionary) -> bool:
	if Time.get_ticks_msec() - _relevant_at > 10000:
		_relevant_at = Time.get_ticks_msec()
		_relevant_cache = Health.any_file(func(f: String) -> bool: return f.ends_with(".import"))
	return _relevant_cache


# ---------------------------------------------------------------- helpers

## Validates an asset path. Returns "" or an error message.
static func _check_asset(path: String) -> String:
	var err := check_path(path, true)
	if err != "":
		return err
	if not FileAccess.file_exists(path):
		return "File not found: " + path
	if not FileAccess.file_exists(path + ".import"):
		return "%s has no .import file (it is not an imported asset, or has not been imported yet)" % path
	return ""


static func _normalize(path: String) -> String:
	return path.trim_suffix(".import") if path.ends_with(".import") else path


## Writes .import files to match `state` (snapshot of .import paths) and reimports the assets.
## Undo/redo target.
func _apply_import_state(state: Dictionary) -> void:
	var sources := PackedStringArray()
	for p: String in state:
		var bytes: Variant = state[p]
		if bytes == null:
			continue
		var f := FileAccess.open(p, FileAccess.WRITE)
		if f != null:
			f.store_buffer(bytes)
			f.close()
		sources.append(p.trim_suffix(".import"))
	_reimport(sources)


static func _reimport(sources: PackedStringArray) -> void:
	var efs := EditorInterface.get_resource_filesystem()
	if efs != null and not sources.is_empty():
		efs.reimport_files(sources)


func _wait_for_scan() -> void:
	var efs := EditorInterface.get_resource_filesystem()
	var deadline := Time.get_ticks_msec() + 30000
	while efs != null and efs.is_scanning() and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().process_frame


func _record_import_action(action: String, before: Dictionary) -> void:
	var after := snapshot(before.keys())
	var ur := undo_redo()
	ur.create_action("GodotPilot: " + action)
	ur.add_do_method(self, "_apply_import_state", after)
	ur.add_undo_method(self, "_apply_import_state", before)
	ur.commit_action(false)


# ---------------------------------------------------------------- tools

func _get_import_settings(args: Dictionary) -> Dictionary:
	var path := _normalize(str(args.path))
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not FileAccess.file_exists(path + ".import"):
		return fail("%s has no .import file. Only imported assets (images, audio, fonts, 3D models) have import settings." % path)
	var cfg := ConfigFile.new()
	if cfg.load(path + ".import") != OK:
		return fail("Could not read %s.import" % path)
	var importer := str(cfg.get_value("remap", "importer", ""))
	var params := {}
	var hints := {}
	if cfg.has_section("params"):
		for key in cfg.get_section_keys("params"):
			params[key] = JsonConvert.to_json(cfg.get_value("params", key), 1)
			var h: String = HINTS.get(importer + ":" + key, "")
			if h != "":
				hints[key] = h
	return ok({
		"path": path,
		"importer": importer,
		"type": str(cfg.get_value("remap", "type", "")),
		"uid": str(cfg.get_value("remap", "uid", "")),
		"params": params,
		"hints": hints,
	})


func _set_import_settings(args: Dictionary) -> Dictionary:
	var paths: Array = []
	if typeof(args.get("paths")) == TYPE_ARRAY and not (args.paths as Array).is_empty():
		for p in args.paths:
			paths.append(_normalize(str(p)))
	elif str(args.get("path", "")) != "":
		paths.append(_normalize(str(args.path)))
	else:
		return fail("Pass path or paths")
	if typeof(args.get("params")) != TYPE_DICTIONARY or (args.params as Dictionary).is_empty():
		return fail("params must be an object such as {\"compress/mode\": 0}")
	var params: Dictionary = args.params
	# Validate everything before touching any file.
	var configs := {}
	for p: String in paths:
		var err := _check_asset(p)
		if err != "":
			return fail(err)
		var cfg := ConfigFile.new()
		if cfg.load(p + ".import") != OK:
			return fail("Could not read %s.import" % p)
		for key: String in params:
			if not cfg.has_section_key("params", key):
				var known: Array = Array(cfg.get_section_keys("params")) if cfg.has_section("params") else []
				var leaf := key.get_file().to_lower()
				return fail("%s has no import option '%s' (importer %s)" % [p, key, cfg.get_value("remap", "importer", "?")],
					{"similar": known.filter(func(k: String) -> bool: return leaf != "" and k.to_lower().contains(leaf))})
			var conv := JsonConvert.from_json_like(params[key], cfg.get_value("params", key))
			if not conv.ok:
				return fail("%s: %s" % [key, conv.error])
			cfg.set_value("params", key, conv.value)
		configs[p] = cfg
	await _wait_for_scan()
	var import_files: Array = paths.map(func(p: String) -> String: return p + ".import")
	var before := snapshot(import_files)
	for p: String in configs:
		var serr: Error = (configs[p] as ConfigFile).save(p + ".import")
		if serr != OK:
			_apply_import_state(before)
			return fail("Saving %s.import failed: %s" % [p, error_string(serr)])
	_reimport(PackedStringArray(paths))
	_record_import_action("Import settings", before)
	var changed := {}
	for key in params:
		changed[key] = JsonConvert.to_json((configs[paths[0]] as ConfigFile).get_value("params", key), 1)
	return ok({"paths": paths, "changed": changed, "reimported": true})


func _reimport_files(args: Dictionary) -> Dictionary:
	if typeof(args.get("paths")) != TYPE_ARRAY or (args.paths as Array).is_empty():
		return fail("Pass paths: an array of res:// asset paths")
	var paths := PackedStringArray()
	for p in args.paths:
		var path := _normalize(str(p))
		var err := _check_asset(path)
		if err != "":
			return fail(err)
		paths.append(path)
	await _wait_for_scan()
	_reimport(paths)
	return ok({"reimported": Array(paths)})


func _setup_pixel_art(args: Dictionary) -> Dictionary:
	var do_textures: bool = args.get("reimport_textures", true)
	var do_snap: bool = args.get("snap_2d_transforms", true)
	var settings := {PIXEL_FILTER_SETTING: 0}
	if do_snap:
		settings[PIXEL_SNAP_SETTING] = true
	var old_settings := {}
	var changed_settings := {}
	for key: String in settings:
		var old: Variant = ProjectSettings.get_setting(key) if ProjectSettings.has_setting(key) else null
		old_settings[key] = old
		if old != settings[key]:
			changed_settings[key] = settings[key]

	# Texture imports: mipmaps blur scaled pixel art and lossy compression smears it.
	var texture_changes: Array = []
	var configs := {}
	if do_textures:
		for f in Health.walk_files("res://", false):
			if not f.ends_with(".import"):
				continue
			var cfg := ConfigFile.new()
			if cfg.load(f) != OK or str(cfg.get_value("remap", "importer", "")) != "texture":
				continue
			var changes: Array = []
			if bool(cfg.get_value("params", "mipmaps/generate", false)):
				cfg.set_value("params", "mipmaps/generate", false)
				changes.append("mipmaps/generate: false")
			if int(cfg.get_value("params", "compress/mode", 0)) == 1:
				cfg.set_value("params", "compress/mode", 0)
				changes.append("compress/mode: Lossless")
			if not changes.is_empty():
				configs[f] = cfg
				texture_changes.append({"path": f.trim_suffix(".import"), "changes": changes})

	if changed_settings.is_empty() and configs.is_empty():
		return ok({"changed": false, "note": "The project is already set up for pixel art."})
	await _wait_for_scan()
	var before := snapshot(configs.keys())
	for f: String in configs:
		(configs[f] as ConfigFile).save(f)
	var after := snapshot(configs.keys())
	for key: String in changed_settings:
		ProjectSettings.set_setting(key, changed_settings[key])
	ProjectSettings.save()
	var sources := PackedStringArray(configs.keys().map(func(f: String) -> String: return f.trim_suffix(".import")))
	_reimport(sources)

	var ur := undo_redo()
	ur.create_action("GodotPilot: Pixel art setup")
	for key: String in changed_settings:
		ur.add_do_method(ProjectSettings, "set_setting", key, changed_settings[key])
		ur.add_undo_method(ProjectSettings, "set_setting", key, old_settings[key])
	ur.add_do_method(ProjectSettings, "save")
	ur.add_undo_method(ProjectSettings, "save")
	if not configs.is_empty():
		ur.add_do_method(self, "_apply_import_state", after)
		ur.add_undo_method(self, "_apply_import_state", before)
	ur.commit_action(false)

	var setting_report := {}
	for key: String in changed_settings:
		setting_report[key] = {"from": JsonConvert.to_json(old_settings[key], 1), "to": JsonConvert.to_json(changed_settings[key], 1)}
	return ok({
		"changed": true,
		"settings": setting_report,
		"textures": texture_changes,
		"note": "Nodes with their own texture_filter set (not Inherit) keep it. For crisp scaling also consider display/window/stretch/mode = viewport.",
	})
