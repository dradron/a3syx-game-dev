@tool
extends RefCounted
## In-editor tests for the Git extras, Asset Library, Multiplayer and Scaffolding tool groups.
## Run with:
##   node scripts/godot-test.mjs git_assets_scaffold_tests.gd
## The git tests turn the (temporary) test project into a throwaway repository. Online Asset
## Library tests are skipped when the network is unavailable.

const Settings = preload("res://addons/godot_pilot/settings.gd")
const GitTools = preload("res://addons/godot_pilot/tools/git_tools.gd")

var plugin: EditorPlugin
var passes := 0
var skipped := 0
var failures: Array[String] = []


func run(p: EditorPlugin) -> void:
	plugin = p
	for i in 10:
		await plugin.get_tree().process_frame
	var efs := EditorInterface.get_resource_filesystem()
	while efs.is_scanning():
		await plugin.get_tree().process_frame
	print("\n=== GodotPilot git/assets/multiplayer/scaffold tests (Godot %s) ===" % Engine.get_version_info().string)
	await _test_registry()
	await _test_scaffold()
	await _test_multiplayer()
	await _test_assets()
	await _test_git()
	print("\n=== %d passed, %d failed (%d skipped) ===" % [passes, failures.size(), skipped])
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


func skip(what: String, why: String) -> void:
	skipped += 1
	print("  skip ", what, " (", why, ")")


func root() -> Node:
	return EditorInterface.get_edited_scene_root()


func node(path: String) -> Node:
	return root().get_node_or_null(path) if root() != null else null


func frames(n: int = 3) -> void:
	for i in n:
		await plugin.get_tree().process_frame


func wait_scan() -> void:
	await frames(5)
	var efs := EditorInterface.get_resource_filesystem()
	while efs.is_scanning():
		await plugin.get_tree().process_frame


func group_of(tool_name: String) -> Object:
	var tool: RefCounted = plugin.registry.get_tool(tool_name)
	return tool.handler.get_object() if tool != null else null


## Compiles a script file (or source) and reports whether it is valid GDScript.
func valid_gd(path_or_source: String) -> bool:
	var s := GDScript.new()
	s.source_code = FileAccess.get_file_as_string(path_or_source) if path_or_source.begins_with("res://") else path_or_source
	return s.reload() == OK


## Errors from a run_current_scene result, ignoring the editor's own headless noise.
func run_errors(r: Dictionary) -> Array:
	if not r.get("ok", false):
		return [r.get("error")]
	var out: Array = []
	for e in r.result.get("errors", []):
		var s := str(e)
		if s.contains("Parameter \"t\" is null") or s.contains("texture") or s.contains("Texture"):
			continue
		out.append(s)
	return out


func write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


# ---------------------------------------------------------------- registry

func _test_registry() -> void:
	print("\n-- registry")
	var reg: RefCounted = plugin.registry
	for n in ["git_branch", "git_checkout", "git_stash", "git_restore_file", "git_show", "git_blame", "git_pull",
			"search_asset_library", "get_asset_info", "install_asset",
			"setup_multiplayer_spawner", "setup_multiplayer_synchronizer", "create_network_manager",
			"scaffold_player", "scaffold_main_menu", "scaffold_pause_menu", "scaffold_hud", "scaffold_game_manager"]:
		check(reg.has_tool(n), "tool registered: " + n)
	check(reg.get_tool("install_asset").dangerous, "install_asset is dangerous")
	check(not group_of("scaffold_hud").is_relevant({}) and not group_of("install_asset").is_relevant({}), "scaffold and asset groups are opt-in")
	check(group_of("setup_multiplayer_spawner").is_relevant({"MultiplayerSpawner": true}), "multiplayer relevant with a spawner")
	check(not group_of("setup_multiplayer_spawner").is_relevant({"Node2D": true}), "multiplayer not relevant otherwise")


# ---------------------------------------------------------------- scaffolding

