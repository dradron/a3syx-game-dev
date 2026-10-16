@tool
extends "tool_group.gd"
## Themes and UI styling: Theme resources (.tres) and their items, generated flat styles,
## type variations, per-node theme overrides and the project-wide theme and font.
## Theme file changes are undoable from the global history, node overrides from the scene's.

const KINDS := ["color", "constant", "font", "font_size", "stylebox", "icon"]
const STYLES := ["none", "flat_dark", "flat_light"]
## Control property prefix of each override kind ("theme_override_colors/font_color").
const OVERRIDE_PREFIX := {
	"color": "theme_override_colors/",
	"constant": "theme_override_constants/",
	"font": "theme_override_fonts/",
	"font_size": "theme_override_font_sizes/",
	"stylebox": "theme_override_styles/",
	"icon": "theme_override_icons/",
}
## Shorthand keys accepted in stylebox objects, expanded to their four sides.
const SIDE_SHORTHANDS := {
	"corner_radius_all": ["corner_radius_top_left", "corner_radius_top_right", "corner_radius_bottom_right", "corner_radius_bottom_left"],
	"border_width_all": ["border_width_left", "border_width_top", "border_width_right", "border_width_bottom"],
	"content_margin_all": ["content_margin_left", "content_margin_top", "content_margin_right", "content_margin_bottom"],
	"expand_margin_all": ["expand_margin_left", "expand_margin_top", "expand_margin_right", "expand_margin_bottom"],
}


func get_tools() -> Array:
	var kind := s_enum("Item kind.", KINDS)
	var value := s_any("Value: color \"#rrggbb(aa)\"; constant/font_size an integer; font/icon a res:// path; stylebox a res:// path or an object like {\"_type\": \"StyleBoxFlat\", \"bg_color\": \"#333\", \"corner_radius_all\": 6, \"border_width_all\": 2, \"border_color\": \"#fff\", \"content_margin_all\": 8}. null clears it.")
	return [
		_tool("create_theme", ToolBase.KIND_WRITE,
			"Create a Theme resource (.tres), optionally with a default font and size and a generated flat style (Button, Panel, LineEdit, TextEdit, ProgressBar, ...) built from a base and accent color.",
			{
				"path": s_str("res:// path ending in .tres."),
				"default_font": s_str("res:// path of a Font (.ttf/.otf/.tres) used as the theme's default font."),
				"default_font_size": s_int("Default font size in pixels."),
				"style": s_enum("Generated style (default none: an empty theme).", STYLES),
				"base_color": s_str("Background color of panels and buttons, e.g. \"#2b2f3a\" (defaults per style)."),
				"accent_color": s_str("Accent color for focus, pressed state and progress fill, e.g. \"#4c9aff\"."),
				"corner_radius": s_int("Corner radius of generated styleboxes (default 4)."),
				"overwrite": s_bool("Replace an existing file (default false)."),
			},
			["path"], _create_theme),
		_tool("set_theme_item", ToolBase.KIND_WRITE,
			"Set or clear one item of a Theme file, e.g. type \"Button\", kind \"color\", name \"font_color\", value \"#ffcc00\"; or kind \"stylebox\", name \"normal\" with a stylebox object.",
			{
				"theme": s_str("res:// path of the Theme .tres."),
				"type": s_str("Theme type, e.g. \"Button\", \"Label\" or a type variation name."),
				"kind": kind,
				"name": s_str("Item name, e.g. \"font_color\", \"normal\", \"separation\"."),
				"value": value,
			},
			["theme", "type", "kind", "name"], _set_theme_item),
		_tool("get_theme_info", ToolBase.KIND_READ,
			"Describe a Theme file (items by type and kind, type variations, default font), or a Control node's theme, type variation and theme overrides.",
			{
				"theme": s_str("res:// path of a Theme."),
				"node_path": s_str("Or: a Control node in the edited scene."),
				"type": s_str("Only this theme type."),
			},
			[], _get_theme_info),
		_tool("set_theme_override", ToolBase.KIND_WRITE,
			"Override one theme item on a single Control node (like the Inspector's Theme Overrides), e.g. kind \"font_size\", name \"font_size\", value 32.",
			{"node_path": s_str("Control node path."), "kind": kind.duplicate(), "name": s_str("Item name, e.g. \"font_color\"."), "value": value.duplicate()},
			["node_path", "kind", "name", "value"], _set_theme_override),
		_tool("clear_theme_override", ToolBase.KIND_WRITE,
			"Remove a theme override from a Control node.",
			{"node_path": s_str("Control node path."), "kind": kind.duplicate(), "name": s_str("Item name.")},
			["node_path", "kind", "name"], _clear_theme_override),
		_tool("set_project_theme", ToolBase.KIND_WRITE,
			"Set the project-wide theme (gui/theme/custom) and/or default font (gui/theme/custom_font). font_size sets the theme's default_font_size. Pass theme null or \"\" to remove the project theme.",
			{
				"theme": s_str("res:// path of a Theme, or \"\" to clear."),
				"default_font": s_str("res:// path of a Font, or \"\" to clear."),
				"font_size": s_int("Default font size, stored in the theme (needs a project theme)."),
			},
			[], _set_project_theme),
		_tool("create_theme_type_variation", ToolBase.KIND_WRITE,
			"Add a type variation to a Theme (e.g. \"TitleLabel\" based on \"Label\") with its own items, and optionally assign it to nodes via theme_type_variation.",
			{
				"theme": s_str("res:// path of the Theme .tres."),
				"name": s_str("Variation name, e.g. \"TitleLabel\"."),
				"base_type": s_str("Built-in type it extends, e.g. \"Label\" or \"Button\"."),
				"items": s_obj("Items by kind: {\"color\": {\"font_color\": \"#fff\"}, \"font_size\": {\"font_size\": 32}, \"stylebox\": {\"normal\": {...}}}."),
				"node_paths": s_arr("Controls whose theme_type_variation is set to this variation."),
			},
			["theme", "name", "base_type"], _create_type_variation),
	]


