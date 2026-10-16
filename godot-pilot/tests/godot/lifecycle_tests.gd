@tool
extends RefCounted
## Plugin lifecycle and secret-handling tests:
## - disabling the plugin stops the bridge, removes the dock and the runtime autoload
## - re-enabling brings everything back
## - no API key or bridge token is ever written under res://
## Run with: node scripts/godot-test.mjs lifecycle_tests.gd

const Settings = preload("res://addons/godot_pilot/settings.gd")
const PLUGIN := "godot_pilot"
var FAKE_KEY := "sk-ant-test-%d-%d" % [randi(), Time.get_ticks_usec()]

var passes := 0
var failures: Array[String] = []
var tree: SceneTree


func run(plugin: EditorPlugin) -> void:
	# The plugin (which owns this object) is freed during the test; keep ourselves alive.
	Engine.set_meta("godot_pilot_lifecycle_test", self)
	tree = plugin.get_tree()
	for i in 10:
		await tree.process_frame
	while EditorInterface.get_resource_filesystem().is_scanning():
		await tree.process_frame
	print("\n=== GodotPilot lifecycle tests (Godot %s) ===" % Engine.get_version_info().string)

	# Use private ports so the tests never collide with a Godot editor you have open.
	Settings.set_value("bridge/port", 31000 + randi() % 8000)
	Settings.set_value("bridge/http_port", 41000 + randi() % 8000)
	plugin.restart_bridge()
	Settings.set_value("anthropic/api_key", FAKE_KEY)
	Settings.set_value("openai/api_key", FAKE_KEY + "-openai")
	var token := str(Settings.get_value("bridge/token"))
	var port := int(Settings.get_value("bridge/port"))
	var http_port := int(Settings.get_value("bridge/http_port"))
	# Exercise the tools and chat saving so anything that could leak a secret gets written.
	await plugin.executor.execute("create_scene", {"path": "res://secret_check.tscn", "root_type": "Node2D"}, "mcp")
	await plugin.executor.execute("save_scene", {}, "mcp")
	# A chat interrupted mid-task: the last reply asked for a tool that never returned.
	plugin.dock._new_chat()
	plugin.dock.agent.history = [
		{"role": "user", "content": [{"type": "text", "text": "remember the trumpet"}]},
		{"role": "assistant", "provider": "anthropic", "content": [
			{"type": "text", "text": "Working on it."},
			{"type": "tool_use", "id": "toolu_crash", "name": "list_files", "input": {}}]},
	]
	plugin.dock._chat_title = "restore test"
	plugin.dock._save_chat()
	var chat_file: String = "user://godot_pilot/chats/%s.json" % plugin.dock._chat_id
	var saved: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(chat_file))
	saved["in_progress"] = true  # as if Godot closed while the agent was running
	FileAccess.open(chat_file, FileAccess.WRITE).store_string(JSON.stringify(saved))

	print("\n-- enabled")
	check(EditorInterface.is_plugin_enabled(PLUGIN), "plugin enabled")
	check(await _port_open(port), "bridge accepts connections on %d" % port)
	check(await _port_open(http_port), "MCP HTTP endpoint accepts connections on %d" % http_port)
	check(_dock_present(), "dock present")
	check(_listening_on_loopback_only(port), "bridge is not reachable on other interfaces")

	print("\n-- disable")
	print("GODOT_PILOT_DISABLE_BEGIN")
	EditorInterface.set_plugin_enabled(PLUGIN, false)
	for i in 10:
		await tree.process_frame
	print("GODOT_PILOT_DISABLE_END")
	check(not EditorInterface.is_plugin_enabled(PLUGIN), "plugin disabled")
	check(not await _port_open(port), "bridge port closed")
	check(not await _port_open(http_port), "MCP HTTP port closed")
	check(not _dock_present(), "dock removed")
	check(not ProjectSettings.has_setting("autoload/GodotPilotRuntime"), "runtime autoload removed")
	check(not FileAccess.file_exists(Settings.discovery_file(port)), "discovery file removed")

	print("\n-- re-enable")
	EditorInterface.set_plugin_enabled(PLUGIN, true)
	for i in 10:
		await tree.process_frame
	check(EditorInterface.is_plugin_enabled(PLUGIN), "plugin enabled again")
	check(await _port_open(port), "bridge listening again")
	check(await _port_open(http_port), "MCP HTTP listening again")
	check(_dock_present(), "dock back")
	check(ProjectSettings.has_setting("autoload/GodotPilotRuntime"), "runtime autoload added on enable")

	print("\n-- the previous chat comes back")
	var new_dock: Control = null
	for n in EditorInterface.get_base_control().find_children("GodotPilot*", "VBoxContainer", true, false):
		if n.get_script() != null and str(n.get_script().resource_path).ends_with("chat_dock.gd"):
			new_dock = n
	if new_dock != null:
		var hist: Array = new_dock.agent.history
		check(hist.size() >= 2 and str(hist[0].content[0].text) == "remember the trumpet", "history restored after restart", hist.size())
		check(hist.size() == 3 and hist[2].content[0].type == "tool_result" and hist[2].content[0].is_error, "unfinished tool call closed as interrupted (chat stays valid)")
		var texts: Array = []
		for c in new_dock._messages.find_children("*", "RichTextLabel", true, false):
			texts.append((c as RichTextLabel).get_parsed_text())
		check(texts.any(func(t: String) -> bool: return t.contains("Godot closed while GodotPilot was working")), "user is told the task was interrupted", texts)
		var cont: Array = new_dock._messages.find_children("*", "Button", true, false).filter(func(b: Button) -> bool: return b.text == "Continue")
		check(cont.size() == 1, "with a Continue button")
		check(new_dock._prompt.placeholder_text == "Reply or ask a follow-up…", "ready to continue the conversation")

	print("\n-- secrets")
	ProjectSettings.save()
	var leaks := _scan("res://", [FAKE_KEY, token])
	check(leaks.is_empty(), "no API key or bridge token under res:// (incl. .godot)", leaks)
	var chats := _scan("user://godot_pilot", [FAKE_KEY, token])
	check(chats.is_empty(), "no secrets in saved chats", chats)

	# Leave the project as we found it (plugin enabled, autoload registered) for later suites.
	ProjectSettings.save()
	for i in 5:
		await tree.process_frame
	print("\n=== %d passed, %d failed ===" % [passes, failures.size()])
	for f in failures:
		print("FAILED: ", f)
	Engine.remove_meta("godot_pilot_lifecycle_test")
	tree.quit(1 if not failures.is_empty() else 0)


