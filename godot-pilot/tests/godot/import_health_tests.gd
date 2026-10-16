@tool
extends RefCounted
## In-editor tests for the import settings, project health, export preset and C# tool groups.
## Run with:
##   node scripts/godot-test.mjs import_health_tests.gd

const Settings = preload("res://addons/godot_pilot/settings.gd")
const CSharpTools = preload("res://addons/godot_pilot/tools/csharp_tools.gd")
const DIR := "res://hc"
const PIX := DIR + "/pix.png"
const BEEP := DIR + "/beep.wav"
const PRESETS := "res://export_presets.cfg"

var plugin: EditorPlugin
var passes := 0
var failures: Array[String] = []


func run(p: EditorPlugin) -> void:
	plugin = p
	for i in 10:
		await plugin.get_tree().process_frame
	var efs := EditorInterface.get_resource_filesystem()
	while efs.is_scanning():
		await plugin.get_tree().process_frame
	print("\n=== GodotPilot import/health/export/C# tests (Godot %s) ===" % Engine.get_version_info().string)
	await _setup_assets()
	await _test_relevance()
	await _test_import()
	await _test_pixel_art()
	await _test_health()
	await _test_unused_and_stats()
	await _test_export_presets()
	await _test_csharp()
	print("\n=== %d passed, %d failed ===" % [passes, failures.size()])
	for f in failures:
		print("FAILED: ", f)
	plugin.get_tree().quit(1 if not failures.is_empty() else 0)


# ---------------------------------------------------------------- helpers

func t(tool_name: String, args: Dictionary = {}) -> Dictionary:
	return await plugin.executor.execute(tool_name, args, "mcp")


func check(cond: bool, what: String, detail: Variant = null) -> void:
	if cond:
		passes += 1
		print("  ok   ", what)
	else:
		failures.append(what + ("" if detail == null else "  -> " + str(detail)))
		print("  FAIL ", what, "" if detail == null else "  -> " + str(detail))


func ok(r: Dictionary, what: String) -> bool:
	check(r.get("ok", false), what, r.get("error"))
	return r.get("ok", false)


func root() -> Node:
	return EditorInterface.get_edited_scene_root()


func node(path: String) -> Node:
	return root().get_node_or_null(path) if root() != null else null


func frames(n: int = 3) -> void:
	for i in n:
		await plugin.get_tree().process_frame


func write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func import_param(path: String, key: String) -> Variant:
	var cfg := ConfigFile.new()
	cfg.load(path + ".import")
	return cfg.get_value("params", key, null)


## Scans the filesystem and waits until every path has a .import file.
func wait_imported(paths: Array) -> bool:
	var efs := EditorInterface.get_resource_filesystem()
	if not efs.is_scanning():
		efs.scan()
	var deadline := Time.get_ticks_msec() + 60000
	var next_scan := Time.get_ticks_msec() + 3000
	while Time.get_ticks_msec() < deadline:
		await frames(1)
		if efs.is_scanning():
			continue
		if paths.all(func(p: String) -> bool: return FileAccess.file_exists(p + ".import")):
			return true
		if Time.get_ticks_msec() > next_scan:
			next_scan = Time.get_ticks_msec() + 3000
			efs.scan()
	return false


# ---------------------------------------------------------------- setup

func _setup_assets() -> void:
	print("\n-- sample assets")
	# Godot 4.3 cannot import textures from a folder the same scan discovers, so register the
	# folder first.
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(DIR))
	await wait_imported([])
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	img.fill(Color.RED)
	check(img.save_png(PIX) == OK, "png written")
	img.save_png(DIR + "/unused.png")
	img.save_png(DIR + "/used.png")
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = 22050
	var data := PackedByteArray()
	data.resize(4410)
	wav.data = data
	check(wav.save_to_wav(BEEP) == OK, "wav written")
	var imported := await wait_imported([PIX, BEEP, DIR + "/unused.png", DIR + "/used.png"])
	check(imported, "sample assets imported")


func _test_relevance() -> void:
	print("\n-- relevance")
	var reg: RefCounted = plugin.registry
	var keep_profile: Variant = Settings.get_value("tools/profile")
	var keep_groups: Variant = Settings.get_value("tools/groups")
	Settings.set_value("tools/profile", "smart")
	Settings.set_value("tools/groups", {})
	var listed: Array = reg.listed_names()
	check("get_import_settings" in listed, "import group relevant with imported assets")
	check(not "check_project_health" in listed and plugin.registry.has_tool("check_project_health"), "project health is on demand (find_tools), not listed by default")
	check(not "create_export_preset" in listed, "export presets hidden without export_presets.cfg")
	check(not "build_csharp" in listed, "C# hidden without .cs/.csproj files")
	Settings.set_value("tools/profile", keep_profile)
	Settings.set_value("tools/groups", keep_groups)
	var b: RefCounted = reg.get_tool("build_csharp")
	check(b != null and b.dangerous, "build_csharp is dangerous")


