@tool
extends RefCounted
## In-editor tests for node_extra_tools.gd (change type, unique names, instances, metadata,
## editor lock, grouping, copying, open scenes) and code_tools.gd (classes, usages, rename,
## function editing, TODOs). Run with:
##   node scripts/godot-test.mjs nodes_code_tests.gd

## Names a rename produces are split so the "name already used" check does not see them here.
const NEW_FUNC := "apply_" + "damage"
const NEW_HANDLER := "_on_area_" + "touched"

var plugin: EditorPlugin
var passes := 0
var failures: Array[String] = []


func run(p: EditorPlugin) -> void:
	plugin = p
	for i in 10:
		await plugin.get_tree().process_frame
	await _wait_scan()
	print("\n=== GodotPilot node/code tool tests (Godot %s) ===" % Engine.get_version_info().string)
	await _test_change_type()
	await _test_flags_and_instances()
	await _test_metadata_and_lock()
	await _test_group_and_copy()
	await _test_open_scenes()
	await _test_root_type()
	await _test_code_setup()
	await _test_code_search()
	await _test_rename()
	await _test_functions()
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


func _wait_scan() -> void:
	var efs := EditorInterface.get_resource_filesystem()
	await frames(2)
	while efs.is_scanning():
		await plugin.get_tree().process_frame


## Saves a small scene file directly (not opened in the editor).
func _make_scene(path: String, root_name: String, child_name: String) -> void:
	var r := Node2D.new()
	r.name = root_name
	var c := Sprite2D.new()
	c.name = child_name
	r.add_child(c)
	c.owner = r
	var packed := PackedScene.new()
	packed.pack(r)
	r.free()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	ResourceSaver.save(packed, path)
	EditorInterface.get_resource_filesystem().update_file(path)


# ---------------------------------------------------------------- change type

func _test_change_type() -> void:
	print("\n-- change_node_type")
	ok(await t("create_scene", {"path": "res://t3/main.tscn", "root_type": "Node2D", "root_name": "Main"}), "create_scene")
	await t("add_node", {"type": "Sprite2D", "name": "Hero", "properties": {"position": [10, 20]}})
	await t("add_node", {"type": "Node2D", "name": "Child", "parent": "Hero"})
	await t("add_node", {"type": "Area2D", "name": "Zone"})
	await t("add_node", {"type": "Node", "name": "Logic"})
	await t("add_to_group", {"paths": ["Hero"], "group": "heroes"})
	await t("connect_signal", {"source": "Zone", "signal": "body_entered", "target": "Hero", "method": "_on_zone"})
	check(root().get_child_count() == 3, "scene built", root().get_child_count())

	var r: Dictionary = await t("change_node_type", {"path": "Hero", "new_type": "AnimatedSprite2D"})
	ok(r, "change_node_type")
	var hero := node("Hero")
	check(hero is AnimatedSprite2D, "Hero is now an AnimatedSprite2D", hero)
	check(hero != null and (hero as Node2D).position == Vector2(10, 20), "position copied")
	check(hero != null and hero.get_node_or_null("Child") != null and hero.get_node("Child").owner == root(), "children moved and owned")
	check(hero != null and hero.is_in_group("heroes"), "groups kept")
	check(hero != null and hero.get_index() == 0, "same index", hero.get_index() if hero else -1)
	check(hero != null and node("Zone").is_connected("body_entered", Callable(hero, "_on_zone")), "incoming connection re-targeted")
	ok(await t("editor_undo", {"history": "scene"}), "undo change type")
	hero = node("Hero")
	check(hero != null and hero.get_class() == "Sprite2D" and hero.get_node_or_null("Child") != null, "undo restored the Sprite2D with its child", hero)
	check(hero != null and node("Zone").is_connected("body_entered", Callable(hero, "_on_zone")), "undo restored the connection")
	ok(await t("editor_redo", {"history": "scene"}), "redo change type")
	check(node("Hero") is AnimatedSprite2D, "redo")
	var bad: Dictionary = await t("change_node_type", {"path": "Hero", "new_type": "Resource"})
	check(not bad.ok, "non-Node type rejected")
	var missing: Dictionary = await t("change_node_type", {"path": "Nope", "new_type": "Node2D"})
	check(not missing.ok, "missing node rejected")


