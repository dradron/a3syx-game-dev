@tool
extends "tool_group.gd"
## Ready-made, playable building blocks: a player controller (2D platformer, 2D top-down,
## 3D first/third person) with a test level, a main menu, a pause menu, a HUD and a game
## manager autoload. Each tool writes scene + script files (and input actions or an autoload
## it needs) as a single undo step, and returns what to do next.

const SettingsTools = preload("settings_tools.gd")

const PLAYER_KINDS := ["platformer_2d", "top_down_2d", "first_person_3d", "third_person_3d"]
const HUD_ELEMENTS := ["health_bar", "score", "timer", "ammo"]
const GM_FEATURES := ["score", "lives", "save_load", "scene_switching"]

## Input actions each player kind uses, created when missing.
const PLAYER_ACTIONS := {
	"platformer_2d": {"move_left": ["A", "Left"], "move_right": ["D", "Right"], "jump": ["Space", "W", "Up"]},
	"top_down_2d": {"move_left": ["A", "Left"], "move_right": ["D", "Right"], "move_up": ["W", "Up"], "move_down": ["S", "Down"]},
	"first_person_3d": {"move_forward": ["W", "Up"], "move_back": ["S", "Down"], "move_left": ["A", "Left"], "move_right": ["D", "Right"], "jump": ["Space"]},
	"third_person_3d": {"move_forward": ["W", "Up"], "move_back": ["S", "Down"], "move_left": ["A", "Left"], "move_right": ["D", "Right"], "jump": ["Space"]},
}
const PAUSE_ACTION := {"pause": ["Escape", "joy_button_6"]}

const PLAYER_COLOR := Color(0.3, 0.6, 1.0)
const GROUND_COLOR := Color(0.32, 0.36, 0.42)


func get_tools() -> Array:
	var overwrite := s_bool("Replace files that already exist (default false).")
	return [
		_tool("scaffold_player", ToolBase.KIND_WRITE,
			"Create a playable player: scene + script with movement, collision, camera and a placeholder visual, plus a small test level (with_level) to try it. Missing input actions (move_left, jump, ...) are added to the input map. One undo step.",
			{
				"kind": s_enum("Controller type.", PLAYER_KINDS),
				"path": s_str("Folder for the files (default res://player)."),
				"name": s_str("Player node name (default \"Player\"); files are named after it in snake_case."),
				"with_level": s_bool("Also create <name>_level.tscn with ground and the player in it (default true)."),
				"overwrite": overwrite,
			},
			["kind"], _scaffold_player),
		_tool("scaffold_main_menu", ToolBase.KIND_WRITE,
			"Create a main menu: a Control scene with a title and a column of buttons, and a script wiring them (Play opens play_scene, Quit quits, other buttons emit menu_action). One undo step.",
			{
				"path": s_str("Folder for the files (default res://ui)."),
				"title": s_str("Title text (default: the project name)."),
				"buttons": s_arr("Button labels (default [\"Play\", \"Settings\", \"Quit\"])."),
				"play_scene": s_str("res:// scene the Play button opens (can be set later in the Inspector)."),
				"overwrite": overwrite,
			},
			[], _scaffold_main_menu),
		_tool("scaffold_pause_menu", ToolBase.KIND_WRITE,
			"Create a pause menu: a CanvasLayer scene (process mode Always) with Resume and Quit buttons; the \"pause\" action (Esc, added if missing) toggles get_tree().paused. Instance it in your game scene. One undo step.",
			{
				"path": s_str("Folder for the files (default res://ui)."),
				"main_menu_scene": s_str("Optional res:// scene for a \"Main Menu\" button."),
				"overwrite": overwrite,
			},
			[], _scaffold_pause_menu),
		_tool("scaffold_hud", ToolBase.KIND_WRITE,
			"Create a HUD: a CanvasLayer scene with the chosen elements and a script exposing setters (set_health, set_score, set_time, set_ammo). Instance it in your game scene. One undo step.",
			{
				"path": s_str("Folder for the files (default res://ui)."),
				"elements": s_arr("Any of health_bar, score, timer, ammo (default all)."),
				"overwrite": overwrite,
			},
			[], _scaffold_hud),
		_tool("scaffold_game_manager", ToolBase.KIND_WRITE,
			"Create a game manager singleton script (score, lives, save/load to user://, scene switching) and register it as an autoload. One undo step.",
			{
				"path": s_str("res:// .gd path (default res://game_manager.gd)."),
				"autoload": s_bool("Register as an autoload (default true)."),
				"autoload_name": s_str("Autoload name (default \"GameManager\")."),
				"features": s_arr("Any of score, lives, save_load, scene_switching (default all)."),
				"overwrite": overwrite,
			},
			[], _scaffold_game_manager),
	]


# ---------------------------------------------------------------- shared helpers

## Validates a target folder. Returns "" or an error.
static func _check_folder(folder: String) -> String:
	var err := check_path(folder, true)
	if err != "":
		return err
	if folder.get_extension() != "":
		return "path is a folder, e.g. res://player (got a file name)."
	return ""


static func _existing(paths: Array) -> Array:
	return paths.filter(func(p: String) -> bool: return FileAccess.file_exists(p))


## Writes a script and keeps the editor in sync.
static func _write_script(path: String, source: String) -> Error:
	var previous := read_text(path)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var err := _store_text(path, source)
	if err == OK:
		sync_after_write(path, source, previous)
	return err


static func _own(node: Node, root: Node) -> void:
	for c in node.get_children():
		c.owner = root
		if c.scene_file_path == "":
			_own(c, root)