# ---------------------------------------------------------------- import settings

func _test_import() -> void:
	print("\n-- import settings")
	var g: Dictionary = await t("get_import_settings", {"path": PIX})
	check(g.ok and g.result.importer == "texture" and g.result.params.has("compress/mode") and g.result.hints.has("compress/mode"), "get_import_settings texture", g.get("result"))
	var g2: Dictionary = await t("get_import_settings", {"path": "res://icon.svg.import"})
	check(g2.ok and g2.result.path == "res://icon.svg", "get_import_settings accepts the .import path")
	var bad: Dictionary = await t("get_import_settings", {"path": "res://project.godot"})
	check(not bad.ok, "non-imported file rejected")

	ok(await t("set_import_settings", {"path": PIX, "params": {"mipmaps/generate": true, "process/size_limit": 8}}), "set_import_settings")
	check(import_param(PIX, "mipmaps/generate") == true and int(import_param(PIX, "process/size_limit")) == 8, "import options written")
	var tex := load(PIX) as Texture2D
	check(tex != null and tex.get_width() == 8, "texture reimported with the size limit", tex.get_width() if tex != null else null)
	await t("editor_undo", {"history": "global"})
	check(import_param(PIX, "mipmaps/generate") == false and int(import_param(PIX, "process/size_limit")) == 0, "undo restores import options")
	tex = load(PIX) as Texture2D
	check(tex != null and tex.get_width() == 16, "undo reimports", tex.get_width() if tex != null else null)

	var unknown: Dictionary = await t("set_import_settings", {"path": PIX, "params": {"mipmaps/nope": 1}})
	check(not unknown.ok and "nope" in unknown.error, "unknown option rejected", unknown.get("error"))
	var badval: Dictionary = await t("set_import_settings", {"path": PIX, "params": {"mipmaps/generate": [1, 2]}})
	check(not badval.ok, "wrong value type rejected")
	var noparams: Dictionary = await t("set_import_settings", {"path": PIX, "params": {}})
	check(not noparams.ok, "empty params rejected")

	var w: Dictionary = await t("get_import_settings", {"path": BEEP})
	check(w.ok and w.result.importer == "wav" and w.result.params.has("edit/loop_mode"), "get_import_settings wav", w.get("result"))
	ok(await t("set_import_settings", {"paths": [BEEP], "params": {"edit/loop_mode": 2}}), "set wav loop mode")
	check(int(import_param(BEEP, "edit/loop_mode")) == 2, "wav loop mode written")
	var stream := load(BEEP) as AudioStreamWAV
	check(stream != null and stream.loop_mode == AudioStreamWAV.LOOP_FORWARD, "wav reimported looping", stream.loop_mode if stream != null else null)

	ok(await t("reimport_files", {"paths": [PIX, BEEP]}), "reimport_files")
	var missing: Dictionary = await t("reimport_files", {"paths": [DIR + "/nothing.png"]})
	check(not missing.ok, "reimport of a missing file fails")


func _test_pixel_art() -> void:
	print("\n-- pixel art")
	await t("set_import_settings", {"path": PIX, "params": {"mipmaps/generate": true, "compress/mode": 1}})
	var old_filter: int = ProjectSettings.get_setting("rendering/textures/canvas_textures/default_texture_filter")
	var r: Dictionary = await t("setup_pixel_art", {})
	check(r.ok and r.result.changed, "setup_pixel_art", r.get("error"))
	check(int(ProjectSettings.get_setting("rendering/textures/canvas_textures/default_texture_filter")) == 0, "filter set to Nearest")
	check(bool(ProjectSettings.get_setting("rendering/2d/snap/snap_2d_transforms_to_pixel")), "2D transform snapping on")
	check(import_param(PIX, "mipmaps/generate") == false and int(import_param(PIX, "compress/mode")) == 0, "texture import fixed")
	var listed: bool = r.ok and r.result.textures.any(func(e: Dictionary) -> bool: return e.path == PIX)
	check(listed, "changed texture reported", r.get("result"))
	var again: Dictionary = await t("setup_pixel_art", {})
	check(again.ok and not again.result.changed, "second run changes nothing", again.get("result"))
	await t("editor_undo", {"history": "global"})
	check(int(ProjectSettings.get_setting("rendering/textures/canvas_textures/default_texture_filter")) == old_filter, "undo restores the filter")
	check(not bool(ProjectSettings.get_setting("rendering/2d/snap/snap_2d_transforms_to_pixel")), "undo restores snapping")
	check(import_param(PIX, "mipmaps/generate") == true and int(import_param(PIX, "compress/mode")) == 1, "undo restores texture import")
	await t("set_import_settings", {"path": PIX, "params": {"mipmaps/generate": false, "compress/mode": 0}})


