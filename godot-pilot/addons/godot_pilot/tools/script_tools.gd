@tool
extends "tool_group.gd"
## Creating, attaching and validating GDScript files.

const TEMPLATES := ["default", "empty", "topdown_2d", "platformer_2d", "character_3d"]
const CHECK_TIMEOUT_MS := 30000


func get_tools() -> Array:
	return [
		_tool("create_script", ToolBase.KIND_WRITE,
			"Create a GDScript file from a template, or with the exact content you pass. Optionally attach it to a node in the same step.",
			{
				"path": s_str("res:// path ending in .gd."),
				"extends": s_str("Base class (default \"Node\"; ignored when content is given)."),
				"template": s_enum("Template when no content is given (default \"default\"): topdown_2d / platformer_2d give WASD/arrow movement for CharacterBody2D.", TEMPLATES),
				"class_name": s_str("Optional class_name to declare."),
				"content": s_str("Full script source. Overrides extends/template."),
				"attach_to": s_str("Node path to attach the new script to (optional)."),
				"overwrite": s_bool("Replace an existing file (default false)."),
			},
			["path"], _create_script),
		_tool("attach_script", ToolBase.KIND_WRITE,
			"Attach an existing script to a node in the edited scene.",
			{"node_path": s_str("Node path."), "script_path": s_str("res:// path of the script.")},
			["node_path", "script_path"], _attach_script),
		_tool("validate_script", ToolBase.KIND_READ,
			"Parse a GDScript with Godot's compiler and return errors with line numbers. Pass a path to check a file, or source to check unsaved code.",
			{
				"path": s_str("res:// path of a .gd file."),
				"source": s_str("Script source to check instead of a file."),
			},
			[], _validate_script),
	]


# ---------------------------------------------------------------- create / attach

func _create_script(args: Dictionary) -> Dictionary:
	var path: String = args.path
	var err := check_path(path, true)
	if err != "":
		return fail(err)
	if path.get_extension() != "gd":
		return fail("Script path must end with .gd")
	if FileAccess.file_exists(path) and not args.get("overwrite", false):
		return fail("%s already exists. Use write_file to change it, or pass overwrite=true." % path)
	var source := str(args.get("content", ""))
	if source == "":
		var base := str(args.get("extends", "Node"))
		if not ClassDB.class_exists(base) and not JsonConvert.class_inherits(base, "Object"):
			return fail("Unknown base class '%s'" % base)
		source = build_template(str(args.get("template", "default")), base, str(args.get("class_name", "")))
	var werr := write_text_undoable(path, source, "Create " + path.get_file())
	if werr != OK:
		return fail("Writing %s failed: %s" % [path, error_string(werr)])
	var result := {"path": path, "lines": source.count("\n") + 1}
	var check := await _run_check(path)
	result["valid"] = check.valid
	if not check.valid:
		result["errors"] = check.errors
	if args.has("attach_to") and str(args.attach_to) != "":
		if not check.valid:
			result["attached"] = false
			return fail("Script was created but has errors, so it was not attached.", result)
		var attach: Dictionary = await _attach(str(args.attach_to), path, true)
		if not attach.ok:
			return fail("Script created, but attaching failed: " + attach.error, result)
		result["attached_to"] = attach.result.node_path
	return ok(result)


func _attach_script(args: Dictionary) -> Dictionary:
	return await _attach(str(args.node_path), str(args.script_path))


