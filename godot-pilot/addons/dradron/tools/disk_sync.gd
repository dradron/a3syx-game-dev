@tool
extends RefCounted
## Keeps the editor in step with open scenes and project.godot when a tool changes them on
## disk outside the editor (a terminal command, a headless Godot run, an export, a text edit).
## Otherwise Godot asks "Files have been modified outside Godot" every time its window gets
## focus, and saving from the editor would write its stale copy over the new file.

const PROJECT_FILE := "res://project.godot"

## Modified time of each scene file as the editor last saved or loaded it (via Dradron).
static var known_times := {}
## Write tools running right now: files may be half changed, and sync() follows.
static var tools_running := 0


## Godot's "Files have been modified outside Godot" dialog. Found by its layout (a list
## between two labels), since its title is translated.
static func disk_dialog() -> ConfirmationDialog:
	for c in EditorInterface.get_base_control().get_children():
		if c.get_class() != "ConfirmationDialog":
			continue
		for box in c.get_children():
			var kids := box.get_children() if box is VBoxContainer else []
			if kids.size() == 3 and kids[0] is Label and kids[1] is Tree and kids[2] is Label:
				return c
	return null


## Closes that dialog when it has nothing to say: Godot opens it when it gets focus while a
## tool is still changing files (sync() follows when the tool ends, and Godot checks again at
## the next focus), and after a later check finds nothing it empties the list but leaves the
## dialog open. Returns true if it was closed.
static func tidy_dialog() -> bool:
	var dialog := disk_dialog()
	if dialog == null or not dialog.visible:
		return false
	var tree: Tree = null
	for box in dialog.get_children():
		if box is VBoxContainer and box.get_child_count() == 3 and box.get_child(1) is Tree:
			tree = box.get_child(1)
	var listed := tree.get_root().get_child_count() if tree != null and tree.get_root() != null else 0
	if listed == 0 or tools_running > 0:
		dialog.hide()
		return true
	return false


## Called from EditorPlugin.scene_saved: the editor's copy matches the file.
static func note_saved(path: String) -> void:
	known_times[path] = FileAccess.get_modified_time(path)


## Modified times of the open scenes and project.godot, plus project.godot's text, taken
## before a tool runs.
static func snapshot() -> Dictionary:
	var times := {}
	for path in EditorInterface.get_open_scenes():
		if path.begins_with("res://") and FileAccess.file_exists(path):
			times[path] = FileAccess.get_modified_time(path)
	return {"times": times, "project_time": FileAccess.get_modified_time(PROJECT_FILE), "project_text": FileAccess.get_file_as_string(PROJECT_FILE)}


## Reloads what changed on disk since `before`. A scene tab with unsaved edits of its own is
## left alone (that is a real conflict, and Godot asks about it). Returns the files reloaded.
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
	# Opened while the tool ran, the dialog lists files that are now in step: close it and let
	# Godot check again, so it only comes back for changes Dradron did not make.
	var dialog := disk_dialog()
	if dialog != null and dialog.visible and tools_running == 0:
		dialog.hide()
		EditorInterface.get_base_control().get_parent().notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	return synced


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