# ---------------------------------------------------------------- project health

func _test_health() -> void:
	print("\n-- project health")
	write(DIR + "/broken.tscn", "[gd_scene load_steps=2 format=3]\n\n[ext_resource type=\"Texture2D\" uid=\"uid://bzzzzzzzzzzzz\" path=\"res://hc/" + "gone.png\" id=\"1\"]\n\n[node name=\"Broken\" type=\"Sprite2D\"]\ntexture = ExtResource(\"1\")\n")
	write(DIR + "/bad.gd", "extends Node\n\nfunc _ready() -> void:\n\tvar x: int = \"text\" +\n")
	write(DIR + "/good.gd", "extends Node\n\nconst OTHER = preload(\"bad_ref_ok.gd\")\n")
	write(DIR + "/bad_ref_ok.gd", "extends RefCounted\n")
	write(DIR + "/noimport.ogg", "not really audio")
	ProjectSettings.set_setting("autoload/GhostLoad", "*res://hc/" + "ghost.gd")
	var r: Dictionary = await t("check_project_health", {})
	ProjectSettings.set_setting("autoload/GhostLoad", null)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(DIR + "/noimport.ogg"))
	if not ok(r, "check_project_health"):
		return
	var res: Dictionary = r.result
	check(res.broken_references.any(func(b: Dictionary) -> bool: return b.file == DIR + "/broken.tscn" and str(b.path).ends_with("gone.png")), "broken path found", res.broken_references)
	check(res.unknown_uids.any(func(b: Dictionary) -> bool: return b.uid == "uid://bzzzzzzzzzzzz"), "unknown uid found", res.unknown_uids)
	check(DIR + "/bad.gd" in res.scripts_with_errors, "failing script found", res.scripts_with_errors)
	check(not DIR + "/good.gd" in res.scripts_with_errors, "relative preload compiles", res.scripts_with_errors)
	check(not res.scripts_with_errors.any(func(s: String) -> bool: return s.begins_with("res://tests/")), "test scripts compile", res.scripts_with_errors)
	check(str(res.main_scene) != "", "missing main scene reported")
	check(res.missing_autoloads.any(func(a: Dictionary) -> bool: return a.name == "GhostLoad"), "missing autoload reported", res.missing_autoloads)
	check(DIR + "/noimport.ogg" in res.assets_without_import, "asset without .import reported", res.assets_without_import)
	check(not res.broken_references.any(func(b: Dictionary) -> bool: return str(b.file).begins_with("res://addons/")), "addons skipped")
	check(res.problem_count > 0, "problem count")
	var quick: Dictionary = await t("check_project_health", {"check_scripts": false})
	check(quick.ok and not quick.result.has("scripts_with_errors"), "check_scripts=false skips compiling")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(DIR + "/bad.gd"))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(DIR + "/broken.tscn"))


