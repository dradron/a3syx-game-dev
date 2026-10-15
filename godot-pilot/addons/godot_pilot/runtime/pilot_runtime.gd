extends Node
## Autoload added by GodotPilot while the plugin is enabled. It does nothing unless the game
## was started from the editor with the debugger attached; then it answers screenshot requests
## sent by the editor (see debugger_plugin.gd). It is inert in exported games.

const CAPTURE := "godot_pilot"


func _ready() -> void:
	if EngineDebugger.is_active() and not EngineDebugger.has_capture(CAPTURE):
		EngineDebugger.register_message_capture(CAPTURE, _on_message)


func _exit_tree() -> void:
	if EngineDebugger.is_active() and EngineDebugger.has_capture(CAPTURE):
		EngineDebugger.unregister_message_capture(CAPTURE)


func _on_message(message: String, data: Array) -> bool:
	if message.trim_prefix(CAPTURE + ":") == "capture":
		var max_size: int = int(data[0]) if data.size() > 0 else 1024
		_capture.call_deferred(max_size)
		return true
	return false


func _capture(max_size: int) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	if img == null or img.is_empty():
		EngineDebugger.send_message(CAPTURE + ":capture_result", ["", 0, 0])
		return
	var longest := maxi(img.get_width(), img.get_height())
	if longest > max_size:
		var s := float(max_size) / float(longest)
		img.resize(maxi(1, roundi(img.get_width() * s)), maxi(1, roundi(img.get_height() * s)), Image.INTERPOLATE_BILINEAR)
	var png := img.save_png_to_buffer()
	EngineDebugger.send_message(CAPTURE + ":capture_result", [Marshalls.raw_to_base64(png), img.get_width(), img.get_height()])
