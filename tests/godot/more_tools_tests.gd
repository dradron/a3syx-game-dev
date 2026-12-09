@tool
extends RefCounted
## In-editor tests for the 0.6 tool groups (nodes, scenes, resources, files, project settings,
## editor, runtime, tile maps, animation, build). Run with:
##   node scripts/godot-test.mjs more_tools_tests.gd

const Settings = preload("res://addons/dradron/settings.gd")
const ToolExecutorScript = preload("res://addons/dradron/tools/tool_executor.gd")
## Split so move_file's reference update does not rewrite this running script.
const GLOW := "res://t2/" + "glow.gdshader"
const GLOW2 := "res://t2/sub/" + "glow2.gdshader"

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
	print("\n=== Dradron extra tool tests (Godot %s) ===" % Engine.get_version_info().string)
	await _test_registry()
	await _test_nodes()
	await _test_scenes()
	await _test_resources()
	await _test_files()
	await _test_settings()
	await _test_editor()
	await _test_tilemap()
	await _test_animation()
	await _test_build()
	await _test_runtime()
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


# ---------------------------------------------------------------- registry / approval

func _test_registry() -> void:
	print("\n-- registry")
	var names: Array = plugin.registry.names()
	check(names.size() >= 100, "at least 100 tools", names.size())
	print("     (%d tools)" % names.size())
	var shell: RefCounted = plugin.registry.get_tool("run_shell_command")
	var gd: RefCounted = plugin.registry.get_tool("run_gdscript")
	check(shell != null and shell.dangerous and gd != null and gd.dangerous, "terminal and editor-script tools are marked dangerous")
	var write: RefCounted = plugin.registry.get_tool("write_file")
	var ex: RefCounted = plugin.executor
	var keep_auto: Variant = Settings.get_value("auto_approve")
	var keep_danger: Variant = Settings.get_value("auto_approve_dangerous")
	Settings.set_value("auto_approve", true)
	Settings.set_value("auto_approve_dangerous", false)
	check(not ex.needs_approval(write, "chat") and ex.needs_approval(shell, "chat"), "auto-approve still asks for dangerous tools")
	Settings.set_value("auto_approve_dangerous", true)
	check(not ex.needs_approval(shell, "chat"), "dangerous tools run without asking when allowed")
	Settings.set_value("auto_approve", false)
	Settings.set_value("auto_approve_dangerous", false)
	check(ex.needs_approval(shell, "chat") and ex.needs_approval(write, "chat"), "default asks for both")
	Settings.set_value("auto_approve", keep_auto)
	Settings.set_value("auto_approve_dangerous", keep_danger)
	var seen := {}
	for n in names:
		seen[n] = true
	check(seen.size() == names.size(), "tool names are unique")
	await _test_profiles()


func _test_profiles() -> void:
	print("\n-- tool profiles and discovery")
	var reg: RefCounted = plugin.registry
	var keep_profile: Variant = Settings.get_value("tools/profile")
	var keep_groups: Variant = Settings.get_value("tools/groups")
	Settings.set_value("tools/profile", "smart")
	Settings.set_value("tools/groups", {})
	var listed: Array = reg.listed_names()
	check(listed.size() < reg.names().size(), "smart profile lists fewer tools", "%d of %d" % [listed.size(), reg.names().size()])
	check("find_tools" in listed and "call_tool" in listed and "add_node" in listed, "core and discovery tools are listed")
	check(not "game_send_input" in listed, "running-game tools hidden while nothing runs")
	check(reg.list().size() == listed.size(), "list() follows the profile")
	Settings.set_value("tools/groups", {"tilemap": "on", "node_ops": "off"})
	listed = reg.listed_names()
	check("tilemap_set_cells" in listed and not "find_nodes" in listed, "per-group overrides")
	Settings.set_value("tools/profile", "all")
	check(reg.listed_names().size() == reg.names().size(), "all profile lists everything")
	Settings.set_value("tools/profile", "smart")
	Settings.set_value("tools/groups", {})

	var groups: Dictionary = await t("find_tools")
	check(groups.ok and groups.result.groups.any(func(g: Dictionary) -> bool: return g.group == "tilemap" and g.tools > 0), "find_tools lists groups", groups.get("result"))
	var found: Dictionary = await t("find_tools", {"query": "tile cells"})
	check(found.ok and found.result.tools.any(func(x: Dictionary) -> bool: return x.name == "tilemap_set_cells" and x.has("input_schema")), "find_tools by query returns schemas", found.get("result"))
	var by_group: Dictionary = await t("find_tools", {"group": "animation"})
	check(by_group.ok and by_group.result.tools.size() == reg.tools_of(reg.group_of("create_animation")).size(), "find_tools by group")
	var called: Dictionary = await t("call_tool", {"name": "get_project_info", "arguments": {}})
	check(called.ok and called.result.name == "Dradron Demo", "call_tool runs a tool", called.get("error"))
	var bad: Dictionary = await t("call_tool", {"name": "no_such_tool"})
	check(not bad.ok and "Unknown tool" in bad.error, "call_tool with an unknown tool")
	var loop: Dictionary = await t("call_tool", {"name": "call_tool", "arguments": {"name": "get_project_info"}})
	check(not loop.ok, "call_tool cannot call itself")
	# Approvals apply to the inner tool.
	var asked: Array = []
	var ex: RefCounted = plugin.executor
	var keep_handler: Callable = ex.approval_handler
	var keep_auto: Variant = Settings.get_value("auto_approve")
	Settings.set_value("auto_approve", false)
	ex.approval_handler = func(info: Dictionary) -> String:
		asked.append(info.name)
		return "reject"
	var rejected: Dictionary = await ex.execute("call_tool", {"name": "create_folder", "arguments": {"path": "res://t2/nope"}}, "chat")
	check(not rejected.ok and asked == ["create_folder"] and not DirAccess.dir_exists_absolute("res://t2/nope"), "call_tool asks for approval of the real tool", asked)
	ex.approval_handler = keep_handler
	Settings.set_value("auto_approve", keep_auto)
	Settings.set_value("tools/profile", keep_profile)
	Settings.set_value("tools/groups", keep_groups)


# ---------------------------------------------------------------- nodes

