@tool
extends EditorDebuggerPlugin
## Editor side of the runtime channel: asks the running game for screenshots and receives them.
## Also remembers the error a run stopped at: the debugger only shows it while the game is
## paused (Godot 4.3 never adds it to the Errors list), so "Fix errors" after stopping the game
## would otherwise find nothing.

signal capture_received(data: Dictionary)

const CAPTURE := "godot_pilot"
const LogReader = preload("../tools/log_reader.gd")

## Errors the game stopped at during the current or most recent run.
var recent_errors: Array[String] = []


func _has_capture(prefix: String) -> bool:
	return prefix == CAPTURE


var _next_id := 0
var _replies := {}  # request id -> Dictionary


## Sends a request to the running game and waits for its reply (see pilot_runtime.gd).
## Returns { ok, error, ... }.
func request(method: String, args: Dictionary, timeout_ms: int = 15000) -> Dictionary:
	var session: EditorDebuggerSession = null
	for s: EditorDebuggerSession in get_sessions():
		if s.is_active():
			session = s
	if session == null:
		return {"ok": false, "error": "The game is not running. Start it with run_project or run_current_scene first."}
	_next_id += 1
	var id := _next_id
	session.send_message(CAPTURE + ":request", [id, method, JSON.stringify(args)])
	var tree := Engine.get_main_loop() as SceneTree
	var deadline := Time.get_ticks_msec() + timeout_ms
	while not _replies.has(id) and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	if not _replies.has(id):
		return {"ok": false, "error": "The game did not answer in time. Is the GodotPilotRuntime autoload enabled, and is the game paused at an error?"}
	var r: Dictionary = _replies[id]
	_replies.erase(id)
	return r


func _capture(message: String, data: Array, _session_id: int) -> bool:
	if message.ends_with(":reply") and data.size() >= 2:
		var parsed: Variant = JSON.parse_string(str(data[1]))
		_replies[int(data[0])] = parsed if typeof(parsed) == TYPE_DICTIONARY else {"ok": false, "error": "bad reply"}
		return true
	if message.ends_with("capture_result"):
		capture_received.emit({
			"png": str(data[0]) if data.size() > 0 else "",
			"width": int(data[1]) if data.size() > 1 else 0,
			"height": int(data[2]) if data.size() > 2 else 0,
		})
		return true
	return false


func _setup_session(session_id: int) -> void:
	var session := get_session(session_id)
	if session == null:
		return
	session.started.connect(func() -> void: recent_errors.clear())
	session.breaked.connect(func(_can_debug: bool) -> void: _record_break())


func _record_break() -> void:
	# The Stack Trace panel is filled in over the next frames.
	var tree := Engine.get_main_loop() as SceneTree
	for i in 6:
		await tree.process_frame
	var text := LogReader.debugger_break()
	if text != "" and not text in recent_errors:
		recent_errors.append(text)


## Sends a capture request to the first active game session. Returns false if none is running.
func request_capture(max_size: int) -> bool:
	for session: EditorDebuggerSession in get_sessions():
		if session.is_active():
			session.send_message(CAPTURE + ":capture", [max_size])
			return true
	return false