func _test_scaffold() -> void:
	print("\n-- scaffolding: players")
	var plat: Dictionary = await t("scaffold_player", {"kind": "platformer_2d", "path": "res://sc/plat"})
	ok(plat, "scaffold_player platformer_2d")
	var plat_level := "res://sc/plat/player_level.tscn"
	check(FileAccess.file_exists("res://sc/plat/player.gd") and FileAccess.file_exists("res://sc/plat/player.tscn") and FileAccess.file_exists(plat_level), "player files written", plat.get("result"))
	check(valid_gd("res://sc/plat/player.gd"), "platformer script compiles")
	check(ProjectSettings.has_setting("input/jump") and ProjectSettings.has_setting("input/move_left"), "input actions created")
	check(plat.ok and "jump" in plat.result.input_actions_created, "created actions reported", plat.get("result"))
	var ps: PackedScene = load("res://sc/plat/player.tscn")
	var pinst := ps.instantiate() if ps != null else null
	check(pinst is CharacterBody2D and pinst.get_node_or_null("Camera2D") != null and pinst.get_node_or_null("CollisionShape2D") != null and pinst.get_script() != null, "player scene has body, camera, collision, script")
	if pinst != null:
		pinst.free()
	var again: Dictionary = await t("scaffold_player", {"kind": "platformer_2d", "path": "res://sc/plat"})
	check(not again.ok and "exist" in again.error, "existing files refused without overwrite", again.get("error"))
	var bad_name: Dictionary = await t("scaffold_player", {"kind": "platformer_2d", "path": "res://sc/x", "name": "1 bad/name"})
	check(not bad_name.ok, "invalid player name refused")
	var bad_kind: Dictionary = await t("scaffold_player", {"kind": "racing"})
	check(not bad_kind.ok, "unknown kind refused")
	var bad_path: Dictionary = await t("scaffold_player", {"kind": "top_down_2d", "path": "res://addons/godot_pilot/x"})
	check(not bad_path.ok, "writing into GodotPilot's folder refused")

	# Run the platformer level: no errors, and the player lands on the ground.
	ok(await t("open_scene", {"path": plat_level}), "open platformer level")
	var run: Dictionary = await t("run_current_scene", {"wait_seconds": 2.5})
	check(run.ok and run.result.running, "platformer level runs", run)
	check(run_errors(run).is_empty(), "platformer level runs without errors", run_errors(run))
	var pos: Dictionary = await t("game_get_property", {"path": "Player", "properties": ["position"]})
	var py: float = float(pos.result.values.position[1]) if pos.ok else -999.0
	check(pos.ok and py > 60.0 and py < 90.0, "player fell onto the ground", pos.get("result"))
	await t("stop_project")
	await frames(10)

	var fps: Dictionary = await t("scaffold_player", {"kind": "first_person_3d", "path": "res://sc/fps", "name": "Hero"})
	ok(fps, "scaffold_player first_person_3d")
	check(valid_gd("res://sc/fps/hero.gd"), "first-person script compiles")
	ok(await t("open_scene", {"path": "res://sc/fps/hero_level.tscn"}), "open 3D level")
	var run3: Dictionary = await t("run_current_scene", {"wait_seconds": 2.5})
	check(run3.ok and run3.result.running, "3D level runs", run3)
	check(run_errors(run3).is_empty(), "3D level runs without errors", run_errors(run3))
	var pos3: Dictionary = await t("game_get_property", {"path": "Hero", "properties": ["position"]})
	var hy: float = float(pos3.result.values.position[1]) if pos3.ok else -999.0
	check(pos3.ok and absf(hy) < 0.2, "3D player stands on the ground", pos3.get("result"))
	await t("stop_project")
	await frames(10)

	var tp: Dictionary = await t("scaffold_player", {"kind": "third_person_3d", "path": "res://sc/tp", "with_level": false})
	ok(tp, "scaffold_player third_person_3d without level")
	check(valid_gd("res://sc/tp/player.gd") and not FileAccess.file_exists("res://sc/tp/player_level.tscn"), "third-person script compiles, no level")
	var tps: PackedScene = load("res://sc/tp/player.tscn")
	var tpi := tps.instantiate() if tps != null else null
	check(tpi != null and tpi.get_node_or_null("CameraPivot/SpringArm3D/Camera3D") != null, "third-person camera rig")
	if tpi != null:
		tpi.free()

	# Undo removes files and the input actions it created; redo brings them back.
	var had_up := ProjectSettings.has_setting("input/move_up")
	var td: Dictionary = await t("scaffold_player", {"kind": "top_down_2d", "path": "res://sc/td"})
	ok(td, "scaffold_player top_down_2d")
	check(valid_gd("res://sc/td/player.gd"), "top-down script compiles")
	check(ProjectSettings.has_setting("input/move_up"), "move_up action created")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists("res://sc/td/player.gd") and not FileAccess.file_exists("res://sc/td/player.tscn") and not FileAccess.file_exists("res://sc/td/player_level.tscn"), "undo removes the scaffolded files")
	check(had_up or not ProjectSettings.has_setting("input/move_up"), "undo removes the created input action")
	await t("editor_redo", {"history": "global"})
	check(FileAccess.file_exists("res://sc/td/player.tscn") and ProjectSettings.has_setting("input/move_up"), "redo restores files and action")

	print("\n-- scaffolding: menus, HUD, game manager")
	var menu: Dictionary = await t("scaffold_main_menu", {"path": "res://sc/ui", "title": "Pilot Game", "buttons": ["Play", "Options", "Quit"], "play_scene": plat_level})
	ok(menu, "scaffold_main_menu")
	check(valid_gd("res://sc/ui/main_menu.gd"), "main menu script compiles")
	check(FileAccess.get_file_as_string("res://sc/ui/main_menu.gd").contains(plat_level), "play_scene written into the script")
	var ms: PackedScene = load("res://sc/ui/main_menu.tscn")
	var mi := ms.instantiate() if ms != null else null
	var btns: Node = mi.get_node_or_null("Center/Menu/Buttons") if mi != null else null
	check(btns != null and btns.get_child_count() == 3 and btns.get_child(1) is Button and (btns.get_child(1) as Button).text == "Options", "menu has the buttons", menu.get("result"))
	if mi != null:
		mi.free()
	var dup_btn: Dictionary = await t("scaffold_main_menu", {"path": "res://sc/ui2", "buttons": ["Play", "play"]})
	check(not dup_btn.ok, "duplicate buttons refused")
	ok(await t("open_scene", {"path": "res://sc/ui/main_menu.tscn"}), "open main menu")
	var run_menu: Dictionary = await t("run_current_scene", {"wait_seconds": 1.5})
	check(run_menu.ok and run_menu.result.running and run_errors(run_menu).is_empty(), "main menu runs without errors", run_errors(run_menu))
	await t("stop_project")
	await frames(10)

	var pause: Dictionary = await t("scaffold_pause_menu", {"path": "res://sc/ui", "main_menu_scene": "res://sc/ui/main_menu.tscn"})
	ok(pause, "scaffold_pause_menu")
	check(valid_gd("res://sc/ui/pause_menu.gd"), "pause menu script compiles")
	check(ProjectSettings.has_setting("input/pause"), "pause action exists")
	var pms: PackedScene = load("res://sc/ui/pause_menu.tscn")
	var pmi := pms.instantiate() if pms != null else null
	check(pmi is CanvasLayer and pmi.process_mode == Node.PROCESS_MODE_ALWAYS and pmi.get_node_or_null("%MainMenuButton") != null, "pause menu is an always-processing CanvasLayer")
	if pmi != null:
		pmi.free()
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists("res://sc/ui/pause_menu.tscn") and FileAccess.file_exists("res://sc/ui/main_menu.tscn"), "undo removes only the pause menu")
	await t("editor_redo", {"history": "global"})
	check(FileAccess.file_exists("res://sc/ui/pause_menu.tscn"), "redo restores the pause menu")

	var hud: Dictionary = await t("scaffold_hud", {"path": "res://sc/ui", "elements": ["health_bar", "score"]})
	ok(hud, "scaffold_hud")
	var hud_src := FileAccess.get_file_as_string("res://sc/ui/hud.gd")
	check(valid_gd(hud_src) and hud_src.contains("func set_health") and hud_src.contains("func set_score") and not hud_src.contains("set_ammo"), "HUD script has only the chosen setters")
	var bad_el: Dictionary = await t("scaffold_hud", {"path": "res://sc/ui3", "elements": ["minimap"]})
	check(not bad_el.ok, "unknown HUD element refused")
	var sg: Object = group_of("scaffold_hud")
	var all_ok := true
	for combo in [["timer"], ["ammo"], ["health_bar", "score", "timer", "ammo"]]:
		all_ok = all_ok and valid_gd(sg.hud_script(combo))
	check(all_ok, "every HUD element combination compiles")
	var hud_dir := "res://sc/ui"
	var hud_all: Dictionary = await t("scaffold_hud", {"path": hud_dir, "overwrite": true})
	ok(hud_all, "scaffold_hud overwrite with all elements")
	check(FileAccess.get_file_as_string(hud_dir + "/hud.gd").contains("set_ammo"), "overwrite replaced the HUD")
	await t("editor_undo", {"history": "global"})
	check(FileAccess.get_file_as_string(hud_dir + "/hud.gd") == hud_src, "undo restores the previous HUD script")

	# A game scene with the HUD and pause menu instanced runs cleanly.
	ok(await t("create_scene", {"path": "res://sc/game.tscn", "root_type": "Node2D", "root_name": "Game"}), "create game scene")
	ok(await t("instance_scene", {"scene_path": "res://sc/ui/hud.tscn"}), "instance HUD")
	ok(await t("instance_scene", {"scene_path": "res://sc/ui/pause_menu.tscn"}), "instance pause menu")
	await t("save_scene")

	var gm: Dictionary = await t("scaffold_game_manager", {"path": "res://sc/game_manager.gd"})
	ok(gm, "scaffold_game_manager")
	check(valid_gd("res://sc/game_manager.gd"), "game manager compiles")
	check(str(ProjectSettings.get_setting("autoload/GameManager", "")).ends_with("res://sc/game_manager.gd"), "GameManager autoload registered")
	var gm_combos_ok := true
	for combo in [[], ["score"], ["lives"], ["save_load"], ["scene_switching"], ["save_load", "lives"], ["score", "save_load"]]:
		gm_combos_ok = gm_combos_ok and valid_gd(sg.game_manager_script(combo, ""))
	check(gm_combos_ok, "every game manager feature combination compiles")
	var gm_dup: Dictionary = await t("scaffold_game_manager", {"path": "res://sc/gm2.gd"})
	check(not gm_dup.ok and "already exists" in gm_dup.error, "duplicate autoload refused", gm_dup.get("error"))
	var gm_bad: Dictionary = await t("scaffold_game_manager", {"path": "res://sc/gm3.gd", "features": ["teleport"]})
	check(not gm_bad.ok, "unknown feature refused")

	await wait_scan()
	var run_game: Dictionary = await t("run_current_scene", {"wait_seconds": 1.5})
	check(run_game.ok and run_game.result.running and run_errors(run_game).is_empty(), "game with HUD, pause menu and GameManager runs without errors", run_errors(run_game))
	var gm_score: Dictionary = await t("game_call_method", {"path": "/root/GameManager", "method": "add_score", "args": [5]})
	var gm_val: Dictionary = await t("game_get_property", {"path": "/root/GameManager", "properties": ["score", "lives"]})
	check(gm_score.ok and gm_val.ok and int(gm_val.result.values.score) == 5 and int(gm_val.result.values.lives) == 3, "GameManager works in game", gm_val)
	# (The HUD is the health/score version again after the undo above.)
	var hud_call: Dictionary = await t("game_call_method", {"path": "HUD", "method": "set_score", "args": [75]})
	var hud_text: Dictionary = await t("game_get_property", {"path": "HUD/Margin/TopBar/ScoreLabel", "properties": ["text"]})
	check(hud_call.ok and hud_text.ok and hud_text.result.values.text == "Score: 75", "HUD setter works in game", [hud_call, hud_text])
	await t("stop_project")
	await frames(10)

	await t("editor_undo", {"history": "global"})
	check(not ProjectSettings.has_setting("autoload/GameManager") and not FileAccess.file_exists("res://sc/game_manager.gd"), "undo removes the game manager and its autoload")


