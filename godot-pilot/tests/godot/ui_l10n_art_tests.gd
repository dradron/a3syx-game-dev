@tool
extends RefCounted
## In-editor tests for the theme, localization and placeholder art tool groups. Run with:
##   node scripts/godot-test.mjs ui_l10n_art_tests.gd

const DIR := "res://t3/"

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
	print("\n=== GodotPilot UI / localization / art tool tests (Godot %s) ===" % Engine.get_version_info().string)
	await _test_registry()
	await _test_themes()
	await _test_localization()
	await _test_art()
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


## Loads a resource fresh from disk, bypassing the cache.
func fresh(path: String) -> Resource:
	return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)


func _test_registry() -> void:
	print("\n-- registry")
	var reg: RefCounted = plugin.registry
	for n in ["create_theme", "set_theme_item", "get_theme_info", "set_theme_override", "clear_theme_override",
			"set_project_theme", "create_theme_type_variation", "list_translations", "set_translation", "add_locale",
			"generate_pot", "set_locale_settings", "generate_texture", "generate_sprite_sheet", "generate_noise_texture",
			"generate_gradient_texture", "generate_sound"]:
		check(reg.get_tool(n) != null, "tool registered: " + n)
	var names: Array = reg.names()
	var seen := {}
	for n in names:
		seen[n] = true
	check(seen.size() == names.size(), "tool names are unique")
	var found: Dictionary = await t("find_tools", {"group": "placeholder_art"})
	check(found.ok and found.result.tools.size() == 5, "placeholder art reachable through find_tools", found.get("result"))


# ---------------------------------------------------------------- themes