func _attach(node_path_str: String, script_path: String, already_checked: bool = false) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node := find_node(node_path_str)
	if node == null:
		return node_not_found(node_path_str)
	var err := check_path(script_path)
	if err != "":
		return fail(err)
	if not ResourceLoader.exists(script_path):
		return fail("Script not found: " + script_path)
	var script := load(script_path) as Script
	if script == null:
		return fail("%s is not a script" % script_path)
	# can_instantiate() is always false for non-@tool scripts inside the editor, so ask the compiler.
	if script is GDScript and not already_checked:
		var check := await _run_check(script_path)
		if not check.valid:
			return fail("%s has errors and cannot be attached." % script_path, {"errors": check.errors})
	var base := script.get_instance_base_type()
	if base != &"" and not node.is_class(base):
		return fail("%s extends %s, but %s is a %s" % [script_path, base, node.name, node.get_class()])
	var ur := undo_redo()
	ur.create_action("GodotPilot: Attach %s to %s" % [script_path.get_file(), node.name], UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(node, "set_script", script)
	ur.add_undo_method(node, "set_script", node.get_script())
	ur.commit_action()
	return ok({"node_path": node_path(node), "script": script_path})


static func build_template(template: String, base: String, cls: String) -> String:
	var header := "extends %s\n" % base
	if cls != "":
		header = "class_name %s\n%s" % [cls, header]
	match template:
		"empty":
			return header
		"topdown_2d":
			return ("class_name %s\n" % cls if cls != "" else "") + """extends CharacterBody2D
## Top-down movement with WASD or the arrow keys.

@export var speed: float = 220.0
@export var acceleration: float = 1800.0
@export var friction: float = 2200.0


func _physics_process(delta: float) -> void:
	var input := _read_input()
	if input != Vector2.ZERO:
		velocity = velocity.move_toward(input * speed, acceleration * delta)
	else:
		velocity = velocity.move_toward(Vector2.ZERO, friction * delta)
	move_and_slide()


func _read_input() -> Vector2:
	var dir := Vector2.ZERO
	if Input.is_physical_key_pressed(KEY_D) or Input.is_action_pressed(&"ui_right"):
		dir.x += 1.0
	if Input.is_physical_key_pressed(KEY_A) or Input.is_action_pressed(&"ui_left"):
		dir.x -= 1.0
	if Input.is_physical_key_pressed(KEY_S) or Input.is_action_pressed(&"ui_down"):
		dir.y += 1.0
	if Input.is_physical_key_pressed(KEY_W) or Input.is_action_pressed(&"ui_up"):
		dir.y -= 1.0
	return dir.normalized()
"""
		"platformer_2d":
			return ("class_name %s\n" % cls if cls != "" else "") + """extends CharacterBody2D
## Side-scrolling movement: A/D or arrows to run, W/Space/Up to jump.

@export var speed: float = 260.0
@export var jump_velocity: float = -420.0

var gravity: float = ProjectSettings.get_setting("physics/2d/default_gravity", 980.0)


func _physics_process(delta: float) -> void:
	if not is_on_floor():
		velocity.y += gravity * delta
	var jump := Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_SPACE) \\
			or Input.is_action_pressed(&"ui_up")
	if jump and is_on_floor():
		velocity.y = jump_velocity
	var dir := 0.0
	if Input.is_physical_key_pressed(KEY_D) or Input.is_action_pressed(&"ui_right"):
		dir += 1.0
	if Input.is_physical_key_pressed(KEY_A) or Input.is_action_pressed(&"ui_left"):
		dir -= 1.0
	velocity.x = dir * speed
	move_and_slide()
"""
		"character_3d":
			return ("class_name %s\n" % cls if cls != "" else "") + """extends CharacterBody3D
## Basic 3D movement: WASD to move, Space to jump.

@export var speed: float = 5.0
@export var jump_velocity: float = 4.5

var gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity", 9.8)


func _physics_process(delta: float) -> void:
	if not is_on_floor():
		velocity.y -= gravity * delta
	if Input.is_physical_key_pressed(KEY_SPACE) and is_on_floor():
		velocity.y = jump_velocity
	var input := Vector2.ZERO
	if Input.is_physical_key_pressed(KEY_D): input.x += 1.0
	if Input.is_physical_key_pressed(KEY_A): input.x -= 1.0
	if Input.is_physical_key_pressed(KEY_S): input.y += 1.0
	if Input.is_physical_key_pressed(KEY_W): input.y -= 1.0
	var dir := (transform.basis * Vector3(input.x, 0.0, input.y)).normalized()
	velocity.x = dir.x * speed
	velocity.z = dir.z * speed
	move_and_slide()
"""
	return header + """

func _ready() -> void:
	pass


func _process(delta: float) -> void:
	pass
"""


# ---------------------------------------------------------------- validation

func _validate_script(args: Dictionary) -> Dictionary:
	var path := str(args.get("path", ""))
	var source := str(args.get("source", ""))
	if path == "" and source == "":
		return fail("Pass path or source")
	var check_path_str := path
	if source != "":
		# Check unsaved code from a scratch file inside the project so res:// references resolve.
		check_path_str = "res://.godot/godot_pilot/validate_tmp.gd"
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(check_path_str.get_base_dir()))
		var serr := _store_text(check_path_str, source)
		if serr != OK:
			return fail("Could not write a scratch file: " + error_string(serr))
	else:
		var err := check_path(path)
		if err != "":
			return fail(err)
		if path.get_extension() != "gd":
			return fail("validate_script only checks .gd files")
		if not FileAccess.file_exists(path):
			return fail("File not found: " + path)
	var check := await _run_check(check_path_str)
	if source != "":
		DirAccess.remove_absolute(ProjectSettings.globalize_path(check_path_str))
		for e in check.errors:
			e.file = path if path != "" else "<source>"
	if check.has("error"):
		return fail(check.error)
	return ok({"path": path if path != "" else "<source>", "valid": check.valid, "errors": check.errors})