func group_title() -> String:
	return "Themes and UI styling"


func relevant_classes() -> Array:
	return ["Control", "Button", "Label", "Panel", "PanelContainer", "LineEdit", "TextEdit", "RichTextLabel",
		"VBoxContainer", "HBoxContainer", "MarginContainer", "CenterContainer", "GridContainer", "TextureButton",
		"CheckBox", "OptionButton", "ProgressBar", "ItemList", "TabContainer", "CanvasLayer"]


# ---------------------------------------------------------------- value conversion

static func _data_type(kind: String) -> int:
	match kind:
		"color": return Theme.DATA_TYPE_COLOR
		"constant": return Theme.DATA_TYPE_CONSTANT
		"font": return Theme.DATA_TYPE_FONT
		"font_size": return Theme.DATA_TYPE_FONT_SIZE
		"icon": return Theme.DATA_TYPE_ICON
		"stylebox": return Theme.DATA_TYPE_STYLEBOX
	return -1


## Converts a JSON value for a theme item kind. Returns { ok, value, error }.
static func convert_item(kind: String, value: Variant) -> Dictionary:
	match kind:
		"color":
			return JsonConvert.from_json(value, {"type": TYPE_COLOR})
		"constant", "font_size":
			if typeof(value) in [TYPE_INT, TYPE_FLOAT] or (typeof(value) == TYPE_STRING and str(value).is_valid_int()):
				return {"ok": true, "value": int(value), "error": ""}
			return {"ok": false, "value": null, "error": "%s must be an integer" % kind}
		"font":
			return JsonConvert.from_json(value, {"type": TYPE_OBJECT, "hint": PROPERTY_HINT_RESOURCE_TYPE, "hint_string": "Font"})
		"icon":
			return JsonConvert.from_json(value, {"type": TYPE_OBJECT, "hint": PROPERTY_HINT_RESOURCE_TYPE, "hint_string": "Texture2D"})
		"stylebox":
			return stylebox_from_json(value)
	return {"ok": false, "value": null, "error": "kind must be one of " + ", ".join(KINDS)}