func _test_themes() -> void:
	print("\n-- themes")
	var theme_path := DIR + "ui_theme.tres"
	var r: Dictionary = await t("create_theme", {"path": theme_path, "style": "flat_dark", "accent_color": "#ff8800", "default_font_size": 18})
	ok(r, "create_theme flat_dark")
	var th := fresh(theme_path) as Theme
	check(th != null and th.get_stylebox("normal", "Button") is StyleBoxFlat and th.default_font_size == 18, "theme saved with styles and font size")
	check(th != null and th.get_stylebox("pressed", "Button").bg_color.is_equal_approx(Color("#ff8800")), "accent used for pressed button")
	var again: Dictionary = await t("create_theme", {"path": theme_path})
	check(not again.ok, "create_theme refuses to overwrite")
	var bad_path: Dictionary = await t("create_theme", {"path": DIR + "theme.txt"})
	check(not bad_path.ok, "create_theme needs .tres")

	# A font resource for default_font.
	var font := SystemFont.new()
	ResourceSaver.save(font, DIR + "sys_font.tres")
	EditorInterface.get_resource_filesystem().update_file(DIR + "sys_font.tres")
	ok(await t("create_theme", {"path": DIR + "font_theme.tres", "default_font": DIR + "sys_font.tres"}), "create_theme with default_font")
	var ft := fresh(DIR + "font_theme.tres") as Theme
	check(ft != null and ft.default_font is SystemFont, "default font stored")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists(DIR + "font_theme.tres"), "undo removes a created theme")

	ok(await t("set_theme_item", {"theme": theme_path, "type": "Button", "kind": "color", "name": "font_color", "value": "#ffcc00"}), "set_theme_item color")
	check((fresh(theme_path) as Theme).get_color("font_color", "Button").is_equal_approx(Color("#ffcc00")), "color saved")
	r = await t("set_theme_item", {"theme": theme_path, "type": "Button", "kind": "stylebox", "name": "normal",
		"value": {"_type": "StyleBoxFlat", "bg_color": "#333333", "corner_radius_all": 6, "border_width_all": 2, "border_color": "#ffffff", "content_margin_all": 8}})
	ok(r, "set_theme_item stylebox with *_all shorthands")
	var sb := (fresh(theme_path) as Theme).get_stylebox("normal", "Button") as StyleBoxFlat
	check(sb != null and sb.corner_radius_top_left == 6 and sb.corner_radius_bottom_right == 6 and sb.border_width_bottom == 2 and is_equal_approx(sb.content_margin_left, 8.0), "shorthands expanded", sb)
	check(load(theme_path).get_stylebox("normal", "Button").corner_radius_top_left == 6, "loaded theme updated in memory")
	await t("editor_undo", {"history": "global"})
	sb = (fresh(theme_path) as Theme).get_stylebox("normal", "Button") as StyleBoxFlat
	check(sb != null and sb.corner_radius_top_left == 4, "undo restores the previous stylebox", sb.corner_radius_top_left if sb else null)
	check(load(theme_path).get_stylebox("normal", "Button").corner_radius_top_left == 4, "undo also updates the loaded theme")
	ok(await t("set_theme_item", {"theme": theme_path, "type": "Label", "kind": "constant", "name": "outline_size", "value": 3}), "set_theme_item constant")
	ok(await t("set_theme_item", {"theme": theme_path, "type": "Label", "kind": "constant", "name": "outline_size", "value": null}), "set_theme_item null clears")
	check(not (fresh(theme_path) as Theme).has_constant("outline_size", "Label"), "item cleared")
	var miss: Dictionary = await t("set_theme_item", {"theme": theme_path, "type": "Label", "kind": "constant", "name": "outline_size", "value": null})
	check(not miss.ok, "clearing a missing item fails")
	var bad_color: Dictionary = await t("set_theme_item", {"theme": theme_path, "type": "Label", "kind": "color", "name": "font_color", "value": "notacolor"})
	check(not bad_color.ok, "invalid color rejected")
	var no_theme: Dictionary = await t("set_theme_item", {"theme": DIR + "missing.tres", "type": "Label", "kind": "color", "name": "font_color", "value": "#fff"})
	check(not no_theme.ok, "missing theme file fails")
	var odd: Dictionary = await t("set_theme_item", {"theme": theme_path, "type": "Label", "kind": "color", "name": "font_colour", "value": "#fff"})
	check(odd.ok and odd.result.has("warning"), "unknown item name warns", odd.get("result"))

	var info: Dictionary = await t("get_theme_info", {"theme": theme_path})
	check(info.ok and info.result.types.has("Button") and info.result.types.Button.has("stylebox") and info.result.types.Button.color.font_color == "#ffcc00", "get_theme_info on a theme", info.get("result"))
	var no_args: Dictionary = await t("get_theme_info")
	check(not no_args.ok, "get_theme_info needs theme or node_path")

	# Node overrides
	ok(await t("create_scene", {"path": DIR + "ui.tscn", "root_type": "Control", "root_name": "UI"}), "create_scene ui")
	await t("add_node", {"type": "Label", "name": "Title", "properties": {"text": "Title text"}})
	await t("add_node", {"type": "Button", "name": "Btn"})
	await t("add_node", {"type": "Node2D", "name": "NotUi"})
	ok(await t("set_theme_override", {"node_path": "Title", "kind": "font_size", "name": "font_size", "value": 32}), "set_theme_override font_size")
	var title := node("Title") as Label
	check(title.has_theme_font_size_override("font_size") and title.get_theme_font_size("font_size") == 32, "override applied")
	await t("editor_undo", {"history": "scene"})
	check(not title.has_theme_font_size_override("font_size"), "undo removes the override")
	await t("editor_redo", {"history": "scene"})
	check(title.has_theme_font_size_override("font_size"), "redo re-applies it")
	ok(await t("set_theme_override", {"node_path": "Btn", "kind": "stylebox", "name": "normal", "value": {"bg_color": "#802020", "corner_radius_all": 10}}), "set_theme_override stylebox")
	var bsb := (node("Btn") as Button).get_theme_stylebox("normal") as StyleBoxFlat
	check(bsb != null and bsb.corner_radius_top_right == 10, "stylebox override (StyleBoxFlat by default)")
	ok(await t("set_theme_override", {"node_path": "Title", "kind": "color", "name": "font_color", "value": "#00ff00"}), "set_theme_override color")
	var bad_name: Dictionary = await t("set_theme_override", {"node_path": "Title", "kind": "color", "name": "nope_color", "value": "#00ff00"})
	check(not bad_name.ok and bad_name.result != null and "font_color" in bad_name.result.valid_names, "unknown override name lists valid names")
	var not_ctrl: Dictionary = await t("set_theme_override", {"node_path": "NotUi", "kind": "color", "name": "font_color", "value": "#fff"})
	check(not not_ctrl.ok, "override on a non-Control fails")
	var ninfo: Dictionary = await t("get_theme_info", {"node_path": "Title"})
	check(ninfo.ok and ninfo.result.overrides.font_size.font_size == 32 and ninfo.result.overrides.color.font_color == "#00ff00", "get_theme_info on a node", ninfo.get("result"))
	ok(await t("clear_theme_override", {"node_path": "Title", "kind": "color", "name": "font_color"}), "clear_theme_override")
	check(not title.has_theme_color_override("font_color"), "override cleared")
	await t("editor_undo", {"history": "scene"})
	check(title.has_theme_color_override("font_color"), "undo restores the cleared override")
	await t("clear_theme_override", {"node_path": "Title", "kind": "color", "name": "font_color"})
	var clear_again: Dictionary = await t("clear_theme_override", {"node_path": "Title", "kind": "color", "name": "font_color"})
	check(not clear_again.ok, "clearing a missing override fails")

	# Type variations
	r = await t("create_theme_type_variation", {"theme": theme_path, "name": "TitleLabel", "base_type": "Label",
		"items": {"font_size": {"font_size": 40}, "color": {"font_color": "#ffffff"}}, "node_paths": ["Title"]})
	ok(r, "create_theme_type_variation")
	var vt := fresh(theme_path) as Theme
	check(vt.get_type_variation_base("TitleLabel") == &"Label" and vt.get_font_size("font_size", "TitleLabel") == 40, "variation saved")
	check(str(title.theme_type_variation) == "TitleLabel", "variation assigned to the node")
	await t("editor_undo", {"history": "scene"})
	check(str(title.theme_type_variation) == "", "undo unassigns the variation")
	var bad_base: Dictionary = await t("create_theme_type_variation", {"theme": theme_path, "name": "Fancy", "base_type": "Node2D"})
	check(not bad_base.ok, "variation of a non-Control base fails")
	var builtin_name: Dictionary = await t("create_theme_type_variation", {"theme": theme_path, "name": "Label", "base_type": "Label"})
	check(not builtin_name.ok, "variation named like a built-in class fails")
	await t("save_scene")

	# Project theme
	var old_custom := str(ProjectSettings.get_setting("gui/theme/custom", ""))
	ok(await t("set_project_theme", {"theme": theme_path, "font_size": 20}), "set_project_theme")
	check(str(ProjectSettings.get_setting("gui/theme/custom")) == theme_path, "gui/theme/custom set")
	check((fresh(theme_path) as Theme).default_font_size == 20, "font size stored in the theme")
	ok(await t("set_project_theme", {"default_font": DIR + "sys_font.tres"}), "set_project_theme default_font")
	check(str(ProjectSettings.get_setting("gui/theme/custom_font")) == DIR + "sys_font.tres", "gui/theme/custom_font set")
	await t("editor_undo", {"history": "global"})
	check(str(ProjectSettings.get_setting("gui/theme/custom_font", "")) == "", "undo clears the font setting")
	await t("editor_undo", {"history": "global"})
	check(str(ProjectSettings.get_setting("gui/theme/custom", "")) == old_custom, "undo restores gui/theme/custom")
	check((fresh(theme_path) as Theme).default_font_size == 18, "undo restores the theme font size")
	var missing_theme: Dictionary = await t("set_project_theme", {"theme": DIR + "nothere.tres"})
	check(not missing_theme.ok, "set_project_theme with a missing theme fails")
	var nothing: Dictionary = await t("set_project_theme")
	check(not nothing.ok, "set_project_theme needs arguments")


