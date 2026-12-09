@tool
extends Node
## Voice input without Windows' "online speech recognition" setting. A private Edge or Chrome
## window (its own profile, so the user's browser is never touched) opens Dradron's voice page
## (voice.html, served by the MCP HTTP server) off-screen. The browser's speech recognition
## turns speech into text and posts it back with the microphone level. The microphone is
## allowed up front for that profile (--use-fake-ui-for-media-stream), so no prompt appears.

signal transcript(final_text: String, interim: String)
signal level(value: float)
signal finished(final_text: String, error: String)

const ToolGroup = preload("../tools/tool_group.gd")
const Settings = preload("../settings.gd")

var server: Node = null
var active := false
var _pid := 0
var _final := ""
var _error := ""
var _ended := false


## Path of a Chromium browser with speech recognition (Edge first: always on Windows), or "".
static func find_browser() -> String:
	var candidates: Array[String] = []
	match OS.get_name():
		"Windows":
			for base in [OS.get_environment("ProgramFiles(x86)"), OS.get_environment("ProgramFiles"), OS.get_environment("LOCALAPPDATA")]:
				if base != "":
					candidates.append(base.path_join("Microsoft/Edge/Application/msedge.exe"))
					candidates.append(base.path_join("Google/Chrome/Application/chrome.exe"))
		"macOS":
			candidates = ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"]
		_:
			candidates = ["/usr/bin/google-chrome", "/usr/bin/google-chrome-stable", "/usr/bin/microsoft-edge", "/usr/bin/chromium", "/usr/bin/chromium-browser"]
	for c in candidates:
		if FileAccess.file_exists(c):
			return c
	return ""


## Starts listening. Returns "" on success, otherwise why it could not start.
func start(p_server: Node) -> String:
	if active:
		return ""
	server = p_server
	if server == null or not server.is_listening():
		return "Voice input needs Dradron's local server; turn on the bridge in Settings > MCP."
	var exe := find_browser()
	if exe == "":
		return "no-browser"
	var key := Crypto.new().generate_random_bytes(16).hex_encode()
	server.voice_key = key
	server.voice_stop = false
	server.voice_lang = str(Settings.get_value("ui/voice_language"))
	if not server.voice_event.is_connected(_on_event):
		server.voice_event.connect(_on_event)
	_final = ""
	_error = ""
	_ended = false
	var url: String = str(server.get_url()).trim_suffix("/mcp") + "/voice?key=" + key
	var profile := OS.get_cache_dir().path_join("dradron/voice_browser")
	DirAccess.make_dir_recursive_absolute(profile)
	_pid = OS.create_process(exe, PackedStringArray([
		"--app=" + url,
		"--user-data-dir=" + profile,
		"--use-fake-ui-for-media-stream",   # this private profile may use the microphone
		"--window-size=320,140",
		"--window-position=-4000,-4000",     # off-screen
		"--no-first-run", "--no-default-browser-check", "--disable-sync",
		# Keep the off-screen page treated as visible, so it keeps listening.
		"--disable-features=CalculateNativeWinOcclusion",
		"--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding",
	]), false)
	if _pid <= 0:
		server.voice_key = ""
		return "Could not start %s." % exe.get_file()
	active = true
	_refocus_editor()
	return ""


## Stops listening; `finished` follows once the last words are in.
func stop() -> void:
	if not active:
		return
	server.voice_stop = true
	var deadline := Time.get_ticks_msec() + 2500
	while not _ended and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	_finish()


func _finish() -> void:
	if not active:
		return
	active = false
	ToolGroup.kill_tree(_pid)
	_pid = 0
	if server != null:
		server.voice_key = ""
	finished.emit(_final, _error)


func _on_event(ev: Dictionary) -> void:
	match str(ev.get("type", "")):
		"text":
			_final = str(ev.get("final", ""))
			transcript.emit(_final, str(ev.get("interim", "")))
		"level":
			level.emit(float(ev.get("level", 0.0)))
		"error":
			_error = str(ev.get("text", "Voice input failed."))
			_finish()
		"ended":
			_final = str(ev.get("final", _final))
			_ended = true


## The new browser window takes focus; give it back to the editor (a few times, as the window
## may appear late). Timer callbacks are dropped safely if this node is freed meanwhile.
func _refocus_editor() -> void:
	for i in 3:
		get_tree().create_timer(0.6 * (i + 1)).timeout.connect(DisplayServer.window_move_to_foreground)


func _exit_tree() -> void:
	if active:
		ToolGroup.kill_tree(_pid)
		active = false
