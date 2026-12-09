@tool
extends "tool_group.gd"
## Testing, exporting and terminal commands. Everything runs as a separate process with its
## output captured to a log file, so the editor stays responsive.

const TEST_TIMEOUT_MS := 300000
const EXPORT_TIMEOUT_MS := 900000


func get_tools() -> Array:
	return [
		_tool("run_tests", ToolBase.KIND_WRITE,
			"Run the project's unit tests headless with GUT or GdUnit4 (auto-detected from res://addons) and return the results.",
			{
				"framework": s_enum("Test framework (default auto).", ["auto", "gut", "gdunit4"]),
				"path": s_str("Test folder or file (default res://test, or res://tests)."),
				"timeout_seconds": s_int("Give up after this many seconds (default 300)."),
			},
			[], _run_tests),
		_tool("run_headless_script", ToolBase.KIND_WRITE,
			"Run a script that extends SceneTree or MainLoop in a separate headless Godot process (godot --headless -s <script>) and return its printed output. Good for quick experiments, data generation and checks.",
			{
				"path": s_str("res:// path of the script."),
				"args": s_arr("Extra arguments, readable with OS.get_cmdline_user_args()."),
				"timeout_seconds": s_int("Give up after this many seconds (default 60)."),
			},
			["path"], _run_headless_script),
		_tool("list_export_presets", ToolBase.KIND_READ,
			"List the export presets from Project > Export (name, platform, output path) and whether export templates are installed.",
			{}, [], _list_export_presets),
		_tool("export_project", ToolBase.KIND_WRITE,
			"Export the game with an export preset (needs the export templates installed). Can take several minutes.",
			{
				"preset": s_str("Export preset name."),
				"output": s_str("Output file, relative to the project folder (default: the preset's export path)."),
				"mode": s_enum("release (default), debug, or pack (.pck/.zip only).", ["release", "debug", "pack"]),
			},
			["preset"], _export_project),
		dangerous(_tool("run_shell_command", ToolBase.KIND_WRITE,
			"Run a terminal command in the project folder (cmd.exe on Windows, sh elsewhere) and return its output and exit code. For tools such as npm, python, blender or git commands not covered by the git tools. Godot itself only with --headless; use run_project to see the game.",
			{
				"command": s_str("Command line."),
				"timeout_seconds": s_int("Give up after this many seconds (default 120, max 600)."),
			},
			["command"], _run_shell_command)),
	]


func _result(r: Dictionary, extra: Dictionary = {}) -> Dictionary:
	var out := {"exit_code": r.code, "output": tail_text(str(r.output))}
	if r.timed_out:
		out["timed_out"] = true
	out.merge(extra)
	return ok(out)


func _run_tests(args: Dictionary) -> Dictionary:
	var fw := str(args.get("framework", "auto"))
	var has_gut := FileAccess.file_exists("res://addons/gut/gut_cmdln.gd")
	var has_gdunit := FileAccess.file_exists("res://addons/gdUnit4/bin/GdUnitCmdTool.gd")
	if fw == "auto":
		fw = "gut" if has_gut else ("gdunit4" if has_gdunit else "")
	if fw == "":
		return fail("No test framework found. Install GUT (res://addons/gut) or GdUnit4 (res://addons/gdUnit4) from the Asset Library.")
	var path := str(args.get("path", ""))
	if path == "":
		path = "res://tests" if DirAccess.dir_exists_absolute("res://tests") and not DirAccess.dir_exists_absolute("res://test") else "res://test"
	var err := check_path(path)
	if err != "":
		return fail(err)
	var cli: Array
	if fw == "gut":
		if not has_gut:
			return fail("GUT is not installed in res://addons/gut")
		cli = ["-s", "res://addons/gut/gut_cmdln.gd", "-gexit"]
		cli.append("-gtest=" + path if path.ends_with(".gd") else "-gdir=" + path)
		if DirAccess.dir_exists_absolute(path):
			cli.append("-ginclude_subdirs")
	else:
		if not has_gdunit:
			return fail("GdUnit4 is not installed in res://addons/gdUnit4")
		cli = ["-s", "res://addons/gdUnit4/bin/GdUnitCmdTool.gd", "--ignoreHeadlessMode", "-a", path]
	var r: Dictionary = await run_godot(cli, int(args.get("timeout_seconds", TEST_TIMEOUT_MS / 1000)) * 1000)
	return _result(r, {"framework": fw, "path": path, "passed": r.code == 0 and not r.timed_out})