# ---------------------------------------------------------------- multiplayer

func _test_multiplayer() -> void:
	print("\n-- multiplayer")
	ok(await t("create_scene", {"path": "res://mp/mp_player.tscn", "root_type": "CharacterBody2D", "root_name": "MpPlayer"}), "create player scene")
	await t("save_scene")
	ok(await t("create_scene", {"path": "res://mp/world.tscn", "root_type": "Node2D", "root_name": "World"}), "create world scene")
	await t("add_node", {"type": "Node2D", "name": "Players"})
	await t("add_node", {"type": "CharacterBody2D", "name": "Hero"})
	await t("add_node", {"type": "Sprite2D", "name": "Sprite2D", "parent": "Hero"})

	var sp: Dictionary = await t("setup_multiplayer_spawner", {"spawn_path": "Players", "scenes": ["res://mp/mp_player.tscn"], "spawn_limit": 4})
	ok(sp, "setup_multiplayer_spawner")
	var spawner := node("MultiplayerSpawner") as MultiplayerSpawner
	check(spawner != null and str(spawner.spawn_path) == "../Players" and spawner.get_spawnable_scene_count() == 1 and spawner.spawn_limit == 4, "spawner configured", sp.get("result"))
	check(spawner != null and spawner.get_node_or_null(spawner.spawn_path) == node("Players"), "spawn_path resolves to Players")
	await t("editor_undo", {"history": "scene"})
	check(node("MultiplayerSpawner") == null, "undo removes the spawner")
	await t("editor_redo", {"history": "scene"})
	check(node("MultiplayerSpawner") != null, "redo restores the spawner")
	var sp_bad: Dictionary = await t("setup_multiplayer_spawner", {"scenes": ["res://mp/missing.tscn"]})
	check(not sp_bad.ok, "missing spawnable scene refused")
	var sp_bad2: Dictionary = await t("setup_multiplayer_spawner", {"spawn_path": "Nope"})
	check(not sp_bad2.ok, "missing spawn_path refused")

	var sy: Dictionary = await t("setup_multiplayer_synchronizer", {"path": "Hero", "properties": ["position", "velocity", {"property": "Sprite2D:modulate", "mode": "watch"}], "replication_interval": 0.1, "visibility": "private"})
	ok(sy, "setup_multiplayer_synchronizer")
	var sync := node("Hero/MultiplayerSynchronizer") as MultiplayerSynchronizer
	var cfg: SceneReplicationConfig = sync.replication_config if sync != null else null
	check(sync != null and str(sync.root_path) == ".." and not sync.public_visibility and is_equal_approx(sync.replication_interval, 0.1), "synchronizer configured", sy.get("result"))
	check(cfg != null and cfg.get_properties().size() == 3 and cfg.has_property(NodePath(".:position")) and cfg.has_property(NodePath("Sprite2D:modulate")), "replication config properties", cfg.get_properties() if cfg != null else null)
	if cfg != null and cfg.has_method("property_get_replication_mode"):
		check(int(cfg.call("property_get_replication_mode", NodePath("Sprite2D:modulate"))) == SceneReplicationConfig.REPLICATION_MODE_ON_CHANGE
			and int(cfg.call("property_get_replication_mode", NodePath(".:position"))) == SceneReplicationConfig.REPLICATION_MODE_ALWAYS, "replication modes")
	var sy_bad: Dictionary = await t("setup_multiplayer_synchronizer", {"path": "Hero", "properties": ["not_a_property"]})
	check(not sy_bad.ok, "unknown property refused")
	var sy_bad2: Dictionary = await t("setup_multiplayer_synchronizer", {"path": "Hero", "properties": ["Nope:position"]})
	check(not sy_bad2.ok, "unknown child node refused")
	await t("editor_undo", {"history": "scene"})
	check(node("Hero/MultiplayerSynchronizer") == null, "undo removes the synchronizer")
	await t("editor_redo", {"history": "scene"})
	ok(await t("save_scene"), "save world scene")
	var world_text := FileAccess.get_file_as_string("res://mp/world.tscn")
	check(world_text.contains("SceneReplicationConfig") and world_text.contains("MultiplayerSpawner"), "replication config saved in the scene")

	var nm: Dictionary = await t("create_network_manager", {"path": "res://mp/network.gd", "port": 7777, "max_clients": 4})
	ok(nm, "create_network_manager")
	var nm_src := FileAccess.get_file_as_string("res://mp/network.gd")
	check(valid_gd(nm_src) and nm_src.contains("ENetMultiplayerPeer") and nm_src.contains("DEFAULT_PORT: int = 7777") and nm_src.contains("func host(") and nm_src.contains("func join("), "network manager script compiles", nm_src.left(200))
	check(str(ProjectSettings.get_setting("autoload/Network", "")).ends_with("res://mp/network.gd"), "Network autoload registered")
	var nm_dup: Dictionary = await t("create_network_manager", {"path": "res://mp/network2.gd"})
	check(not nm_dup.ok, "duplicate autoload refused")
	var nm_bad: Dictionary = await t("create_network_manager", {"path": "res://mp/x.gd", "autoload": false, "port": 70000})
	check(not nm_bad.ok, "bad port refused")
	var ws: Dictionary = await t("create_network_manager", {"path": "res://mp/ws_network.gd", "transport": "websocket", "autoload": false})
	ok(ws, "websocket network manager")
	var ws_src := FileAccess.get_file_as_string("res://mp/ws_network.gd")
	check(valid_gd(ws_src) and ws_src.contains("WebSocketMultiplayerPeer"), "websocket script compiles")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists("res://mp/ws_network.gd"), "undo removes the websocket script")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists("res://mp/network.gd") and not ProjectSettings.has_setting("autoload/Network"), "undo removes the network manager and its autoload")
	await t("editor_redo", {"history": "global"})
	check(FileAccess.file_exists("res://mp/network.gd") and ProjectSettings.has_setting("autoload/Network"), "redo restores them")
	await t("editor_undo", {"history": "global"})