## A StyleBox from a res:// path or an object with "_type" (default StyleBoxFlat) whose
## *_all shorthands are expanded to the four sides.
static func stylebox_from_json(value: Variant) -> Dictionary:
	if typeof(value) == TYPE_DICTIONARY:
		var d: Dictionary = (value as Dictionary).duplicate()
		if not d.has("_type") and not d.has("path"):
			d["_type"] = "StyleBoxFlat"
		for key: String in SIDE_SHORTHANDS:
			if d.has(key):
				for side: String in SIDE_SHORTHANDS[key]:
					if not d.has(side):
						d[side] = d[key]
				d.erase(key)
		value = d
	return JsonConvert.from_json(value, {"type": TYPE_OBJECT, "hint": PROPERTY_HINT_RESOURCE_TYPE, "hint_string": "StyleBox"})


# ---------------------------------------------------------------- theme files

func _theme_path_check(path: String, must_exist: bool) -> String:
	var err := check_path(path, true)
	if err != "":
		return err
	if not path.get_extension() in ["tres", "res"]:
		return "Theme path must end with .tres"
	if must_exist and not FileAccess.file_exists(path):
		return "File not found: " + path
	return ""


## Loads a Theme file. Returns the Theme or an error String.
func _load_theme(path: String) -> Variant:
	var err := _theme_path_check(path, true)
	if err != "":
		return err
	var res: Resource = load(path)
	if not res is Theme:
		return "%s is not a Theme (it is a %s)" % [path, res.get_class() if res != null else "unloadable file"]
	return res


## Saves `theme` to `path` as one undoable step (undo restores the file and the loaded Theme).
func _save_theme(theme: Theme, path: String, action: String) -> String:
	var before := snapshot([path])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var err := ResourceSaver.save(theme, path)
	if err != OK:
		return "Saving %s failed: %s" % [path, error_string(err)]
	if theme.resource_path != path:
		theme.take_over_path(path)
	refresh_file(path)
	var ur := undo_redo()
	ur.create_action("GodotPilot: " + action)
	ur.add_do_method(self, "_restore_theme", path, snapshot([path]))
	ur.add_undo_method(self, "_restore_theme", path, before)
	ur.commit_action(false)
	return ""


## Undo/redo target: restores the file bytes, then makes the loaded (cached) Theme match them
## so Controls already using it update too.
func _restore_theme(path: String, state: Dictionary) -> void:
	_restore_files(state)
	if not ResourceLoader.has_cached(path) or not FileAccess.file_exists(path):
		return
	var cached: Resource = load(path)
	var fresh: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if cached is Theme and fresh is Theme and cached != fresh:
		var t := cached as Theme
		t.clear()
		t.merge_with(fresh as Theme)
		t.default_font = (fresh as Theme).default_font
		t.default_font_size = (fresh as Theme).default_font_size
		t.default_base_scale = (fresh as Theme).default_base_scale


