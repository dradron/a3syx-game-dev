@tool
extends RefCounted
## In-editor update test: builds a GodotPilot zip from the installed addon (marked as a new
## version), installs it with the updater the way Settings > Install update does, and checks
## the plugin comes back with the new files and working tools. Run with:
##   node scripts/godot-test.mjs update_tests.gd

const Updater = preload("res://addons/godot_pilot/ui/updater.gd")
const ADDON := "res://addons/godot_pilot"
const PLUGIN := "godot_pilot"

var passes := 0
var failures: Array[String] = []
var tree: SceneTree


func run(plugin: EditorPlugin) -> void:
	# The plugin that owns this object is replaced during the test; keep ourselves alive.
	Engine.set_meta("godot_pilot_update_test", self)
	tree = plugin.get_tree()
	for i in 10:
		await tree.process_frame
	while EditorInterface.get_resource_filesystem().is_scanning():
		await tree.process_frame
	print("\n=== GodotPilot update tests (Godot %s) ===" % Engine.get_version_info().string)

	print("\n-- package checks")
	var tmp := OS.get_cache_dir().path_join("godot_pilot_update_test")
	DirAccess.make_dir_recursive_absolute(tmp)
	var bad_zip := tmp.path_join("not_pilot.zip")
	_write_zip(bad_zip, {"hello/readme.txt": "hi".to_utf8_buffer()})
	var bad: Dictionary = Updater.read_package(bad_zip)
	check(not bad.ok and "not a GodotPilot package" in bad.error, "zip without the addon is refused", bad.error)
	var evil_zip := tmp.path_join("evil.zip")
	_write_zip(evil_zip, {"addons/godot_pilot/plugin.cfg": "[plugin]\nversion=\"1\"".to_utf8_buffer(), "addons/godot_pilot/plugin.gd": PackedByteArray(), "addons/godot_pilot/../../evil.gd": "x".to_utf8_buffer()})
	var evil: Dictionary = Updater.read_package(evil_zip)
	check(not evil.ok and "unsafe path" in evil.error, "zip with ../ paths is refused", evil.error)

	print("\n-- install a new version")
	var files := _addon_files(ADDON)
	var cfg := (files["plugin.cfg"] as PackedByteArray).get_string_from_utf8()
	var re := RegEx.create_from_string("version=\"[^\"]*\"")
	files["plugin.cfg"] = re.sub(cfg, "version=\"9.9.9\"").to_utf8_buffer()
	files["UPDATE_MARKER.txt"] = "new build".to_utf8_buffer()
	var zip_path := tmp.path_join("godot-pilot-test-update.zip")
	var entries := {}
	for rel: String in files:
		entries["godot-pilot-9.9.9/addons/godot_pilot/" + rel] = files[rel]
	_write_zip(zip_path, entries)
	var pkg: Dictionary = Updater.read_package(zip_path)
	check(pkg.ok and pkg.version == "9.9.9" and pkg.files.has("ui/chat_dock.gd"), "package read (top folder stripped)", pkg.get("error"))
	# A stale file from the old version must be gone afterwards.
	var stale := ADDON.path_join("STALE_OLD_FILE.txt")
	var f := FileAccess.open(stale, FileAccess.WRITE)
	f.store_string("old")
	f.close()
	Updater.start(pkg, ADDON)
	var saw_disabled := false
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline:
		await tree.process_frame
		if not EditorInterface.is_plugin_enabled(PLUGIN):
			saw_disabled = true
		elif saw_disabled and EditorInterface.get_base_control().find_child("GodotPilotUpdater", true, false) == null:
			break
	check(saw_disabled, "plugin was switched off during the update")
	check(EditorInterface.is_plugin_enabled(PLUGIN), "plugin is enabled again")
	check(FileAccess.file_exists(ADDON.path_join("UPDATE_MARKER.txt")), "new files installed")
	check(not FileAccess.file_exists(stale), "files from the old version removed")
	check(Updater.installed_version(ADDON) == "9.9.9", "plugin.cfg is the new version", Updater.installed_version(ADDON))
	for i in 30:
		await tree.process_frame
	var new_plugin := _find_plugin()
	check(new_plugin != null and new_plugin.get("dock") != null, "new plugin instance with its dock")
	if new_plugin != null:
		var texts: Array = []
		for c in new_plugin.dock._messages.find_children("*", "RichTextLabel", true, false):
			texts.append((c as RichTextLabel).get_parsed_text())
		check(texts.any(func(t: String) -> bool: return t.contains("GodotPilot updated to 9.9.9")), "the chat says it was updated", texts)
		var r: Dictionary = await new_plugin.executor.execute("get_project_info", {}, "mcp")
		check(r.ok, "tools work after the update", r.get("error"))

	print("\n=== %d passed, %d failed ===" % [passes, failures.size()])
	for fl in failures:
		print("FAILED: ", fl)
	Engine.remove_meta("godot_pilot_update_test")
	tree.quit(1 if not failures.is_empty() else 0)


func check(cond: bool, what: String, detail: Variant = null) -> void:
	if cond:
		passes += 1
		print("  ok   ", what)
	else:
		failures.append(what + ("" if detail == null else "  -> " + str(detail)))
		print("  FAIL ", what, "" if detail == null else "  -> " + str(detail))


func _write_zip(path: String, entries: Dictionary) -> void:
	var z := ZIPPacker.new()
	z.open(path)
	for name: String in entries:
		z.start_file(name)
		z.write_file(entries[name])
		z.close_file()
	z.close()


func _addon_files(dir: String, rel: String = "") -> Dictionary:
	var out := {}
	var da := DirAccess.open(dir.path_join(rel))
	for fname in da.get_files():
		var r := rel.path_join(fname) if rel != "" else fname
		out[r] = FileAccess.get_file_as_bytes(dir.path_join(r))
	for d in da.get_directories():
		out.merge(_addon_files(dir, rel.path_join(d) if rel != "" else d))
	return out


func _find_plugin() -> EditorPlugin:
	for n in EditorInterface.get_base_control().get_tree().root.find_children("*", "EditorPlugin", true, false):
		if n.get("dock") != null and n.get("executor") != null:
			return n
	return null