func check(cond: bool, what: String, detail: Variant = null) -> void:
	if cond:
		passes += 1
		print("  ok   ", what)
	else:
		failures.append(what + ("" if detail == null else "  -> " + str(detail)))
		print("  FAIL ", what, "" if detail == null else "  -> " + str(detail))


func _dock_present() -> bool:
	for n in EditorInterface.get_base_control().find_children("GodotPilot*", "VBoxContainer", true, false):
		if n.get_script() != null and str(n.get_script().resource_path).ends_with("chat_dock.gd"):
			return true
	return false


func _port_open(port: int, host: String = "127.0.0.1") -> bool:
	var peer := StreamPeerTCP.new()
	if peer.connect_to_host(host, port) != OK:
		return false
	var deadline := Time.get_ticks_msec() + 1500
	while Time.get_ticks_msec() < deadline:
		peer.poll()
		match peer.get_status():
			StreamPeerTCP.STATUS_CONNECTED:
				peer.disconnect_from_host()
				return true
			StreamPeerTCP.STATUS_ERROR, StreamPeerTCP.STATUS_NONE:
				return false
		await tree.process_frame
	return false


## The server binds 127.0.0.1, so binding the same port on all interfaces must still work for
## a non-loopback address only if it was not taken there. A simple proxy for "loopback only":
## connecting via a non-loopback local address fails.
func _listening_on_loopback_only(port: int) -> bool:
	for addr in IP.get_local_addresses():
		if addr.begins_with("127.") or addr == "::1" or addr.contains(":"):
			continue
		var peer := StreamPeerTCP.new()
		if peer.connect_to_host(addr, port) != OK:
			continue
		var deadline := Time.get_ticks_msec() + 800
		while Time.get_ticks_msec() < deadline:
			peer.poll()
			if peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
				return false
			if peer.get_status() != StreamPeerTCP.STATUS_CONNECTING:
				break
			OS.delay_msec(20)
		return true
	return true


func _scan(dir: String, needles: Array) -> Array:
	var hits: Array = []
	var da := DirAccess.open(dir)
	if da == null:
		return hits
	da.include_hidden = true
	for f in da.get_files():
		var path := dir.path_join(f)
		var data := FileAccess.get_file_as_bytes(path).get_string_from_utf8()
		for n in needles:
			if n != "" and data.contains(n):
				hits.append(path)
	for sub in da.get_directories():
		hits.append_array(_scan(dir.path_join(sub), needles))
	return hits