## Packs `root` (freeing it) and saves it to `path`.
static func _save_scene(root: Node, path: String) -> Error:
	_own(root, root)
	var packed := PackedScene.new()
	var err := packed.pack(root)
	root.free()
	if err != OK:
		return err
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	# Saving over an existing scene keeps its UID, so scenes instancing it still resolve.
	# A cached copy is replaced by the new scene so later loads see the new content.
	if ResourceLoader.has_cached(path):
		packed.take_over_path(path)
	err = ResourceSaver.save(packed, path)
	if err != OK:
		return err
	refresh_file(path)
	if path in EditorInterface.get_open_scenes():
		EditorInterface.reload_scene_from_path(path)
		DiskSync.note_saved(path)
	return OK


## Adds input actions that don't exist yet. Returns { created: [names], changes: {key: [old, new]} }.
static func _ensure_actions(actions: Dictionary) -> Dictionary:
	var created: Array = []
	var changes := {}
	for action: String in actions:
		var key := "input/" + action
		if ProjectSettings.has_setting(key):
			continue
		var events: Array = []
		for e in actions[action]:
			var ev: Variant = SettingsTools.parse_event(str(e))
			if ev is InputEvent:
				events.append(ev)
		var data := {"deadzone": 0.5, "events": events}
		ProjectSettings.set_setting(key, data)
		changes[key] = [null, data]
		created.append(action)
	if not created.is_empty():
		ProjectSettings.save()
	return {"created": created, "changes": changes}


## Records everything a scaffold did (files and project settings such as input actions or an
## autoload) as one undo step. The work is already done, so the action is committed without
## running it again.
func _commit(action: String, before: Dictionary, changes: Dictionary) -> void:
	var after := snapshot(before.keys())
	var ur := undo_redo()
	ur.create_action("Dradron: " + action)
	ur.add_do_method(self, "_restore_files", after)
	for key: String in changes:
		ur.add_do_method(ProjectSettings, "set_setting", key, changes[key][1])
	if not changes.is_empty():
		ur.add_do_method(ProjectSettings, "save")
	for key: String in changes:
		ur.add_undo_method(ProjectSettings, "set_setting", key, changes[key][0])
	if not changes.is_empty():
		ur.add_undo_method(ProjectSettings, "save")
	ur.add_undo_method(self, "_restore_files", before)
	ur.commit_action(false)


## Registers an autoload through ProjectSettings (the "*" prefix makes it a global singleton).
## The editor's own autoload API records a separate undo action, so it is not used here.
## Returns the change in the format _commit expects.
static func _register_autoload(autoload_name: String, path: String) -> Dictionary:
	var key := "autoload/" + autoload_name
	var value := "*" + path
	ProjectSettings.set_setting(key, value)
	ProjectSettings.save()
	return {key: [null, value]}


## Rescans the project so new files (and new folders, which update_file cannot add) are
## registered with their UIDs. A scan already running may have passed the new folder, so wait
## for it and start a fresh one.
func _rescan() -> void:
	var efs := EditorInterface.get_resource_filesystem()
	if efs == null:
		return
	var deadline := Time.get_ticks_msec() + 15000
	while efs.is_scanning() and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().process_frame
	efs.scan()


## Puts files and settings back after a scaffold failed half-way.
func _rollback(before: Dictionary, changes: Dictionary) -> void:
	_restore_files(before)
	for key: String in changes:
		ProjectSettings.set_setting(key, changes[key][0])
	if not changes.is_empty():
		ProjectSettings.save()


static func _full_rect(c: Control) -> Control:
	c.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return c


static func _rect_polygon(size: Vector2, color: Color) -> Polygon2D:
	var p := Polygon2D.new()
	var h := size / 2.0
	p.polygon = PackedVector2Array([Vector2(-h.x, -h.y), Vector2(h.x, -h.y), Vector2(h.x, h.y), Vector2(-h.x, h.y)])
	p.color = color
	return p


static func _box_2d(node_name: String, pos: Vector2, size: Vector2) -> StaticBody2D:
	var body := StaticBody2D.new()
	body.name = node_name
	body.position = pos
	var shape := CollisionShape2D.new()
	shape.name = "CollisionShape2D"
	var rect := RectangleShape2D.new()
	rect.size = size
	shape.shape = rect
	body.add_child(shape)
	var visual := _rect_polygon(size, GROUND_COLOR)
	visual.name = "Visual"
	body.add_child(visual)
	return body


