@tool
extends RefCounted
## Keeps the editor in step with open scenes, open scripts and project.godot when a tool
## changes them on disk outside the editor (a terminal command, a headless Godot run, an
## export, a text edit). Otherwise Godot asks "Files have been modified outside Godot" every
## time its window gets focus, and saving from the editor would write its stale copy over the
## new file.

const PROJECT_FILE := "res://project.godot"
const AUTO_RELOAD := "text_editor/behavior/files/auto_reload_scripts_on_external_change"

## Modified time of each scene file as the editor last saved or loaded it (via Dradron).
static var known_times := {}
## Write tools running right now: files may be half changed, and sync() follows.
static var tools_running := 0


## Godot's "Files have been modified outside Godot" dialog for scenes and project.godot.
static func disk_dialog() -> ConfirmationDialog:
	return _find_disk_dialog(EditorInterface.get_base_control())


## The Script editor's own dialog of that name, for open scripts.
static func script_dialog() -> ConfirmationDialog:
	return _find_disk_dialog(EditorInterface.get_script_editor())


## Found by its layout (a list of files with labels), since its title is translated.
static func _find_disk_dialog(parent: Node) -> ConfirmationDialog:
	if parent == null:
		return null
	for c in parent.get_children():
		if c.get_class() == "ConfirmationDialog" and _file_list(c) != null:
			return c
	return null


## Godot 4.4+: label, list, label. Godot 4.3: label, label, list in the Script editor, and
## label, list in the editor's own dialog (also recognised by its "Reload" button, as that
## shape is common).
static func _file_list(dialog: Node) -> Tree:
	for box in dialog.get_children():
		if not box is VBoxContainer or box.get_child_count() < 2 or box.get_child_count() > 3:
			continue
		var tree: Tree = null
		var labels := 0
		for c in box.get_children():
			if c is Tree:
				tree = c
			elif c is Label:
				labels += 1
		if tree == null or labels != box.get_child_count() - 1:
			continue
		if labels == 2 or (dialog as ConfirmationDialog).get_ok_button().text.to_lower().contains("reload"):
			return tree
	return null


## Closes these dialogs when they have nothing to say: Godot opens one when it gets focus while
## a tool is still changing files (sync() follows when the tool ends, and Godot checks again at
## the next focus), and after a later check finds nothing it empties the list but leaves the
## dialog open. Returns true if one was closed.
static func tidy_dialog() -> bool:
	var closed := false
	for dialog in [disk_dialog(), script_dialog()]:
		if dialog == null or not dialog.visible:
			continue
		var tree := _file_list(dialog)
		var listed := tree.get_root().get_child_count() if tree != null and tree.get_root() != null else 0
		if listed == 0 or tools_running > 0:
			dialog.hide()
			closed = true
	return closed


## Called from EditorPlugin.scene_saved: the editor's copy matches the file.
static func note_saved(path: String) -> void:
	known_times[path] = FileAccess.get_modified_time(path)


## Modified times of the open scenes, open scripts and project.godot, plus project.godot's
## text, taken before a tool runs.
static func snapshot() -> Dictionary:
	var times := {}
	for path in EditorInterface.get_open_scenes():
		if path.begins_with("res://") and FileAccess.file_exists(path):
			times[path] = FileAccess.get_modified_time(path)
	return {"times": times, "scripts": _open_script_times(), "project_time": FileAccess.get_modified_time(PROJECT_FILE), "project_text": FileAccess.get_file_as_string(PROJECT_FILE)}


static func _open_script_times() -> Dictionary:
	var times := {}
	var se := EditorInterface.get_script_editor()
	if se == null:
		return times
	for scr in se.get_open_scripts():
		if scr != null and scr.resource_path.begins_with("res://") and not scr.resource_path.contains("::") and FileAccess.file_exists(scr.resource_path):
			times[scr.resource_path] = FileAccess.get_modified_time(scr.resource_path)
	return times


## Reloads what changed on disk since `before`. A tab with unsaved edits of its own is left
## alone (that is a real conflict, and Godot asks about it). Returns the files reloaded.
static func sync(before: Dictionary) -> PackedStringArray:
	var synced := PackedStringArray()
	var unsaved := PackedStringArray()
	if EditorInterface.has_method("get_unsaved_scenes"):
		unsaved = EditorInterface.call("get_unsaved_scenes")
	for path: String in before.times:
		if not FileAccess.file_exists(path) or not path in EditorInterface.get_open_scenes():
			continue
		var now := FileAccess.get_modified_time(path)
		if now == before.times[path] or known_times.get(path, -1) == now:
			continue  # unchanged, or saved by the editor itself
		if not EditorInterface.has_method("get_unsaved_scenes") or path in unsaved:
			continue
		EditorInterface.reload_scene_from_path(path)
		known_times[path] = now
		synced.append(path)
	if FileAccess.get_modified_time(PROJECT_FILE) != before.project_time:
		apply_project_file(str(before.project_text))
		synced.append(PROJECT_FILE)
	var scripts: Dictionary = before.get("scripts", {})
	var changed_scripts := PackedStringArray()
	for path: String in scripts:
		if FileAccess.file_exists(path) and FileAccess.get_modified_time(path) != scripts[path]:
			changed_scripts.append(path)
	if not changed_scripts.is_empty():
		reload_script_tabs()
		synced.append_array(changed_scripts)
	# Opened while the tool ran, a dialog lists files that are now in step: close it and let
	# Godot check again, so it only comes back for changes Dradron did not make.
	var dialog := disk_dialog()
	if dialog != null and dialog.visible and tools_running == 0:
		dialog.hide()
		EditorInterface.get_base_control().get_parent().notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	if tools_running == 0:
		tidy_dialog()
	return synced


## Has the Script editor reload open scripts that changed on disk, as it does by itself when
## "Auto Reload Scripts on External Change" is on (here only for this check, the user's
## setting is kept). Tabs with unsaved edits are not reloaded; Godot asks about those.
static func reload_script_tabs() -> void:
	var se := EditorInterface.get_script_editor()
	if se == null:
		return
	var settings := EditorInterface.get_editor_settings()
	var had: Variant = settings.get_setting(AUTO_RELOAD) if settings.has_setting(AUTO_RELOAD) else true
	if had != true:
		settings.set_setting(AUTO_RELOAD, true)
	se.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)  # the Script editor's check for changed files
	if had != true:
		settings.set_setting(AUTO_RELOAD, had)


## Loads project.godot as changed on disk into the editor's ProjectSettings (like Godot's own
## "Reload from disk"), then saves, so the editor's copy and the file agree again.
## `previous_text` is the file before the change: settings removed from it are reset.
static func apply_project_file(previous_text: String) -> void:
	var now := ConfigFile.new()
	if now.load(PROJECT_FILE) != OK:
		return
	var present := {}
	for section in now.get_sections():
		if section == "":
			continue
		for key in now.get_section_keys(section):
			var setting := section + "/" + key
			present[setting] = true
			var value: Variant = now.get_value(section, key)
			var current: Variant = ProjectSettings.get_setting(setting) if ProjectSettings.has_setting(setting) else null
			if typeof(current) != typeof(value) or current != value:
				ProjectSettings.set_setting(setting, value)
	var old := ConfigFile.new()
	if old.parse(previous_text) == OK:
		for section in old.get_sections():
			if section == "":
				continue
			for key in old.get_section_keys(section):
				var setting := section + "/" + key
				if not present.has(setting) and ProjectSettings.has_setting(setting):
					ProjectSettings.set_setting(setting, null)
	ProjectSettings.save()