# ---------------------------------------------------------------- localization

func _test_localization() -> void:
	print("\n-- localization")
	var csv := DIR + "text.csv"
	await t("write_file", {"path": DIR + "loc.gd", "content": "extends Node\n\nfunc _ready() -> void:\n\tprint(tr(\"HELLO\"))\n\tprint(tr('Bye', \"menu\"))\n\tprint(tr_n(\"%d apple\", \"%d apples\", 3))\n\tprint(TranslationServer.translate(\"Quote \\\"x\\\"\"))\n"})
	var r: Dictionary = await t("set_translation", {"csv": csv, "key": "MENU_START", "values": {"fr": "Commencer", "en": "Start"}})
	ok(r, "set_translation creates the CSV")
	var text := FileAccess.get_file_as_string(csv)
	check(text.begins_with("keys,en,fr\n") and text.contains("MENU_START,Start,Commencer"), "CSV header and row", text)
	var reg := PackedStringArray(ProjectSettings.get_setting("internationalization/locale/translations", PackedStringArray()))
	check(r.ok and r.result.registered.size() == 2 and reg.size() == 2, "translations registered", [r.get("result"), reg])
	check(reg.size() > 0 and FileAccess.file_exists(reg[0]), "generated translation files exist", reg)
	r = await t("set_translation", {"csv": csv, "key": "GREETING", "values": {"en": "Hello, \"friend\"\nwelcome", "fr": "Salut"}})
	ok(r, "set_translation with commas, quotes and newline")
	var rows: Dictionary = await t("list_translations", {"csv": csv})
	check(rows.ok and rows.result.rows.GREETING.en == "Hello, \"friend\"\nwelcome" and rows.result.rows.MENU_START.fr == "Commencer", "CSV quoting round-trips", rows.get("result"))
	var tr_res: Variant = load(reg[0]) if reg.size() > 0 else null
	check(tr_res is Translation and (tr_res as Translation).get_message(&"GREETING") != &"", "imported translation contains the new key")
	ok(await t("set_translation", {"csv": csv, "key": "MENU_START", "values": {"fr": "Démarrer"}}), "set_translation updates one locale")
	rows = await t("list_translations", {"csv": csv})
	check(rows.result.rows.MENU_START.fr == "Démarrer" and rows.result.rows.MENU_START.en == "Start", "other locales kept")
	await t("editor_undo", {"history": "global"})
	rows = await t("list_translations", {"csv": csv})
	check(rows.result.rows.MENU_START.fr == "Commencer", "undo restores the CSV row")
	ok(await t("add_locale", {"csv": csv, "locale": "de", "copy_from": "en"}), "add_locale")
	rows = await t("list_translations", {"csv": csv})
	check("de" in rows.result.locales and rows.result.rows.MENU_START.de == "Start", "locale column added and copied", rows.get("result"))
	reg = PackedStringArray(ProjectSettings.get_setting("internationalization/locale/translations", PackedStringArray()))
	check(reg.size() == 3, "new locale registered", reg)
	var dup: Dictionary = await t("add_locale", {"csv": csv, "locale": "de"})
	check(not dup.ok, "duplicate locale rejected")
	var bad_loc: Dictionary = await t("add_locale", {"csv": csv, "locale": "not a locale"})
	check(not bad_loc.ok, "invalid locale rejected")
	await t("editor_undo", {"history": "global"})
	reg = PackedStringArray(ProjectSettings.get_setting("internationalization/locale/translations", PackedStringArray()))
	check(reg.size() == 2 and not FileAccess.get_file_as_string(csv).contains(",de"), "undo removes the locale column and registration", reg)
	ok(await t("set_translation", {"csv": csv, "key": "GREETING", "remove": true}), "set_translation remove")
	rows = await t("list_translations", {"csv": csv})
	check(not rows.result.rows.has("GREETING"), "key removed")
	var gone: Dictionary = await t("set_translation", {"csv": csv, "key": "GREETING", "remove": true})
	check(not gone.ok, "removing a missing key fails")
	var no_vals: Dictionary = await t("set_translation", {"csv": csv, "key": "X"})
	check(not no_vals.ok, "set_translation needs values")
	var not_csv: Dictionary = await t("set_translation", {"csv": DIR + "text.txt", "key": "X", "values": {"en": "x"}})
	check(not not_csv.ok, "non-CSV path rejected")
	var all: Dictionary = await t("list_translations")
	check(all.ok and all.result.csv_files.any(func(c: Dictionary) -> bool: return c.path == csv and "MENU_START" in c.keys) and all.result.registered.size() == 2, "list_translations overview", all.get("result"))

	# POT
	var pot := DIR + "messages.pot"
	var old_pot := PackedStringArray(ProjectSettings.get_setting("internationalization/locale/translations_pot_files", PackedStringArray()))
	r = await t("generate_pot", {"path": pot, "register_sources": true})
	ok(r, "generate_pot")
	var pot_text := FileAccess.get_file_as_string(pot)
	for needle in ["msgid \"HELLO\"", "msgctxt \"menu\"\nmsgid \"Bye\"", "msgid \"%d apple\"\nmsgid_plural \"%d apples\"", "msgid \"Title text\"", "msgid \"Quote \\\"x\\\"\""]:
		check(pot_text.contains(needle), "POT contains " + needle.replace("\n", " | "), pot_text)
	check(not pot_text.contains("GodotPilot\"") and not pot_text.contains("addons/"), "addons are not scanned")
	var pot_files := PackedStringArray(ProjectSettings.get_setting("internationalization/locale/translations_pot_files", PackedStringArray()))
	check((DIR + "loc.gd") in pot_files and (DIR + "ui.tscn") in pot_files, "sources registered for POT generation", pot_files)
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists(pot) and PackedStringArray(ProjectSettings.get_setting("internationalization/locale/translations_pot_files", PackedStringArray())) == old_pot, "undo removes the POT and the setting")
	var bad_pot: Dictionary = await t("generate_pot", {"path": DIR + "messages.txt"})
	check(not bad_pot.ok, "generate_pot needs .pot")

	# Locale settings
	ok(await t("set_locale_settings", {"test_locale": "fr", "fallback": "en"}), "set_locale_settings")
	check(str(ProjectSettings.get_setting("internationalization/locale/test")) == "fr", "test locale set")
	await t("editor_undo", {"history": "global"})
	check(str(ProjectSettings.get_setting("internationalization/locale/test", "")) == "", "undo clears the test locale")
	var bad_set: Dictionary = await t("set_locale_settings", {"fallback": "x y"})
	check(not bad_set.ok, "invalid fallback rejected")
	var none: Dictionary = await t("set_locale_settings")
	check(not none.ok, "set_locale_settings needs arguments")
	var loc_group: RefCounted = plugin.registry.group_of("set_translation")
	check(loc_group.is_relevant({}), "localization group relevant once translations exist")
	check(not plugin.registry.group_of("generate_sound").is_relevant({}), "placeholder art group is not offered by default")