func _test_nodes() -> void:
	print("\n-- node operations")
	ok(await t("create_scene", {"path": "res://t2/main.tscn", "root_type": "Node2D", "root_name": "Main"}), "create_scene main")
	await t("add_node", {"type": "Area2D", "name": "EnemyA"})
	await t("add_node", {"type": "Area2D", "name": "EnemyB"})
	await t("add_node", {"type": "CollisionShape2D", "parent": "EnemyA"})
	await t("add_node", {"type": "Sprite2D", "name": "Deco", "properties": {"texture": "res://icon.svg"}})
	await t("add_node", {"type": "Control", "name": "Hud"})
	check(root().get_child_count() == 4, "scene built", root().get_child_count())

	var found: Dictionary = await t("find_nodes", {"name": "enemy*"})
	check(found.ok and found.result.count == 2, "find_nodes by name pattern", found.get("result"))
	var by_type: Dictionary = await t("find_nodes", {"type": "CollisionObject2D"})
	check(by_type.ok and by_type.result.count == 2, "find_nodes by base class", by_type.get("result"))

	ok(await t("move_node", {"path": "Deco", "index": 0}), "move_node")
	check(root().get_child(0).name == "Deco", "Deco is first")
	ok(await t("editor_undo", {"history": "scene"}), "editor_undo")
	check(root().get_child(0).name == "EnemyA", "undo restored the order", root().get_child(0).name)
	ok(await t("editor_redo", {"history": "scene"}), "editor_redo")
	check(root().get_child(0).name == "Deco", "redo moved it again")

	ok(await t("add_to_group", {"paths": ["EnemyA", "EnemyB"], "group": "enemies"}), "add_to_group")
	check(node("EnemyA").is_in_group("enemies") and node("EnemyB").is_in_group("enemies"), "nodes in group")
	var groups: Dictionary = await t("list_groups")
	check(groups.ok and groups.result.groups.get("enemies", []).size() == 2, "list_groups", groups.get("result"))
	ok(await t("remove_from_group", {"paths": ["EnemyB"], "group": "enemies"}), "remove_from_group")
	check(not node("EnemyB").is_in_group("enemies"), "EnemyB left the group")

	ok(await t("connect_signal", {"source": "EnemyA", "signal": "body_entered", "target": ".", "method": "_on_hit"}), "connect_signal")
	var conns: Dictionary = await t("list_signal_connections", {"path": "EnemyA"})
	check(conns.ok and conns.result.connections.size() == 1 and conns.result.connections[0].method == "_on_hit", "list_signal_connections", conns.get("result"))
	ok(await t("disconnect_signal", {"source": "EnemyA", "signal": "body_entered", "target": ".", "method": "_on_hit"}), "disconnect_signal")
	check(not node("EnemyA").is_connected("body_entered", Callable(root(), "_on_hit")), "disconnected")
	await t("editor_undo", {"history": "scene"})
	check(node("EnemyA").is_connected("body_entered", Callable(root(), "_on_hit")), "undo reconnects")
	var bad_disc: Dictionary = await t("disconnect_signal", {"source": "EnemyB", "signal": "body_entered", "target": ".", "method": "_on_hit"})
	check(not bad_disc.ok, "disconnecting a missing connection fails")

	var warns: Dictionary = await t("get_node_warnings")
	check(warns.ok and warns.result.warnings.any(func(w: Dictionary) -> bool: return w.path == "EnemyA/CollisionShape2D"), "get_node_warnings finds the shapeless CollisionShape2D", warns.get("result"))

	ok(await t("set_control_layout", {"path": "Hud", "preset": "full_rect"}), "set_control_layout")
	var hud := node("Hud") as Control
	check(hud.anchor_right == 1.0 and hud.anchor_bottom == 1.0, "Hud anchors full rect")
	var not_control: Dictionary = await t("set_control_layout", {"path": "Deco", "preset": "center"})
	check(not not_control.ok, "layout on a non-Control fails")

	ok(await t("set_layer_name", {"kind": "2d_physics", "layer": 2, "name": "enemies"}), "set_layer_name")
	var layers: Dictionary = await t("set_collision_layers", {"path": "EnemyA", "layers": ["enemies", 3], "mask": [1]})
	ok(layers, "set_collision_layers")
	check((node("EnemyA") as Area2D).collision_layer == 6 and (node("EnemyA") as Area2D).collision_mask == 1, "collision bits", layers.get("result"))
	var bad_layer: Dictionary = await t("set_collision_layers", {"path": "EnemyA", "layers": ["nope"]})
	check(not bad_layer.ok, "unknown layer name rejected")
	ok(await t("save_scene"), "save main scene")


# ---------------------------------------------------------------- scenes

func _test_scenes() -> void:
	print("\n-- scene operations")
	var br: Dictionary = await t("save_branch_as_scene", {"path": "EnemyA", "scene_path": "res://t2/enemy.tscn"})
	ok(br, "save_branch_as_scene")
	check(FileAccess.file_exists("res://t2/enemy.tscn"), "branch scene written")
	var enemy := node("EnemyA")
	check(enemy != null and enemy.scene_file_path == "res://t2/enemy.tscn", "branch replaced by an instance")
	check(enemy != null and enemy.get_index() == 1, "instance kept its position", enemy.get_index() if enemy else -1)
	check(enemy != null and enemy.is_connected("body_entered", Callable(root(), "_on_hit")), "instance kept the signal connection")
	var packed := load("res://t2/enemy.tscn") as PackedScene
	var inst := packed.instantiate()
	check(inst.get_node_or_null("CollisionShape2D") != null, "branch scene contains the children")
	inst.free()
	await t("editor_undo", {"history": "scene"})
	check(node("EnemyA") != null and node("EnemyA").scene_file_path == "" and not FileAccess.file_exists("res://t2/enemy.tscn"), "undo restores the branch and removes the file")
	await t("editor_redo", {"history": "scene"})
	check(node("EnemyA") != null and node("EnemyA").scene_file_path == "res://t2/enemy.tscn", "redo")
	ok(await t("save_scene"), "save")

	var inh: Dictionary = await t("create_inherited_scene", {"base_scene": "res://t2/enemy.tscn", "path": "res://t2/boss.tscn", "open": false})
	ok(inh, "create_inherited_scene")
	var boss_text := FileAccess.get_file_as_string("res://t2/boss.tscn")
	check(boss_text.contains("instance=ExtResource") and boss_text.contains("enemy.tscn"), "inherited scene references its base", boss_text.left(300))

	var deps: Dictionary = await t("get_scene_dependencies", {"path": "res://t2/main.tscn", "recursive": true})
	var dep_paths: Array = deps.result.dependencies.map(func(d: Dictionary) -> String: return d.path) if deps.ok else []
	check("res://t2/enemy.tscn" in dep_paths and "res://icon.svg" in dep_paths, "get_scene_dependencies", dep_paths)
	ok(await t("reload_scene"), "reload_scene")
	check(root() != null and root().name == "Main", "scene still open after reload")


# ---------------------------------------------------------------- resources

