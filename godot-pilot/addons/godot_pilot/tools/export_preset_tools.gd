@tool
extends "tool_group.gd"
## Export presets in res://export_presets.cfg: creating, changing and deleting them. Presets
## are written with the keys Godot itself reads; options left out take the platform defaults
## when the preset is loaded. Every change is undoable (Ctrl+Z restores the file).

const PRESETS_FILE := "res://export_presets.cfg"
## Godot 4.4+ stores the runnable preset per platform in this section; 4.3 uses "runnable".
const RUNNABLE_SECTION := "runnable_presets"

## Per platform: default export path (relative to the project) and the minimum options.
const PLATFORMS := {
	"Windows Desktop": {"path": "build/windows/%s.exe", "options": {"binary_format/architecture": "x86_64", "binary_format/embed_pck": false}},
	"Linux": {"path": "build/linux/%s.x86_64", "options": {"binary_format/architecture": "x86_64", "binary_format/embed_pck": false}},
	"macOS": {"path": "build/macos/%s.zip", "options": {"binary_format/architecture": "universal", "application/bundle_identifier": "com.example.game"}},
	"Web": {"path": "build/web/index.html", "options": {"variant/extensions_support": false, "vram_texture_compression/for_desktop": true, "vram_texture_compression/for_mobile": false}},
	"Android": {"path": "build/android/%s.apk", "options": {"gradle_build/use_gradle_build": false, "architectures/arm64-v8a": true, "package/unique_name": "com.example.$genname"}},
	"iOS": {"path": "build/ios/%s.ipa", "options": {"application/bundle_identifier": "com.example.game", "application/app_store_team_id": ""}},
}

## Top-level preset keys, in the order Godot writes them, with their defaults.
const TOP_KEYS := {
	"name": "",
	"platform": "",
	"runnable": false,
	"advanced_options": false,
	"dedicated_server": false,
	"custom_features": "",
	"export_filter": "all_resources",
	"include_filter": "",
	"exclude_filter": "",
	"export_path": "",
	"encryption_include_filters": "",
	"encryption_exclude_filters": "",
	"encrypt_pck": false,
	"encrypt_directory": false,
	"script_export_mode": 2,
}


func get_tools() -> Array:
	return [
		_tool("create_export_preset", ToolBase.KIND_WRITE,
			"Add an export preset to export_presets.cfg for a platform: \"Windows Desktop\", \"Linux\", \"macOS\", \"Web\", \"Android\" or \"iOS\". Unset options use Godot's defaults. Undoable.",
			{
				"name": s_str("Preset name, e.g. \"Windows\"."),
				"platform": s_enum("Target platform.", PLATFORMS.keys()),
				"export_path": s_str("Output file relative to the project, e.g. \"build/game.exe\" (default per platform)."),
				"runnable": s_bool("Use this preset for one-click deploy / remote debug (default true)."),
			},
			["name", "platform"], _create_export_preset),
		_tool("set_export_preset_option", ToolBase.KIND_WRITE,
			"Change one setting of an export preset: a top-level key (export_path, include_filter, exclude_filter, export_filter, custom_features, runnable, name...) or an option as \"options/<key>\", e.g. \"options/application/bundle_identifier\". Undoable.",
			{
				"preset": s_str("Preset name."),
				"key": s_str("Key, e.g. \"include_filter\" or \"options/binary_format/embed_pck\"."),
				"value": s_any("New value (string, number or boolean)."),
			},
			["preset", "key", "value"], _set_export_preset_option),
		_tool("delete_export_preset", ToolBase.KIND_WRITE,
			"Delete an export preset; the remaining presets are renumbered. Undoable.",
			{"name": s_str("Preset name.")},
			["name"], _delete_export_preset),
	]


func group_title() -> String:
	return "Export presets"


func is_relevant(_project_classes: Dictionary) -> bool:
	return FileAccess.file_exists(PRESETS_FILE)


# ---------------------------------------------------------------- reading / writing