# ---------------------------------------------------------------- unique names / instances

func _test_flags_and_instances() -> void:
	print("\n-- unique names and instances")
	ok(await t("set_unique_name", {"path": "Zone"}), "set_unique_name")
	check(node("Zone").unique_name_in_owner and root().get_node_or_null("%Zone") == node("Zone"), "%Zone resolves")
	await t("editor_undo", {"history": "scene"})
	check(not node("Zone").unique_name_in_owner, "undo clears unique name")
	var root_unique: Dictionary = await t("set_unique_name", {"path": "."})
	check(not root_unique.ok, "unique name on root rejected")

	_make_scene("res://t3/part.tscn", "Part", "Inner")
	await _wait_scan()
	ok(await t("instance_scene", {"scene_path": "res://t3/part.tscn"}), "instance part")
	var part := node("Part")
	check(part != null and part.scene_file_path == "res://t3/part.tscn", "Part instanced")
	ok(await t("set_editable_children", {"path": "Part"}), "set_editable_children")
	check(root().is_editable_instance(part), "Part children editable")
	await t("editor_undo", {"history": "scene"})
	check(not root().is_editable_instance(part), "undo turns editable children off")
	var not_inst: Dictionary = await t("set_editable_children", {"path": "Zone"})
	check(not not_inst.ok, "editable children on a non-instance rejected")

	var ml: Dictionary = await t("make_instance_local", {"path": "Part"})
	ok(ml, "make_instance_local")
	check(part.scene_file_path == "" and part.get_node("Inner").owner == root(), "Part is local and Inner owned by the scene", ml.get("result"))
	await t("editor_undo", {"history": "scene"})
	check(part.scene_file_path == "res://t3/part.tscn" and part.get_node("Inner").owner == part, "undo restores the instance")
	await t("editor_redo", {"history": "scene"})
	ok(await t("save_scene"), "save after make local")
	var text := FileAccess.get_file_as_string("res://t3/main.tscn")
	check(text.contains("[node name=\"Inner\" type=\"Sprite2D\" parent=\"Part\"") and not text.contains("part.tscn"), "saved scene contains the local nodes", text)
	var ml_bad: Dictionary = await t("make_instance_local", {"path": "Zone"})
	check(not ml_bad.ok, "make local on a non-instance rejected")


# ---------------------------------------------------------------- metadata / lock

func _test_metadata_and_lock() -> void:
	print("\n-- metadata and editor lock")
	ok(await t("set_node_metadata", {"path": "Zone", "key": "speed", "value": 5}), "set_node_metadata")
	check(node("Zone").get_meta("speed", 0) == 5, "meta stored")
	var md: Dictionary = await t("get_node_metadata", {"path": "Zone"})
	check(md.ok and md.result.metadata.get("speed") == 5, "get_node_metadata", md.get("result"))
	ok(await t("set_node_metadata", {"path": "Zone", "key": "speed", "value": null}), "remove metadata")
	check(not node("Zone").has_meta("speed"), "meta removed")
	await t("editor_undo", {"history": "scene"})
	check(node("Zone").get_meta("speed", 0) == 5, "undo restores the meta")
	var bad_key: Dictionary = await t("set_node_metadata", {"path": "Zone", "key": "a b", "value": 1})
	check(not bad_key.ok, "invalid metadata key rejected")

	ok(await t("set_editor_lock", {"paths": ["Zone", "Hero"]}), "set_editor_lock")
	check(node("Zone").get_meta("_edit_lock_", false) and node("Hero").get_meta("_edit_lock_", false), "nodes locked")
	await t("editor_undo", {"history": "scene"})
	check(not node("Zone").has_meta("_edit_lock_"), "undo unlocks")
	ok(await t("set_select_as_group", {"paths": ["Hero"]}), "set_select_as_group")
	check(node("Hero").get_meta("_edit_group_", false), "Hero grouped")
	ok(await t("set_select_as_group", {"paths": ["Hero"], "enabled": false}), "ungroup")
	check(not node("Hero").has_meta("_edit_group_"), "Hero ungrouped")
	var plain: Dictionary = await t("set_editor_lock", {"paths": ["Logic"]})
	check(not plain.ok, "lock on a plain Node rejected")