static func _box_3d(node_name: String, pos: Vector3, size: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = node_name
	body.position = pos
	var shape := CollisionShape3D.new()
	shape.name = "CollisionShape3D"
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	var mesh := MeshInstance3D.new()
	mesh.name = "Mesh"
	var bm := BoxMesh.new()
	bm.size = size
	var mat := StandardMaterial3D.new()
	mat.albedo_color = GROUND_COLOR
	bm.material = mat
	mesh.mesh = bm
	body.add_child(mesh)
	return body


static func _button(text: String) -> Button:
	var b := Button.new()
	var node_name := text.validate_node_name().replace(" ", "")
	b.name = (node_name if node_name != "" else "Option") + "Button"
	b.text = text
	b.custom_minimum_size = Vector2(0, 40)
	return b


# ---------------------------------------------------------------- player

func _scaffold_player(args: Dictionary) -> Dictionary:
	var kind := str(args.kind)
	if not kind in PLAYER_KINDS:
		return fail("kind must be one of: " + ", ".join(PackedStringArray(PLAYER_KINDS)))
	var folder := str(args.get("path", "res://player")).trim_suffix("/")
	var ferr := _check_folder(folder)
	if ferr != "":
		return fail(ferr)
	var node_name := str(args.get("name", "Player")).validate_node_name()
	if node_name == "" or not node_name.replace(" ", "_").is_valid_identifier():
		return fail("name must be a simple node name such as \"Player\".")
	var base := node_name.to_snake_case()
	var script_path := folder.path_join(base + ".gd")
	var scene_path := folder.path_join(base + ".tscn")
	var level_path := folder.path_join(base + "_level.tscn")
	var with_level: bool = args.get("with_level", true)
	var paths: Array = [script_path, scene_path]
	if with_level:
		paths.append(level_path)
	var existing := _existing(paths)
	if not existing.is_empty() and not args.get("overwrite", false):
		return fail("Files already exist: %s. Pass overwrite=true or another path/name." % ", ".join(PackedStringArray(existing)))

	var before := snapshot(paths)
	var actions := _ensure_actions(PLAYER_ACTIONS[kind])
	var werr := _write_script(script_path, player_script(kind))
	if werr != OK:
		_rollback(before, actions.changes)
		return fail("Writing %s failed: %s" % [script_path, error_string(werr)])
	var script: Script = load(script_path)
	var root := _build_player(kind, node_name)
	root.set_script(script)
	var serr := _save_scene(root, scene_path)
	if serr == OK and with_level:
		serr = _save_scene(_build_level(kind, node_name, scene_path), level_path)
	if serr != OK:
		_rollback(before, actions.changes)
		return fail("Saving the scene failed: " + error_string(serr))
	_commit("Scaffold %s player" % kind, before, actions.changes)
	await _rescan()

	var controls: String
	match kind:
		"platformer_2d":
			controls = "A/D or arrows to run, Space/W/Up to jump."
		"top_down_2d":
			controls = "WASD or arrows to move."
		"first_person_3d":
			controls = "WASD to move, mouse to look, Space to jump, Esc frees the mouse (click to capture again)."
		_:
			controls = "WASD to move (relative to the camera), mouse to orbit the camera, Space to jump, Esc frees the mouse."
	var steps: Array = []
	if with_level:
		steps.append("Open %s and run it with F6 (or run_current_scene) to try the controls." % level_path)
	steps.append("Instance %s in your own level (instance_scene). It needs ground with collision." % scene_path)
	steps.append("Tune speed and jump in the Inspector (exported variables), and replace the placeholder visual with your art.")
	return ok({
		"kind": kind,
		"script": script_path,
		"scene": scene_path,
		"level": level_path if with_level else "",
		"input_actions_created": actions.created,
		"controls": controls,
		"next_steps": steps,
	})


func _build_player(kind: String, node_name: String) -> Node:
	if kind.ends_with("_2d"):
		var body := CharacterBody2D.new()
		body.name = node_name
		if kind == "top_down_2d":
			body.motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
		var size := Vector2(32, 48) if kind == "platformer_2d" else Vector2(32, 32)
		var visual := _rect_polygon(size, PLAYER_COLOR)
		visual.name = "Visual"
		body.add_child(visual)
		var shape := CollisionShape2D.new()
		shape.name = "CollisionShape2D"
		var rect := RectangleShape2D.new()
		rect.size = size
		shape.shape = rect
		body.add_child(shape)
		var cam := Camera2D.new()
		cam.name = "Camera2D"
		cam.position_smoothing_enabled = true
		body.add_child(cam)
		return body
	var body3 := CharacterBody3D.new()
	body3.name = node_name
	var col := CollisionShape3D.new()
	col.name = "CollisionShape3D"
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.4
	capsule.height = 1.8
	col.shape = capsule
	col.position = Vector3(0, 0.9, 0)
	body3.add_child(col)
	var model := MeshInstance3D.new()
	model.name = "Model"
	var cm := CapsuleMesh.new()
	cm.radius = 0.4
	cm.height = 1.8
	var mat := StandardMaterial3D.new()
	mat.albedo_color = PLAYER_COLOR
	cm.material = mat
	model.mesh = cm
	model.position = Vector3(0, 0.9, 0)
	body3.add_child(model)
	if kind == "first_person_3d":
		model.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		var head := Node3D.new()
		head.name = "Head"
		head.position = Vector3(0, 1.6, 0)
		body3.add_child(head)
		var cam3 := Camera3D.new()
		cam3.name = "Camera3D"
		cam3.current = true
		head.add_child(cam3)
	else:
		# A small box on the model's front shows which way the player faces.
		var nose := MeshInstance3D.new()
		nose.name = "Nose"
		var nm := BoxMesh.new()
		nm.size = Vector3(0.2, 0.2, 0.3)
		nose.mesh = nm
		nose.position = Vector3(0, 0.5, -0.4)
		model.add_child(nose)
		var pivot := Node3D.new()
		pivot.name = "CameraPivot"
		pivot.position = Vector3(0, 1.5, 0)
		pivot.rotation = Vector3(-0.35, 0, 0)
		body3.add_child(pivot)
		var arm := SpringArm3D.new()
		arm.name = "SpringArm3D"
		arm.spring_length = 4.0
		arm.margin = 0.2
		pivot.add_child(arm)
		var cam := Camera3D.new()
		cam.name = "Camera3D"
		cam.current = true
		arm.add_child(cam)
	return body3


func _build_level(kind: String, node_name: String, player_scene: String) -> Node:
	var packed: PackedScene = ResourceLoader.load(player_scene, "", ResourceLoader.CACHE_MODE_REPLACE)
	var player := packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	if kind.ends_with("_2d"):
		var level := Node2D.new()
		level.name = node_name + "Level"
		if kind == "platformer_2d":
			level.add_child(_box_2d("Ground", Vector2(0, 120), Vector2(1600, 40)))
			level.add_child(_box_2d("Platform", Vector2(220, 20), Vector2(200, 20)))
			level.add_child(_box_2d("Platform2", Vector2(-260, -40), Vector2(160, 20)))
		else:
			level.add_child(_box_2d("WallTop", Vector2(0, -300), Vector2(1000, 20)))
			level.add_child(_box_2d("WallBottom", Vector2(0, 300), Vector2(1000, 20)))
			level.add_child(_box_2d("WallLeft", Vector2(-500, 0), Vector2(20, 620)))
			level.add_child(_box_2d("WallRight", Vector2(500, 0), Vector2(20, 620)))
			level.add_child(_box_2d("Block", Vector2(150, -80), Vector2(80, 80)))
		level.add_child(player)
		return level
	var level3 := Node3D.new()
	level3.name = node_name + "Level"
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation = Vector3(deg_to_rad(-50), deg_to_rad(30), 0)
	sun.shadow_enabled = true
	level3.add_child(sun)
	var env := WorldEnvironment.new()
	env.name = "WorldEnvironment"
	var environment := Environment.new()
	environment.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.environment = environment
	level3.add_child(env)
	level3.add_child(_box_3d("Ground", Vector3(0, -0.5, 0), Vector3(40, 1, 40)))
	level3.add_child(_box_3d("Box", Vector3(3, 0.5, -4), Vector3(1, 1, 1)))
	level3.add_child(_box_3d("Step", Vector3(-3, 0.25, -5), Vector3(2, 0.5, 2)))
	level3.add_child(player)
	return level3


static func player_script(kind: String) -> String:
	match kind:
		"platformer_2d":
			return """extends CharacterBody2D
## Platformer player: move_left / move_right to run, jump to jump.
## Generated by Dradron. Tune the exported values in the Inspector.

## Running speed in pixels per second.
@export var speed: float = 260.0
## Upward speed when jumping (negative is up).
@export var jump_velocity: float = -430.0
## How quickly the player reaches full speed (pixels per second squared).
@export var acceleration: float = 2400.0
## Seconds after walking off a ledge during which a jump still works.
@export var coyote_time: float = 0.1
## Seconds a jump press is remembered before landing.
@export var jump_buffer: float = 0.1

var gravity: float = float(ProjectSettings.get_setting("physics/2d/default_gravity", 980.0))
var _coyote_left: float = 0.0
var _buffer_left: float = 0.0


func _physics_process(delta: float) -> void:
	if is_on_floor():
		_coyote_left = coyote_time
	else:
		velocity.y += gravity * delta
		_coyote_left -= delta

	_buffer_left -= delta
	if Input.is_action_just_pressed("jump"):
		_buffer_left = jump_buffer
	if _buffer_left > 0.0 and _coyote_left > 0.0:
		velocity.y = jump_velocity
		_buffer_left = 0.0
		_coyote_left = 0.0
	# Releasing jump early makes a shorter jump.
	if Input.is_action_just_released("jump") and velocity.y < 0.0:
		velocity.y *= 0.5

	var direction := Input.get_axis("move_left", "move_right")
	velocity.x = move_toward(velocity.x, direction * speed, acceleration * delta)
	move_and_slide()
"""
		"top_down_2d":
			return """extends CharacterBody2D
## Top-down player: move_left / move_right / move_up / move_down (WASD or arrows).
## Generated by Dradron. Tune the exported values in the Inspector.

## Top speed in pixels per second.
@export var speed: float = 220.0
## How quickly the player speeds up (pixels per second squared).
@export var acceleration: float = 1800.0
## How quickly the player stops when no key is held.
@export var friction: float = 2200.0


func _physics_process(delta: float) -> void:
	var input := Input.get_vector("move_left", "move_right", "move_up", "move_down")
	if input != Vector2.ZERO:
		velocity = velocity.move_toward(input * speed, acceleration * delta)
	else:
		velocity = velocity.move_toward(Vector2.ZERO, friction * delta)
	move_and_slide()
"""
		"first_person_3d":
			return """extends CharacterBody3D
## First-person player: WASD (move_forward/back/left/right) to move, mouse to look, jump to
## jump. Esc frees the mouse; click to capture it again.
## Generated by Dradron. Tune the exported values in the Inspector.

@export var speed: float = 5.0
@export var jump_velocity: float = 4.5
## Radians turned per pixel of mouse movement.
@export var mouse_sensitivity: float = 0.003

var gravity: float = float(ProjectSettings.get_setting("physics/3d/default_gravity", 9.8))

@onready var head: Node3D = $Head


func _ready() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _unhandled_input(event: InputEvent) -> void:
	var motion := event as InputEventMouseMotion
	if motion != null and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		rotate_y(-motion.relative.x * mouse_sensitivity)
		head.rotate_x(-motion.relative.y * mouse_sensitivity)
		head.rotation.x = clampf(head.rotation.x, deg_to_rad(-89.0), deg_to_rad(89.0))
	elif event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseButton and event.is_pressed():
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _physics_process(delta: float) -> void:
	if not is_on_floor():
		velocity.y -= gravity * delta
	if Input.is_action_just_pressed("jump") and is_on_floor():
		velocity.y = jump_velocity
	var input := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	var direction := (transform.basis * Vector3(input.x, 0.0, input.y)).normalized()
	if direction != Vector3.ZERO:
		velocity.x = direction.x * speed
		velocity.z = direction.z * speed
	else:
		velocity.x = move_toward(velocity.x, 0.0, speed)
		velocity.z = move_toward(velocity.z, 0.0, speed)
	move_and_slide()
"""
	return """extends CharacterBody3D
## Third-person player: WASD (move_forward/back/left/right) moves relative to the camera,
## the mouse orbits the camera, jump jumps. Esc frees the mouse; click to capture it again.
## Generated by Dradron. Tune the exported values in the Inspector.

@export var speed: float = 5.0
@export var jump_velocity: float = 4.5
## Radians the camera turns per pixel of mouse movement.
@export var mouse_sensitivity: float = 0.004
## How fast the model turns to face the movement direction.
@export var turn_speed: float = 12.0

var gravity: float = float(ProjectSettings.get_setting("physics/3d/default_gravity", 9.8))

@onready var pivot: Node3D = $CameraPivot
@onready var spring_arm: SpringArm3D = $CameraPivot/SpringArm3D
@onready var model: Node3D = $Model


func _ready() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	# Keep the camera arm from colliding with the player itself.
	spring_arm.add_excluded_object(get_rid())


func _unhandled_input(event: InputEvent) -> void:
	var motion := event as InputEventMouseMotion
	if motion != null and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		pivot.rotation.y -= motion.relative.x * mouse_sensitivity
		pivot.rotation.x = clampf(pivot.rotation.x - motion.relative.y * mouse_sensitivity, deg_to_rad(-70.0), deg_to_rad(30.0))
	elif event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseButton and event.is_pressed():
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _physics_process(delta: float) -> void:
	if not is_on_floor():
		velocity.y -= gravity * delta
	if Input.is_action_just_pressed("jump") and is_on_floor():
		velocity.y = jump_velocity
	var input := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	# Move relative to where the camera looks (its rotation around the vertical axis).
	var direction := (Basis(Vector3.UP, pivot.rotation.y) * Vector3(input.x, 0.0, input.y)).normalized()
	if direction != Vector3.ZERO:
		velocity.x = direction.x * speed
		velocity.z = direction.z * speed
		var target_angle := atan2(-direction.x, -direction.z)
		model.rotation.y = lerp_angle(model.rotation.y, target_angle, clampf(turn_speed * delta, 0.0, 1.0))
	else:
		velocity.x = move_toward(velocity.x, 0.0, speed)
		velocity.z = move_toward(velocity.z, 0.0, speed)
	move_and_slide()
"""


# ---------------------------------------------------------------- main menu

func _scaffold_main_menu(args: Dictionary) -> Dictionary:
	var folder := str(args.get("path", "res://ui")).trim_suffix("/")
	var ferr := _check_folder(folder)
	if ferr != "":
		return fail(ferr)
	var labels: Array = args.get("buttons", ["Play", "Settings", "Quit"])
	if labels.is_empty():
		return fail("Pass at least one button label.")
	var seen := {}
	for l in labels:
		var key := str(l).strip_edges()
		if key == "":
			return fail("Button labels must not be empty.")
		if seen.has(key.to_lower()):
			return fail("Duplicate button '%s'." % key)
		seen[key.to_lower()] = true
	var play_scene := str(args.get("play_scene", ""))
	var warning := ""
	if play_scene != "":
		var perr := check_path(play_scene)
		if perr != "":
			return fail(perr)
		if not play_scene.get_extension() in ["tscn", "scn"]:
			return fail("play_scene must be a .tscn file.")
		if not FileAccess.file_exists(play_scene):
			warning = "%s does not exist yet; Play will warn until it does." % play_scene
	var title := str(args.get("title", ProjectSettings.get_setting("application/config/name", "My Game")))
	if title == "":
		title = "My Game"
	var script_path := folder.path_join("main_menu.gd")
	var scene_path := folder.path_join("main_menu.tscn")
	var paths: Array = [script_path, scene_path]
	var existing := _existing(paths)
	if not existing.is_empty() and not args.get("overwrite", false):
		return fail("Files already exist: %s. Pass overwrite=true or another path." % ", ".join(PackedStringArray(existing)))

	var before := snapshot(paths)
	var werr := _write_script(script_path, main_menu_script(play_scene))
	if werr != OK:
		_rollback(before, {})
		return fail("Writing %s failed: %s" % [script_path, error_string(werr)])
	var root := _full_rect(Control.new())
	root.name = "MainMenu"
	root.set_script(load(script_path))
	var bg := _full_rect(ColorRect.new()) as ColorRect
	bg.name = "Background"
	bg.color = Color(0.1, 0.11, 0.14)
	root.add_child(bg)
	var center := _full_rect(CenterContainer.new())
	center.name = "Center"
	root.add_child(center)
	var vbox := VBoxContainer.new()
	vbox.name = "Menu"
	vbox.custom_minimum_size = Vector2(260, 0)
	vbox.add_theme_constant_override("separation", 24)
	center.add_child(vbox)
	var label := Label.new()
	label.name = "Title"
	label.text = title
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", 48)
	vbox.add_child(label)
	var buttons := VBoxContainer.new()
	buttons.name = "Buttons"
	buttons.unique_name_in_owner = true
	buttons.add_theme_constant_override("separation", 10)
	vbox.add_child(buttons)
	var names: Array = []
	for l in labels:
		var b := _button(str(l).strip_edges())
		buttons.add_child(b, true)
		names.append(str(b.name))
	var serr := _save_scene(root, scene_path)
	if serr != OK:
		_rollback(before, {})
		return fail("Saving the scene failed: " + error_string(serr))
	_commit("Scaffold main menu", before, {})
	await _rescan()
	var result := {
		"scene": scene_path,
		"script": script_path,
		"buttons": names,
		"next_steps": [
			"Make it the first screen: set_main_scene %s." % scene_path,
			"Set play_scene on the MainMenu node (Inspector) if you have not passed it.",
			"Other buttons emit menu_action(button_name); handle it in main_menu.gd's _on_button_pressed.",
		],
	}
	if warning != "":
		result["warning"] = warning
	return ok(result)


static func main_menu_script(play_scene: String) -> String:
	return """extends Control
## Main menu. Every button inside %Buttons calls _on_button_pressed with its label:
## Play opens play_scene, Quit closes the game, anything else emits menu_action.
## Generated by Dradron.

## Emitted for buttons without built-in behavior (e.g. "Settings").
signal menu_action(action: String)

## Scene the Play button opens.
@export_file("*.tscn") var play_scene: String = "{PLAY_SCENE}"

@onready var buttons: Container = %Buttons


func _ready() -> void:
	for child in buttons.get_children():
		var button := child as Button
		if button != null:
			button.pressed.connect(_on_button_pressed.bind(button.text))
	# Focus the first button so the menu works with a keyboard or gamepad.
	if buttons.get_child_count() > 0:
		(buttons.get_child(0) as Control).grab_focus()


func _on_button_pressed(action: String) -> void:
	match action.to_lower():
		"play", "start", "new game":
			_play()
		"quit", "exit":
			get_tree().quit()
		_:
			menu_action.emit(action)
			print("Menu button pressed: ", action)


func _play() -> void:
	if play_scene == "" or not ResourceLoader.exists(play_scene):
		push_warning("Set play_scene on the MainMenu node to the scene the Play button should open.")
		return
	get_tree().change_scene_to_file(play_scene)
""".replace("{PLAY_SCENE}", play_scene.c_escape())


# ---------------------------------------------------------------- pause menu

func _scaffold_pause_menu(args: Dictionary) -> Dictionary:
	var folder := str(args.get("path", "res://ui")).trim_suffix("/")
	var ferr := _check_folder(folder)
	if ferr != "":
		return fail(ferr)
	var main_menu := str(args.get("main_menu_scene", ""))
	if main_menu != "":
		var merr := check_path(main_menu)
		if merr != "":
			return fail(merr)
		if not main_menu.get_extension() in ["tscn", "scn"]:
			return fail("main_menu_scene must be a .tscn file.")
	var script_path := folder.path_join("pause_menu.gd")
	var scene_path := folder.path_join("pause_menu.tscn")
	var paths: Array = [script_path, scene_path]
	var existing := _existing(paths)
	if not existing.is_empty() and not args.get("overwrite", false):
		return fail("Files already exist: %s. Pass overwrite=true or another path." % ", ".join(PackedStringArray(existing)))

	var before := snapshot(paths)
	var actions := _ensure_actions(PAUSE_ACTION)
	var werr := _write_script(script_path, pause_menu_script(main_menu))
	if werr != OK:
		_rollback(before, actions.changes)
		return fail("Writing %s failed: %s" % [script_path, error_string(werr)])
	var root := CanvasLayer.new()
	root.name = "PauseMenu"
	root.layer = 10
	root.process_mode = Node.PROCESS_MODE_ALWAYS
	root.set_script(load(script_path))
	var dim := _full_rect(ColorRect.new()) as ColorRect
	dim.name = "Dim"
	dim.color = Color(0, 0, 0, 0.55)
	root.add_child(dim)
	var center := _full_rect(CenterContainer.new())
	center.name = "Center"
	root.add_child(center)
	var vbox := VBoxContainer.new()
	vbox.name = "Menu"
	vbox.custom_minimum_size = Vector2(240, 0)
	vbox.add_theme_constant_override("separation", 10)
	center.add_child(vbox)
	var label := Label.new()
	label.name = "Title"
	label.text = "Paused"
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", 36)
	vbox.add_child(label)
	var button_texts: Array = ["Resume"]
	if main_menu != "":
		button_texts.append("Main Menu")
	button_texts.append("Quit")
	for text: String in button_texts:
		var b := _button(text)
		b.unique_name_in_owner = true
		vbox.add_child(b)
	var serr := _save_scene(root, scene_path)
	if serr != OK:
		_rollback(before, actions.changes)
		return fail("Saving the scene failed: " + error_string(serr))
	_commit("Scaffold pause menu", before, actions.changes)
	await _rescan()
	return ok({
		"scene": scene_path,
		"script": script_path,
		"input_actions_created": actions.created,
		"next_steps": [
			"Instance %s in your game scene (instance_scene); it starts hidden." % scene_path,
			"Press Esc (the \"pause\" action) in the running game to pause and resume.",
			"Nodes that must keep running while paused need process_mode Always.",
		],
	})


static func pause_menu_script(main_menu: String) -> String:
	var src := """extends CanvasLayer
## Pause menu: the "pause" action (Esc) toggles it. Its process mode is Always, so it keeps
## working while the rest of the game is paused.
## Generated by Dradron.

## Scene the Main Menu button opens (empty: no such button).
@export_file("*.tscn") var main_menu_scene: String = "{MAIN_MENU}"

@onready var resume_button: Button = %ResumeButton
@onready var quit_button: Button = %QuitButton


func _ready() -> void:
	visible = false
	resume_button.pressed.connect(resume)
	quit_button.pressed.connect(_on_quit_pressed)
	var main_menu_button := get_node_or_null("%MainMenuButton") as Button
	if main_menu_button != null:
		main_menu_button.pressed.connect(_on_main_menu_pressed)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		if get_tree().paused:
			resume()
		else:
			pause()
		get_viewport().set_input_as_handled()


func pause() -> void:
	get_tree().paused = true
	visible = true
	resume_button.grab_focus()


func resume() -> void:
	get_tree().paused = false
	visible = false


func _on_main_menu_pressed() -> void:
	resume()
	if main_menu_scene != "" and ResourceLoader.exists(main_menu_scene):
		get_tree().change_scene_to_file(main_menu_scene)
	else:
		push_warning("Set main_menu_scene on the PauseMenu node.")


func _on_quit_pressed() -> void:
	get_tree().quit()
"""
	return src.replace("{MAIN_MENU}", main_menu.c_escape())


# ---------------------------------------------------------------- HUD

func _scaffold_hud(args: Dictionary) -> Dictionary:
	var folder := str(args.get("path", "res://ui")).trim_suffix("/")
	var ferr := _check_folder(folder)
	if ferr != "":
		return fail(ferr)
	var elements: Array = []
	for e in args.get("elements", HUD_ELEMENTS):
		var el := str(e)
		if not el in HUD_ELEMENTS:
			return fail("Unknown HUD element '%s'. Use: %s" % [el, ", ".join(PackedStringArray(HUD_ELEMENTS))])
		if not el in elements:
			elements.append(el)
	if elements.is_empty():
		return fail("Pass at least one element.")
	var script_path := folder.path_join("hud.gd")
	var scene_path := folder.path_join("hud.tscn")
	var paths: Array = [script_path, scene_path]
	var existing := _existing(paths)
	if not existing.is_empty() and not args.get("overwrite", false):
		return fail("Files already exist: %s. Pass overwrite=true or another path." % ", ".join(PackedStringArray(existing)))

	var before := snapshot(paths)
	var werr := _write_script(script_path, hud_script(elements))
	if werr != OK:
		_rollback(before, {})
		return fail("Writing %s failed: %s" % [script_path, error_string(werr)])
	var root := CanvasLayer.new()
	root.name = "HUD"
	root.set_script(load(script_path))
	var margin := _full_rect(MarginContainer.new())
	margin.name = "Margin"
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	root.add_child(margin)
	var bar := HBoxContainer.new()
	bar.name = "TopBar"
	bar.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	bar.add_theme_constant_override("separation", 24)
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_child(bar)
	var setters: Array = []
	for el: String in elements:
		match el:
			"health_bar":
				var hp := ProgressBar.new()
				hp.name = "HealthBar"
				hp.custom_minimum_size = Vector2(200, 24)
				hp.max_value = 100
				hp.value = 100
				hp.show_percentage = false
				hp.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				hp.unique_name_in_owner = true
				bar.add_child(hp)
				setters.append("set_health(value, max_value = -1)")
			"score":
				bar.add_child(_hud_label("ScoreLabel", "Score: 0"))
				setters.append("set_score(value)")
			"timer":
				bar.add_child(_hud_label("TimerLabel", "00:00"))
				setters.append("set_time(seconds)")
			"ammo":
				bar.add_child(_hud_label("AmmoLabel", "Ammo: 0"))
				setters.append("set_ammo(current, max_ammo = -1)")
	var serr := _save_scene(root, scene_path)
	if serr != OK:
		_rollback(before, {})
		return fail("Saving the scene failed: " + error_string(serr))
	_commit("Scaffold HUD", before, {})
	await _rescan()
	return ok({
		"scene": scene_path,
		"script": script_path,
		"elements": elements,
		"setters": setters,
		"next_steps": [
			"Instance %s in your game scene (instance_scene)." % scene_path,
			"Update it from game code, e.g. $HUD.%s(...)." % str(setters[0]).get_slice("(", 0),
		],
	})


static func _hud_label(node_name: String, text: String) -> Label:
	var l := Label.new()
	l.name = node_name
	l.text = text
	l.unique_name_in_owner = true
	l.add_theme_font_size_override("font_size", 22)
	return l


static func hud_script(elements: Array) -> String:
	var src := """extends CanvasLayer
## Game HUD. Call the setters from game code, e.g. $HUD.set_score(10).
## Generated by Dradron.
"""
	var vars := ""
	var funcs := ""
	if "health_bar" in elements:
		vars += "@onready var health_bar: ProgressBar = %HealthBar\n"
		funcs += """

## Shows health; pass max_value to change the maximum too.
func set_health(value: float, max_value: float = -1.0) -> void:
	if max_value > 0.0:
		health_bar.max_value = max_value
	health_bar.value = value
"""
	if "score" in elements:
		vars += "@onready var score_label: Label = %ScoreLabel\n"
		funcs += """

func set_score(value: int) -> void:
	score_label.text = "Score: " + str(value)
"""
	if "timer" in elements:
		vars += "@onready var timer_label: Label = %TimerLabel\n"
		funcs += """

## Shows a time as minutes:seconds.
func set_time(seconds: float) -> void:
	var total := maxi(int(seconds), 0)
	timer_label.text = "%02d:%02d" % [int(total / 60.0), total % 60]
"""
	if "ammo" in elements:
		vars += "@onready var ammo_label: Label = %AmmoLabel\n"
		funcs += """

## Shows ammo; pass max_ammo to show "current / max".
func set_ammo(current: int, max_ammo: int = -1) -> void:
	if max_ammo < 0:
		ammo_label.text = "Ammo: " + str(current)
	else:
		ammo_label.text = "Ammo: %d / %d" % [current, max_ammo]
"""
	return src + "\n" + vars + funcs


# ---------------------------------------------------------------- game manager

func _scaffold_game_manager(args: Dictionary) -> Dictionary:
	var path := str(args.get("path", "res://game_manager.gd"))
	var err := check_path(path, true)
	if err != "":
		return fail(err)
	if path.get_extension() != "gd":
		return fail("path must end with .gd")
	if FileAccess.file_exists(path) and not args.get("overwrite", false):
		return fail("%s already exists. Pass overwrite=true or another path." % path)
	var features: Array = []
	for f in args.get("features", GM_FEATURES):
		var feat := str(f)
		if not feat in GM_FEATURES:
			return fail("Unknown feature '%s'. Use: %s" % [feat, ", ".join(PackedStringArray(GM_FEATURES))])
		if not feat in features:
			features.append(feat)
	var autoload: bool = args.get("autoload", true)
	var name := str(args.get("autoload_name", "GameManager"))
	if autoload:
		if not name.is_valid_identifier():
			return fail("'%s' is not a valid autoload name." % name)
		if ClassDB.class_exists(name) or Engine.has_singleton(name):
			return fail("'%s' would hide a built-in class or singleton." % name)
		if ProjectSettings.has_setting("autoload/" + name):
			return fail("An autoload named '%s' already exists (%s)." % [name, ProjectSettings.get_setting("autoload/" + name)])
	var before := snapshot([path])
	var werr := _write_script(path, game_manager_script(features, name if autoload else ""))
	if werr != OK:
		return fail("Writing %s failed: %s" % [path, error_string(werr)])
	var changes := {}
	if autoload:
		changes = _register_autoload(name, path)
	_commit("Scaffold game manager", before, changes)
	await _rescan()
	var api: Array = ["new_game()"]
	if "score" in features:
		api.append_array(["score", "high_score", "add_score(points)", "signal score_changed"])
	if "lives" in features:
		api.append_array(["lives", "lose_life()", "add_life()", "signal lives_changed", "signal game_over"])
	if "save_load" in features:
		api.append_array(["save_game()", "load_game()", "save_data (extra values to save)"])
	if "scene_switching" in features:
		api.append_array(["change_scene(path)", "reload_scene()", "signal scene_changed"])
	var who := name if autoload else "the node with this script"
	return ok({
		"path": path,
		"autoload": name if autoload else "",
		"features": features,
		"api": api,
		"next_steps": [
			"Call it from anywhere, e.g. %s.%s." % [who, "add_score(10)" if "score" in features else "new_game()"],
			"Connect HUD updates to its signals in your game scene's _ready().",
		],
	})


static func game_manager_script(features: Array, autoload_name: String) -> String:
	var score := "score" in features
	var lives := "lives" in features
	var save := "save_load" in features
	var scenes := "scene_switching" in features
	var who := autoload_name if autoload_name != "" else "GameManager"
	var s := "extends Node\n"
	s += "## Game manager: global game state that survives scene changes.\n"
	s += "## Use it from any script as " + who + ".<member>, e.g. " + who + ".new_game().\n"
	s += "## Generated by Dradron.\n\n"
	if score:
		s += "## Emitted when the score changes.\nsignal score_changed(score: int)\n"
		s += "## Emitted when a new high score is reached.\nsignal high_score_changed(high_score: int)\n"
	if lives:
		s += "## Emitted when lives change.\nsignal lives_changed(lives: int)\n"
		s += "## Emitted when the last life is lost.\nsignal game_over\n"
	if save:
		s += "## Emitted after save_game() / load_game() succeed.\nsignal game_saved\nsignal game_loaded\n"
	if scenes:
		s += "## Emitted right before switching to another scene.\nsignal scene_changed(path: String)\n"
	s += "\n"
	if save:
		s += "const SAVE_PATH: String = \"user://savegame.json\"\n\n"
	if lives:
		s += "## Lives at the start of a new game.\n@export var starting_lives: int = 3\n\n"
	if score:
		s += "var score: int = 0\nvar high_score: int = 0\n"
	if lives:
		s += "var lives: int = 3\n"
	if save:
		s += "## Anything else to keep between sessions (unlocked levels, settings...). Saved as JSON.\nvar save_data: Dictionary = {}\n"
	s += "\n\nfunc _ready() -> void:\n"
	if save:
		s += "\tload_game()\n"
	if lives:
		s += "\tlives = starting_lives\n"
	if not save and not lives:
		s += "\tpass\n"
	s += "\n\n## Resets the state for a fresh game.\nfunc new_game() -> void:\n"
	if score:
		s += "\tscore = 0\n\tscore_changed.emit(score)\n"
	if lives:
		s += "\tlives = starting_lives\n\tlives_changed.emit(lives)\n"
	if not score and not lives:
		s += "\tpass\n"
	if score:
		s += """

func add_score(points: int) -> void:
	score += points
	score_changed.emit(score)
	if score > high_score:
		high_score = score
		high_score_changed.emit(high_score)
"""
	if lives:
		s += """

func lose_life() -> void:
	lives = maxi(lives - 1, 0)
	lives_changed.emit(lives)
	if lives == 0:
		game_over.emit()


func add_life() -> void:
	lives += 1
	lives_changed.emit(lives)
"""
	if save:
		s += """

## Writes the save file. Returns true on success.
func save_game() -> bool:
	var data: Dictionary = {"saved_at": Time.get_datetime_string_from_system(), "extra": save_data}
"""
		if score:
			s += "\tdata[\"high_score\"] = high_score\n"
		if lives:
			s += "\tdata[\"lives\"] = lives\n"
		s += """	var file := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if file == null:
		push_warning("Could not save the game: " + error_string(FileAccess.get_open_error()))
		return false
	file.store_string(JSON.stringify(data, "\\t"))
	file.close()
	game_saved.emit()
	return true


## Reads the save file if there is one. Returns true when something was loaded.
func load_game() -> bool:
	if not FileAccess.file_exists(SAVE_PATH):
		return false
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(SAVE_PATH))
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("The save file is damaged; ignoring it.")
		return false
	var data: Dictionary = parsed
	var extra: Variant = data.get("extra", {})
	if typeof(extra) == TYPE_DICTIONARY:
		save_data = extra
"""
		if score:
			s += "\thigh_score = int(data.get(\"high_score\", high_score))\n"
		s += "\tgame_loaded.emit()\n\treturn true\n"
	if scenes:
		s += """

## Switches to another scene file (deferred, so the current frame finishes first).
func change_scene(path: String) -> void:
	if not ResourceLoader.exists(path):
		push_warning("Scene not found: " + path)
		return
	scene_changed.emit(path)
	get_tree().call_deferred("change_scene_to_file", path)


## Restarts the current scene.
func reload_scene() -> void:
	get_tree().call_deferred("reload_current_scene")
"""
	return s


func group_title() -> String:
	return "Scaffolding"


func is_relevant(_project_classes: Dictionary) -> bool:
	return false
