@tool
extends RefCounted
## In-editor tests for the AnimationTree, Particles and Audio tool groups. Run with:
##   node scripts/godot-test.mjs animtree_fx_audio_tests.gd

const DIR := "res://t_atfx/"

var plugin: EditorPlugin
var passes := 0
var failures: Array[String] = []


func run(p: EditorPlugin) -> void:
	plugin = p
	for i in 10:
		await plugin.get_tree().process_frame
	var efs := EditorInterface.get_resource_filesystem()
	while efs.is_scanning():
		await plugin.get_tree().process_frame
	print("\n=== GodotPilot AnimationTree / Particles / Audio tests (Godot %s) ===" % Engine.get_version_info().string)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(DIR))
	await _test_registry()
	await _test_animation_tree()
	await _test_particles()
	await _test_audio()
	print("\n=== %d passed, %d failed ===" % [passes, failures.size()])
	for f in failures:
		print("FAILED: ", f)
	plugin.get_tree().quit(1 if not failures.is_empty() else 0)


# ---------------------------------------------------------------- helpers

func t(tool_name: String, args: Dictionary = {}) -> Dictionary:
	return await plugin.executor.execute(tool_name, args, "mcp")


func check(cond: bool, what: String, detail: Variant = null) -> void:
	if cond:
		passes += 1
		print("  ok   ", what)
	else:
		failures.append(what + ("" if detail == null else "  -> " + str(detail)))
		print("  FAIL ", what, "" if detail == null else "  -> " + str(detail))


func ok(r: Dictionary, what: String) -> bool:
	check(r.get("ok", false), what, r.get("error"))
	return r.get("ok", false)


func root() -> Node:
	return EditorInterface.get_edited_scene_root()


func node(path: String) -> Node:
	return root().get_node_or_null(path) if root() != null else null


func frames(n: int = 3) -> void:
	for i in n:
		await plugin.get_tree().process_frame


func undo() -> void:
	await t("editor_undo", {"history": "scene"})
	await frames(2)


func redo() -> void:
	await t("editor_redo", {"history": "scene"})
	await frames(2)


# ---------------------------------------------------------------- registry

func _test_registry() -> void:
	print("\n-- registry")
	var names: Array = plugin.registry.names()
	for n in ["create_animation_tree", "animtree_add_state", "animtree_add_transition", "animtree_remove_state",
			"animtree_remove_transition", "animtree_set_blend_point", "animtree_info", "animtree_set_parameter",
			"create_particles", "set_particles_params", "convert_particles",
			"add_audio_player", "set_audio_stream", "get_audio_info"]:
		check(n in names, "tool registered: " + n)
	var seen := {}
	for n in names:
		seen[n] = true
	check(seen.size() == names.size(), "tool names are unique")


# ---------------------------------------------------------------- AnimationTree