## Loads the presets file into {extra: [[section, {key: value}]], presets: [{main, options}]}.
static func _load_presets() -> Dictionary:
	var data := {"extra": [], "presets": [], "runnable": {}}
	var cfg := ConfigFile.new()
	if not FileAccess.file_exists(PRESETS_FILE):
		return data
	if cfg.load(PRESETS_FILE) != OK:
		return {"error": "Could not parse export_presets.cfg"}
	var i := 0
	while cfg.has_section("preset.%d" % i):
		data.presets.append({"main": _section(cfg, "preset.%d" % i), "options": _section(cfg, "preset.%d.options" % i)})
		i += 1
	for s in cfg.get_sections():
		if s == RUNNABLE_SECTION:
			data.runnable = _section(cfg, s)
		elif not s.begins_with("preset."):
			data.extra.append([s, _section(cfg, s)])
	return data


static func _section(cfg: ConfigFile, section: String) -> Dictionary:
	var out := {}
	if cfg.has_section(section):
		for k in cfg.get_section_keys(section):
			out[k] = cfg.get_value(section, k)
	return out


## Writes the presets back in Godot's layout: [runnable_presets], then [preset.N] / [preset.N.options].
func _save_presets(data: Dictionary, action: String) -> Dictionary:
	var cfg := ConfigFile.new()
	if not (data.runnable as Dictionary).is_empty():
		for k in data.runnable:
			cfg.set_value(RUNNABLE_SECTION, k, data.runnable[k])
	for e in data.extra:
		for k in e[1]:
			cfg.set_value(e[0], k, e[1][k])
	for i in data.presets.size():
		var p: Dictionary = data.presets[i]
		for k in p.main:
			cfg.set_value("preset.%d" % i, k, p.main[k])
		# Godot 4.3 errors on a preset without an options section, so always write one.
		if (p.options as Dictionary).is_empty():
			cfg.set_value("preset.%d.options" % i, "custom_template/debug", "")
		for k in p.options:
			cfg.set_value("preset.%d.options" % i, k, p.options[k])
	var before := snapshot([PRESETS_FILE])
	var err := cfg.save(PRESETS_FILE)
	if err != OK:
		return fail("Saving export_presets.cfg failed: " + error_string(err))
	refresh_file(PRESETS_FILE)
	record_files(action, before)
	return ok()


static func _find(data: Dictionary, name: String) -> int:
	for i in data.presets.size():
		if str(data.presets[i].main.get("name", "")) == name:
			return i
	return -1


static func _summary(p: Dictionary, index: int) -> Dictionary:
	return {
		"index": index,
		"name": p.main.get("name", ""),
		"platform": p.main.get("platform", ""),
		"export_path": p.main.get("export_path", ""),
		"runnable": p.main.get("runnable", false),
		"options": p.options,
	}


const EDITOR_NOTE := "The open editor keeps its own copy of the presets; reload the project (Project > Reload Current Project) before editing presets in Project > Export, or it may overwrite this change. Command-line exports and export_project use the file directly."


# ---------------------------------------------------------------- tools

func _create_export_preset(args: Dictionary) -> Dictionary:
	var name := str(args.name).strip_edges()
	var platform := str(args.platform)
	if name == "":
		return fail("Preset name is empty")
	if not PLATFORMS.has(platform):
		return fail("Unknown platform '%s'. Use one of: %s" % [platform, ", ".join(PLATFORMS.keys())])
	var data := _load_presets()
	if data.has("error"):
		return fail(data.error)
	if _find(data, name) != -1:
		return fail("An export preset named '%s' already exists" % name)
	var export_path := str(args.get("export_path", ""))
	if export_path == "":
		export_path = str(PLATFORMS[platform].path)
		if export_path.contains("%s"):
			var file_name := str(ProjectSettings.get_setting("application/config/name", "game")).validate_filename().replace(" ", "_")
			export_path = export_path % (file_name if file_name != "" else "game")
	export_path = export_path.trim_prefix("res://")
	if export_path.is_absolute_path() or export_path.contains(".."):
		return fail("export_path must be relative to the project folder, e.g. \"build/game.exe\"")
	var runnable: bool = args.get("runnable", true)
	var main := TOP_KEYS.duplicate()
	main["name"] = name
	main["platform"] = platform
	main["export_path"] = export_path
	# Only one runnable preset per platform.
	if runnable:
		for p in data.presets:
			if str(p.main.get("platform", "")) == platform:
				p.main["runnable"] = false
		data.runnable[platform] = name
	main["runnable"] = runnable
	var preset := {"main": main, "options": (PLATFORMS[platform].options as Dictionary).duplicate()}
	data.presets.append(preset)
	var r := _save_presets(data, "Create export preset " + name)
	if not r.ok:
		return r
	var out := _summary(preset, data.presets.size() - 1)
	out["note"] = EDITOR_NOTE
	if platform in ["macOS", "iOS", "Android"]:
		out["next_steps"] = "Set the bundle/package identifier and signing options with set_export_preset_option before exporting."
	return ok(out)


