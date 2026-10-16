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
var _pending := {}  # request ids still awaited; late replies to abandoned requests are dropped
## Incremented every time a session stops in the debugger (breakpoint, step, break, error), so
## callers can wait for the next stop after pressing a debugger button.
var break_count := 0

const PAUSED_ERROR := "The game is paused in the debugger (breakpoint, step or error), so it cannot answer. Use debug_get_state to inspect it and debug_continue to resume."


## The active game session, or null when nothing runs.
func active_session() -> EditorDebuggerSession:
	var session: EditorDebuggerSession = null
	for s: EditorDebuggerSession in get_sessions():
		if s.is_active():
			session = s
	return session


## Sends a request to the running game and waits for its reply (see pilot_runtime.gd).
## Returns { ok, error, ... }.
func request(method: String, args: Dictionary, timeout_ms: int = 15000) -> Dictionary:
	var session := active_session()
	if session == null:
		return {"ok": false, "error": "The game is not running. Start it with run_project or run_current_scene first."}
	# A game stopped in its debug loop only processes debugger commands.
	if session.is_breaked():
		return {"ok": false, "error": PAUSED_ERROR}
	_next_id += 1
	var id := _next_id
	_pending[id] = true
	session.send_message(CAPTURE + ":request", [id, method, JSON.stringify(args)])
	var tree := Engine.get_main_loop() as SceneTree
	var deadline := Time.get_ticks_msec() + timeout_ms
	var error := ""
	while not _replies.has(id):
		if Time.get_ticks_msec() >= deadline:
			error = "The game did not answer in time. Is the GodotPilotRuntime autoload enabled?"
		elif not session.is_active():
			error = "The game stopped before answering."
		elif session.is_breaked():
			error = PAUSED_ERROR
		if error != "":
			_pending.erase(id)
			return {"ok": false, "error": error}
		await tree.process_frame
	_pending.erase(id)
	var r: Dictionary = _replies[id]
	_replies.erase(id)
	return r


func _capture(message: String, data: Array, _session_id: int) -> bool:
	if message.ends_with(":reply") and data.size() >= 2:
		var parsed: Variant = JSON.parse_string(str(data[1]))
		if _pending.has(int(data[0])):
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
	session.breaked.connect(_on_breaked)


func _on_breaked(_can_debug: bool) -> void:
	break_count += 1
	_record_break()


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
