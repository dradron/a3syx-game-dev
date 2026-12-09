@tool
extends "tool_group.gd"
## Running the game and reading its output.

const LogReader = preload("log_reader.gd")
const ToolExecutor = preload("tool_executor.gd")

const MAX_WAIT := 20.0


func get_tools() -> Array:
	return [
		_tool("run_project", ToolBase.KIND_WRITE,
			"Run the project's main scene, wait a few seconds, then return whether it is still running plus new output and errors.",
			{"wait_seconds": s_num("Seconds to let the game run before reporting (default 3, max 20).")},
			[], _run_project),
		_tool("run_current_scene", ToolBase.KIND_WRITE,
			"Run the edited scene (saved first), wait a few seconds, then return output and errors.",
			{"wait_seconds": s_num("Seconds to let the game run before reporting (default 3, max 20).")},
			[], _run_current_scene),
		_tool("stop_project", ToolBase.KIND_WRITE,
			"Stop the running game.",
			{}, [], _stop_project),
		_tool("get_output_log", ToolBase.KIND_READ,
			"Recent text from the editor Output panel (includes the running game's prints), the Debugger's error list, and the game's log file.",
			{
				"max_lines": s_int("Maximum Output panel lines to return (default 150)."),
				"errors_only": s_bool("Only return error and warning lines (default false)."),
			},
			[], _get_output_log),
	]


func _run_project(args: Dictionary) -> Dictionary:
	var main := str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if main == "":
		return fail("No main scene is set. Call set_main_scene first, or use run_current_scene.")
	return await _run(args, func() -> void: EditorInterface.play_main_scene())


func _run_current_scene(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	if root.scene_file_path == "":
		return fail("Save the scene first (save_scene with a path).")
	EditorInterface.save_scene()
	return await _run(args, func() -> void: EditorInterface.play_current_scene())


func _run(args: Dictionary, start: Callable) -> Dictionary:
	if EditorInterface.is_playing_scene():
		EditorInterface.stop_playing_scene()
		await plugin.get_tree().create_timer(0.5).timeout
	# Let a running filesystem scan finish first, so files written just before (new scenes,
	# imported assets) are registered and the game does not warn about unknown uids.
	var efs := EditorInterface.get_resource_filesystem()
	var scan_deadline := Time.get_ticks_msec() + 15000
	while efs != null and efs.is_scanning() and Time.get_ticks_msec() < scan_deadline:
		await plugin.get_tree().process_frame
	# Godot saves every open scene before it runs; a tab whose file is gone would stop the run
	# with a "Save Scene As" dialog.
	var closed := ToolExecutor.close_missing_scene_tabs()
	var before := LogReader.editor_log_text()
	start.call()
	var wait := clampf(float(args.get("wait_seconds", 3.0)), 0.5, MAX_WAIT)
	await plugin.get_tree().create_timer(wait).timeout
	var after := LogReader.editor_log_text()
	# The Output panel is usually cleared on play; otherwise keep only the new part.
	var new_text := after.substr(before.length()) if after.begins_with(before) else after
	var lines := LogReader.tail(new_text, 120)
	var result := {
		"running": EditorInterface.is_playing_scene(),
		"output": lines,
		"errors": LogReader.error_lines(new_text) + LogReader.debugger_errors(40, _recorded_errors()),
	}
	if LogReader.debugger_break() != "":
		result["paused_at_error"] = true
	if not closed.is_empty():
		result["closed_scene_tabs"] = closed
	return ok(result)


func _stop_project(_args: Dictionary) -> Dictionary:
	var was := EditorInterface.is_playing_scene()
	if was:
		EditorInterface.stop_playing_scene()
	return ok({"was_running": was})


func _get_output_log(args: Dictionary) -> Dictionary:
	var max_lines := int(args.get("max_lines", 150))
	var text := LogReader.editor_log_text()
	var errors_only: bool = args.get("errors_only", false)
	var result := {
		"running": EditorInterface.is_playing_scene(),
		"debugger_errors": LogReader.debugger_errors(60, _recorded_errors()),
	}
	if errors_only:
		result["output_errors"] = LogReader.error_lines(text)
	else:
		result["output"] = LogReader.tail(text, max_lines)
	var game_log := LogReader.game_log_tail(60)
	if game_log != "":
		result["game_log_file"] = game_log if not errors_only else "\n".join(LogReader.error_lines(game_log))
	return ok(result)


## Break errors recorded by the debugger plugin during the most recent run.
func _recorded_errors() -> Array:
	var dbg: Variant = plugin.get("debugger_plugin")
	return dbg.recent_errors.duplicate() if dbg != null else []


func group_title() -> String:
	return "Running the game"


func is_core() -> bool:
	return true
