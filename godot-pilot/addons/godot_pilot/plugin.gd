@tool
extends EditorPlugin
## GodotPilot entry point: registers settings and tools, adds the chat dock, starts the MCP bridge.

const Settings = preload("settings.gd")
const ToolRegistry = preload("tools/tool_registry.gd")
const ToolExecutor = preload("tools/tool_executor.gd")
const BridgeServer = preload("bridge/bridge_server.gd")
const MCPHttpServer = preload("bridge/mcp_http_server.gd")
const DebuggerPlugin = preload("runtime/debugger_plugin.gd")
const ChatDockScene = preload("ui/chat_dock.tscn")

const TOOL_GROUPS := [
	preload("tools/project_tools.gd"),
	preload("tools/file_tools.gd"),
	preload("tools/scene_tools.gd"),
	preload("tools/node_tools.gd"),
	preload("tools/script_tools.gd"),
	preload("tools/run_tools.gd"),
	preload("tools/vision_tools.gd"),
	preload("tools/git_tools.gd"),
	preload("tools/web_tools.gd"),
	preload("tools/node_ops_tools.gd"),
	preload("tools/scene_ops_tools.gd"),
	preload("tools/resource_tools.gd"),
	preload("tools/filesystem_tools.gd"),
	preload("tools/settings_tools.gd"),
	preload("tools/editor_tools.gd"),
	preload("tools/runtime_tools.gd"),
	preload("tools/tilemap_tools.gd"),
	preload("tools/animation_tools.gd"),
	preload("tools/build_tools.gd"),
	preload("tools/gridmap_tools.gd"),
	preload("tools/navigation_tools.gd"),
	preload("tools/shape_tools.gd"),
	preload("tools/animation_tree_tools.gd"),
	preload("tools/particles_tools.gd"),
	preload("tools/audio_tools.gd"),
	preload("tools/node_extra_tools.gd"),
	preload("tools/code_tools.gd"),
	preload("tools/import_tools.gd"),
	preload("tools/project_health_tools.gd"),
	preload("tools/export_preset_tools.gd"),
	preload("tools/csharp_tools.gd"),
	preload("tools/debugger_tools.gd"),
	preload("tools/runtime_extra_tools.gd"),
	preload("tools/threed_tools.gd"),
	preload("tools/physics_tools.gd"),
	preload("tools/git_extra_tools.gd"),
	preload("tools/asset_library_tools.gd"),
	preload("tools/multiplayer_tools.gd"),
	preload("tools/scaffold_tools.gd"),
	preload("tools/theme_tools.gd"),
	preload("tools/localization_tools.gd"),
	preload("tools/placeholder_art_tools.gd"),
	preload("tools/meta_tools.gd"),
]

const RUNTIME_AUTOLOAD := "GodotPilotRuntime"

var registry: RefCounted
var executor: RefCounted
var bridge: Node
## Built-in MCP-over-HTTP endpoint (used by "Claude subscription" mode and HTTP MCP clients).
var mcp_http: Node
var dock: Control
var debugger_plugin: EditorDebuggerPlugin
var _self_test: Object


func _enter_tree() -> void:
	Settings.register_all()
	registry = ToolRegistry.new()
	for group_script in TOOL_GROUPS:
		registry.register_group(group_script.new(self))
	executor = ToolExecutor.new(registry)

	debugger_plugin = DebuggerPlugin.new()
	add_debugger_plugin(debugger_plugin)

	bridge = BridgeServer.new()
	bridge.name = "GodotPilotBridge"
	bridge.setup(registry, executor)
	add_child(bridge)

	mcp_http = MCPHttpServer.new()
	mcp_http.name = "GodotPilotMcpHttp"
	mcp_http.setup(registry, executor)
	add_child(mcp_http)

	dock = ChatDockScene.instantiate()
	dock.name = "GodotPilot"
	dock.setup(self)
	add_control_to_dock(DOCK_SLOT_RIGHT_UR, dock)

	restart_bridge()
	_watch_for_updates()
	_maybe_run_self_test()