## Runs `godot --headless --check-only --script <path>` on a worker thread so the editor stays
## responsive. Returns { valid: bool, errors: [{file, line, message, severity}] }.
func _run_check(path: String) -> Dictionary:
	# No worker thread: the checker runs as its own process, writes everything to a log file,
	# and the editor polls it from the main thread. (Running OS.execute on a thread inside the
	# editor coincided with an editor crash.)
	var exe := OS.get_executable_path()
	var log_path := ProjectSettings.globalize_path("user://godot_pilot/check_%d.log" % Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(log_path.get_base_dir())
	var cli := PackedStringArray([
		"--headless", "--path", ProjectSettings.globalize_path("res://"),
		"--log-file", log_path, "--check-only", "--script", path,
	])
	var pid := OS.create_process(exe, cli, false)
	if pid <= 0:
		return {"valid": false, "errors": [], "error": "Could not start the script checker."}
	var started := Time.get_ticks_msec()
	var tree := plugin.get_tree()
	while OS.is_process_running(pid):
		if Time.get_ticks_msec() - started > CHECK_TIMEOUT_MS:
			OS.kill(pid)
			return {"valid": false, "errors": [], "error": "The script check timed out."}
		await tree.process_frame
	var code := int(OS.call("get_process_exit_code", pid)) if OS.has_method("get_process_exit_code") else -1
	var text := FileAccess.get_file_as_string(log_path).replace("\r", "")
	DirAccess.remove_absolute(log_path)
	var errors := parse_check_output(text)
	var no_errors: bool = errors.filter(func(e: Dictionary) -> bool: return e.severity == "error").is_empty()
	var valid: bool = no_errors and code <= 0 and not text.contains("Failed to load script")
	if not valid and errors.is_empty():
		errors.append({"file": path, "line": 0, "message": text.strip_edges().right(2000), "severity": "error"})
	return {"valid": valid, "errors": errors}


static func parse_check_output(text: String) -> Array:
	var re := RegEx.new()
	re.compile("SCRIPT (ERROR|WARNING): (.+)\\n\\s*at: [^\\n]*\\((res://[^\\n]*?|[^\\n]*?):(\\d+)\\)")
	var out: Array = []
	for m in re.search_all(text):
		var msg := m.get_string(2).trim_prefix("Parse Error: ").strip_edges()
		out.append({
			"file": m.get_string(3),
			"line": m.get_string(4).to_int(),
			"message": msg,
			"severity": "error" if m.get_string(1) == "ERROR" else "warning",
		})
	return out


func group_title() -> String:
	return "Scripts"


func is_core() -> bool:
	return true
