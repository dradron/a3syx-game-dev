@tool
extends RefCounted
## Real clipboard paste test (needs a window, so run with --windowed). The runner puts an
## image on the OS clipboard first; this presses Ctrl+V in the chat box like a user would.
##   node scripts/godot-test.mjs --windowed paste_tests.gd -- --shots-dir=<abs path>

var plugin: EditorPlugin
var passes := 0
var failures: Array[String] = []


func run(p: EditorPlugin) -> void:
	plugin = p
	var tree := plugin.get_tree()
	var out_dir := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots-dir="):
			out_dir = a.get_slice("=", 1)
	for i in 30:
		await tree.process_frame
	while EditorInterface.get_resource_filesystem().is_scanning():
		await tree.process_frame
	print("\n=== GodotPilot paste test (Godot %s) ===" % Engine.get_version_info().string)
	var dock: Control = plugin.dock
	dock._new_chat()
	var has_api := DisplayServer.has_method("clipboard_has_image")
	check(has_api, "this Godot version can read images from the clipboard")
	if has_api:
		check(DisplayServer.call("clipboard_has_image"), "the OS clipboard holds an image")
	# Press Ctrl+V in the focused chat box, through the normal input path.
	dock._prompt.grab_focus()
	await tree.process_frame
	var ev := InputEventKey.new()
	ev.keycode = KEY_V
	ev.physical_keycode = KEY_V
	ev.ctrl_pressed = true
	ev.pressed = true
	dock.get_viewport().push_input(ev)
	var up := ev.duplicate() as InputEventKey
	up.pressed = false
	dock.get_viewport().push_input(up)
	# The Windows fallback reads the clipboard in the background; give it a moment.
	var deadline := Time.get_ticks_msec() + 8000
	while dock._images.is_empty() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	check(dock._images.size() == 1, "Ctrl+V attached the clipboard image", dock._images.size())
	check(dock._attach_row.visible, "its thumbnail is shown above the input")
	check(dock._prompt.text == "", "no stray text was pasted into the box", dock._prompt.text)
	if dock._images.size() == 1:
		var tex: Texture2D = dock._images[0].texture
		check(tex.get_width() == 300 and tex.get_height() == 200, "image size kept (300x200)", [tex.get_width(), tex.get_height()])
	if out_dir != "":
		var win := EditorInterface.get_base_control().get_window()
		var img := win.get_texture().get_image()
		var r := Rect2i(dock.get_global_rect()).intersection(Rect2i(Vector2i.ZERO, img.get_size()))
		var crop := img.get_region(r)
		crop = crop.get_region(Rect2i(0, maxi(0, crop.get_height() - 230), crop.get_width(), mini(230, crop.get_height())))
		crop.save_png(out_dir.path_join("composer-pasted.png"))
		print("saved ", out_dir.path_join("composer-pasted.png"))
	print("\n=== %d passed, %d failed ===" % [passes, failures.size()])
	for f in failures:
		print("FAILED: ", f)
	tree.quit(1 if not failures.is_empty() else 0)


func check(cond: bool, what: String, detail: Variant = null) -> void:
	if cond:
		passes += 1
		print("  ok   ", what)
	else:
		failures.append(what + ("" if detail == null else "  -> " + str(detail)))
		print("  FAIL ", what, "" if detail == null else "  -> " + str(detail))