func _test_animation_tree() -> void:
	print("\n-- animation tree")
	ok(await t("create_scene", {"path": DIR + "hero.tscn", "root_type": "CharacterBody2D", "root_name": "Hero"}), "create hero scene")
	await t("add_node", {"type": "AnimationPlayer", "name": "Anim"})
	for a in ["idle", "run", "jump", "walk_left", "walk_right"]:
		await t("create_animation", {"path": "Anim", "name": a, "length": 0.5})
	check((node("Anim") as AnimationPlayer).has_animation("walk_right"), "animations ready")

	var bad: Dictionary = await t("create_animation_tree", {"anim_player": "Nope"})
	check(not bad.ok, "create_animation_tree rejects a missing player")
	ok(await t("create_animation_tree", {"anim_player": "Anim"}), "create_animation_tree")
	var tree := node("AnimationTree") as AnimationTree
	check(tree != null and tree.anim_player == NodePath("../Anim") and tree.tree_root is AnimationNodeStateMachine and tree.active, "tree wired to the player", tree.anim_player if tree else null)
	await undo()
	check(node("AnimationTree") == null, "undo removes the tree")
	await redo()
	tree = node("AnimationTree") as AnimationTree
	check(tree != null, "redo restores the tree")
	var sm := tree.tree_root as AnimationNodeStateMachine

	ok(await t("animtree_add_state", {"path": "AnimationTree", "name": "Idle", "animation": "idle"}), "add state Idle")
	ok(await t("animtree_add_state", {"path": "AnimationTree", "name": "Run", "animation": "run", "position": [400, 50]}), "add state Run")
	ok(await t("animtree_add_state", {"path": "AnimationTree", "name": "Movement", "type": "blend_space_1d"}), "add nested blend space")
	ok(await t("animtree_add_state", {"path": "AnimationTree", "name": "Air", "type": "state_machine"}), "add nested state machine")
	check(sm.has_node("Idle") and sm.has_node("Run") and sm.get_node("Movement") is AnimationNodeBlendSpace1D and sm.get_node("Air") is AnimationNodeStateMachine, "states added")
	check(sm.get_node_position("Run") == Vector2(400, 50), "graph position kept")
	var warned: Dictionary = await t("animtree_add_state", {"path": "AnimationTree", "name": "Dance", "animation": "dance"})
	check(warned.ok and str(warned.result.get("warning", "")).contains("dance"), "warns about a missing animation", warned.get("result"))
	await undo()
	check(not sm.has_node("Dance"), "undo removes the state")
	var dup: Dictionary = await t("animtree_add_state", {"path": "AnimationTree", "name": "Idle", "animation": "idle"})
	check(not dup.ok, "duplicate state rejected")
	var no_type: Dictionary = await t("animtree_add_state", {"path": "AnimationTree", "name": "X"})
	check(not no_type.ok, "state without animation or type rejected")

	var start: Dictionary = await t("animtree_add_transition", {"path": "AnimationTree", "from": "Start", "to": "Idle"})
	ok(start, "transition from Start")
	check(start.ok and start.result.advance_mode == "auto", "start transition advances automatically", start.get("result"))
	var to_run: Dictionary = await t("animtree_add_transition", {"path": "AnimationTree", "from": "Idle", "to": "Run", "advance_condition": "is_running", "xfade_time": 0.2, "switch_mode": "sync"})
	ok(to_run, "transition with a condition")
	check(to_run.ok and to_run.result.condition_parameter == "parameters/conditions/is_running", "condition parameter reported", to_run.get("result"))
	ok(await t("animtree_add_transition", {"path": "AnimationTree", "from": "Run", "to": "Idle", "advance_expression": "velocity.x == 0"}), "transition with an expression")
	var tr := sm.get_transition(1)
	check(sm.get_transition_count() == 3 and tr.advance_condition == &"is_running" and is_equal_approx(tr.xfade_time, 0.2) and tr.switch_mode == AnimationNodeStateMachineTransition.SWITCH_MODE_SYNC, "transition settings")
	var upd: Dictionary = await t("animtree_add_transition", {"path": "AnimationTree", "from": "Idle", "to": "Run", "xfade_time": 0.5})
	check(upd.ok and upd.result.has("updated") and is_equal_approx(tr.xfade_time, 0.5) and sm.get_transition_count() == 3, "existing transition updated", upd.get("result"))
	await undo()
	check(is_equal_approx(tr.xfade_time, 0.2), "undo restores the transition settings")
	var bad_tr: Dictionary = await t("animtree_add_transition", {"path": "AnimationTree", "from": "Idle", "to": "Nope"})
	check(not bad_tr.ok, "transition to a missing state rejected")
	var bad_expr: Dictionary = await t("animtree_add_transition", {"path": "AnimationTree", "from": "Idle", "to": "Movement", "advance_expression": "velocity.x ==="})
	check(not bad_expr.ok, "invalid expression rejected")

	# Nested state machine.
	ok(await t("animtree_add_state", {"path": "AnimationTree", "state_machine": "Air", "name": "Jump", "animation": "jump"}), "add state inside a nested machine")
	ok(await t("animtree_add_transition", {"path": "AnimationTree", "state_machine": "parameters/Air", "from": "Start", "to": "Jump"}), "nested start transition (parameters/ path)")
	var air := sm.get_node("Air") as AnimationNodeStateMachine
	check(air.has_node("Jump") and air.has_transition("Start", "Jump"), "nested machine edited")

	# Blend space points.
	ok(await t("animtree_set_blend_point", {"path": "AnimationTree", "blend_space": "Movement", "animation": "walk_left", "position": -1}), "blend point walk_left")
	ok(await t("animtree_set_blend_point", {"path": "AnimationTree", "blend_space": "Movement", "animation": "walk_right", "position": 1}), "blend point walk_right")
	ok(await t("animtree_set_blend_point", {"path": "AnimationTree", "blend_space": "Movement", "animation": "idle", "position": 0}), "blend point idle")
	var bs := sm.get_node("Movement") as AnimationNodeBlendSpace1D
	check(bs.get_blend_point_count() == 3, "three blend points")
	ok(await t("animtree_set_blend_point", {"path": "AnimationTree", "blend_space": "Movement", "animation": "walk_right", "position": 2}), "move a blend point")
	check(bs.get_blend_point_count() == 3 and bs.get_blend_point_position(1) == 2.0 and bs.max_space == 2.0, "point moved and range grown", bs.max_space)
	await undo()
	check(bs.get_blend_point_position(1) == 1.0 and bs.max_space == 1.0, "undo restores the point and range")
	ok(await t("animtree_set_blend_point", {"path": "AnimationTree", "blend_space": "Movement", "animation": "idle", "remove": true}), "remove a blend point")
	check(bs.get_blend_point_count() == 2, "point removed")
	await undo()
	check(bs.get_blend_point_count() == 3 and (bs.get_blend_point_node(2) as AnimationNodeAnimation).animation == &"idle", "undo restores the point")
	var not_bs: Dictionary = await t("animtree_set_blend_point", {"path": "AnimationTree", "blend_space": "Air", "animation": "idle", "position": 0})
	check(not not_bs.ok, "blend point on a state machine rejected")

	# Info and parameters.
	await frames(3)
	var info: Dictionary = await t("animtree_info", {"path": "AnimationTree"})
	ok(info, "animtree_info")
	if info.ok:
		var r: Dictionary = info.result.root
		check(r.type == "state_machine" and r.start_state == "Idle" and r.states.has("Run") and r.states.Run.animation == "run", "info lists states and the start state", r)
		check(r.states.Movement.points.size() == 3 and r.states.Air.states.has("Jump") and r.states.Air.start_state == "Jump", "info nests blend spaces and machines")
		check(r.transitions.any(func(x: Dictionary) -> bool: return x.get("advance_condition", "") == "is_running"), "info shows conditions")
		check(info.result.parameters.has("parameters/conditions/is_running") and info.result.parameters.has("parameters/Movement/blend_position"), "info lists parameters", info.result.parameters.keys())
	ok(await t("animtree_set_parameter", {"path": "AnimationTree", "parameter": "parameters/conditions/is_running", "value": true}), "set condition parameter")
	check(tree.get("parameters/conditions/is_running") == true, "condition set")
	await undo()
	check(tree.get("parameters/conditions/is_running") == false, "undo resets the condition")
	var bp: Dictionary = await t("animtree_set_parameter", {"path": "AnimationTree", "parameter": "Movement/blend_position", "value": 0.5})
	ok(bp, "set blend position (short name)")
	check(is_equal_approx(float(tree.get("parameters/Movement/blend_position")), 0.5), "blend position set", [bp.get("result"), tree.get("parameters/Movement/blend_position")])
	var bad_param: Dictionary = await t("animtree_set_parameter", {"path": "AnimationTree", "parameter": "parameters/nope", "value": 1})
	check(not bad_param.ok, "unknown parameter rejected")

	# Removing.
	ok(await t("animtree_remove_transition", {"path": "AnimationTree", "from": "Idle", "to": "Run"}), "remove transition")
	check(not sm.has_transition("Idle", "Run"), "transition removed")
	await undo()
	check(sm.has_transition("Idle", "Run") and _transition(sm, "Idle", "Run").advance_condition == &"is_running", "undo restores the same transition")
	var no_tr: Dictionary = await t("animtree_remove_transition", {"path": "AnimationTree", "from": "Run", "to": "Air"})
	check(not no_tr.ok, "removing a missing transition fails")
	ok(await t("animtree_remove_state", {"path": "AnimationTree", "name": "Run"}), "remove state")
	check(not sm.has_node("Run") and not sm.has_transition("Idle", "Run") and not sm.has_transition("Run", "Idle"), "state and its transitions removed")
	await undo()
	check(sm.has_node("Run") and sm.has_transition("Idle", "Run") and sm.has_transition("Run", "Idle") and sm.get_node_position("Run") == Vector2(400, 50), "undo restores the state, transitions and position")
	var no_start: Dictionary = await t("animtree_remove_state", {"path": "AnimationTree", "name": "Start"})
	check(not no_start.ok, "Start cannot be removed")
	var not_tree: Dictionary = await t("animtree_info", {"path": "Anim"})
	check(not not_tree.ok, "animtree_info on a non-tree fails")

	# Blend space 2D as the root.
	ok(await t("create_animation_tree", {"name": "Aim", "root": "blend_space_2d"}), "tree with a 2D blend space root")
	ok(await t("animtree_set_blend_point", {"path": "Aim", "animation": "walk_left", "position": [-1, 0]}), "2D blend point")
	var bs2 := (node("Aim") as AnimationTree).tree_root as AnimationNodeBlendSpace2D
	check(bs2.get_blend_point_count() == 1 and bs2.get_blend_point_position(0) == Vector2(-1, 0), "2D point placed")
	var bad_pos: Dictionary = await t("animtree_set_blend_point", {"path": "Aim", "animation": "idle", "position": 3})
	check(not bad_pos.ok, "2D point needs [x, y]")
	ok(await t("save_scene"), "save hero scene")