func _create_theme(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := _theme_path_check(path, false)
	if err != "":
		return fail(err)
	if FileAccess.file_exists(path) and not args.get("overwrite", false):
		return fail("%s already exists. Pass overwrite=true or use set_theme_item." % path)
	var theme := Theme.new()
	if args.has("default_font") and str(args.default_font) != "":
		var f := convert_item("font", args.default_font)
		if not f.ok:
			return fail("default_font: " + f.error)
		theme.default_font = f.value
	if args.has("default_font_size"):
		var size := int(args.default_font_size)
		if size < 1 or size > 512:
			return fail("default_font_size must be 1-512")
		theme.default_font_size = size
	var style := str(args.get("style", "none"))
	if style != "none":
		var dark := style == "flat_dark"
		var base_r := JsonConvert.from_json(args.get("base_color", "#2b2f3a" if dark else "#e9ecf1"), {"type": TYPE_COLOR})
		var accent_r := JsonConvert.from_json(args.get("accent_color", "#4c9aff" if dark else "#2f6fd6"), {"type": TYPE_COLOR})
		if not base_r.ok or not accent_r.ok:
			return fail("base_color/accent_color: " + (base_r.error if not base_r.ok else accent_r.error))
		_apply_flat_style(theme, base_r.value, accent_r.value, dark, int(args.get("corner_radius", 4)))
	var serr := _save_theme(theme, path, "Create theme " + path.get_file())
	if serr != "":
		return fail(serr)
	return ok({"path": path, "style": style, "types": Array(theme.get_type_list())})


static func _flat(bg: Color, radius: int, margin_h: int = 8, margin_v: int = 4, border: Color = Color(0, 0, 0, 0), border_w: int = 0) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = margin_h
	sb.content_margin_right = margin_h
	sb.content_margin_top = margin_v
	sb.content_margin_bottom = margin_v
	if border_w > 0:
		sb.border_color = border
		sb.set_border_width_all(border_w)
	return sb


## Fills a theme with a coherent flat look derived from two colors.
static func _apply_flat_style(theme: Theme, base: Color, accent: Color, dark: bool, radius: int) -> void:
	var text := Color(0.93, 0.94, 0.96) if dark else Color(0.12, 0.13, 0.16)
	var muted := Color(text, 0.45)
	var raised := base.lightened(0.12) if dark else base.darkened(0.06)
	var hover := base.lightened(0.2) if dark else base.darkened(0.12)
	var field := base.darkened(0.25) if dark else Color.WHITE
	var panel := base
	# Buttons
	theme.set_stylebox("normal", "Button", _flat(raised, radius))
	theme.set_stylebox("hover", "Button", _flat(hover, radius))
	theme.set_stylebox("pressed", "Button", _flat(accent, radius))
	theme.set_stylebox("disabled", "Button", _flat(Color(raised, 0.5), radius))
	var focus := _flat(Color(0, 0, 0, 0), radius, 8, 4, accent, 2)
	focus.draw_center = false
	theme.set_stylebox("focus", "Button", focus)
	for item in ["font_color", "font_hover_color", "font_focus_color"]:
		theme.set_color(item, "Button", text)
	theme.set_color("font_pressed_color", "Button", Color.WHITE if accent.get_luminance() < 0.6 else Color.BLACK)
	theme.set_color("font_disabled_color", "Button", muted)
	# Panels
	theme.set_stylebox("panel", "Panel", _flat(panel, radius, 0, 0))
	theme.set_stylebox("panel", "PanelContainer", _flat(panel, radius, 8, 8))
	theme.set_stylebox("panel", "PopupPanel", _flat(panel, radius, 6, 6, raised, 1))
	# Text fields
	for type in ["LineEdit", "TextEdit"]:
		theme.set_stylebox("normal", type, _flat(field, radius, 6, 4, raised, 1))
		theme.set_stylebox("focus", type, _flat(Color(0, 0, 0, 0), radius, 6, 4, accent, 2))
		theme.set_stylebox("read_only", type, _flat(Color(field, 0.6), radius, 6, 4, raised, 1))
		theme.set_color("font_color", type, text)
		theme.set_color("font_placeholder_color", type, muted)
		theme.set_color("caret_color", type, accent)
		theme.set_color("selection_color", type, Color(accent, 0.35))
	# Labels and misc
	theme.set_color("font_color", "Label", text)
	theme.set_stylebox("background", "ProgressBar", _flat(field, radius, 0, 0))
	theme.set_stylebox("fill", "ProgressBar", _flat(accent, radius, 0, 0))
	theme.set_color("font_color", "ProgressBar", text)
	theme.set_stylebox("panel", "TooltipPanel", _flat(raised, radius, 6, 4))
	theme.set_color("font_color", "TooltipLabel", text)


func _set_theme_item(args: Dictionary) -> Dictionary:
	var loaded: Variant = _load_theme(str(args.theme))
	if typeof(loaded) == TYPE_STRING:
		return fail(loaded)
	var theme: Theme = loaded
	var kind := str(args.kind)
	var type := str(args.type).strip_edges()
	var item := str(args.name).strip_edges()
	if not type.is_valid_identifier() or not item.is_valid_identifier():
		return fail("type and name must be identifiers, e.g. \"Button\" and \"font_color\"")
	var dt := _data_type(kind)
	if dt < 0:
		return fail("kind must be one of " + ", ".join(KINDS))
	var value: Variant = args.get("value")
	var cleared := value == null
	if cleared:
		if not theme.has_theme_item(dt, item, type):
			return fail("%s has no %s '%s' for %s" % [args.theme, kind, item, type])
		theme.clear_theme_item(dt, item, type)
	else:
		var r := convert_item(kind, value)
		if not r.ok:
			return fail(r.error)
		theme.set_theme_item(dt, item, type, r.value)
	var serr := _save_theme(theme, str(args.theme), "Theme %s %s/%s" % [type, kind, item])
	if serr != "":
		return fail(serr)
	var result := {"theme": args.theme, "type": type, "kind": kind, "name": item}
	if cleared:
		result["cleared"] = true
	else:
		result["value"] = JsonConvert.to_json(theme.get_theme_item(dt, item, type), 1)
	if ClassDB.class_exists(type) and not _known_item(type, kind, item):
		result["warning"] = "%s does not use a %s named '%s' by default; check the name with get_theme_info on the default theme." % [type, kind, item]
	return ok(result)


## True if the engine's default theme (or a class's own theme items) know this item.
static func _known_item(type: String, kind: String, item: String) -> bool:
	var default_theme := ThemeDB.get_default_theme()
	var cls := type
	while cls != "":
		if default_theme.has_theme_item(_data_type(kind), item, cls):
			return true
		cls = ClassDB.get_parent_class(cls)
	return false


static func _theme_items(theme: Theme, only_type: String) -> Dictionary:
	var out := {}
	var types: Array = Array(theme.get_type_list())
	for type in types:
		if only_type != "" and type != only_type:
			continue
		var entry := {}
		var base := str(theme.get_type_variation_base(type))
		if base != "":
			entry["variation_of"] = base
		for kind: String in KINDS:
			var dt := _data_type(kind)
			var items := {}
			for item in theme.get_theme_item_list(dt, type):
				items[str(item)] = JsonConvert.to_json(theme.get_theme_item(dt, item, type), 1)
			if not items.is_empty():
				entry[kind] = items
		out[str(type)] = entry
	return out


func _get_theme_info(args: Dictionary) -> Dictionary:
	var only_type := str(args.get("type", ""))
	if args.has("theme") and str(args.theme) != "":
		var loaded: Variant = _load_theme(str(args.theme))
		if typeof(loaded) == TYPE_STRING:
			return fail(loaded)
		var theme: Theme = loaded
		var info := {
			"path": args.theme,
			"default_font": JsonConvert.to_json(theme.default_font, 1),
			"default_font_size": theme.default_font_size,
			"types": _theme_items(theme, only_type),
		}
		if str(ProjectSettings.get_setting("gui/theme/custom", "")) == str(args.theme):
			info["project_theme"] = true
		return ok(info)
	if not args.has("node_path"):
		return fail("Pass theme (a res:// Theme path) or node_path")
	if scene_root() == null:
		return no_scene_error()
	var node := find_node(str(args.node_path))
	if node == null:
		return node_not_found(str(args.node_path))
	if not (node is Control or node is Window):
		return fail("%s is a %s, not a Control" % [node.name, node.get_class()])
	var overrides := {}
	for kind: String in KINDS:
		var prefix: String = OVERRIDE_PREFIX[kind]
		var items := {}
		for p in node.get_property_list():
			var pname := str(p.name)
			if pname.begins_with(prefix):
				var v: Variant = node.get(pname)
				if v != null:
					items[pname.substr(prefix.length())] = JsonConvert.to_json(v, 1)
		if not items.is_empty():
			overrides[kind] = items
	var own: Theme = node.get("theme")
	var inherited := ""
	var up := node.get_parent()
	while up != null and inherited == "":
		if (up is Control or up is Window) and up.get("theme") != null:
			inherited = node_path(up) if up.is_inside_tree() else str(up.name)
		up = up.get_parent()
	var result := {
		"path": node_path(node),
		"type": node.get_class(),
		"theme_type_variation": str(node.get("theme_type_variation")),
		"theme": JsonConvert.to_json(own, 1),
		"overrides": overrides,
		"project_theme": str(ProjectSettings.get_setting("gui/theme/custom", "")),
	}
	if inherited != "":
		result["inherits_theme_from"] = inherited
	if own != null and own.resource_path == "":
		result["theme_items"] = _theme_items(own, only_type)
	return ok(result)


# ---------------------------------------------------------------- node overrides

## Resolves the target Control and the override property. Returns [node, property] or an error Dictionary.
func _override_target(args: Dictionary) -> Variant:
	if scene_root() == null:
		return no_scene_error()
	var node := find_node(str(args.node_path))
	if node == null:
		return node_not_found(str(args.node_path))
	if not (node is Control or node is Window):
		return fail("%s is a %s, not a Control" % [node.name, node.get_class()])
	var kind := str(args.kind)
	if not OVERRIDE_PREFIX.has(kind):
		return fail("kind must be one of " + ", ".join(KINDS))
	var prop: String = OVERRIDE_PREFIX[kind] + str(args.name)
	var valid: Array = []
	for p in node.get_property_list():
		var pname := str(p.name)
		if pname.begins_with(OVERRIDE_PREFIX[kind]):
			valid.append(pname.substr(str(OVERRIDE_PREFIX[kind]).length()))
	if not str(args.name) in valid:
		return fail("%s has no %s item '%s'" % [node.get_class(), kind, args.name], {"valid_names": valid})
	return [node, prop]


func _set_theme_override(args: Dictionary) -> Dictionary:
	var target: Variant = _override_target(args)
	if typeof(target) == TYPE_DICTIONARY:
		return target
	var node: Node = target[0]
	var prop: String = target[1]
	if args.get("value") == null:
		return _clear_theme_override(args)
	var r := convert_item(str(args.kind), args.value)
	if not r.ok:
		return fail(r.error)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Theme override %s on %s" % [args.name, node.name], UndoRedo.MERGE_DISABLE, scene_root())
	ur.add_do_property(node, prop, r.value)
	ur.add_undo_property(node, prop, node.get(prop))
	ur.commit_action()
	return ok({"path": node_path(node), "property": prop, "value": JsonConvert.to_json(node.get(prop), 1)})


func _clear_theme_override(args: Dictionary) -> Dictionary:
	var target: Variant = _override_target(args)
	if typeof(target) == TYPE_DICTIONARY:
		return target
	var node: Node = target[0]
	var prop: String = target[1]
	var old: Variant = node.get(prop)
	if old == null:
		return fail("%s has no %s override '%s'" % [node.name, args.kind, args.name])
	var ur := undo_redo()
	ur.create_action("GodotPilot: Clear theme override %s on %s" % [args.name, node.name], UndoRedo.MERGE_DISABLE, scene_root())
	ur.add_do_property(node, prop, null)
	ur.add_undo_property(node, prop, old)
	ur.commit_action()
	return ok({"path": node_path(node), "cleared": prop})


# ---------------------------------------------------------------- project theme

func _set_project_theme(args: Dictionary) -> Dictionary:
	var changes := {}
	var theme_path := str(ProjectSettings.get_setting("gui/theme/custom", ""))
	if args.has("theme"):
		var tp := "" if args.theme == null else str(args.theme)
		if tp != "":
			var loaded: Variant = _load_theme(tp)
			if typeof(loaded) == TYPE_STRING:
				return fail(loaded)
		changes["gui/theme/custom"] = tp
		theme_path = tp
	if args.has("default_font"):
		var fp := "" if args.default_font == null else str(args.default_font)
		if fp != "":
			var err := check_path(fp)
			if err != "":
				return fail(err)
			var f := convert_item("font", fp)
			if not f.ok:
				return fail("default_font: " + f.error)
		changes["gui/theme/custom_font"] = fp
	var theme_before := {}
	var theme_after := {}
	if args.has("font_size"):
		var size := int(args.font_size)
		if size < 1 or size > 512:
			return fail("font_size must be 1-512")
		if theme_path == "":
			return fail("font_size is stored in the project theme; pass theme or create one with create_theme first")
		var loaded2: Variant = _load_theme(theme_path)
		if typeof(loaded2) == TYPE_STRING:
			return fail(loaded2)
		var theme: Theme = loaded2
		theme_before = snapshot([theme_path])
		theme.default_font_size = size
		var serr := ResourceSaver.save(theme, theme_path)
		if serr != OK:
			return fail("Saving %s failed: %s" % [theme_path, error_string(serr)])
		theme_after = snapshot([theme_path])
	if changes.is_empty() and theme_after.is_empty():
		return fail("Pass theme, default_font and/or font_size")
	var ur := undo_redo()
	ur.create_action("GodotPilot: Project theme")
	for key: String in changes:
		ur.add_do_method(ProjectSettings, "set_setting", key, changes[key])
		ur.add_undo_method(ProjectSettings, "set_setting", key, ProjectSettings.get_setting(key, ""))
	ur.add_do_method(ProjectSettings, "save")
	ur.add_undo_method(ProjectSettings, "save")
	if not theme_after.is_empty():
		ur.add_do_method(self, "_restore_theme", theme_path, theme_after)
		ur.add_undo_method(self, "_restore_theme", theme_path, theme_before)
	ur.commit_action()
	var result := {
		"theme": str(ProjectSettings.get_setting("gui/theme/custom", "")),
		"default_font": str(ProjectSettings.get_setting("gui/theme/custom_font", "")),
		"note": "The running game picks up the project theme on its next start; the editor's 2D view may need the scene reopened.",
	}
	if args.has("font_size"):
		result["font_size"] = int(args.font_size)
	return ok(result)


# ---------------------------------------------------------------- type variations

func _create_type_variation(args: Dictionary) -> Dictionary:
	var loaded: Variant = _load_theme(str(args.theme))
	if typeof(loaded) == TYPE_STRING:
		return fail(loaded)
	var theme: Theme = loaded
	var vname := str(args.name).strip_edges()
	var base := str(args.base_type).strip_edges()
	if not vname.is_valid_identifier():
		return fail("Variation name must be an identifier, e.g. \"TitleLabel\"")
	if ClassDB.class_exists(vname):
		return fail("'%s' is a built-in class; pick a new name such as \"Title%s\"" % [vname, vname])
	if not ClassDB.class_exists(base) or not (ClassDB.is_parent_class(base, "Control") or ClassDB.is_parent_class(base, "Window")):
		if not theme.get_type_list().has(base):
			return fail("base_type must be a Control class (e.g. \"Label\") or a type in this theme")
	# Validate every node before changing anything.
	var nodes: Array[Node] = []
	for p in args.get("node_paths", []):
		if scene_root() == null:
			return no_scene_error()
		var n := find_node(str(p))
		if n == null:
			return node_not_found(str(p))
		if not (n is Control or n is Window):
			return fail("%s is not a Control" % p)
		nodes.append(n)
	var pending: Array = []
	var items: Variant = args.get("items", {})
	if typeof(items) != TYPE_DICTIONARY:
		return fail("items must be an object keyed by kind")
	for kind: String in items:
		if _data_type(kind) < 0:
			return fail("Unknown kind '%s'; use %s" % [kind, ", ".join(KINDS)])
		if typeof(items[kind]) != TYPE_DICTIONARY:
			return fail("items.%s must be an object {name: value}" % kind)
		for item: String in items[kind]:
			var r := convert_item(kind, items[kind][item])
			if not r.ok:
				return fail("%s/%s: %s" % [kind, item, r.error])
			pending.append([_data_type(kind), item, r.value])
	theme.set_type_variation(vname, base)
	for it in pending:
		theme.set_theme_item(it[0], it[1], vname, it[2])
	var serr := _save_theme(theme, str(args.theme), "Type variation " + vname)
	if serr != "":
		return fail(serr)
	if not nodes.is_empty():
		var ur := undo_redo()
		ur.create_action("GodotPilot: Use %s" % vname, UndoRedo.MERGE_DISABLE, scene_root())
		for n in nodes:
			ur.add_do_property(n, "theme_type_variation", StringName(vname))
			ur.add_undo_property(n, "theme_type_variation", n.get("theme_type_variation"))
		ur.commit_action()
	return ok({"theme": args.theme, "variation": vname, "base_type": base, "items": _theme_items(theme, vname).get(vname, {}),
		"assigned_to": nodes.map(func(n: Node) -> String: return node_path(n))})