func _test_resources() -> void:
	print("\n-- resources")
	var cr: Dictionary = await t("create_resource", {"path": "res://t2/mat.tres", "type": "StandardMaterial3D", "properties": {"albedo_color": "#ff0000"}})
	ok(cr, "create_resource")
	var mat := ResourceLoader.load("res://t2/mat.tres", "", ResourceLoader.CACHE_MODE_IGNORE) as StandardMaterial3D
	check(mat != null and mat.albedo_color.is_equal_approx(Color.RED), "material saved with its color")
	var bad: Dictionary = await t("create_resource", {"path": "res://t2/x.tres", "type": "Node2D"})
	check(not bad.ok, "create_resource rejects non-resources")
	var props: Dictionary = await t("get_resource_properties", {"path": "res://t2/mat.tres", "changed_only": true})
	check(props.ok and props.result.properties.any(func(e: Dictionary) -> bool: return e.name == "albedo_color"), "get_resource_properties", props.get("result"))
	ok(await t("set_resource_property", {"path": "res://t2/mat.tres", "property": "metallic", "value": 0.5}), "set_resource_property")
	check(FileAccess.get_file_as_string("res://t2/mat.tres").contains("metallic = 0.5"), "file updated")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.get_file_as_string("res://t2/mat.tres").contains("metallic = 0.5"), "undo restores the file")

	var code := "shader_type canvas_item;\nuniform float strength = 1.0;\nuniform vec4 tint : source_color = vec4(1.0);\nvoid fragment() {\n\tCOLOR *= tint * strength;\n}\n"
	var sm: Dictionary = await t("create_shader_material", {"shader_path": GLOW, "shader_code": code, "material_path": "res://t2/glow.tres", "node_path": "Deco", "parameters": {"strength": 2.0}})
	ok(sm, "create_shader_material")
	var deco := node("Deco") as Sprite2D
	check(deco.material is ShaderMaterial and is_equal_approx(float((deco.material as ShaderMaterial).get_shader_parameter("strength")), 2.0), "material assigned with parameter")
	check(sm.ok and sm.result.uniforms.size() == 2, "uniforms listed", sm.get("result"))
	ok(await t("set_shader_parameter", {"material_path": "res://t2/glow.tres", "parameter": "tint", "value": "#00ff00"}), "set_shader_parameter")
	var glow := ResourceLoader.load("res://t2/glow.tres", "", ResourceLoader.CACHE_MODE_IGNORE) as ShaderMaterial
	var tint: Variant = glow.get_shader_parameter("tint")
	check(tint is Color and (tint as Color).is_equal_approx(Color(0, 1, 0)), "tint saved", tint)
	var bad_param: Dictionary = await t("set_shader_parameter", {"material_path": "res://t2/glow.tres", "parameter": "nope", "value": 1})
	check(not bad_param.ok and "strength" in bad_param.error, "unknown uniform lists the real ones", bad_param.error)
	ok(await t("save_scene"), "save")


# ---------------------------------------------------------------- files

func _test_files() -> void:
	print("\n-- files")
	ok(await t("create_folder", {"path": "res://t2/sub"}), "create_folder")
	check(DirAccess.dir_exists_absolute("res://t2/sub"), "folder exists")
	ok(await t("copy_file", {"from": "res://t2/enemy.tscn", "to": "res://t2/sub/enemy_copy.tscn"}), "copy_file")
	var orig_head := FileAccess.get_file_as_string("res://t2/enemy.tscn").get_slice("\n", 0)
	var copy_head := FileAccess.get_file_as_string("res://t2/sub/enemy_copy.tscn").get_slice("\n", 0)
	check(FileAccess.file_exists("res://t2/sub/enemy_copy.tscn") and (not orig_head.contains("uid=") or orig_head != copy_head), "copy has no duplicate uid", copy_head)

	var mv: Dictionary = await t("move_file", {"from": GLOW, "to": GLOW2})
	ok(mv, "move_file")
	check(FileAccess.file_exists(GLOW2) and not FileAccess.file_exists(GLOW), "file moved")
	check(FileAccess.get_file_as_string("res://t2/glow.tres").contains(GLOW2), "reference updated in glow.tres", mv.get("result"))
	var refs: Dictionary = await t("find_references", {"path": GLOW2})
	check(refs.ok and "res://t2/glow.tres" in refs.result.referenced_by, "find_references", refs.get("result"))
	await t("editor_undo", {"history": "global"})
	check(FileAccess.file_exists(GLOW) and FileAccess.get_file_as_string("res://t2/glow.tres").contains(GLOW), "undo moves it back")
	await t("editor_redo", {"history": "global"})

	var found: Dictionary = await t("search_in_files", {"query": "uniform float", "dir": "res://t2"})
	check(found.ok and found.result.count >= 1 and str(found.result.matches[0]).contains("glow2.gdshader:2:"), "search_in_files", found.get("result"))
	var re_found: Dictionary = await t("search_in_files", {"query": "uniform\\s+vec4", "regex": true, "extensions": ["gdshader"], "dir": "res://t2"})
	check(re_found.ok and re_found.result.count == 1, "regex search", re_found.get("result"))
	var dry: Dictionary = await t("replace_in_files", {"find": "strength", "replace": "power", "extensions": ["gdshader"], "dry_run": true})
	check(dry.ok and dry.result.files.get(GLOW2, 0) == 2, "replace dry run counts", dry.get("result"))
	check(FileAccess.get_file_as_string(GLOW2).contains("strength"), "dry run changes nothing")
	ok(await t("replace_in_files", {"find": "strength", "replace": "power", "extensions": ["gdshader"]}), "replace_in_files")
	check(FileAccess.get_file_as_string(GLOW2).contains("uniform float power"), "replaced")
	await t("editor_undo", {"history": "global"})
	check(FileAccess.get_file_as_string(GLOW2).contains("uniform float strength"), "undo restores the replace")

	var info: Dictionary = await t("get_file_info", {"path": "res://icon.svg"})
	check(info.ok and str(info.result.get("uid", "")).begins_with("uid://") and info.result.get("imported") == true, "get_file_info", info.get("result"))
	ok(await t("delete_file", {"path": "res://t2/sub/enemy_copy.tscn"}), "delete_file")
	check(not FileAccess.file_exists("res://t2/sub/enemy_copy.tscn"), "deleted")
	await t("editor_undo", {"history": "global"})
	check(FileAccess.file_exists("res://t2/sub/enemy_copy.tscn"), "undo restores the deleted file")
	var protected: Dictionary = await t("delete_file", {"path": "res://addons/dradron/plugin.gd"})
	check(not protected.ok, "cannot delete Dradron's own files")
	var escape: Dictionary = await t("move_file", {"from": "res://icon.svg", "to": "res://../icon.svg"})
	check(not escape.ok, "move outside the project refused")


# ---------------------------------------------------------------- project settings