func _transition(sm: AnimationNodeStateMachine, from: StringName, to: StringName) -> AnimationNodeStateMachineTransition:
	for i in sm.get_transition_count():
		if sm.get_transition_from(i) == from and sm.get_transition_to(i) == to:
			return sm.get_transition(i)
	return null


# ---------------------------------------------------------------- particles

func _test_particles() -> void:
	print("\n-- particles")
	ok(await t("create_scene", {"path": DIR + "fx.tscn", "root_type": "Node3D", "root_name": "Fx"}), "create fx scene")
	await t("add_node", {"type": "Node2D", "name": "Layer2D"})
	var fire: Dictionary = await t("create_particles", {"preset": "fire", "parent": "Layer2D", "position": [100, 50]})
	ok(fire, "create_particles fire (2D GPU)")
	var fp := node("Layer2D/FireParticles") as GPUParticles2D
	var mat := fp.process_material as ParticleProcessMaterial if fp else null
	check(fp != null and fp.position == Vector2(100, 50) and fp.texture != null, "fire node placed with a texture")
	check(mat != null and mat.particle_flag_disable_z and mat.color_ramp is GradientTexture1D and mat.scale_curve is CurveTexture and mat.gravity.y < 0 and mat.emission_shape == ParticleProcessMaterial.EMISSION_SHAPE_SPHERE, "fire process material set up", mat.gravity if mat else null)
	await undo()
	check(node("Layer2D/FireParticles") == null, "undo removes the emitter")
	await redo()
	fp = node("Layer2D/FireParticles") as GPUParticles2D
	check(fp != null, "redo restores the emitter")

	ok(await t("create_particles", {"preset": "explosion", "gpu": false, "parent": "Layer2D", "name": "Boom"}), "create explosion (2D CPU)")
	var boom := node("Layer2D/Boom") as CPUParticles2D
	check(boom != null and boom.one_shot and boom.explosiveness == 1.0 and boom.color_ramp is Gradient and boom.scale_amount_curve != null and boom.gravity.y > 0, "CPU explosion set up")
	ok(await t("create_particles", {"preset": "snow", "dimension": "3d", "position": [0, 5, 0], "amount": 300}), "create snow (3D GPU)")
	var snow := node("SnowParticles") as GPUParticles3D
	var quad := snow.draw_pass_1 as QuadMesh if snow else null
	check(snow != null and snow.amount == 300 and snow.position == Vector3(0, 5, 0) and quad != null and (quad.material as StandardMaterial3D).billboard_mode == BaseMaterial3D.BILLBOARD_PARTICLES, "3D snow with a billboard quad")
	check(snow != null and (snow.process_material as ParticleProcessMaterial).emission_shape == ParticleProcessMaterial.EMISSION_SHAPE_BOX and (snow.process_material as ParticleProcessMaterial).emission_box_extents.x == 5.0, "snow emits from a box")
	ok(await t("create_particles", {"preset": "confetti", "dimension": "3d", "gpu": false, "one_shot": true}), "create confetti (3D CPU)")
	var conf := node("ConfettiParticles") as CPUParticles3D
	check(conf != null and conf.one_shot and conf.mesh != null and conf.color_initial_ramp != null, "CPU confetti with mesh and color variation")
	var bad: Dictionary = await t("create_particles", {"preset": "lava"})
	check(not bad.ok, "unknown preset rejected")

	var old_ramp: Texture2D = mat.color_ramp if mat else null
	fp = node("Layer2D/FireParticles") as GPUParticles2D
	mat = fp.process_material as ParticleProcessMaterial
	old_ramp = mat.color_ramp
	var sp: Dictionary = await t("set_particles_params", {"path": "Layer2D/FireParticles", "params": {
		"amount": 80, "lifetime": 2, "initial_velocity": [10, 20], "color_ramp": ["#ffffff", "#0000ff00"],
		"emission_shape": "box", "emission_extents": [20, 5], "scale_curve": [0.2, 1, 0.5], "direction": [1, 0]}})
	ok(sp, "set_particles_params on GPU")
	var cr := mat.color_ramp as GradientTexture1D
	check(fp.amount == 80 and fp.lifetime == 2.0 and mat.initial_velocity_min == 10.0 and mat.initial_velocity_max == 20.0, "node and velocity params")
	check(cr != null and cr.gradient.colors[1].is_equal_approx(Color(0, 0, 1, 0)) and mat.emission_shape == ParticleProcessMaterial.EMISSION_SHAPE_BOX and mat.emission_box_extents == Vector3(20, 5, 1) and mat.direction == Vector3(1, 0, 0), "material params")
	check(mat.scale_curve is CurveTexture and (mat.scale_curve as CurveTexture).curve.point_count == 3, "custom scale curve")
	await undo()
	check(fp.amount == 40 and mat.color_ramp == old_ramp and mat.emission_shape == ParticleProcessMaterial.EMISSION_SHAPE_SPHERE, "undo restores the params")
	ok(await t("set_particles_params", {"path": "Layer2D/Boom", "params": {"scale": [0.5, 1], "gravity": [0, 200], "emission_shape": "box", "emission_extents": [30, 10], "color": "#ff0000"}}), "set_particles_params on CPU")
	check(boom.scale_amount_min == 0.5 and boom.gravity == Vector2(0, 200) and boom.emission_shape == CPUParticles2D.EMISSION_SHAPE_RECTANGLE and boom.emission_rect_extents == Vector2(30, 10) and boom.color == Color.RED, "CPU params")
	var unknown: Dictionary = await t("set_particles_params", {"path": "Layer2D/Boom", "params": {"wobble": 1}})
	check(not unknown.ok, "unknown param rejected")
	var bad_val: Dictionary = await t("set_particles_params", {"path": "Layer2D/Boom", "params": {"emission_shape": "torus"}})
	check(not bad_val.ok, "bad emission shape rejected")
	var not_particles: Dictionary = await t("set_particles_params", {"path": "Layer2D", "params": {"amount": 3}})
	check(not not_particles.ok, "non-particle node rejected")
	var tex_3d: Dictionary = await t("set_particles_params", {"path": "SnowParticles", "params": {"texture": "res://icon.svg"}})
	check(not tex_3d.ok, "texture on 3D particles rejected")

	# GPU -> CPU and back.
	var old := fp
	ok(await t("convert_particles", {"path": "Layer2D/FireParticles", "to": "cpu"}), "convert GPU to CPU")
	var cpu := node("Layer2D/FireParticles")
	check(cpu is CPUParticles2D and cpu.get("amount") == 40 and (cpu as Node2D).position == Vector2(100, 50) and cpu.get_index() == 0, "converted node keeps name, amount, position and index", cpu)
	check(cpu is CPUParticles2D and (cpu as CPUParticles2D).color_ramp != null and (cpu as CPUParticles2D).texture != null, "conversion keeps the color ramp and texture")
	await undo()
	check(node("Layer2D/FireParticles") == old, "undo brings back the GPU node")
	await redo()
	check(node("Layer2D/FireParticles") is CPUParticles2D, "redo converts again")
	ok(await t("convert_particles", {"path": "ConfettiParticles", "to": "gpu"}), "convert 3D CPU to GPU")
	var g3 := node("ConfettiParticles") as GPUParticles3D
	check(g3 != null and g3.one_shot and g3.draw_pass_1 != null and g3.process_material is ParticleProcessMaterial, "3D conversion keeps mesh and settings")
	var same: Dictionary = await t("convert_particles", {"path": "SnowParticles", "to": "gpu"})
	check(not same.ok, "converting to the same kind fails")
	ok(await t("save_scene"), "save fx scene")