func _test_unused_and_stats() -> void:
	print("\n-- unused assets and stats")
	var used_uid := ""
	var cfg := ConfigFile.new()
	if cfg.load(DIR + "/used.png.import") == OK:
		used_uid = str(cfg.get_value("remap", "uid", ""))
	write(DIR + "/user.tscn", "[gd_scene load_steps=2 format=3]\n\n[ext_resource type=\"Texture2D\" uid=\"" + used_uid + "\" path=\"res://hc/" + "used.png\" id=\"1\"]\n\n[node name=\"User\" type=\"Sprite2D\"]\ntexture = ExtResource(\"1\")\n\n[node name=\"Child\" type=\"Node2D\" parent=\".\"]\n")
	# Referenced only by uid from a resource.
	write(DIR + "/by_uid.tres", "[gd_resource type=\"AtlasTexture\" load_steps=2 format=3]\n\n[ext_resource type=\"Texture2D\" uid=\"" + str(_uid_of(PIX)) + "\" id=\"1\"]\n\n[resource]\natlas = ExtResource(\"1\")\n")
	var r: Dictionary = await t("find_unused_assets", {})
	if ok(r, "find_unused_assets"):
		var paths: Array = r.result.unused.map(func(e: Dictionary) -> String: return e.path)
		check(DIR + "/unused.png" in paths, "unused image found", paths)
		check(not DIR + "/used.png" in paths, "image used by path not listed")
		check(not PIX in paths, "image used by uid only not listed")
		check(not "res://icon.svg" in paths, "project icon not listed")
		check(DIR + "/user.tscn" in paths, "unreferenced scene listed")
	var only: Dictionary = await t("find_unused_assets", {"kinds": ["audio"]})
	check(only.ok and only.result.unused.all(func(e: Dictionary) -> bool: return e.kind == "audio"), "kinds filter", only.get("result"))
	var bad: Dictionary = await t("find_unused_assets", {"kinds": ["bogus"]})
	check(not bad.ok, "unknown kind rejected")

	var s: Dictionary = await t("get_project_stats", {})
	if ok(s, "get_project_stats"):
		check(s.result.by_extension.get("png", 0) >= 3 and s.result.by_extension.has("gd"), "counts by type", s.result.by_extension)
		check(s.result.gdscript_lines > 0 and s.result.scenes >= 1 and s.result.nodes_in_text_scenes >= 2, "lines, scenes and nodes", s.result)
		check(s.result.largest_files.size() > 0 and not str(s.result.largest_files[0].path).begins_with("res://addons/"), "largest files without addons")
	var with_addons: Dictionary = await t("get_project_stats", {"include_addons": true})
	check(with_addons.ok and with_addons.result.files > s.result.files, "include_addons counts more files")


func _uid_of(path: String) -> String:
	var cfg := ConfigFile.new()
	cfg.load(path + ".import")
	return str(cfg.get_value("remap", "uid", ""))


# ---------------------------------------------------------------- export presets

func _preset_cfg() -> ConfigFile:
	var cfg := ConfigFile.new()
	cfg.load(PRESETS)
	return cfg


func _test_export_presets() -> void:
	print("\n-- export presets")
	var c: Dictionary = await t("create_export_preset", {"name": "Windows", "platform": "Windows Desktop", "export_path": "build/game.exe"})
	check(c.ok and c.result.index == 0, "create_export_preset", c.get("error"))
	var cfg := _preset_cfg()
	check(cfg.get_value("preset.0", "platform", "") == "Windows Desktop" and cfg.get_value("preset.0", "export_path", "") == "build/game.exe"
		and cfg.get_value("preset.0", "runnable", false) == true and cfg.get_value("preset.0", "export_filter", "") == "all_resources", "preset section written")
	check(cfg.get_value("preset.0.options", "binary_format/architecture", "") == "x86_64", "options section written")
	check(cfg.get_value("runnable_presets", "Windows Desktop", "") == "Windows", "runnable preset recorded")
	ok(await t("create_export_preset", {"name": "Web", "platform": "Web"}), "create Web preset")
	check(_preset_cfg().get_value("preset.1", "export_path", "") == "build/web/index.html", "default export path")
	var dup: Dictionary = await t("create_export_preset", {"name": "Web", "platform": "Linux"})
	check(not dup.ok, "duplicate name rejected")
	var badp: Dictionary = await t("create_export_preset", {"name": "X", "platform": "Amiga"})
	check(not badp.ok, "unknown platform rejected")

	var listed: Dictionary = await t("list_export_presets")
	check(listed.ok and listed.result.presets.size() == 2, "presets readable by list_export_presets", listed.get("result"))

	ok(await t("set_export_preset_option", {"preset": "Windows", "key": "include_filter", "value": "*.json"}), "set top-level key")
	check(_preset_cfg().get_value("preset.0", "include_filter", "") == "*.json", "include_filter written")
	ok(await t("set_export_preset_option", {"preset": "Windows", "key": "options/binary_format/embed_pck", "value": true}), "set option")
	check(_preset_cfg().get_value("preset.0.options", "binary_format/embed_pck", false) == true, "option written as bool")
	await t("editor_undo", {"history": "global"})
	check(_preset_cfg().get_value("preset.0.options", "binary_format/embed_pck", true) == false, "undo restores the option")
	var badkey: Dictionary = await t("set_export_preset_option", {"preset": "Windows", "key": "nonsense", "value": 1})
	check(not badkey.ok, "unknown top-level key rejected")
	var nopreset: Dictionary = await t("set_export_preset_option", {"preset": "Nope", "key": "export_path", "value": "a"})
	check(not nopreset.ok, "missing preset rejected")

	ok(await t("delete_export_preset", {"name": "Windows"}), "delete_export_preset")
	cfg = _preset_cfg()
	check(cfg.get_value("preset.0", "name", "") == "Web" and not cfg.has_section("preset.1") and cfg.has_section("preset.0.options"), "remaining presets renumbered")
	check(not cfg.has_section_key("runnable_presets", "Windows Desktop"), "runnable entry removed")
	var gone: Dictionary = await t("delete_export_preset", {"name": "Windows"})
	check(not gone.ok, "deleting a missing preset fails")
	await t("editor_undo", {"history": "global"})
	cfg = _preset_cfg()
	check(cfg.get_value("preset.0", "name", "") == "Windows" and cfg.get_value("preset.1", "name", "") == "Web", "undo restores the deleted preset")

	# A real Godot process must accept the file: export a .pck with the Web preset.
	var pck: Dictionary = await t("export_project", {"preset": "Windows", "output": "build/test.pck", "mode": "pack"})
	check(pck.ok, "Godot exports with the created preset", pck.get("error", "") + " " + str(pck.get("result", {}).get("output", "")).right(600))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PRESETS))