func _set_export_preset_option(args: Dictionary) -> Dictionary:
	var data := _load_presets()
	if data.has("error"):
		return fail(data.error)
	var idx := _find(data, str(args.preset))
	if idx == -1:
		return fail("No export preset named '%s'" % args.preset)
	var key := str(args.key).strip_edges()
	var value: Variant = args.get("value")
	var p: Dictionary = data.presets[idx]
	var old: Variant
	if key.begins_with("options/"):
		var opt := key.substr(8)
		if opt == "":
			return fail("Option name missing after options/")
		old = p.options.get(opt)
		if old != null:
			var conv := JsonConvert.from_json_like(value, old)
			if not conv.ok:
				return fail("%s: %s" % [key, conv.error])
			value = conv.value
		p.options[opt] = value
	else:
		if key == "platform":
			return fail("The platform of a preset cannot be changed; create a new preset instead")
		if not TOP_KEYS.has(key) and key != "seed":
			return fail("Unknown preset key '%s'. Top-level keys: %s. Platform options start with \"options/\"." % [key, ", ".join(TOP_KEYS.keys())])
		old = p.main.get(key, TOP_KEYS.get(key))
		if old != null:
			var conv2 := JsonConvert.from_json_like(value, old)
			if not conv2.ok:
				return fail("%s: %s" % [key, conv2.error])
			value = conv2.value
		if key == "name":
			if str(value).strip_edges() == "" or (_find(data, str(value)) != -1 and str(value) != str(args.preset)):
				return fail("Invalid or duplicate preset name '%s'" % value)
			var platform := str(p.main.get("platform", ""))
			if str(data.runnable.get(platform, "")) == str(args.preset):
				data.runnable[platform] = value
		elif key == "export_path":
			value = str(value).trim_prefix("res://")
		elif key == "runnable":
			var plat := str(p.main.get("platform", ""))
			if bool(value):
				for other in data.presets:
					if str(other.main.get("platform", "")) == plat:
						other.main["runnable"] = false
				data.runnable[plat] = p.main.get("name", "")
			elif str(data.runnable.get(plat, "")) == str(p.main.get("name", "")):
				data.runnable.erase(plat)
		p.main[key] = value
	var r := _save_presets(data, "Export preset %s: %s" % [args.preset, key])
	if not r.ok:
		return r
	var out := {"preset": p.main.get("name", ""), "key": key, "value": JsonConvert.to_json(value, 1), "previous": JsonConvert.to_json(old, 1)}
	if key.begins_with("options/") and old == null:
		out["note"] = "This option was not in the file before; check the name in Project > Export if the export ignores it."
	return ok(out)


func _delete_export_preset(args: Dictionary) -> Dictionary:
	var data := _load_presets()
	if data.has("error"):
		return fail(data.error)
	var name := str(args.name)
	var idx := _find(data, name)
	if idx == -1:
		return fail("No export preset named '%s'" % name)
	var platform := str(data.presets[idx].main.get("platform", ""))
	data.presets.remove_at(idx)
	if str(data.runnable.get(platform, "")) == name:
		data.runnable.erase(platform)
	var r := _save_presets(data, "Delete export preset " + name)
	if not r.ok:
		return r
	var remaining: Array = []
	for i in data.presets.size():
		remaining.append({"index": i, "name": data.presets[i].main.get("name", ""), "platform": data.presets[i].main.get("platform", "")})
	return ok({"deleted": name, "remaining": remaining, "note": EDITOR_NOTE})
