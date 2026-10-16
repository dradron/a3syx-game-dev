@tool
extends EditorPlugin
## Installer that moves a project from GodotPilot to Dradron (the plugin's new name).
##
## It ships as res://addons/godot_pilot inside GodotPilot-to-Dradron-<version>.zip, so the
## "Install update..." button of an installed GodotPilot accepts it. Once enabled it unpacks the
## bundled dradron.zip into res://addons/dradron and turns Dradron on. Dradron then copies the
## settings and saved chats, replaces the autoload and deletes this folder (migration.gd).

const PAYLOAD := "dradron.zip"
const PREFIX := "addons/dradron/"


func _enter_tree() -> void:
	if DisplayServer.get_name() == "headless":
		return
	_install.call_deferred()


func _install() -> void:
	var zip := ZIPReader.new()
	var payload: String = get_script().resource_path.get_base_dir().path_join(PAYLOAD)
	if zip.open(payload) != OK:
		push_error("Dradron installer: %s is missing." % payload)
		return
	for entry in zip.get_files():
		if not entry.begins_with(PREFIX) or entry.ends_with("/") or entry.contains(".."):
			continue
		var path := "res://" + entry
		DirAccess.make_dir_recursive_absolute(path.get_base_dir())
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f != null:
			f.store_buffer(zip.read_file(entry))
			f.close()
	zip.close()
	var efs := EditorInterface.get_resource_filesystem()
	efs.scan()
	await get_tree().process_frame
	while efs.is_scanning():
		await get_tree().process_frame
	EditorInterface.set_plugin_enabled("dradron", true)