# ---------------------------------------------------------------- placeholder art

func _test_art() -> void:
	print("\n-- placeholder art")
	var png := DIR + "art/ball.png"
	var r: Dictionary = await t("generate_texture", {"path": png, "width": 32, "height": 32, "shape": "circle", "fill": "#ff0000", "outline_color": "#000000", "outline_width": 2})
	ok(r, "generate_texture circle")
	check(r.ok and r.result.imported, "texture imported", r.get("result"))
	var img := Image.load_from_file(ProjectSettings.globalize_path(png))
	check(img != null and img.get_width() == 32 and img.get_pixel(16, 16).is_equal_approx(Color(1, 0, 0, 1)), "center filled", img.get_pixel(16, 16) if img else null)
	check(img != null and img.get_pixel(0, 0).a == 0.0, "corner transparent")
	check(img != null and img.get_pixel(1, 16).r < 0.5 and img.get_pixel(1, 16).a > 0.2, "outline drawn at the edge", img.get_pixel(1, 16) if img else null)
	var edge_alpha := img.get_pixel(5, 5).a if img else 0.0
	check(edge_alpha > 0.0 and edge_alpha < 1.0 or img.get_pixel(4, 4).a > 0.0 and img.get_pixel(4, 4).a < 1.0, "anti-aliased edge pixels")
	check(ResourceLoader.exists(png) and load(png) is Texture2D, "texture loadable")
	var again: Dictionary = await t("generate_texture", {"path": png})
	check(not again.ok, "generate_texture refuses to overwrite")
	ok(await t("generate_texture", {"path": png, "shape": "star", "width": 48, "height": 40, "gradient": ["#ffff00", "#ff8800"], "overwrite": true}), "generate_texture star with gradient (overwrite)")
	var img2 := Image.load_from_file(ProjectSettings.globalize_path(png))
	check(img2.get_width() == 48 and img2.get_height() == 40, "overwritten size")
	await t("editor_undo", {"history": "global"})
	var img3 := Image.load_from_file(ProjectSettings.globalize_path(png))
	check(img3 != null and img3.get_width() == 32, "undo restores the previous image")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists(png), "undo deletes a generated texture")
	for shape in ["rect", "rounded_rect", "triangle", "diamond", "capsule", "arrow"]:
		var sr: Dictionary = await t("generate_texture", {"path": DIR + "art/%s.png" % shape, "width": 24, "height": 16, "shape": shape, "fill": "#3366cc"})
		check(sr.ok, "shape " + shape, sr.get("error"))
	var big: Dictionary = await t("generate_texture", {"path": DIR + "art/huge.png", "width": 5000})
	check(not big.ok, "oversized texture rejected")
	var bad_fill: Dictionary = await t("generate_texture", {"path": DIR + "art/x.png", "fill": "nope"})
	check(not bad_fill.ok, "bad fill color rejected")

	r = await t("generate_sprite_sheet", {"path": DIR + "art/sheet.png", "frame_width": 16, "frames": 6, "columns": 3, "shape": "diamond", "animation": "spin", "colors": ["#ff0000", "#00ff00"]})
	ok(r, "generate_sprite_sheet")
	check(r.ok and r.result.hframes == 3 and r.result.vframes == 2, "hframes/vframes returned", r.get("result"))
	var sheet := Image.load_from_file(ProjectSettings.globalize_path(DIR + "art/sheet.png"))
	check(sheet.get_width() == 48 and sheet.get_height() == 32, "sheet size")
	check(sheet.get_pixel(8, 8).g < 0.3 and sheet.get_pixel(24, 8).g > 0.5, "colors cycle per frame", [sheet.get_pixel(8, 8), sheet.get_pixel(24, 8)])
	ok(await t("generate_sprite_sheet", {"path": DIR + "art/hue.png", "frames": 4, "animation": "hue", "shape": "circle"}), "generate_sprite_sheet hue")
	var bad_sheet: Dictionary = await t("generate_sprite_sheet", {"path": DIR + "art/bad.png", "frames": 0})
	check(not bad_sheet.ok, "zero frames rejected")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists(DIR + "art/hue.png"), "undo deletes the sheet")

	var noise := DIR + "art/clouds.tres"
	ok(await t("generate_noise_texture", {"path": noise, "noise_type": "cellular", "frequency": 0.05, "width": 128, "seamless": true, "color_ramp": ["#000033", "#ffffff"]}), "generate_noise_texture")
	var nt := fresh(noise) as NoiseTexture2D
	check(nt != null and nt.width == 128 and nt.height == 128 and nt.seamless and nt.noise is FastNoiseLite and (nt.noise as FastNoiseLite).noise_type == FastNoiseLite.TYPE_CELLULAR and nt.color_ramp != null, "noise texture saved", nt)
	var bad_ramp: Dictionary = await t("generate_noise_texture", {"path": DIR + "art/n2.tres", "color_ramp": ["#000"]})
	check(not bad_ramp.ok, "one-color ramp rejected")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists(noise), "undo deletes the noise texture")

	var grad := DIR + "art/glow.tres"
	ok(await t("generate_gradient_texture", {"path": grad, "colors": ["#ffffff", "#ffffff00"], "fill": "radial", "width": 64}), "generate_gradient_texture radial")
	var gt := fresh(grad) as GradientTexture2D
	check(gt != null and gt.fill == GradientTexture2D.FILL_RADIAL and gt.gradient.get_point_count() == 2 and gt.height == 64, "gradient texture saved")
	ok(await t("generate_gradient_texture", {"path": DIR + "art/sky.tres", "colors": ["#203060", "#80b0ff", "#ffffff"], "offsets": [0, 0.7, 1], "direction": "vertical"}), "generate_gradient_texture vertical with offsets")
	var sky := fresh(DIR + "art/sky.tres") as GradientTexture2D
	check(sky != null and is_equal_approx(sky.gradient.get_offset(1), 0.7) and sky.fill_to == Vector2(0, 1), "offsets and direction")
	var bad_off: Dictionary = await t("generate_gradient_texture", {"path": DIR + "art/g3.tres", "colors": ["#000", "#fff"], "offsets": [0]})
	check(not bad_off.ok, "mismatched offsets rejected")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists(DIR + "art/sky.tres"), "undo deletes the gradient texture")

	var wav := DIR + "sfx/coin.wav"
	r = await t("generate_sound", {"path": wav, "kind": "coin", "seed": 3})
	ok(r, "generate_sound coin")
	check(r.ok and r.result.imported, "sound imported", r.get("result"))
	var stream: Variant = load(wav) if ResourceLoader.exists(wav) else null
	check(stream is AudioStreamWAV and (stream as AudioStreamWAV).get_length() > 0.3, "WAV loads with the right length", stream)
	for kind in ["beep", "jump", "hit", "explosion", "laser", "powerup", "click"]:
		var sr: Dictionary = await t("generate_sound", {"path": DIR + "sfx/%s.wav" % kind, "kind": kind})
		check(sr.ok and FileAccess.get_file_as_bytes(DIR + "sfx/%s.wav" % kind).size() > 100, "sound " + kind, sr.get("error"))
	var peak := 0
	var bytes := FileAccess.get_file_as_bytes(DIR + "sfx/explosion.wav")
	for i in range(44, bytes.size() - 1, 2):
		peak = maxi(peak, absi(bytes.decode_s16(i)))
	check(peak > 3000 and peak <= 32767, "explosion has audible samples", peak)
	var bad_dur: Dictionary = await t("generate_sound", {"path": DIR + "sfx/long.wav", "kind": "beep", "duration": 30})
	check(not bad_dur.ok, "too long a sound rejected")
	var bad_ext: Dictionary = await t("generate_sound", {"path": DIR + "sfx/beep.ogg", "kind": "beep"})
	check(not bad_ext.ok, "generate_sound needs .wav")
	await t("editor_undo", {"history": "global"})
	check(not FileAccess.file_exists(DIR + "sfx/click.wav"), "undo deletes the sound")