func _test_settings() -> void:
	print("\n-- project settings")
	var name: Dictionary = await t("get_project_setting", {"name": "application/config/name"})
	check(name.ok and name.result.value == "Dradron Demo", "get_project_setting", name.get("result"))
	var many: Dictionary = await t("get_project_setting", {"name": "display/window/size/"})
	check(many.ok and many.result.settings.has("display/window/size/viewport_width"), "settings by prefix")
	var old_w: int = ProjectSettings.get_setting("display/window/size/viewport_width")
	ok(await t("set_project_setting", {"name": "display/window/size/viewport_width", "value": 800}), "set_project_setting")
	check(typeof(ProjectSettings.get_setting("display/window/size/viewport_width")) == TYPE_INT and int(ProjectSettings.get_setting("display/window/size/viewport_width")) == 800, "value applied as int")
	await t("editor_undo", {"history": "global"})
	check(int(ProjectSettings.get_setting("display/window/size/viewport_width")) == old_w, "undo restores the setting")

	ok(await t("add_input_action", {"action": "jump", "events": ["Space", "joy_button_0", "mouse_left"]}), "add_input_action")
	var acts: Dictionary = await t("list_input_actions")
	check(acts.ok and acts.result.actions.has("jump") and acts.result.actions.jump.events.size() == 3, "input action listed", acts.get("result"))
	await t("add_input_action", {"action": "jump", "events": ["W", "Space"]})
	acts = await t("list_input_actions")
	check(acts.result.actions.jump.events.size() == 4, "events added without duplicates", acts.result.actions.jump)
	var bad_ev: Dictionary = await t("add_input_action", {"action": "x", "events": ["NotAKey123"]})
	check(not bad_ev.ok, "unknown key rejected")
	ok(await t("remove_input_action", {"action": "jump"}), "remove_input_action")
	check(not ProjectSettings.has_setting("input/jump"), "action removed")

	await t("write_file", {"path": "res://t2/state.gd", "content": "extends Node\n\nvar score := 0\n"})
	ok(await t("add_autoload", {"name": "GameState", "path": "res://t2/state.gd"}), "add_autoload")
	check(str(ProjectSettings.get_setting("autoload/GameState", "")).ends_with("res://t2/state.gd"), "autoload registered")
	ok(await t("remove_autoload", {"name": "GameState"}), "remove_autoload")
	check(not ProjectSettings.has_setting("autoload/GameState"), "autoload removed")
	var own: Dictionary = await t("remove_autoload", {"name": "DradronRuntime"})
	check(not own.ok, "Dradron's runtime autoload is protected")

	var plugins: Dictionary = await t("list_plugins")
	check(plugins.ok and plugins.result.plugins.any(func(p: Dictionary) -> bool: return p.name == "dradron" and p.enabled), "list_plugins", plugins.get("result"))
	var self_off: Dictionary = await t("set_plugin_enabled", {"name": "dradron", "enabled": false})
	check(not self_off.ok, "Dradron cannot disable itself")

	var ln: Dictionary = await t("list_layer_names", {"kind": "2d_physics"})
	check(ln.ok and ln.result.layers["2d_physics"].get("2") == "enemies", "list_layer_names", ln.get("result"))

	ok(await t("set_audio_bus", {"name": "Music", "volume_db": -6.0, "add_effect": "AudioEffectReverb"}), "set_audio_bus create")
	var buses: Dictionary = await t("list_audio_buses")
	var music: Array = buses.result.buses.filter(func(b: Dictionary) -> bool: return b.name == "Music") if buses.ok else []
	check(music.size() == 1 and is_equal_approx(float(music[0].volume_db), -6.0) and music[0].effects.size() == 1, "bus listed with volume and effect", music)
	check(FileAccess.file_exists(buses.result.layout_file) if buses.ok else false, "bus layout saved")
	await t("editor_undo", {"history": "global"})
	check(AudioServer.get_bus_index("Music") == -1, "undo removes the bus")
	await t("editor_redo", {"history": "global"})
	check(AudioServer.get_bus_index("Music") != -1, "redo brings it back")
	ok(await t("set_audio_bus", {"name": "Music", "remove": true}), "remove bus")
	check(AudioServer.get_bus_index("Music") == -1, "bus removed")

	var cls: Dictionary = await t("search_classes", {"query": "body", "base": "PhysicsBody2D"})
	check(cls.ok and "CharacterBody2D" in cls.result.classes and not "Node3D" in cls.result.classes, "search_classes", cls.get("result"))


# ---------------------------------------------------------------- editor

func _test_editor() -> void:
	print("\n-- editor")
	ok(await t("open_in_editor", {"path": "res://t2/state.gd", "line": 3}), "open_in_editor script")
	ok(await t("open_in_editor", {"path": "res://t2/main.tscn"}), "open_in_editor scene")
	ok(await t("select_in_filesystem", {"path": "res://t2/state.gd"}), "select_in_filesystem")
	ok(await t("set_main_screen", {"screen": "2D"}), "set_main_screen")
	var es: Dictionary = await t("get_editor_setting", {"name": "text_editor/"})
	check(es.ok and es.result.settings.size() > 5, "get_editor_setting prefix")
	var priv: Dictionary = await t("get_editor_setting", {"name": "dradron/anthropic/api_key"})
	check(not priv.ok, "Dradron's own settings are not readable")
	var priv_list: Dictionary = await t("get_editor_setting", {"name": "dradron/"})
	check(priv_list.ok and priv_list.result.settings.is_empty(), "prefix listing hides private settings")
	var key := "text_editor/behavior/indent/size"
	var before: Variant = EditorInterface.get_editor_settings().get_setting(key)
	ok(await t("set_editor_setting", {"name": key, "value": 2}), "set_editor_setting")
	check(int(EditorInterface.get_editor_settings().get_setting(key)) == 2, "editor setting applied")
	await t("editor_undo", {"history": "global"})
	check(EditorInterface.get_editor_settings().get_setting(key) == before, "undo restores the editor setting")
	var set_priv: Dictionary = await t("set_editor_setting", {"name": "dradron/provider", "value": "x"})
	check(not set_priv.ok, "Dradron settings cannot be changed by tools")

	var src := "class_name Hero\nextends CharacterBody2D\n\nsignal died(reason: String)\n\nenum State { IDLE, RUN }\nconst SPEED := 200.0\n\n@export var health: int = 3\n@export_range(0, 10) var armor := 1\nvar _state := State.IDLE\n\n\nfunc _ready() -> void:\n\tpass\n\n\nstatic func make(a: int, b := 2) -> Hero:\n\treturn null\n"
	await t("write_file", {"path": "res://t2/hero.gd", "content": src})
	var info: Dictionary = await t("get_script_info", {"path": "res://t2/hero.gd"})
	if ok(info, "get_script_info"):
		var r: Dictionary = info.result
		check(r["class_name"] == "Hero" and r["extends"] == "CharacterBody2D", "class_name and extends", r)
		check(r.signals == ["died(reason: String)"] and r.enums == ["State"] and r.constants == ["SPEED"], "signals, enums, constants", r)
		check(r.exports.size() == 2 and r.exports[0].name == "health" and r.exports[0].type == "int", "exports", r.exports)
		check(r.variables.size() == 1 and r.variables[0].name == "_state", "variables", r.variables)
		check(r.functions.size() == 2 and r.functions[0].line == 14 and str(r.functions[1].signature).begins_with("static make("), "functions with lines", r.functions)

	var gd: Dictionary = await t("run_gdscript", {"code": "var names := []\nfor c in scene.get_children():\n\tnames.append(str(c.name))\nreturn names"})
	check(gd.ok and "Deco" in gd.result.result, "run_gdscript returns a value", gd)
	var gd_bad: Dictionary = await t("run_gdscript", {"code": "this is not gdscript"})
	check(not gd_bad.ok, "run_gdscript reports compile errors")


# ---------------------------------------------------------------- tile maps

