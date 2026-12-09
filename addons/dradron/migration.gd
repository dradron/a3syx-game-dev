@tool
extends RefCounted
## One-time move from the plugin's old name (GodotPilot, res://addons/godot_pilot) to Dradron.
## Runs every time the plugin starts, but each step only acts while something old is left, so
## after the first run it does nothing.
##
## - Settings: "godot_pilot/..." editor settings are copied to "dradron/..." (API keys, model,
##   permissions, bridge token). The old ones stay, for other projects still on GodotPilot.
## - Saved chats: user://godot_pilot is moved to user://dradron.
## - The project's GodotPilotRuntime autoload is replaced by DradronRuntime.
## - The old plugin is turned off and its folder deleted.
## - A .gitignore line for addons/godot_pilot gets a matching addons/dradron line.

const Settings = preload("settings.gd")

const OLD_PREFIX := "godot_pilot/"
const NEW_PREFIX := "dradron/"
const OLD_USER_DIR := "user://godot_pilot"
const NEW_USER_DIR := "user://dradron"
const OLD_AUTOLOAD := "GodotPilotRuntime"
const OLD_PLUGIN := "godot_pilot"
const OLD_ADDON_DIR := "res://addons/godot_pilot"
const SETTINGS_MARKER := "dradron/internal/settings_moved_from_godot_pilot"
## Engine meta the dock reads to tell the user what was carried over.
const NOTICE_META := "dradron_migrated"


## Steps that must run before the plugin registers its settings and opens its chats.
static func before_start() -> void:
	if Engine.has_meta("godot_pilot_updated_to"):
		Engine.remove_meta("godot_pilot_updated_to")  # set by the old updater that ran the installer
	var notes := PackedStringArray()
	var settings := _copy_settings()
	if settings > 0:
		notes.append("%d settings" % settings)
	var chats := _move_user_data()
	if chats > 0:
		notes.append("%d saved chats" % chats)
	if not notes.is_empty():
		Engine.set_meta(NOTICE_META, "Moved from GodotPilot: " + ", ".join(notes) + ".")


## Steps that need the running plugin: the autoload, the old plugin and folder, .gitignore.
static func after_start(plugin: EditorPlugin, autoload_name: String, autoload_path: String) -> void:
	if ProjectSettings.has_setting("autoload/" + OLD_AUTOLOAD):
		plugin.remove_autoload_singleton(OLD_AUTOLOAD)
		if not ProjectSettings.has_setting("autoload/" + autoload_name):
			plugin.add_autoload_singleton(autoload_name, autoload_path)
	_update_gitignore()
	if DirAccess.dir_exists_absolute(OLD_ADDON_DIR):
		_retire_old_plugin.call_deferred(plugin.get_tree())


## Copies the old settings once (a marker records it). A Dradron setting the user already
## changed is kept; one still at its default takes the old value.
static func _copy_settings() -> int:
	var es := EditorInterface.get_editor_settings()
	if es.has_setting(SETTINGS_MARKER):
		return 0
	var copied := 0
	for p in es.get_property_list():
		var key := str(p.name)
		if not key.begins_with(OLD_PREFIX):
			continue
		var short := key.substr(OLD_PREFIX.length())
		var new_key := NEW_PREFIX + short
		if es.has_setting(new_key) and es.get_setting(new_key) != Settings.DEFAULTS.get(short):
			continue
		var value: Variant = es.get_setting(key)
		if typeof(value) == TYPE_STRING:
			value = (value as String).replace("godot-pilot-mcp", "dradron-mcp")
		es.set_setting(new_key, value)
		copied += 1
	if copied > 0:
		es.set_setting(SETTINGS_MARKER, true)
	return copied


## Moves the old user:// folder (saved chats and the like). Returns the number of chats moved.
static func _move_user_data() -> int:
	if not DirAccess.dir_exists_absolute(OLD_USER_DIR):
		return 0
	var old_chats := OLD_USER_DIR.path_join("chats")
	var count := DirAccess.get_files_at(old_chats).size() if DirAccess.dir_exists_absolute(old_chats) else 0
	if not DirAccess.dir_exists_absolute(NEW_USER_DIR):
		if DirAccess.rename_absolute(OLD_USER_DIR, NEW_USER_DIR) == OK:
			return count
	# Dradron already has its own folder: move the old chats in one by one, keeping newer ones.
	var new_chats := NEW_USER_DIR.path_join("chats")
	DirAccess.make_dir_recursive_absolute(new_chats)
	var moved := 0
	if DirAccess.dir_exists_absolute(old_chats):
		for f in DirAccess.get_files_at(old_chats):
			if not FileAccess.file_exists(new_chats.path_join(f)) and DirAccess.rename_absolute(old_chats.path_join(f), new_chats.path_join(f)) == OK:
				moved += 1
	_remove_tree(OLD_USER_DIR)
	return moved


static func _update_gitignore() -> void:
	var path := "res://.gitignore"
	if not FileAccess.file_exists(path):
		return
	var text := FileAccess.get_file_as_string(path)
	if not text.contains("addons/godot_pilot") or text.contains("addons/dradron"):
		return
	var added := PackedStringArray()
	for line in text.split("\n"):
		if line.contains("addons/godot_pilot"):
			added.append(line.strip_edges(false, true).replace("addons/godot_pilot", "addons/dradron"))
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(text.rstrip("\n") + "\n" + "\n".join(added) + "\n")
		f.close()


## Turns the old plugin off, then deletes its folder once it has shut down.
static func _retire_old_plugin(tree: SceneTree) -> void:
	if EditorInterface.is_plugin_enabled(OLD_PLUGIN):
		EditorInterface.set_plugin_enabled(OLD_PLUGIN, false)
	for i in 10:
		await tree.process_frame
	_remove_tree(OLD_ADDON_DIR)
	EditorInterface.get_resource_filesystem().scan()


static func _remove_tree(dir: String) -> void:
	if not (dir.begins_with("res://addons/") or dir.begins_with("user://")):
		return
	var da := DirAccess.open(dir)
	if da == null:
		return
	da.include_hidden = true
	for f in da.get_files():
		DirAccess.remove_absolute(dir.path_join(f))
	for d in da.get_directories():
		_remove_tree(dir.path_join(d))
	DirAccess.remove_absolute(dir)