# ---------------------------------------------------------------- asset library

func _make_zip(path: String, entries: Dictionary) -> void:
	var zp := ZIPPacker.new()
	zp.open(ProjectSettings.globalize_path(path))
	for name: String in entries:
		zp.start_file(name)
		zp.write_file(str(entries[name]).to_utf8_buffer())
		zp.close_file()
	zp.close()


func _test_assets() -> void:
	print("\n-- asset library")
	var keep_web: Variant = Settings.get_value("web_access")
	Settings.set_value("web_access", false)
	var off: Dictionary = await t("search_asset_library", {"query": "dialogue"})
	check(not off.ok and "Web access" in off.error, "search fails when web access is off")
	var off2: Dictionary = await t("install_asset", {"id": 1})
	check(not off2.ok and "Web access" in off2.error, "install fails when web access is off")
	Settings.set_value("web_access", true)
	var bad_ver: Dictionary = await t("search_asset_library", {"query": "x", "godot_version": "four"})
	check(not bad_ver.ok, "bad godot_version refused")
	var bad_id: Dictionary = await t("get_asset_info", {"id": 0})
	check(not bad_id.ok, "asset id must be positive")
	var bad_id2: Dictionary = await t("install_asset", {"id": -5})
	check(not bad_id2.ok, "install with bad id refused")

	# Online: skipped when the Asset Library cannot be reached.
	var found: Dictionary = await t("search_asset_library", {"query": "dialogue", "godot_version": "4.3"})
	if found.ok:
		var assets: Array = found.result.assets
		check(assets.size() > 0 and assets[0].has("id") and assets[0].has("title") and str(assets[0].url).contains("asset-library"), "search_asset_library returns assets", assets.slice(0, 2))
		if assets.size() > 0:
			var info: Dictionary = await t("get_asset_info", {"id": int(assets[0].id)})
			check(info.ok and str(info.result.download_url).begins_with("http") and info.result.has("description"), "get_asset_info returns download_url", info.get("result", info.get("error")))
	else:
		skip("online Asset Library search", str(found.error).left(120))

	# Extraction from a locally built archive (same code path install_asset uses).
	var group: Object = group_of("install_asset")
	var zip_path := "user://pilot_test_asset.zip"
	var addon := "res://addons/pilot_test_addon/"
	_make_zip(zip_path, {
		"pilot-addon-main/README.md": "readme",
		"pilot-addon-main/project.godot": "; must not be extracted",
		"pilot-addon-main/addons/pilot_test_addon/plugin.cfg": "[plugin]\n\nname=\"Pilot Test Addon\"\ndescription=\"\"\nauthor=\"\"\nversion=\"1.0\"\nscript=\"plugin.gd\"\n",
		"pilot-addon-main/addons/pilot_test_addon/plugin.gd": "@tool\nextends EditorPlugin\n",
		"pilot-addon-main/addons/pilot_test_addon/data/info.txt": "v1",
	})
	var plan: Dictionary = group.plan_extraction(zip_path)
	check(plan.ok and plan.files.size() == 3 and plan.addons == ["pilot_test_addon"], "plan_extraction finds addons/ under the archive folder", plan)
	var project_before := FileAccess.get_file_as_string("res://project.godot")
	var inst: Dictionary = await group.install_zip(zip_path, false, false, "Pilot test addon")
	ok(inst, "install_zip")
	check(FileAccess.get_file_as_string(addon + "data/info.txt") == "v1" and FileAccess.file_exists(addon + "plugin.cfg"), "addon files extracted")
	check(not FileAccess.file_exists("res://README.md") and FileAccess.get_file_as_string("res://project.godot") == project_before, "only addons/** extracted")
	check(inst.ok and inst.result.files_written == 3 and inst.result.plugins == ["pilot_test_addon"], "install reports files and plugins", inst.get("result"))
	var again: Dictionary = await group.install_zip(zip_path, false, false)
	check(not again.ok and "already exist" in again.error, "existing files refused without overwrite")
	_make_zip(zip_path, {
		"pilot-addon-main/addons/pilot_test_addon/plugin.cfg": "[plugin]\n\nname=\"Pilot Test Addon\"\ndescription=\"\"\nauthor=\"\"\nversion=\"2.0\"\nscript=\"plugin.gd\"\n",
		"pilot-addon-main/addons/pilot_test_addon/plugin.gd": "@tool\nextends EditorPlugin\n",
		"pilot-addon-main/addons/pilot_test_addon/data/info.txt": "v2",
	})
	var over: Dictionary = await group.install_zip(zip_path, true, true)
	ok(over, "install_zip with overwrite and enable")
	check(FileAccess.get_file_as_string(addon + "data/info.txt") == "v2", "overwrite replaced files")
	check(over.ok and over.result.get("enabled", []) == ["pilot_test_addon"] and EditorInterface.is_plugin_enabled("pilot_test_addon"), "plugin enabled", over.get("result"))
	await t("editor_undo", {"history": "global"})
	check(not EditorInterface.is_plugin_enabled("pilot_test_addon"), "undo disables the plugin")
	await t("editor_undo", {"history": "global"})
	check(FileAccess.get_file_as_string(addon + "data/info.txt") == "v1", "undo restores the overwritten files")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists(addon + "plugin.cfg") and not FileAccess.file_exists(addon + "data/info.txt"), "undo removes the installed files")

	_make_zip(zip_path, {"x/addons/evil/../../../evil.gd": "bad"})
	var evil: Dictionary = await group.install_zip(zip_path, true, false)
	check(not evil.ok and "Unsafe" in evil.error, "paths with .. refused", evil.get("error"))
	_make_zip(zip_path, {"x/addons/godot_pilot/plugin.gd": "bad"})
	var own: Dictionary = await group.install_zip(zip_path, true, false)
	check(not own.ok and "godot_pilot" in own.error and FileAccess.get_file_as_string("res://addons/godot_pilot/plugin.gd") != "bad", "GodotPilot's own folder protected", own.get("error"))
	_make_zip(zip_path, {"proj/project.godot": "x", "proj/main.gd": "extends Node"})
	var noaddon: Dictionary = await group.install_zip(zip_path, true, false)
	check(not noaddon.ok and "addons/" in noaddon.error, "archive without addons/ refused")
	write("user://not_a_zip.zip", "hello")
	var notzip: Dictionary = await group.install_zip("user://not_a_zip.zip", true, false)
	check(not notzip.ok, "invalid archive refused")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(zip_path))
	Settings.set_value("web_access", keep_web)


