@tool
extends RefCounted
## Installs a GodotPilot zip without crashing the editor.
##
## Replacing the addon's files while the plugin runs makes Godot hot-reload them into live
## objects, which can crash the editor. So the work is handed to a small helper node whose
## script exists only in memory (it is never reloaded): it disables the plugin, replaces the
## files, lets Godot rescan and reload the scripts while nothing uses them, then enables the
## plugin again with the new code.

const PLUGIN_NAME := "godot_pilot"
const MARKER := "addons/godot_pilot/plugin.cfg"
const UPDATED_META := "godot_pilot_updated_to"


## Reads and checks a GodotPilot zip. Returns {ok, error, version, files: {relative path: bytes}}.
static func read_package(zip_path: String) -> Dictionary:
	var zip := ZIPReader.new()
	if zip.open(zip_path) != OK:
		return {"ok": false, "error": "Could not open %s as a zip file." % zip_path.get_file()}
	var entries := zip.get_files()
	var prefix := ""
	for e in entries:
		if e.ends_with(MARKER):
			prefix = e.substr(0, e.length() - "plugin.cfg".length())
			break
	if prefix == "":
		zip.close()
		return {"ok": false, "error": "This zip does not contain addons/godot_pilot/plugin.cfg, so it is not a GodotPilot package."}
	var files := {}
	for e in entries:
		if not e.begins_with(prefix) or e.ends_with("/"):
			continue
		var rel := e.substr(prefix.length())
		if rel == "" or rel.begins_with("/") or rel.contains("..") or rel.contains(":") or rel.contains("\\"):
			zip.close()
			return {"ok": false, "error": "The zip contains an unsafe path: %s" % e}
		files[rel] = zip.read_file(e)
	zip.close()
	var cfg := ConfigFile.new()
	if cfg.parse((files["plugin.cfg"] as PackedByteArray).get_string_from_utf8()) != OK:
		return {"ok": false, "error": "The package's plugin.cfg could not be read."}
	if not files.has("plugin.gd"):
		return {"ok": false, "error": "The package has no plugin.gd."}
	return {"ok": true, "error": "", "version": str(cfg.get_value("plugin", "version", "?")), "files": files}


## The installed version (from plugin.cfg next to this script's addon folder).
static func installed_version(addon_dir: String) -> String:
	var cfg := ConfigFile.new()
	if cfg.load(addon_dir.path_join("plugin.cfg")) != OK:
		return "?"
	return str(cfg.get_value("plugin", "version", "?"))


## Starts the installation. `addon_dir` is res://addons/godot_pilot. The plugin is disabled on
## the next frame, so call this last.
static func start(package: Dictionary, addon_dir: String) -> void:
	var script := GDScript.new()
	script.source_code = HELPER_SOURCE
	if script.reload() != OK:
		push_error("GodotPilot: the updater helper failed to compile.")
		return
	var helper: Node = script.new()
	helper.name = "GodotPilotUpdater"
	helper.set("files", package.files)
	helper.set("addon_dir", addon_dir)
	helper.set("plugin_name", PLUGIN_NAME)
	helper.set("version", str(package.version))
	helper.set("meta_name", UPDATED_META)
	EditorInterface.get_base_control().add_child(helper)


## The helper's code. It lives only in memory, so replacing the addon's files cannot reload
## it mid-way. It steps through the update across frames from _process.
const HELPER_SOURCE := """@tool
extends Node

var files := {}
var addon_dir := ""
var plugin_name := ""
var version := ""
var meta_name := ""
var _step := 0
var _frames := 0


func _process(_delta: float) -> void:
	_frames += 1
	match _step:
		0:
			if EditorInterface.is_plugin_enabled(plugin_name):
				EditorInterface.set_plugin_enabled(plugin_name, false)
			_step = 1
			_frames = 0
		1:
			if _frames < 10:
				return  # let the old plugin finish shutting down
			_install()
			EditorInterface.get_resource_filesystem().scan()
			_step = 2
			_frames = 0
		2:
			if _frames < 10 or EditorInterface.get_resource_filesystem().is_scanning():
				return
			_reload_scripts()
			Engine.set_meta(meta_name, version)
			EditorInterface.set_plugin_enabled(plugin_name, true)
			_step = 3
		3:
			queue_free()


func _install() -> void:
	_clear(addon_dir)
	for rel in files:
		var path: String = addon_dir.path_join(rel)
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f != null:
			f.store_buffer(files[rel])
			f.close()


func _clear(dir: String) -> void:
	if not dir.begins_with("res://addons/"):
		return
	var da := DirAccess.open(dir)
	if da == null:
		return
	da.include_hidden = true
	for f in da.get_files():
		DirAccess.remove_absolute(ProjectSettings.globalize_path(dir.path_join(f)))
	for d in da.get_directories():
		_clear(dir.path_join(d))
		DirAccess.remove_absolute(ProjectSettings.globalize_path(dir.path_join(d)))


## Scripts already in memory get the new source now, while nothing is running them.
func _reload_scripts() -> void:
	for rel in files:
		if not str(rel).ends_with(".gd"):
			continue
		var path: String = addon_dir.path_join(rel)
		if ResourceLoader.has_cached(path):
			var s = load(path)
			if s is GDScript:
				s.source_code = FileAccess.get_file_as_string(path)
				s.reload()
"""
