@tool
extends RefCounted
## Captures README screenshots from a real (windowed) editor using the mock LLM server:
##   node scripts/godot-test.mjs --windowed --mock screenshots.gd -- --shots-dir=<abs path>

const Settings = preload("res://addons/godot_pilot/settings.gd")

var plugin: EditorPlugin
var tree: SceneTree
var out_dir := ""


func run(p: EditorPlugin) -> void:
	plugin = p
	tree = plugin.get_tree()
	var port := 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--mock-port="):
			port = a.get_slice("=", 1).to_int()
		elif a.begins_with("--shots-dir="):
			out_dir = a.get_slice("=", 1)
	DirAccess.make_dir_recursive_absolute(out_dir)
	var base := "http://127.0.0.1:%d" % port
	Settings.set_value("provider", "anthropic")
	Settings.set_value("anthropic/api_key", "test-key")
	Settings.set_value("anthropic/base_url", base)
	Settings.set_value("anthropic/model", "claude-sonnet-5-5")
	Settings.set_value("auto_approve", true)
	var win := EditorInterface.get_base_control().get_window()
	win.mode = Window.MODE_WINDOWED
	win.size = Vector2i(1720, 960)
	win.position = Vector2i(40, 40)
	await _frames(30)
	while EditorInterface.get_resource_filesystem().is_scanning():
		await tree.process_frame
	plugin.dock._refresh_models()

	# 1. A finished "make a player" conversation.
	var dock: Control = plugin.dock
	dock._new_chat()
	dock._send("Make a 2D player with WASD movement and a camera")
	# Mid-run: the activity line while the scene is running.
	await _until(func() -> bool: return dock._phase.begins_with("running run_current_scene"), 60000)
	await _frames(40)
	_save(_crop(win, dock), "dock-running.png")
	await _until(func() -> bool: return not dock.agent.running, 60000)
	EditorInterface.set_main_screen_editor("2D")
	await _frames(20)
	for c in dock._cards.values():
		if c.tool_name == "create_script":
			c._toggle()
	await _frames(20)
	_save(win.get_texture().get_image(), "editor.png")
	_save(_crop(win, dock), "dock-chat.png")
	# The composer, empty and with text ready to send.
	var full := _crop(win, dock)
	_save(full.get_region(Rect2i(0, full.get_height() - 150, full.get_width(), 150)), "composer-empty.png")
	dock._prompt.text = "Make the player jump with Space"
	dock._update_send_button()
	await _frames(10)
	full = _crop(win, dock)
	_save(full.get_region(Rect2i(0, full.get_height() - 150, full.get_width(), 150)), "composer-typed.png")
	dock._prompt.text = ""
	dock._update_send_button()

	# 2. An approval prompt.
	Settings.set_value("auto_approve", false)
	dock._new_chat()
	dock._send("make a sprite")
	var card: Variant = null
	await _until(func() -> bool:
		for c in dock._cards.values():
			if c.is_awaiting():
				card = c
				return true
		return false, 15000)
	await _frames(15)
	_save(_crop(win, dock), "dock-approval.png")
	for c in dock._cards.values():
		if is_instance_valid(c) and c.is_awaiting():
			c.resolve("reject")
	await _until(func() -> bool: return not dock.agent.running, 15000)

	# Grouped tool calls: collapsed, then expanded.
	Settings.set_value("auto_approve", true)
	dock._new_chat()
	dock._send("can you check the project files and clean up unused files")
	await _until(func() -> bool: return not dock.agent.running, 30000)
	await _frames(20)
	_save(_crop(win, dock), "dock-grouped.png")
	for c in dock._messages.get_children():
		if c.has_method("set_expanded"):
			c.set_expanded(true)
	await _frames(20)
	_save(_crop(win, dock), "dock-grouped-open.png")

	# Code blocks in a reply.
	dock._new_chat()
	dock._messages.add_user("how do I commit this?")
	var reply = dock._messages.add_assistant()
	reply.set_text("Run these from the repo folder:\n\n```bash\ngit add scripts/music_maker.gd assets/sfx/trumpet.wav\ngit status\ngit commit -m \"Music Maker: add trumpet\"\n```\n\nThen check `git log` to confirm.")
	await _frames(20)
	_save(_crop(win, dock), "dock-codeblock.png")

	# A comparison table, and the model picker popover open.
	dock._new_chat()
	dock._messages.add_user("compare the jump options")
	var table_reply = dock._messages.add_assistant()
	table_reply.set_text("Here's how the options compare:\n\n| Option | Feel | Effort |\n|---|---|---|\n| Fixed jump | Simple, predictable | Low |\n| Variable jump | Hold for higher | Medium |\n| Coyote time | Forgiving at edges | Low |\n\nI'd start with **variable jump**.")
	await _frames(20)
	dock._model_select.pressed.emit()
	await _frames(20)
	_save(_crop_with_popover(win, dock), "dock-table-picker.png")
	dock._model_select._close()

	# 3. Settings dialog, showing Claude subscription mode (with a placeholder account).
	Settings.set_value("provider", "claude_code")
	dock._settings_dialog.open()
	await _until(func() -> bool: return not dock._settings_dialog._cc_status.text.begins_with("Checking"), 20000)
	dock._settings_dialog._cc_status.text = "Signed in as you@example.com (Claude Max plan)."
	dock._settings_dialog._cc_signin.text = "Sign in again"
	await _frames(20)
	var dlg: Window = dock._settings_dialog
	_save(dlg.get_texture().get_image(), "settings.png")
	dlg.hide()

	print("screenshots written to ", out_dir)
	tree.quit(0)


func _crop(win: Window, c: Control) -> Image:
	var img := win.get_texture().get_image()
	var r := Rect2i(c.get_global_rect())
	r = r.intersection(Rect2i(Vector2i.ZERO, img.get_size()))
	return img.get_region(r)


## The dock plus some room to its left, so a popover that sticks out is visible too.
func _crop_with_popover(win: Window, c: Control) -> Image:
	var img := win.get_texture().get_image()
	var r := Rect2i(c.get_global_rect()).grow_side(SIDE_LEFT, 60)
	return img.get_region(r.intersection(Rect2i(Vector2i.ZERO, img.get_size())))


func _save(img: Image, file: String) -> void:
	var path := out_dir.path_join(file)
	img.save_png(path)
	print("saved ", path, " ", img.get_size())


func _frames(n: int) -> void:
	for i in n:
		await tree.process_frame


func _until(cond: Callable, timeout_ms: int) -> void:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while not cond.call() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
