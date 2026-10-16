@tool
extends "tool_group.gd"
## Screenshots of the editor viewports or the running game, for vision-capable models.

const CAPTURE_TIMEOUT := 5.0


func get_tools() -> Array:
	return [
		_tool("capture_viewport", ToolBase.KIND_READ,
			"Take a PNG screenshot of the 2D editor viewport, the 3D editor viewport, or the running game. The image is returned to vision-capable models.",
			{
				"target": s_enum("What to capture (default \"auto\": the running game if any, else the editor viewport for the edited scene).", ["auto", "2d", "3d", "game"]),
				"max_size": s_int("Longest side in pixels; larger captures are scaled down (default 768, enough to read most UI; ask for more only for fine detail)."),
			},
			[], _capture_viewport),
	]


func _capture_viewport(args: Dictionary) -> Dictionary:
	var target := str(args.get("target", "auto"))
	var max_size := clampi(int(args.get("max_size", 768)), 64, 4096)
	if target == "auto":
		if EditorInterface.is_playing_scene():
			target = "game"
		elif scene_root() is Node3D:
			target = "3d"
		else:
			target = "2d"
	var img: Image = null
	match target:
		"2d":
			var vp := EditorInterface.get_editor_viewport_2d()
			if vp != null and vp.get_texture() != null:
				img = vp.get_texture().get_image()
		"3d":
			var vp3 := EditorInterface.get_editor_viewport_3d(0)
			if vp3 != null and vp3.get_texture() != null:
				img = vp3.get_texture().get_image()
		"game":
			var r := await _capture_game(max_size)
			if not r.ok:
				return r
			img = r.result
		_:
			return fail("Unknown target '%s'" % target)
	if img == null or img.is_empty():
		return fail("The %s viewport returned no image (is the editor running headless or minimized?)." % target)
	_fit(img, max_size)
	var png := img.save_png_to_buffer()
	var result := ok({"target": target, "width": img.get_width(), "height": img.get_height(), "bytes": png.size()})
	result["images"] = [{"data": Marshalls.raw_to_base64(png), "mime_type": "image/png"}]
	return result


func _capture_game(max_size: int) -> Dictionary:
	if not EditorInterface.is_playing_scene():
		return fail("The game is not running. Use run_project or run_current_scene first.")
	var dbg = plugin.get("debugger_plugin")
	if dbg == null or not dbg.request_capture(max_size):
		return fail("No active debug session. Make sure the DradronRuntime autoload is enabled (Project Settings > Globals) and the game was started from the editor.")
	var holder := {"data": null}
	var on_result := func(data: Dictionary) -> void: holder.data = data
	dbg.capture_received.connect(on_result)
	var deadline := Time.get_ticks_msec() + int(CAPTURE_TIMEOUT * 1000.0)
	while holder.data == null and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().process_frame
	dbg.capture_received.disconnect(on_result)
	if holder.data == null:
		return fail("The game did not answer the screenshot request within %d s." % int(CAPTURE_TIMEOUT))
	var img := Image.new()
	var err := img.load_png_from_buffer(Marshalls.base64_to_raw(holder.data.png))
	if err != OK:
		return fail("Could not decode the game screenshot")
	return ok(img)


static func _fit(img: Image, max_size: int) -> void:
	var w := img.get_width()
	var h := img.get_height()
	var longest := maxi(w, h)
	if longest <= max_size:
		return
	var s := float(max_size) / float(longest)
	img.resize(maxi(1, roundi(w * s)), maxi(1, roundi(h * s)), Image.INTERPOLATE_BILINEAR)


func group_title() -> String:
	return "Screenshots"


func is_core() -> bool:
	return true