# ---------------------------------------------------------------- update guard
# Importing a new GodotPilot zip while the editor runs makes Godot hot-reload these scripts
# into the running plugin; work that was in progress (an agent run, a waiting tool) can then
# resume inside the replaced code and crash the editor. The plugin notices its own files
# changing and asks for an editor restart instead.

const WATCHED_FILES := ["plugin.cfg", "plugin.gd", "ui/chat_dock.gd", "agent/agent_loop.gd", "tools/tool_executor.gd"]

var _addon_stamp := ""
var _update_timer: Timer


func _watch_for_updates() -> void:
	_addon_stamp = addon_stamp()
	_update_timer = Timer.new()
	_update_timer.wait_time = 2.0
	_update_timer.timeout.connect(_check_for_update)
	add_child(_update_timer)
	_update_timer.start()


## Modification times of GodotPilot's key files; changes when a new version is installed.
func addon_stamp() -> String:
	var dir: String = get_script().resource_path.get_base_dir()
	var parts := PackedStringArray()
	for f in WATCHED_FILES:
		parts.append(str(FileAccess.get_modified_time(dir.path_join(f))))
	return ",".join(parts)


func _check_for_update() -> void:
	if _addon_stamp == "" or addon_stamp() == _addon_stamp:
		return
	_update_timer.stop()
	push_warning("GodotPilot: its files changed on disk (new version installed?). Restart the editor to load it safely.")
	if dock != null and dock.has_method("on_addon_updated"):
		dock.on_addon_updated()


func _exit_tree() -> void:
	if dock != null:
		dock.shutdown()
		remove_control_from_docks(dock)
		dock.queue_free()
		dock = null
	if bridge != null:
		bridge.stop()
		bridge.queue_free()
		bridge = null
	if mcp_http != null:
		mcp_http.stop()
		mcp_http.queue_free()
		mcp_http = null
	if debugger_plugin != null:
		remove_debugger_plugin(debugger_plugin)
		debugger_plugin = null
	if executor != null:
		executor.approval_handler = Callable()
		executor = null
	if registry != null:
		registry.clear()
		registry = null


func _enable_plugin() -> void:
	var runtime_path: String = get_script().resource_path.get_base_dir().path_join("runtime/pilot_runtime.gd")
	if not ProjectSettings.has_setting("autoload/" + RUNTIME_AUTOLOAD):
		add_autoload_singleton(RUNTIME_AUTOLOAD, runtime_path)


func _disable_plugin() -> void:
	if ProjectSettings.has_setting("autoload/" + RUNTIME_AUTOLOAD):
		remove_autoload_singleton(RUNTIME_AUTOLOAD)


## (Re)starts the bridge with the current settings. Returns the status line.
func restart_bridge() -> String:
	if bridge == null:
		return "stopped"
	if not bool(Settings.get_value("bridge/enabled")):
		bridge.stop()
		mcp_http.stop()
		return bridge.get_status()
	var token := str(Settings.get_value("bridge/token"))
	bridge.start(int(Settings.get_value("bridge/port")), token)
	mcp_http.start(int(Settings.get_value("bridge/http_port")), token)
	return bridge.get_status()


## Development hook: `godot --editor --path <project> -- --godot-pilot-test=res://tests/x.gd`
## loads that script and calls run(plugin). The test script decides when to quit.
func _maybe_run_self_test() -> void:
	if Engine.has_meta("godot_pilot_self_test_started"):
		return  # the plugin was re-enabled during a test run
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--godot-pilot-test="):
			var path := arg.get_slice("=", 1)
			var script: Script = load(path)
			if script == null or not script.can_instantiate():
				printerr("GodotPilot: test script missing or invalid: ", path)
				get_tree().quit(2)
				return
			Engine.set_meta("godot_pilot_self_test_started", true)
			_self_test = script.new()
			_self_test.call_deferred("run", self)
			return