# ---------------------------------------------------------------- group / copy

func _test_group_and_copy() -> void:
	print("\n-- group_nodes and copy_nodes_to_scene")
	var hero := node("Hero") as Node2D
	var zone := node("Zone") as Node2D
	zone.position = Vector2(50, 60)
	var hero_global := hero.global_position
	var zone_index := zone.get_index()
	var g: Dictionary = await t("group_nodes", {"paths": ["Zone", "Hero"], "name": "Actors"})
	ok(g, "group_nodes")
	var actors := node("Actors")
	check(actors is Node2D and actors.get_index() == 0, "new Node2D parent at the first index", actors)
	check(node("Actors/Hero") == hero and node("Actors/Zone") == zone and zone.owner == root() and hero.get_node("Child").owner == root(), "nodes moved under the new parent and still owned")
	check(hero.global_position.is_equal_approx(hero_global), "global position kept")
	check(hero.get_index() == 0 and zone.get_index() == 1, "relative order kept")
	await t("editor_undo", {"history": "scene"})
	check(node("Actors") == null and hero.get_parent() == root() and zone.get_index() == zone_index and hero.get_index() == 0, "undo unwraps", [hero.get_index(), zone.get_index()])
	check(hero.owner == root() and hero.get_node("Child").owner == root(), "undo keeps owners")
	var mixed: Dictionary = await t("group_nodes", {"paths": ["Zone", "Hero/Child"]})
	check(not mixed.ok, "nodes with different parents rejected")

	var cp: Dictionary = await t("copy_nodes_to_scene", {"paths": ["Zone"], "target_parent": "Hero"})
	ok(cp, "copy_nodes_to_scene within the scene")
	check(node("Hero/Zone") != null and node("Hero/Zone").owner == root() and node("Zone") != null, "copy added under Hero")
	await t("editor_undo", {"history": "scene"})
	check(node("Hero/Zone") == null, "undo removes the copy")
	var into_self: Dictionary = await t("copy_nodes_to_scene", {"paths": ["Hero"], "target_parent": "Hero/Child"})
	check(not into_self.ok, "copying a node into itself rejected")

	_make_scene("res://t3/other.tscn", "Other", "Existing")
	await _wait_scan()
	var before := FileAccess.get_file_as_string("res://t3/other.tscn")
	var cs: Dictionary = await t("copy_nodes_to_scene", {"paths": ["Hero"], "target_scene": "res://t3/other.tscn"})
	ok(cs, "copy_nodes_to_scene to another scene")
	var other := (ResourceLoader.load("res://t3/other.tscn", "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene).instantiate()
	check(other.get_node_or_null("Hero/Child") != null and other.get_node_or_null("Existing") != null, "other scene contains Hero and its child")
	check(other.get_node_or_null("Hero") != null and other.get_node("Hero").is_in_group("heroes"), "groups copied")
	other.free()
	await t("editor_undo", {"history": "global"})
	check(FileAccess.get_file_as_string("res://t3/other.tscn") == before, "undo restores the other scene file")
	var missing: Dictionary = await t("copy_nodes_to_scene", {"paths": ["Hero"], "target_scene": "res://t3/none.tscn"})
	check(not missing.ok, "missing target scene rejected")
	ok(await t("save_scene"), "save main")


# ---------------------------------------------------------------- open scenes

func _test_open_scenes() -> void:
	print("\n-- list_open_scenes / close_scene")
	var ls: Dictionary = await t("list_open_scenes")
	check(ls.ok and ls.result.current == "res://t3/main.tscn" and ls.result.scenes.size() >= 1, "list_open_scenes", ls.get("result"))
	var open_target: Dictionary = await t("copy_nodes_to_scene", {"paths": ["Hero"], "target_scene": "res://t3/main.tscn", "target_parent": "Zone"})
	check(open_target.ok and node("Zone/Hero") != null, "target_scene equal to the edited scene copies within it")
	await t("editor_undo", {"history": "scene"})
	if not EditorInterface.has_method("close_scene"):
		var r: Dictionary = await t("close_scene")
		check(not r.ok and "4.4" in r.error, "close_scene explains it needs 4.4+", r)
		return
	ok(await t("open_scene", {"path": "res://t3/other.tscn"}), "open other")
	var bad: Dictionary = await t("close_scene", {"path": "res://t3/nope.tscn"})
	check(not bad.ok, "closing a scene that is not open fails")
	var c: Dictionary = await t("close_scene", {"path": "res://t3/other.tscn"})
	ok(c, "close_scene")
	await frames(5)
	check(not "res://t3/other.tscn" in EditorInterface.get_open_scenes(), "other closed", EditorInterface.get_open_scenes())
	check(root() != null and root().scene_file_path == "res://t3/main.tscn", "main is edited again")
	await t("set_node_property", {"path": "Zone", "property": "position", "value": [1, 2]})
	await frames(3)
	var dirty: Dictionary = await t("close_scene")
	check(not dirty.ok and "unsaved" in dirty.error, "unsaved changes block closing", dirty)
	ok(await t("save_scene"), "save main")


# ---------------------------------------------------------------- root type

func _test_root_type() -> void:
	print("\n-- change_node_type on the root")
	var r: Dictionary = await t("change_node_type", {"path": ".", "new_type": "Marker2D"})
	ok(r, "change root type")
	await frames(3)
	check(root() != null and root().get_class() == "Marker2D" and node("Hero") != null, "root is now a Marker2D", root())
	check(FileAccess.get_file_as_string("res://t3/main.tscn").contains("[node name=\"Main\" type=\"Marker2D\""), "file updated")
	await t("editor_undo", {"history": "global"})
	await frames(3)
	check(root() != null and root().get_class() == "Node2D", "undo restores the root type", root())
	var bad: Dictionary = await t("change_node_type", {"path": ".", "new_type": "Control2"})
	check(not bad.ok, "unknown type rejected")


# ---------------------------------------------------------------- code

const PLAYER_SRC := "@tool\nclass_name TestPlayer\nextends Node2D\n## TODO: tidy this up\n\nsignal hit_taken(amount)\n\nvar health := 10\n\n\nfunc take_damage(amount: int) -> void:\n\thealth -= amount\n\thit_taken.emit(amount)\n\tif health <= 0:\n\t\t_die()\n\n\nfunc _die() -> void:\n\tqueue_free()  # FIXME: play an animation\n\n\nclass Inner:\n\tfunc helper() -> int:\n\t\treturn 1\n"
const ENEMY_SRC := "extends Area2D\n\n\nfunc _on_body_entered(body: Node) -> void:\n\tif body is TestPlayer:\n\t\tbody.take_damage(2)\n"
const SPACES_SRC := "extends Node\n\n\nfunc a() -> int:\n    var x := 1\n    return x\n"


func _test_code_setup() -> void:
	print("\n-- code setup")
	ok(await t("write_file", {"path": "res://t3/player.gd", "content": PLAYER_SRC}), "write player.gd")
	ok(await t("write_file", {"path": "res://t3/enemy.gd", "content": ENEMY_SRC}), "write enemy.gd")
	ok(await t("write_file", {"path": "res://t3/spaces.gd", "content": SPACES_SRC}), "write spaces.gd")
	EditorInterface.get_resource_filesystem().update_file("res://t3/player.gd")
	EditorInterface.get_resource_filesystem().scan()
	await _wait_scan()
	ok(await t("create_scene", {"path": "res://t3/arena.tscn", "root_type": "Node2D", "root_name": "Arena"}), "create arena")
	await t("add_node", {"type": "Area2D", "name": "Trap"})
	ok(await t("attach_script", {"node_path": "Trap", "script_path": "res://t3/enemy.gd"}), "attach enemy.gd")
	ok(await t("connect_signal", {"source": "Trap", "signal": "body_entered", "target": "Trap", "method": "_on_body_entered"}), "connect trap")
	ok(await t("save_scene"), "save arena")
	ok(await t("open_scene", {"path": "res://t3/main.tscn"}), "back to main")


func _test_code_search() -> void:
	print("\n-- classes, usages, todos")
	var cl: Dictionary = await t("list_script_classes")
	var entry: Dictionary = {}
	if cl.ok:
		for c: Dictionary in cl.result.classes:
			if c["class"] == "TestPlayer":
				entry = c
	check(entry.get("base") == "Node2D" and entry.get("path") == "res://t3/player.gd" and entry.get("tool") == true, "list_script_classes", cl.get("result"))

	var u: Dictionary = await t("find_symbol_usages", {"name": "take_damage"})
	if ok(u, "find_symbol_usages"):
		check(u.result.definitions.size() == 1 and u.result.definitions[0].file == "res://t3/player.gd" and u.result.definitions[0].line == 11, "definition found", u.result.definitions)
		check(u.result.usages.any(func(e: Dictionary) -> bool: return e.file == "res://t3/enemy.gd" and e.line == 6), "usage in enemy.gd", u.result.usages)
	var h: Dictionary = await t("find_symbol_usages", {"name": "_on_body_entered", "kind": "function"})
	check(h.ok and h.result.usages.any(func(e: Dictionary) -> bool: return e.file == "res://t3/arena.tscn"), "connection in a scene counts as a usage", h.get("result"))
	var bad: Dictionary = await t("find_symbol_usages", {"name": "not valid"})
	check(not bad.ok, "invalid identifier rejected")

	var td: Dictionary = await t("list_todos")
	if ok(td, "list_todos"):
		var tags: Array = td.result.todos.filter(func(e: Dictionary) -> bool: return e.file == "res://t3/player.gd").map(func(e: Dictionary) -> String: return "%s@%d" % [e.tag, e.line])
		check(tags == ["TODO@4", "FIXME@19"], "TODO and FIXME found with lines", tags)


func _test_rename() -> void:
	print("\n-- rename_symbol")
	var dry: Dictionary = await t("rename_symbol", {"old_name": "take_damage", "new_name": NEW_FUNC, "scope": "res://t3", "dry_run": true})
	check(dry.ok and dry.result.files.size() == 2, "dry run lists both scripts", dry.get("result"))
	check(FileAccess.get_file_as_string("res://t3/enemy.gd").contains("take_damage"), "dry run changes nothing")
	ok(await t("rename_symbol", {"old_name": "take_damage", "new_name": NEW_FUNC, "scope": "res://t3"}), "rename_symbol")
	check(FileAccess.get_file_as_string("res://t3/enemy.gd").contains("body." + NEW_FUNC + "(2)") and FileAccess.get_file_as_string("res://t3/player.gd").contains("func " + NEW_FUNC + "("), "both files renamed")
	await t("editor_undo", {"history": "global"})
	check(FileAccess.get_file_as_string("res://t3/player.gd") == PLAYER_SRC and FileAccess.get_file_as_string("res://t3/enemy.gd") == ENEMY_SRC, "undo restores both files")

	ok(await t("rename_symbol", {"old_name": "_on_body_entered", "new_name": NEW_HANDLER, "scope": "res://t3"}), "rename a signal handler")
	var arena := FileAccess.get_file_as_string("res://t3/arena.tscn")
	check(arena.contains("method=\"" + NEW_HANDLER + "\"") and FileAccess.get_file_as_string("res://t3/enemy.gd").contains("func " + NEW_HANDLER), "connection method renamed in the scene", arena)
	await t("editor_undo", {"history": "global"})
	check(FileAccess.get_file_as_string("res://t3/arena.tscn").contains("method=\"_on_body_entered\""), "undo restores the scene")

	var kw: Dictionary = await t("rename_symbol", {"old_name": "take_damage", "new_name": "print", "scope": "res://t3"})
	check(not kw.ok, "global function name rejected")
	var cls: Dictionary = await t("rename_symbol", {"old_name": "take_damage", "new_name": "Node2D", "scope": "res://t3"})
	check(not cls.ok, "built-in class name rejected")
	var taken: Dictionary = await t("rename_symbol", {"old_name": "take_damage", "new_name": "health", "scope": "res://t3"})
	check(not taken.ok and "already used" in taken.error, "existing name rejected", taken.get("error"))


func _test_functions() -> void:
	print("\n-- function source editing")
	var fs: Dictionary = await t("get_function_source", {"path": "res://t3/player.gd", "function": "take_damage"})
	if ok(fs, "get_function_source"):
		check(fs.result.start_line == 11 and fs.result.end_line == 15 and fs.result.source.ends_with("\t\t_die()"), "function range", fs.result)
		check(str(fs.result.numbered).begins_with("11\tfunc take_damage"), "numbered lines", fs.result.numbered)
	var inner: Dictionary = await t("get_function_source", {"path": "res://t3/player.gd", "function": "Inner.helper"})
	check(inner.ok and inner.result.start_line == 23 and inner.result.source.contains("return 1"), "inner class function", inner.get("result"))
	var nf: Dictionary = await t("get_function_source", {"path": "res://t3/player.gd", "function": "nope"})
	check(not nf.ok, "missing function rejected")

	var new_src := "func take_damage(amount: int) -> void:\n    health -= amount * 2\n    if health <= 0:\n        _die()\n"
	ok(await t("replace_function", {"path": "res://t3/player.gd", "function": "take_damage", "new_source": new_src}), "replace_function")
	var text := FileAccess.get_file_as_string("res://t3/player.gd")
	check(text.contains("func take_damage(amount: int) -> void:\n\thealth -= amount * 2\n\tif health <= 0:\n\t\t_die()\n\n\nfunc _die()"), "function replaced with tab indentation", text)
	await t("editor_undo", {"history": "global"})
	check(FileAccess.get_file_as_string("res://t3/player.gd") == PLAYER_SRC, "undo restores the function")
	var broken: Dictionary = await t("replace_function", {"path": "res://t3/player.gd", "function": "take_damage", "new_source": "func take_damage(:\n\tpass\n"})
	check(not broken.ok and FileAccess.get_file_as_string("res://t3/player.gd") == PLAYER_SRC, "code that does not compile is refused", broken.get("error"))
	var not_func: Dictionary = await t("replace_function", {"path": "res://t3/player.gd", "function": "take_damage", "new_source": "var x := 1"})
	check(not not_func.ok, "non-function source rejected")

	ok(await t("add_function", {"path": "res://t3/player.gd", "source": "func heal(n: int) -> void:\n    health += n", "after": "take_damage"}), "add_function after")
	text = FileAccess.get_file_as_string("res://t3/player.gd")
	check(text.contains("\t\t_die()\n\n\nfunc heal(n: int) -> void:\n\thealth += n\n\n\nfunc _die()"), "function inserted between take_damage and _die", text)
	await t("editor_undo", {"history": "global"})
	check(FileAccess.get_file_as_string("res://t3/player.gd") == PLAYER_SRC, "undo removes the added function")
	ok(await t("add_function", {"path": "res://t3/player.gd", "source": "func helper2() -> int:\n\treturn 2", "after": "Inner.helper"}), "add_function to an inner class")
	text = FileAccess.get_file_as_string("res://t3/player.gd")
	check(text.ends_with("\t\treturn 1\n\n\n\tfunc helper2() -> int:\n\t\treturn 2\n"), "inner function indented", text.right(80))
	await t("editor_undo", {"history": "global"})
	ok(await t("add_function", {"path": "res://t3/player.gd", "source": "func at_end() -> void:\n\tpass"}), "add_function at the end")
	check(FileAccess.get_file_as_string("res://t3/player.gd").ends_with("\t\treturn 1\n\n\nfunc at_end() -> void:\n\tpass\n"), "appended at the end")
	await t("editor_undo", {"history": "global"})
	var dup: Dictionary = await t("add_function", {"path": "res://t3/player.gd", "source": "func _die() -> void:\n\tpass"})
	check(not dup.ok, "duplicate function name rejected")

	ok(await t("replace_function", {"path": "res://t3/spaces.gd", "function": "a", "new_source": "func a() -> int:\n\tvar y := 2\n\treturn y"}), "replace in a space-indented file")
	check(FileAccess.get_file_as_string("res://t3/spaces.gd").contains("func a() -> int:\n    var y := 2\n    return y\n"), "tabs converted to the file's 4 spaces", FileAccess.get_file_as_string("res://t3/spaces.gd"))