func _test_tilemap() -> void:
	print("\n-- tile maps")
	if not ClassDB.class_exists("TileMapLayer"):
		check(false, "TileMapLayer exists")
		return
	ok(await t("add_node", {"type": "TileMapLayer", "name": "Ground"}), "add TileMapLayer")
	var layer := node("Ground")
	var ts := TileSet.new()
	ts.tile_size = Vector2i(16, 16)
	var src := TileSetAtlasSource.new()
	src.texture = load("res://icon.svg")
	src.texture_region_size = Vector2i(16, 16)
	src.create_tile(Vector2i(0, 0))
	src.create_tile(Vector2i(1, 0))
	ts.add_source(src, 0)
	layer.set("tile_set", ts)

	var info: Dictionary = await t("tilemap_info", {"path": "Ground"})
	check(info.ok and info.result.sources.size() == 1 and info.result.sources[0].tile_count == 2, "tilemap_info", info.get("result"))
	ok(await t("tilemap_set_cells", {"path": "Ground", "cells": [[0, 0], {"x": 1, "y": 0, "atlas": [1, 0]}]}), "tilemap_set_cells")
	check(layer.call("get_cell_atlas_coords", Vector2i(1, 0)) == Vector2i(1, 0) and layer.call("get_cell_source_id", Vector2i(0, 0)) == 0, "cells painted")
	var bad_tile: Dictionary = await t("tilemap_set_cells", {"path": "Ground", "cells": [[0, 0]], "atlas": [5, 5]})
	check(not bad_tile.ok, "missing atlas tile rejected")
	var fill: Dictionary = await t("tilemap_fill_rect", {"path": "Ground", "x": 0, "y": 2, "width": 4, "height": 3, "outline_only": true})
	check(fill.ok and fill.result.changed_cells == 10, "fill_rect outline", fill.get("result"))
	var cells: Dictionary = await t("tilemap_get_cells", {"path": "Ground", "rect": [0, 2, 4, 3]})
	check(cells.ok and cells.result.count == 10, "tilemap_get_cells in rect", cells.get("result"))
	ok(await t("tilemap_erase", {"path": "Ground", "rect": [0, 2, 4, 3]}), "tilemap_erase")
	check((layer.call("get_used_cells") as Array).size() == 2, "rect erased")
	await t("editor_undo", {"history": "scene"})
	check((layer.call("get_used_cells") as Array).size() == 12, "undo restores erased cells")
	var terr: Dictionary = await t("tilemap_paint_terrain", {"path": "Ground", "cells": [[0, 0]], "terrain": 0})
	check(not terr.ok and "terrain" in terr.error, "terrain painting without terrains fails cleanly")
	var not_map: Dictionary = await t("tilemap_info", {"path": "Deco"})
	check(not not_map.ok, "tilemap tools reject other nodes")


# ---------------------------------------------------------------- animation

func _test_animation() -> void:
	print("\n-- animation")
	await t("add_node", {"type": "AnimationPlayer", "name": "Anim"})
	ok(await t("create_animation", {"path": "Anim", "name": "bob", "length": 1.0, "loop": "linear", "autoplay": true}), "create_animation")
	var ap := node("Anim") as AnimationPlayer
	check(ap.has_animation("bob") and ap.autoplay == "bob" and ap.get_animation("bob").loop_mode == Animation.LOOP_LINEAR, "animation created")
	var tr: Dictionary = await t("add_animation_track", {"path": "Anim", "animation": "bob", "target": "Deco:position", "keys": [{"time": 0, "value": [0, 0]}, {"time": 1.5, "value": [0, 10]}]})
	ok(tr, "add_animation_track value")
	var anim := ap.get_animation("bob")
	check(anim.get_track_count() == 1 and is_equal_approx(anim.length, 1.5) and anim.track_get_key_value(0, 1) == Vector2(0, 10), "track keys and length")
	ok(await t("add_animation_track", {"path": "Anim", "animation": "bob", "target": ".", "type": "method", "keys": [{"time": 0.5, "method": "queue_redraw", "args": []}]}), "add_animation_track method")
	var list: Dictionary = await t("list_animations", {"path": "Anim"})
	check(list.ok and list.result.animated_nodes[0].animations[0].tracks.size() == 2, "list_animations", list.get("result"))
	await t("editor_undo", {"history": "scene"})
	check(anim.get_track_count() == 1, "undo removes the track")
	var bad_target: Dictionary = await t("add_animation_track", {"path": "Anim", "animation": "bob", "target": "Nope:position", "keys": [{"time": 0, "value": 1}]})
	check(not bad_target.ok, "missing target node rejected")
	ok(await t("remove_animation", {"path": "Anim", "animation": "bob"}), "remove_animation")
	check(not ap.has_animation("bob") and ap.autoplay == "", "animation removed")
	await t("editor_undo", {"history": "scene"})
	check(ap.has_animation("bob"), "undo restores the animation")

	await t("add_node", {"type": "AnimatedSprite2D", "name": "Runner"})
	var sheet: Dictionary = await t("setup_animated_sprite", {"path": "Runner", "animation": "run", "sheet": "res://icon.svg", "hframes": 4, "vframes": 2, "sheet_frames": [0, 1, 2], "fps": 8, "play": true})
	ok(sheet, "setup_animated_sprite from a sheet")
	var runner := node("Runner") as AnimatedSprite2D
	check(runner.sprite_frames != null and runner.sprite_frames.get_frame_count("run") == 3 and runner.animation == &"run", "sheet frames", sheet.get("result"))
	check(not runner.sprite_frames.has_animation("default"), "empty default animation dropped")
	var at := runner.sprite_frames.get_frame_texture("run", 1) as AtlasTexture
	check(at != null and at.region.position.x == 32.0, "atlas regions follow the grid", at.region if at else null)
	ok(await t("setup_animated_sprite", {"path": "Runner", "animation": "idle", "frames": ["res://icon.svg", "res://icon.svg"], "save_path": "res://t2/runner_frames.tres"}), "setup_animated_sprite from images")
	check(runner.sprite_frames.get_frame_count("idle") == 2 and runner.sprite_frames.get_frame_count("run") == 3 and runner.sprite_frames.resource_path == "res://t2/runner_frames.tres", "second animation added and saved")
	var all: Dictionary = await t("list_animations")
	check(all.ok and all.result.animated_nodes.size() == 2, "list_animations for the whole scene", all.get("result"))
	ok(await t("save_scene"), "save")


# ---------------------------------------------------------------- build

