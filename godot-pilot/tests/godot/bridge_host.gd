@tool
extends RefCounted
## Keeps a headless editor running with the bridge on a test port so an external MCP client can
## drive it (see scripts/godot-test.mjs --e2e). The runner kills the editor when done.

const Settings = preload("res://addons/godot_pilot/settings.gd")


func run(plugin: EditorPlugin) -> void:
	for i in 10:
		await plugin.get_tree().process_frame
	while EditorInterface.get_resource_filesystem().is_scanning():
		await plugin.get_tree().process_frame
	var port := 0
	var token := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--bridge-port="):
			port = a.get_slice("=", 1).to_int()
		elif a.begins_with("--bridge-token="):
			token = a.get_slice("=", 1)
	Settings.set_value("bridge/port", port)
	Settings.set_value("bridge/token", token)
	Settings.set_value("bridge/write_token_file", false)
	var status: String = plugin.restart_bridge()
	print("GODOT_PILOT_BRIDGE_READY ", status)