# ---------------------------------------------------------------- audio

func _test_audio() -> void:
	print("\n-- audio")
	var wav_path := DIR + "beep.wav"
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = 22050
	wav.stereo = false
	var data := PackedByteArray()
	data.resize(11025 * 2)  # 0.5 s of 16-bit mono
	for i in 11025:
		data.encode_s16(i * 2, int(sin(i * 0.1) * 8000.0))
	wav.data = data
	check(wav.save_to_wav(wav_path) == OK, "test WAV written")
	var efs := EditorInterface.get_resource_filesystem()
	efs.scan()
	for i in 600:
		await frames(1)
		if not efs.is_scanning() and ResourceLoader.exists(wav_path) and FileAccess.file_exists(wav_path + ".import"):
			break
	await frames(5)
	check(load(wav_path) is AudioStreamWAV, "test WAV imported")

	var info: Dictionary = await t("get_audio_info", {"path": wav_path})
	ok(info, "get_audio_info")
	if info.ok:
		var r: Dictionary = info.result
		check(r.type == "AudioStreamWAV" and absf(float(r.length_seconds) - 0.5) < 0.02 and int(r.mix_rate) == 22050 and r.loops == false, "info: type, length, rate, loop", r)
		check(r.importer == "wav" and (r.import_params as Dictionary).has("edit/loop_mode"), "info: import params", r.get("import_params"))
	var missing: Dictionary = await t("get_audio_info", {"path": DIR + "nope.ogg"})
	check(not missing.ok, "get_audio_info on a missing file fails")

	ok(await t("create_scene", {"path": DIR + "sound.tscn", "root_type": "Node2D", "root_name": "Sound"}), "create sound scene")
	var loop_before := _import_loop_mode(wav_path)
	var add: Dictionary = await t("add_audio_player", {"dimension": "2d", "stream": wav_path, "volume_db": -6, "max_distance": 500, "loop": true, "position": [10, 20]})
	ok(add, "add_audio_player 2D with loop")
	await frames(5)
	var p := node("BeepSound") as AudioStreamPlayer2D
	check(p != null and p.stream != null and p.volume_db == -6.0 and p.max_distance == 500.0 and p.bus == &"Master" and p.position == Vector2(10, 20), "player configured", add.get("result"))
	check(_import_loop_mode(wav_path) == 2, "loop written to the import settings", _import_loop_mode(wav_path))
	var fresh := ResourceLoader.load(wav_path, "", ResourceLoader.CACHE_MODE_IGNORE) as AudioStreamWAV
	check(fresh != null and fresh.loop_mode == AudioStreamWAV.LOOP_FORWARD, "reimported stream loops")
	await undo()
	await frames(5)
	check(node("BeepSound") == null and _import_loop_mode(wav_path) == loop_before, "undo removes the player and restores the import", _import_loop_mode(wav_path))
	await redo()
	await frames(5)
	check(node("BeepSound") != null and _import_loop_mode(wav_path) == 2, "redo")

	ok(await t("add_audio_player", {"stream": wav_path, "name": "Music", "autoplay": true}), "add_audio_player (no dimension)")
	var music := node("Music") as AudioStreamPlayer
	check(music != null and music.autoplay, "plain AudioStreamPlayer added")
	var bad_bus: Dictionary = await t("add_audio_player", {"stream": wav_path, "bus": "NoSuchBus"})
	check(not bad_bus.ok, "unknown bus rejected")
	var bad_stream: Dictionary = await t("add_audio_player", {"stream": DIR + "missing.wav"})
	check(not bad_stream.ok, "missing stream rejected")

	ok(await t("set_audio_stream", {"path": "Music", "volume_db": -3, "pitch_scale": 1.2, "autoplay": false}), "set_audio_stream")
	check(music.volume_db == -3.0 and is_equal_approx(music.pitch_scale, 1.2) and not music.autoplay, "player updated")
	await undo()
	check(music.volume_db == 0.0 and music.pitch_scale == 1.0 and music.autoplay, "undo restores the player")
	ok(await t("set_audio_stream", {"path": "Music", "stream": ""}), "clear the stream")
	check(music.stream == null, "stream cleared")
	await undo()
	check(music.stream != null, "undo restores the stream")
	var nothing: Dictionary = await t("set_audio_stream", {"path": "Music"})
	check(not nothing.ok, "set_audio_stream with nothing to change fails")
	var not_player: Dictionary = await t("set_audio_stream", {"path": ".", "volume_db": 1})
	check(not not_player.ok, "set_audio_stream on a non-player fails")
	ok(await t("save_scene"), "save sound scene")


func _import_loop_mode(path: String) -> int:
	var cf := ConfigFile.new()
	if cf.load(path + ".import") != OK:
		return -1
	return int(cf.get_value("params", "edit/loop_mode", -1))