func _test_build() -> void:
	print("\n-- build and commands")
	var presets: Dictionary = await t("list_export_presets")
	check(presets.ok and presets.result.presets.is_empty(), "list_export_presets with none", presets.get("result"))
	var exp: Dictionary = await t("export_project", {"preset": "Windows"})
	check(not exp.ok, "export with a missing preset fails cleanly")
	await t("write_file", {"path": "res://t2/tool_script.gd", "content": "extends SceneTree\n\n\nfunc _init() -> void:\n\tprint(\"pilot-headless \", 6 * 7, \" \", OS.get_cmdline_user_args())\n\tquit()\n"})
	var hs: Dictionary = await t("run_headless_script", {"path": "res://t2/tool_script.gd", "args": ["abc"]})
	check(hs.ok and str(hs.result.output).contains("pilot-headless 42") and str(hs.result.output).contains("abc"), "run_headless_script", hs.get("result"))
	var not_tree: Dictionary = await t("run_headless_script", {"path": "res://t2/state.gd"})
	check(not not_tree.ok, "run_headless_script needs a SceneTree script")
	# Godot shows a blocking alert box for `godot -s` with a non-SceneTree script, so the shell
	# tool refuses that up front instead of hanging until someone clicks OK.
	var BT = load("res://addons/dradron/tools/build_tools.gd")
	check(BT.godot_script_in_command('"C:\\Godot_v4.7.2-stable_win64.exe" --headless --path . -s res://tools/balance_test.gd') == "res://tools/balance_test.gd", "finds the script in a godot -s command")
	check(BT.godot_script_in_command("godot --headless --script tools/x.gd -- 1") == "res://tools/x.gd", "relative --script paths become res://")
	check(BT.godot_script_in_command("npm run build") == "", "other commands are left alone")
	check(BT.windowed_godot_in_command("C:\\Godot_v4.7.2-stable_win64.exe  --path . --position -6000,-6000 res://tools/wave_test.tscn"), "a game window started from the terminal is caught")
	check(BT.windowed_godot_in_command("cd tools && \"C:\\Godot_v4.7.2-stable_win64.exe\" --path .."), "caught after another command")
	check(BT.windowed_godot_in_command("start \"\" godot --path . -e"), "an editor started with start is caught")
	check(BT.windowed_godot_in_command("%GODOT% --path . -s res://tools/sim.gd"), "a script run with a window is caught")
	check(not BT.windowed_godot_in_command("\"C:\\Godot_v4.7.2-stable_win64.exe\" --headless --path . -s res://tools/balance_test.gd"), "--headless is allowed")
	check(not BT.windowed_godot_in_command("godot --path . --export-release Windows build/game.exe"), "exports are allowed")
	check(not BT.windowed_godot_in_command("godot4 --version"), "--version is allowed")
	check(not BT.windowed_godot_in_command("cd godot-pilot && type godot.log && git status"), "folders and files named godot are not Godot")
	# A scene deleted while its tab is open: the tab is closed, so running the game asks nothing.
	var keep_open: Dictionary = await t("create_scene", {"path": "res://t2/stays.tscn", "root_type": "Node2D"})
	var made: Dictionary = await t("create_scene", {"path": "res://t2/gone_view.tscn", "root_type": "Node2D"})
	# Closing tabs (EditorInterface.close_scene) and telling which tabs have unsaved edits
	# (get_unsaved_scenes) need a newer Godot than 4.3; there those parts are left out.
	var modern := EditorInterface.has_method("close_scene") and EditorInterface.has_method("get_unsaved_scenes")
	check(keep_open.ok and made.ok and (not modern or "res://t2/gone_view.tscn" in EditorInterface.get_open_scenes()), "test scenes open", EditorInterface.get_open_scenes())
	EditorInterface.open_scene_from_path("res://t2/stays.tscn")
	var rm := "del /q t2\\gone_view.tscn" if OS.get_name() == "Windows" else "rm t2/gone_view.tscn"
	var removed: Dictionary = await t("run_shell_command", {"command": rm})
	if EditorInterface.has_method("close_scene"):  # Godot 4.4+
		check(not "res://t2/gone_view.tscn" in EditorInterface.get_open_scenes(), "the tab of a scene a command deleted is closed", EditorInterface.get_open_scenes())
		check(removed.ok and "res://t2/gone_view.tscn" in removed.result.get("closed_scene_tabs", []), "the model is told which tab was closed", removed.get("result"))
	else:
		check(removed.ok and not removed.result.has("closed_scene_tabs"), "Godot 4.3: tabs are left alone (no close_scene)", removed.get("result"))
	check(EditorInterface.get_edited_scene_root() != null and EditorInterface.get_edited_scene_root().scene_file_path == "res://t2/stays.tscn", "the scene being edited stays selected")
	check(ToolExecutorScript.close_missing_scene_tabs().is_empty(), "nothing else is closed")
	# A command changes the open scene and project.godot on disk: the editor takes the new
	# versions, so Godot does not ask "Files have been modified outside Godot".
	# Written fresh (not copied: copy keeps the source file's modified time).
	var copy := "type \"%s\" > \"%s\"" if OS.get_name() == "Windows" else "cat '%s' > '%s'"
	var win := func(p: String) -> String: return p.replace("/", "\\") if OS.get_name() == "Windows" else p
	_store("res://t2/changed_scene.txt", "[gd_scene format=3]\n\n[node name=\"ChangedOnDisk\" type=\"Node2D\"]\n")
	await plugin.get_tree().create_timer(1.1).timeout  # modified times count whole seconds
	var changed: Dictionary = await t("run_shell_command", {"command": copy % [win.call("t2/changed_scene.txt"), win.call("t2/stays.tscn")]})
	if modern:
		check(EditorInterface.get_edited_scene_root() != null and EditorInterface.get_edited_scene_root().name == "ChangedOnDisk", "an open scene a command rewrote is reloaded", EditorInterface.get_edited_scene_root())
		check("res://t2/stays.tscn" in changed.result.get("reloaded_in_editor", []), "the model is told it was reloaded", changed.get("result"))
	else:
		check(not changed.result.has("reloaded_in_editor"), "Godot 4.3: open scenes are not reloaded (unsaved edits cannot be told apart)", changed.get("result"))
	var project_text := FileAccess.get_file_as_string("res://project.godot")
	_store("res://t2/project_original.txt", project_text)
	_store("res://t2/project_changed.txt", project_text + "\n[dradron_test]\n\ndisk_sync=\"yes\"\n")
	await plugin.get_tree().create_timer(1.1).timeout
	await t("run_shell_command", {"command": copy % [win.call("t2/project_changed.txt"), "project.godot"]})
	check(ProjectSettings.get_setting("dradron_test/disk_sync", "") == "yes", "a setting a command added to project.godot is loaded")
	await plugin.get_tree().create_timer(1.1).timeout
	await t("run_shell_command", {"command": copy % [win.call("t2/project_original.txt"), "project.godot"]})
	check(not ProjectSettings.has_setting("dradron_test/disk_sync"), "a setting a command removed is removed")
	check(not FileAccess.get_file_as_string("res://project.godot").contains("dradron_test"), "project.godot stays as the command left it")
	var idle: Dictionary = await t("run_shell_command", {"command": "echo nothing"})
	check(not idle.result.has("reloaded_in_editor"), "nothing is reloaded when nothing changed", idle.get("result"))
	var DS: Script = ToolExecutorScript.DiskSync
	if modern:
		# What Godot does when its window gets focus again: no "modified outside Godot" question.
		check(not await _focus_asks_about_disk(), "coming back to the editor asks nothing after the commands")
		# Control: a change Dradron did not make is still noticed by Godot (the check works).
		await plugin.get_tree().create_timer(1.1).timeout
		_store("res://t2/stays.tscn", "[gd_scene format=3]\n\n[node name=\"ChangedBehindTheEditor\" type=\"Node2D\"]\n")
		check(await _focus_asks_about_disk(), "a change made behind Dradron's back is still asked about")
		EditorInterface.reload_scene_from_path("res://t2/stays.tscn")
		# Godot asks while a tool is still changing files: closed, sync follows when the tool ends.
		await plugin.get_tree().create_timer(1.1).timeout
		_store("res://t2/stays.tscn", "[gd_scene format=3]

	[node name=\"MidTool\" type=\"Node2D\"]
	")
		DS.tools_running = 1
		check(await _focus_asks_about_disk(false), "control: Godot asks about a file a running tool changed")
		check(DS.tidy_dialog() and not DS.disk_dialog().visible, "that question is closed while the tool runs")
		DS.tools_running = 0
		# Godot left its dialog open with an empty list after the files were back in step.
		check(await _focus_asks_about_disk(false), "control: asked again once no tool runs")
		EditorInterface.reload_scene_from_path("res://t2/stays.tscn")
		DS.known_times.erase("res://t2/stays.tscn")
		EditorInterface.get_base_control().get_parent().notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
		await plugin.get_tree().process_frame
		var dlg: ConfirmationDialog = DS.disk_dialog()
		var tree: Tree = dlg.find_children("*", "Tree", true, false)[0]
		check(dlg.visible and tree.get_root().get_child_count() == 0, "control: Godot keeps showing the dialog with an empty list")
		plugin.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
		await plugin.get_tree().create_timer(0.6).timeout
		check(not dlg.visible, "the empty dialog is closed when the editor gets focus")
		# Godot asked about project.godot during a tool; when the tool's changes are loaded, the
		# question goes away instead of listing files that are already in step.
		var before: Dictionary = DS.snapshot()
		await plugin.get_tree().create_timer(1.1).timeout
		_store("res://project.godot", FileAccess.get_file_as_string("res://project.godot") + "
	[dradron_test]

	mid_tool=1
	")
		check(await _focus_asks_about_disk(false), "control: Godot asks about project.godot")
		DS.sync(before)
		for i in 3:
			await plugin.get_tree().process_frame
		check(not dlg.visible and ProjectSettings.get_setting("dradron_test/mid_tool", 0) == 1, "after the tool, the change is loaded and the question closed")
		ProjectSettings.set_setting("dradron_test/mid_tool", null)
		ProjectSettings.save()
	# Open scripts: with "Auto Reload Scripts on External Change" off (as the user has it),
	# Godot asks about every open script a tool changed. Dradron reloads those tabs itself.
	var es := EditorInterface.get_editor_settings()
	var auto_key := "text_editor/behavior/files/auto_reload_scripts_on_external_change"
	var auto_before: Variant = es.get_setting(auto_key)
	es.set_setting(auto_key, false)
	var made_script: Dictionary = await t("write_file", {"path": "res://t2/watched.gd", "content": "extends Node

var version := 1
"})
	EditorInterface.edit_script(load("res://t2/watched.gd"))
	await plugin.get_tree().process_frame
	check(made_script.ok and _script_tab_text("var version") != "", "script open in the Script editor")
	await plugin.get_tree().create_timer(1.1).timeout
	_store("res://t2/watched.gd", "extends Node

var version := 2
")
	check(await _script_focus_asks(), "control: Godot asks about an open script changed behind its back")
	DS.reload_script_tabs()
	await plugin.get_tree().create_timer(1.1).timeout
	_store("res://t2/watched_new.txt", "extends Node

var version := 3
")
	var rewrote: Dictionary = await t("run_shell_command", {"command": copy % [win.call("t2/watched_new.txt"), win.call("t2/watched.gd")]})
	check(_script_tab_text("var version").contains("version := 3"), "an open script a command rewrote shows the new text", _script_tab_text("var version"))
	check("res://t2/watched.gd" in rewrote.result.get("reloaded_in_editor", []), "the model is told the script was reloaded", rewrote.get("result"))
	check(not await _script_focus_asks(), "coming back to the editor asks nothing about it")
	await plugin.get_tree().create_timer(1.1).timeout
	var edited: Dictionary = await t("edit_file", {"path": "res://t2/watched.gd", "old_text": "version := 3", "new_text": "version := 4"})
	check(edited.ok and _script_tab_text("var version").contains("version := 4"), "edit_file updates the open tab", _script_tab_text("var version"))
	check(not await _script_focus_asks(), "and Godot asks nothing about the edited script")
	check(es.get_setting(auto_key) == false, "the user's auto-reload setting is left as it was")
	# A tab with unsaved edits of its own is a real conflict: Godot still asks.
	var code := _script_code("var version")
	code.text = code.text + "
# typed by the user
"
	await plugin.get_tree().create_timer(1.1).timeout
	await t("run_shell_command", {"command": copy % [win.call("t2/watched_new.txt"), win.call("t2/watched.gd")]})
	await plugin.get_tree().process_frame
	check(_script_tab_text("var version").contains("typed by the user"), "unsaved edits in a tab are not thrown away")
	check(await _script_focus_asks(), "Godot asks about the conflict")
	code.text = FileAccess.get_file_as_string("res://t2/watched.gd")
	code.tag_saved_version()
	DS.reload_script_tabs()
	es.set_setting(auto_key, auto_before)
	DirAccess.remove_absolute("res://t2/watched_new.txt")
	for f in ["changed_scene.txt", "project_original.txt", "project_changed.txt"]:
		DirAccess.remove_absolute("res://t2/" + f)
	if EditorInterface.has_method("close_scene"):
		EditorInterface.call("close_scene")
	DirAccess.remove_absolute("res://t2/stays.tscn")
	var windowed: Dictionary = await t("run_shell_command", {"command": "\"%s\" --path . res://main.tscn" % OS.get_executable_path()})
	check(not windowed.ok and str(windowed.error).contains("--headless"), "run_shell_command refuses a windowed Godot", windowed)
	var started := Time.get_ticks_msec()
	var blocked: Dictionary = await t("run_shell_command", {"command": "\"%s\" --headless --path . -s res://t2/state.gd" % OS.get_executable_path()})
	check(not blocked.ok and str(blocked.error).contains("alert box") and Time.get_ticks_msec() - started < 3000, "shell godot -s with a non-SceneTree script is refused at once", blocked.get("error"))
	var allowed: Dictionary = await t("run_shell_command", {"command": "\"%s\" --headless --path . -s res://t2/tool_script.gd" % OS.get_executable_path(), "timeout_seconds": 60})
	check(allowed.ok and str(allowed.result.output).contains("pilot-headless 42"), "shell godot -s with a SceneTree script still runs", allowed.get("result"))
	# Any alert box a command's programs show is read, closed and reported (Windows).
	if OS.get_name() == "Windows":
		var t0 := Time.get_ticks_msec()
		var boxed: Dictionary = await t("run_shell_command", {"command": "powershell -NoProfile -Command \"Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.MessageBox]::Show('Disk is full', 'Test alert'); exit 3\"", "timeout_seconds": 60})
		var boxed_out := str(boxed.get("result", {}).get("output", ""))
		check(boxed_out.contains("closed an alert box") and boxed_out.contains("Test alert: Disk is full"), "an alert box from a command is captured and closed", boxed.get("result"))
		check(Time.get_ticks_msec() - t0 < 20000 and int(boxed.get("result", {}).get("exit_code", 0)) == 3, "the command carries on after its alert is closed", Time.get_ticks_msec() - t0)
	# Dialogs the editor opens during a tool call are added to that tool's result.
	var popped: Dictionary = await t("run_gdscript", {"code": "var d := AcceptDialog.new()\nd.name = \"DlgTest\"\nd.title = \"Import failed\"\nd.dialog_text = \"Could not import res://missing.png\"\neditor.get_base_control().add_child(d)\nd.popup_centered()\nreturn 1"})
	check(str(popped.get("result")).contains("Import failed: Could not import res://missing.png"), "an editor dialog opened during a tool is reported", popped.get("result"))
	for d in EditorInterface.get_base_control().find_children("DlgTest", "AcceptDialog", false, false):
		d.queue_free()
	var sh: Dictionary = await t("run_shell_command", {"command": "echo pilot-shell"})
	check(sh.ok and str(sh.result.output).contains("pilot-shell") and sh.result.exit_code == 0, "run_shell_command", sh.get("result"))
	var sh_fail: Dictionary = await t("run_shell_command", {"command": "exit 3"})
	check(sh_fail.ok and sh_fail.result.exit_code == 3, "shell exit code reported", sh_fail.get("result"))
	var tests: Dictionary = await t("run_tests")
	check(not tests.ok and "GUT" in tests.error, "run_tests without a framework explains", tests.error)


# ---------------------------------------------------------------- runtime

func _test_runtime() -> void:
	print("\n-- running game")
	var none: Dictionary = await t("game_get_scene_tree")
	check(not none.ok and "not running" in none.error, "runtime tools need a running game", none.error)
	ok(await t("create_scene", {"path": "res://t2/game.tscn", "root_type": "Node2D", "root_name": "Game"}), "create game scene")
	var script := "extends Node2D\n\nvar hits := 0\nvar accepted := false\nvar keyed := false\n\n\nfunc hit(n: int) -> int:\n\thits += n\n\treturn hits\n\n\nfunc _process(_delta: float) -> void:\n\tif Input.is_action_pressed(\"ui_accept\"):\n\t\taccepted = true\n\tif Input.is_physical_key_pressed(KEY_D):\n\t\tkeyed = true\n"
	await t("create_script", {"path": "res://t2/game.gd", "content": script, "attach_to": "."})
	await t("add_node", {"type": "Node2D", "name": "Child", "properties": {"position": [3, 4]}})
	ok(await t("save_scene"), "save game scene")
	var run: Dictionary = await t("run_current_scene", {"wait_seconds": 2})
	ok(run, "run_current_scene")
	var tree: Dictionary = await t("game_get_scene_tree")
	check(tree.ok and tree.result.tree.name == "Game" and tree.result.tree.children[0].name == "Child", "game_get_scene_tree", tree.get("result"))
	var autoload: Dictionary = await t("game_get_scene_tree", {"path": "/root/DradronRuntime"})
	check(autoload.ok and autoload.result.tree.name == "DradronRuntime", "absolute paths reach autoloads", autoload.get("error"))
	var gp: Dictionary = await t("game_get_property", {"path": "Child", "properties": ["position", "position:x"]})
	check(gp.ok and gp.result.values.position == [3.0, 4.0] and gp.result.values["position:x"] == 3.0, "game_get_property", gp.get("result"))
	var sp: Dictionary = await t("game_set_property", {"path": "Child", "property": "position", "value": [5, 6]})
	check(sp.ok and sp.result.value == [5.0, 6.0], "game_set_property", sp.get("result"))
	var cm: Dictionary = await t("game_call_method", {"method": "hit", "args": [3]})
	check(cm.ok and int(cm.result.result) == 3, "game_call_method", cm.get("result"))
	var bad_m: Dictionary = await t("game_call_method", {"method": "nope"})
	check(not bad_m.ok, "missing method reported")
	var inp: Dictionary = await t("game_send_input", {"events": [{"type": "action", "action": "ui_accept", "hold": 0.3}, {"type": "key", "key": "D", "hold": 0.3}, {"type": "click", "x": 10, "y": 10}, {"type": "wait", "seconds": 0.1}]})
	check(inp.ok and inp.result.events == 4, "game_send_input", inp.get("result"))
	var after: Dictionary = await t("game_get_property", {"properties": ["accepted", "keyed", "hits"]})
	check(after.ok and after.result.values.accepted == true and after.result.values.keyed == true, "input reached the game", after.get("result"))
	var bad_in: Dictionary = await t("game_send_input", {"events": [{"type": "action", "action": "no_such_action"}]})
	check(not bad_in.ok, "unknown action reported")
	var perf: Dictionary = await t("game_get_performance", {"seconds": 1})
	check(perf.ok and perf.result.frames > 0 and perf.result.nodes > 0, "game_get_performance", perf.get("result"))
	await t("stop_project")
	await frames(10)


func _store(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


## Sends the editor the "window got focus" notification and reports whether Godot showed its
## "Files have been modified outside Godot" dialog (closed again unless `close` is false).
func _focus_asks_about_disk(close := true) -> bool:
	var editor_node := EditorInterface.get_base_control().get_parent()
	editor_node.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	for i in 3:
		await plugin.get_tree().process_frame
	var asked := false
	for d in ToolExecutorScript.editor_dialogs():
		if d is ConfirmationDialog and (d as Window).title == "Files have been modified outside Godot":
			asked = true
			if close:
				(d as Window).hide()
	return asked


## The Script editor's text of the open tab that contains `marker`.
func _script_code(marker: String) -> TextEdit:
	for ed in EditorInterface.get_script_editor().get_open_script_editors():
		var code := ed.get_base_editor() as TextEdit
		if code != null and code.text.contains(marker):
			return code
	return null


func _script_tab_text(marker: String) -> String:
	var code := _script_code(marker)
	return code.text if code != null else ""


## Sends the Script editor the "window got focus" notification and reports whether it asked
## about scripts changed on disk (the question is closed again).
func _script_focus_asks() -> bool:
	EditorInterface.get_script_editor().notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	for i in 3:
		await plugin.get_tree().process_frame
	var dialog: ConfirmationDialog = ToolExecutorScript.DiskSync.script_dialog()
	var asked := dialog != null and dialog.visible
	if asked:
		dialog.hide()
	return asked