func _run_headless_script(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not FileAccess.file_exists(path):
		return fail("Script not found: " + path)
	var bad := main_loop_script_error(path)
	if bad != "":
		return fail(bad)
	var cli: Array = ["-s", path]
	var extra: Array = args.get("args", []) if typeof(args.get("args")) == TYPE_ARRAY else []
	if not extra.is_empty():
		cli.append("--")
		for a in extra:
			cli.append(str(a))
	var timeout := clampi(int(args.get("timeout_seconds", 60)), 1, 600)
	return _result(await run_godot(cli, timeout * 1000))


func _list_export_presets(_args: Dictionary) -> Dictionary:
	var v := Engine.get_version_info()
	var version := "%d.%d.%d.%s" % [v.major, v.minor, v.patch, v.status] if int(v.patch) > 0 else "%d.%d.%s" % [v.major, v.minor, v.status]
	var templates := EditorInterface.get_editor_paths().get_data_dir().path_join("export_templates").path_join(version)
	var result := {"presets": [], "export_templates_installed": DirAccess.dir_exists_absolute(templates)}
	var cfg := ConfigFile.new()
	if cfg.load("res://export_presets.cfg") != OK:
		result["note"] = "No export presets yet. Add them in Project > Export."
		return ok(result)
	for section in cfg.get_sections():
		if not section.begins_with("preset.") or section.ends_with(".options"):
			continue
		result.presets.append({
			"name": cfg.get_value(section, "name", ""),
			"platform": cfg.get_value(section, "platform", ""),
			"export_path": cfg.get_value(section, "export_path", ""),
			"runnable": cfg.get_value(section, "runnable", false),
		})
	return ok(result)


func _export_project(args: Dictionary) -> Dictionary:
	var preset := str(args.preset)
	var cfg := ConfigFile.new()
	if cfg.load("res://export_presets.cfg") != OK:
		return fail("No export presets. Add one in Project > Export first.")
	var export_path := ""
	var found := false
	for section in cfg.get_sections():
		if section.begins_with("preset.") and not section.ends_with(".options") and str(cfg.get_value(section, "name", "")) == preset:
			found = true
			export_path = str(cfg.get_value(section, "export_path", ""))
	if not found:
		return fail("No export preset named '%s' (see list_export_presets)" % preset)
	var output := str(args.get("output", export_path))
	if output == "":
		return fail("The preset has no export path; pass output, e.g. \"build/game.exe\".")
	if output.begins_with("res://"):
		output = output.substr(6)
	if output.is_absolute_path() or output.contains(".."):
		return fail("Output must be a path inside the project folder, e.g. \"build/game.exe\".")
	var abs_out := ProjectSettings.globalize_path("res://").path_join(output)
	DirAccess.make_dir_recursive_absolute(abs_out.get_base_dir())
	var flag: String = {"release": "--export-release", "debug": "--export-debug", "pack": "--export-pack"}[str(args.get("mode", "release"))]
	var r: Dictionary = await run_godot([flag, preset, abs_out], EXPORT_TIMEOUT_MS)
	var exists := FileAccess.file_exists(abs_out)
	request_scan()
	var res := _result(r, {"output": abs_out, "created": exists})
	if not exists:
		res.ok = false
		res.error = "The export did not produce %s. Check the output (missing export templates are the usual cause)." % output
	return res


func _run_shell_command(args: Dictionary) -> Dictionary:
	var command := str(args.command).strip_edges()
	if command == "":
		return fail("Empty command")
	if windowed_godot_in_command(command):
		return fail("Not run: this starts Godot with a window. Extra Godot windows started from the terminal have crashed the graphics driver and closed the editor with them. Add --headless for tests and simulations, or use run_project / run_current_scene (then capture_viewport) to see the game.")
	var script := godot_script_in_command(command)
	if script != "":
		var bad := main_loop_script_error(script)
		if bad != "":
			return fail(bad + " Not run: Godot would stop and wait for someone to close an alert box. Use run_headless_script for scripts that extend SceneTree.")
	var timeout := clampi(int(args.get("timeout_seconds", 120)), 1, 600)
	return _result(await run_shell(command, timeout * 1000))


func group_title() -> String:
	return "Tests, export and terminal"


func is_relevant(_project_classes: Dictionary) -> bool:
	return FileAccess.file_exists("res://export_presets.cfg") or DirAccess.dir_exists_absolute("res://addons/gut") \
		or DirAccess.dir_exists_absolute("res://addons/gdUnit4")


# ---------------------------------------------------------------- script checks

## Why `godot -s <path>` would fail, or "" when the script can run that way. Godot reports a
## script that is not a SceneTree/MainLoop with a modal alert box (even with --headless),
## which blocks the process until someone clicks OK, so this is checked before starting it.
static func main_loop_script_error(path: String) -> String:
	if not FileAccess.file_exists(path):
		return "Script not found: %s." % path
	var re := RegEx.create_from_string("(?m)^\\s*extends\\s+([A-Za-z_][A-Za-z0-9_]*|\"[^\"]+\"|'[^']+')")
	var m := re.search(FileAccess.get_file_as_string(path))
	if m == null:
		return "%s has no extends line, so it is a RefCounted; godot -s needs a script that extends SceneTree or MainLoop (and calls quit() when done)." % path
	var base := m.get_string(1)
	if base.begins_with("\"") or base.begins_with("'"):
		return ""  # extends another script by path; let Godot decide
	if ClassDB.class_exists(base):
		if base == "MainLoop" or ClassDB.is_parent_class(base, "MainLoop"):
			return ""
		return "%s extends %s; godot -s needs a script that extends SceneTree or MainLoop (and calls quit() when done)." % [path, base]
	return ""  # a class_name from the project; not checked


## Godot flags that start no window (or quit before opening one).
const NO_WINDOW_FLAGS := ["--headless", "--version", "--help", "-h", "--import", "--export-release", "--export-debug",
	"--export-pack", "--doctool", "--dump-extension-api", "--dump-gdextension-interface"]


## True when a command starts the Godot executable with a window: a game, scene or editor
## outside the one Dradron runs in. Every such window is another OpenGL context, and several
## at once have crashed the NVIDIA driver (and the editor with it).
static func windowed_godot_in_command(command: String) -> bool:
	var token_re := RegEx.create_from_string("^\\s*(\"[^\"]*\"|'[^']*'|\\S+)")
	for part in RegEx.create_from_string("&&|\\|\\||[;&|\\n]").sub(command, "\n", true).split("\n", false):
		var segment := part.strip_edges()
		# `start "title" prog ...`, `call prog ...` and PowerShell's Start-Process run the next token.
		segment = RegEx.create_from_string("(?i)^(?:start(?:-process)?(?:\\s+\"[^\"]*\"(?=\\s+\\S))?|call)\\s+").sub(segment, "")
		var m := token_re.search(segment)
		if m == null:
			continue
		var exe := m.get_string(1).trim_prefix("\"").trim_suffix("\"").trim_prefix("'").trim_suffix("'")
		var name := exe.replace("\\", "/").get_file().to_lower()
		var is_godot := name.begins_with("godot") and (name.ends_with(".exe") or not name.contains(".")) \
			or RegEx.create_from_string("(?i)^[%$]\\{?godot\\w*[%}]?$").search(name) != null
		if not is_godot:
			continue
		var args := " " + segment.substr(m.get_end()).to_lower() + " "
		if args.contains("--display-driver headless"):
			continue
		var windowless := false
		for flag in NO_WINDOW_FLAGS:
			if RegEx.create_from_string("\\s%s[\\s=]" % flag).search(args) != null:
				windowless = true
				break
		if not windowless:
			return true
	return false


## The script a command starts with `godot ... -s <script>` / `--script <script>`, as a
## res:// or absolute path, or "" when the command does not run a script through Godot.
static func godot_script_in_command(command: String) -> String:
	var re := RegEx.create_from_string("(?i)godot[^\\s\"']*[\"']?\\s.*?(?:^|\\s)(?:-s|--script)\\s+[\"']?([^\\s\"']+\\.gd)")
	var m := re.search(command)
	if m == null:
		return ""
	var p := m.get_string(1).replace("\\", "/")
	if p.begins_with("res://") or p.is_absolute_path():
		return p
	return "res://" + p.trim_prefix("./")