# ---------------------------------------------------------------- git

func git(args: Array) -> Dictionary:
	return GitTools.run_git(args)


## Runs git in another directory (the test clone).
func git_in(dir: String, args: Array) -> int:
	var cli := PackedStringArray(["-C", dir])
	cli.append_array(PackedStringArray(args))
	var out: Array = []
	return OS.execute("git", cli, out, true)


func _test_git() -> void:
	print("\n-- git extras")
	if OS.execute("git", PackedStringArray(["--version"]), [], true) != 0:
		skip("git tests", "git is not installed")
		return
	var group: Object = group_of("git_branch")
	var in_repo: bool = git(["rev-parse", "--show-toplevel"]).ok
	if not in_repo:
		var no_repo: Dictionary = await t("git_branch")
		check(not no_repo.ok and "not inside a git repository" in no_repo.error, "fails cleanly outside a repository", no_repo.get("error"))
		check(not group.is_relevant({}), "git extras not relevant without a repository")

	# Throwaway repository in the temporary test project; only gitt/ is tracked.
	var a := "res://gitt/" + "a.gd"
	var b := "res://gitt/" + "b.txt"
	write("res://.gitignore", "/*\n!/.gitignore\n!/gitt/\n")
	write(a, "extends Node\n\nvar v := 1\n")
	write(b, "one\n")
	check(git(["init", "-q"]).ok, "git init")
	git(["symbolic-ref", "HEAD", "refs/heads/main"])
	git(["config", "user.email", "pilot@example.com"])
	git(["config", "user.name", "Pilot Test"])
	git(["config", "commit.gpgsign", "false"])
	git(["config", "core.autocrlf", "false"])
	git(["add", "-A"])
	check(git(["commit", "-q", "-m", "init"]).ok, "initial commit")
	check(group.is_relevant({}), "git extras relevant inside a repository")

	var list: Dictionary = await t("git_branch")
	check(list.ok and list.result.current == "main" and list.result.branches.size() == 1, "git_branch list", list.get("result"))
	ok(await t("git_branch", {"action": "create", "name": "feature"}), "git_branch create")
	var dup: Dictionary = await t("git_branch", {"action": "create", "name": "feature"})
	check(not dup.ok, "duplicate branch refused")
	var badname: Dictionary = await t("git_branch", {"action": "create", "name": "bad..name"})
	check(not badname.ok, "invalid branch name refused")
	var opt: Dictionary = await t("git_branch", {"action": "create", "name": "--upload-pack=x"})
	check(not opt.ok, "option-like branch name refused")

	ok(await t("git_checkout", {"target": "feature"}), "git_checkout feature")
	write(a, "extends Node\n\nvar v := 2\n")
	ok(await t("git_commit", {"message": "feature change", "paths": ["res://gitt"]}), "commit on feature")
	var script: GDScript = load(a)
	check(script != null and script.source_code.contains("v := 2"), "script loaded on feature")
	var co: Dictionary = await t("git_checkout", {"target": "main"})
	ok(co, "git_checkout main")
	check(FileAccess.get_file_as_string(a).contains("v := 1"), "checkout changed the file on disk")
	check(co.ok and a in co.result.changed_files and a in co.result.reloaded, "changed file reported and reloaded", co.get("result"))
	check(script.source_code.contains("v := 1"), "cached script reloaded after checkout")
	var nobranch: Dictionary = await t("git_checkout", {"target": "does-not-exist"})
	check(not nobranch.ok, "checkout of a missing branch refused")

	write(a, "extends Node\n\nvar v := 3\n")
	var dirty: Dictionary = await t("git_checkout", {"target": "feature"})
	check(not dirty.ok and "uncommitted" in dirty.error, "checkout refused with uncommitted changes", dirty.get("error"))

	print("\n-- git stash")
	var push: Dictionary = await t("git_stash", {"action": "push", "message": "wip v3"})
	ok(push, "git_stash push")
	check(FileAccess.get_file_as_string(a).contains("v := 1") and script.source_code.contains("v := 1"), "stash cleaned the file and reloaded it")
	var sl: Dictionary = await t("git_stash", {"action": "list"})
	check(sl.ok and sl.result.stashes.size() == 1 and str(sl.result.stashes[0].message).contains("wip v3"), "git_stash list", sl.get("result"))
	var nothing: Dictionary = await t("git_stash", {"action": "push"})
	check(nothing.ok and not nothing.result.stashed, "push with a clean tree stashes nothing")
	ok(await t("git_stash", {"action": "pop"}), "git_stash pop")
	check(FileAccess.get_file_as_string(a).contains("v := 3"), "pop restored the change")
	ok(await t("git_stash", {"action": "push"}), "stash again")
	ok(await t("git_stash", {"action": "drop", "index": 0}), "git_stash drop")
	var gone: Dictionary = await t("git_stash", {"action": "pop", "index": 0})
	check(not gone.ok, "pop of a missing stash refused")

	print("\n-- git restore / show / blame")
	write(b, "changed\n")
	var rs: Dictionary = await t("git_restore_file", {"paths": [b]})
	ok(rs, "git_restore_file")
	check(FileAccess.get_file_as_string(b) == "one\n", "file restored from HEAD")
	await t("editor_undo", {"history": "global"})
	check(FileAccess.get_file_as_string(b) == "changed\n", "undo brings the discarded change back")
	await t("editor_redo", {"history": "global"})
	check(FileAccess.get_file_as_string(b) == "one\n", "redo restores again")
	var rs_feat: Dictionary = await t("git_restore_file", {"paths": [a], "source": "feature"})
	check(rs_feat.ok and FileAccess.get_file_as_string(a).contains("v := 2"), "restore from another branch", rs_feat.get("error"))
	await t("editor_undo", {"history": "global"})
	var rs_missing: Dictionary = await t("git_restore_file", {"paths": ["res://gitt/" + "nope.txt"]})
	check(not rs_missing.ok, "restoring an unknown file fails")
	var rs_escape: Dictionary = await t("git_restore_file", {"paths": ["res://../x.txt"]})
	check(not rs_escape.ok, "paths outside the project refused")

	var show: Dictionary = await t("git_show")
	check(show.ok and show.result.message == "init" and str(show.result.diff).contains("+one"), "git_show HEAD", show.get("result"))
	var show_f: Dictionary = await t("git_show", {"commit": "feature", "path": a})
	check(show_f.ok and show_f.result.message == "feature change" and str(show_f.result.diff).contains("+var v := 2"), "git_show feature commit for one file", show_f.get("result"))
	var show_bad: Dictionary = await t("git_show", {"commit": "nope123"})
	check(not show_bad.ok, "unknown commit refused")

	var bl: Dictionary = await t("git_blame", {"path": a, "start_line": 1, "end_line": 3})
	check(bl.ok and bl.result.lines.size() == 3 and str(bl.result.lines[2]).contains("Pilot Test") and str(bl.result.lines[2]).contains("var v := 1"), "git_blame", bl.get("result"))
	write("res://gitt/" + "new.txt", "x\n")
	var bl_new: Dictionary = await t("git_blame", {"path": "res://gitt/" + "new.txt"})
	check(not bl_new.ok, "blame of an uncommitted file fails", bl_new.get("error"))
	DirAccess.remove_absolute(ProjectSettings.globalize_path("res://gitt/" + "new.txt"))

	print("\n-- git branch delete")
	git(["checkout", "-q", "--", ProjectSettings.globalize_path(a)])
	var del_cur: Dictionary = await t("git_branch", {"action": "delete", "name": "main"})
	check(not del_cur.ok and "current" in del_cur.error, "deleting the current branch refused")
	var del_unmerged: Dictionary = await t("git_branch", {"action": "delete", "name": "feature"})
	check(not del_unmerged.ok and "not merged" in del_unmerged.error, "deleting an unmerged branch refused", del_unmerged.get("error"))
	var del: Dictionary = await t("git_branch", {"action": "delete", "name": "feature", "force": true})
	check(del.ok and str(del.result.was_at).length() == 40, "force delete reports the old commit", del.get("result"))
	ok(await t("git_branch", {"action": "create", "name": "merged"}), "create merged branch")
	ok(await t("git_branch", {"action": "delete", "name": "merged"}), "delete a merged branch without force")

	print("\n-- git pull")
	var keep_push: Variant = Settings.get_value("git/allow_push")
	Settings.set_value("git/allow_push", false)
	var off: Dictionary = await t("git_pull")
	check(not off.ok and "Allow git push" in off.error, "pull needs the push opt-in")
	Settings.set_value("git/allow_push", true)
	var base := OS.get_cache_dir().path_join("godot_pilot/pull_test_%d" % Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(base)
	var bare := base.path_join("remote.git")
	var clone := base.path_join("clone")
	check(OS.execute("git", PackedStringArray(["init", "-q", "--bare", bare]), [], true) == 0, "bare remote created")
	git(["remote", "add", "origin", bare])
	check(git(["push", "-q", "-u", "origin", "main"]).ok, "pushed to the test remote")
	check(OS.execute("git", PackedStringArray(["clone", "-q", "-b", "main", bare, clone]), [], true) == 0, "cloned the test remote")
	git_in(clone, ["config", "user.email", "other@example.com"])
	git_in(clone, ["config", "user.name", "Other"])
	git_in(clone, ["config", "commit.gpgsign", "false"])
	git_in(clone, ["config", "core.autocrlf", "false"])
	var cf := FileAccess.open(clone.path_join("gitt/b.txt"), FileAccess.WRITE)
	cf.store_string("from remote\n")
	cf.close()
	git_in(clone, ["commit", "-q", "-am", "remote change"])
	check(git_in(clone, ["push", "-q", "origin", "HEAD:main"]) == 0, "remote got a new commit")
	var pull: Dictionary = await t("git_pull")
	ok(pull, "git_pull")
	check(FileAccess.get_file_as_string(b) == "from remote\n", "pull updated the file")
	check(pull.ok and pull.result.updated and b in pull.result.changed_files, "pull reports changed files", pull.get("result"))
	var pull_bad: Dictionary = await t("git_pull", {"remote": "nowhere"})
	check(not pull_bad.ok, "pull from an unknown remote refused")
	Settings.set_value("git/allow_push", keep_push)