# ---------------------------------------------------------------- C#

func _test_csharp() -> void:
	print("\n-- C#")
	var c: Dictionary = await t("create_csharp_script", {"path": DIR + "/Player.cs", "base": "CharacterBody2D"})
	check(c.ok, "create_csharp_script", c.get("error"))
	var src := FileAccess.get_file_as_string(DIR + "/Player.cs")
	check(src.contains("public partial class Player : CharacterBody2D") and src.contains("using Godot;") and src.contains("public override void _Ready()") and not src.contains("namespace"), "C# template", src)
	var res_c: Dictionary = await t("create_csharp_script", {"path": DIR + "/Stats.cs", "base": "Resource"})
	var src2 := FileAccess.get_file_as_string(DIR + "/Stats.cs")
	check(res_c.ok and src2.contains("[GlobalClass]") and not src2.contains("_Ready"), "resource template has no node callbacks", src2)
	var mismatch: Dictionary = await t("create_csharp_script", {"path": DIR + "/Enemy.cs", "class_name": "Foe"})
	check(not mismatch.ok and "file name" in mismatch.error, "class name must match file", mismatch.get("error"))
	var exists: Dictionary = await t("create_csharp_script", {"path": DIR + "/Player.cs"})
	check(not exists.ok, "existing file rejected")
	var badbase: Dictionary = await t("create_csharp_script", {"path": DIR + "/Thing.cs", "base": "NotAClass"})
	check(not badbase.ok, "unknown base rejected")
	var badext: Dictionary = await t("create_csharp_script", {"path": DIR + "/Thing.gd"})
	check(not badext.ok, "non-.cs path rejected")

	await t("create_scene", {"path": DIR + "/cs_scene.tscn", "root_type": "Node2D", "root_name": "Main"})
	var att: Dictionary = await t("create_csharp_script", {"path": DIR + "/Mover.cs", "base": "Node2D", "attach_to": "."})
	if CSharpTools.is_dotnet_editor():
		check(att.ok and att.result.has("attached_to"), "attached in the .NET editor", att)
	else:
		check(att.ok and att.result.attached == false and "NET" in att.result.attach_note, "attach explains the .NET editor is needed", att)
	check(FileAccess.file_exists(DIR + "/Mover.cs"), "file written even without .NET")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists(DIR + "/Mover.cs"), "undo removes the C# script")

	var b: Dictionary = await t("build_csharp", {})
	check(not b.ok and ".csproj" in b.error, "build_csharp without a .csproj fails cleanly", b.get("error"))
	var root_dir := ProjectSettings.globalize_path("res://").replace("/", "\\")
	var sample := "  %shc\\Player.cs(12,5): error CS1002: ; expected [%sGame.csproj]\n%shc\\Player.cs(12,5): error CS1002: ; expected [%sGame.csproj]\nC:\\other\\Lib.cs(3,1): warning CS0168: The variable 'x' is declared but never used [C:\\other\\Lib.csproj]\nBuild FAILED.\n" % [root_dir, root_dir, root_dir, root_dir]
	var parsed: Array = CSharpTools.parse_build_output(sample)
	check(parsed.size() == 2, "build output parsed and deduplicated", parsed)
	if parsed.size() == 2:
		check(parsed[0].file == DIR + "/Player.cs" and parsed[0].line == 12 and parsed[0].code == "CS1002" and parsed[0].message == "; expected", "error mapped to res:// path", parsed[0])
		check(parsed[1].severity == "warning" and parsed[1].file == "C:/other/Lib.cs", "warning outside the project", parsed[1])
