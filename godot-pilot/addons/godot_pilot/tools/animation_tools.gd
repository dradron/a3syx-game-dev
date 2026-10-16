@tool
extends "tool_group.gd"
## Animations: listing, creating AnimationPlayer animations and keyframe tracks, and building
## SpriteFrames for AnimatedSprite2D/3D from images or a sprite sheet. Undoable.

const TRACK_TYPES := {"value": Animation.TYPE_VALUE, "method": Animation.TYPE_METHOD, "bezier": Animation.TYPE_BEZIER}
const INTERPOLATIONS := {"nearest": Animation.INTERPOLATION_NEAREST, "linear": Animation.INTERPOLATION_LINEAR, "cubic": Animation.INTERPOLATION_CUBIC}
const UPDATE_MODES := {"continuous": Animation.UPDATE_CONTINUOUS, "discrete": Animation.UPDATE_DISCRETE, "capture": Animation.UPDATE_CAPTURE}


func get_tools() -> Array:
	var player := s_str("AnimationPlayer node path.")
	return [
		_tool("list_animations", ToolBase.KIND_READ,
			"List animations of an AnimationPlayer (length, loop, tracks) or AnimatedSprite (frames, speed). Without a path, lists every animated node in the scene.",
			{"path": s_str("AnimationPlayer or AnimatedSprite2D/3D node path.")},
			[], _list_animations),
		_tool("create_animation", ToolBase.KIND_WRITE,
			"Create an empty animation in an AnimationPlayer (then add tracks with add_animation_track).",
			{
				"path": player,
				"name": s_str("Animation name, e.g. \"walk\"."),
				"length": s_num("Length in seconds (default 1)."),
				"loop": s_enum("Loop mode (default none).", ["none", "linear", "pingpong"]),
				"library": s_str("Animation library (default: the global one)."),
				"autoplay": s_bool("Play it automatically when the scene starts."),
			},
			["path", "name"], _create_animation),
		_tool("add_animation_track", ToolBase.KIND_WRITE,
			"Add a keyframed track to an animation. Value track: target \"Sprite2D:modulate\", keys [{time, value}]. Method track: target \"Player\", keys [{time, method, args}]. Paths are relative to the AnimationPlayer's root node (usually its parent).",
			{
				"path": player.duplicate(),
				"animation": s_str("Animation name (\"library/name\" for non-global libraries)."),
				"target": s_str("Node path, plus :property for value/bezier tracks, e.g. \"Sprite2D:position\" or \".:rotation\"."),
				"type": s_enum("Track type (default value).", TRACK_TYPES.keys()),
				"keys": s_arr("Keyframes: {time, value} (value/bezier) or {time, method, args} (method).", {"type": "object"}),
				"interpolation": s_enum("Interpolation (default linear).", INTERPOLATIONS.keys()),
				"update_mode": s_enum("Value update mode (default continuous; discrete suits frame indices and booleans).", UPDATE_MODES.keys()),
			},
			["path", "animation", "target", "keys"], _add_track),
		_tool("remove_animation", ToolBase.KIND_WRITE,
			"Delete an animation from an AnimationPlayer.",
			{"path": player.duplicate(), "animation": s_str("Animation name (\"library/name\" for non-global libraries).")},
			["path", "animation"], _remove_animation),
		_tool("setup_animated_sprite", ToolBase.KIND_WRITE,
			"Create or replace an animation in an AnimatedSprite2D/3D's SpriteFrames, from a list of images or from a sprite sheet grid.",
			{
				"path": s_str("AnimatedSprite2D/3D node path."),
				"animation": s_str("Animation name, e.g. \"run\"."),
				"frames": s_arr("Image paths (res://...), one per frame."),
				"sheet": s_str("Or: a sprite sheet image path."),
				"hframes": s_int("Sprite sheet columns."),
				"vframes": s_int("Sprite sheet rows (default 1)."),
				"sheet_frames": s_arr("Which sheet cells to use, in order (0 = top-left, row by row; default all).", {"type": "integer"}),
				"fps": s_num("Frames per second (default 10)."),
				"loop": s_bool("Loop (default true)."),
				"save_path": s_str("Save the SpriteFrames as this .tres (default: embedded, or its existing file)."),
				"play": s_bool("Make this the sprite's current animation and autoplay it (default false)."),
			},
			["path", "animation"], _setup_animated_sprite),
	]


func _player(path: String) -> Variant:
	if scene_root() == null:
		return no_scene_error()
	var n := find_node(path)
	if n == null:
		return node_not_found(path)
	if not n is AnimationPlayer:
		return fail("%s is a %s, not an AnimationPlayer" % [n.name, n.get_class()])
	return n


# ---------------------------------------------------------------- list

func _list_animations(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var nodes: Array[Node] = []
	if str(args.get("path", "")) != "":
		var n := find_node(args.path)
		if n == null:
			return node_not_found(args.path)
		nodes.append(n)
	else:
		for n in owned_subtree(root, root):
			if n is AnimationPlayer or n is AnimatedSprite2D or n is AnimatedSprite3D:
				nodes.append(n)
	var out: Array = []
	for n in nodes:
		if n is AnimationPlayer:
			var ap := n as AnimationPlayer
			var anims: Array = []
			for lib_name in ap.get_animation_library_list():
				var lib := ap.get_animation_library(lib_name)
				for a_name in lib.get_animation_list():
					var a := lib.get_animation(a_name)
					var tracks: Array = []
					for i in a.get_track_count():
						tracks.append({"type": _type_name(a.track_get_type(i)), "path": str(a.track_get_path(i)), "keys": a.track_get_key_count(i)})
					var full := str(a_name) if str(lib_name) == "" else "%s/%s" % [lib_name, a_name]
					anims.append({"name": full, "length": a.length, "loop": ["none", "linear", "pingpong"][a.loop_mode], "tracks": tracks})
			out.append({"path": node_path(ap), "type": "AnimationPlayer", "autoplay": ap.autoplay, "animations": anims})
		elif n is AnimatedSprite2D or n is AnimatedSprite3D:
			var sf: SpriteFrames = n.get("sprite_frames")
			var anims2: Array = []
			if sf != null:
				for a_name in sf.get_animation_names():
					anims2.append({"name": str(a_name), "frames": sf.get_frame_count(a_name), "fps": sf.get_animation_speed(a_name), "loop": sf.get_animation_loop(a_name)})
			out.append({"path": node_path(n), "type": n.get_class(), "animation": str(n.get("animation")), "sprite_frames": sf.resource_path if sf != null else null, "animations": anims2})
		elif args.has("path"):
			return fail("%s is a %s; pass an AnimationPlayer or AnimatedSprite" % [n.name, n.get_class()])
	return ok({"animated_nodes": out})


static func _type_name(t: int) -> String:
	for k: String in TRACK_TYPES:
		if TRACK_TYPES[k] == t:
			return k
	return ["value", "position_3d", "rotation_3d", "scale_3d", "blend_shape", "method", "bezier", "audio", "animation"][t] if t >= 0 and t < 9 else str(t)


# ---------------------------------------------------------------- create / tracks / remove

func _create_animation(args: Dictionary) -> Dictionary:
	var p: Variant = _player(str(args.path))
	if typeof(p) == TYPE_DICTIONARY:
		return p
	var ap: AnimationPlayer = p
	var name := str(args.name)
	if name == "" or name.contains("/") or name.contains(":") or name.contains(","):
		return fail("Invalid animation name")
	var lib_name := str(args.get("library", ""))
	var lib: AnimationLibrary = ap.get_animation_library(lib_name) if ap.has_animation_library(lib_name) else null
	var new_lib := lib == null
	if new_lib:
		lib = AnimationLibrary.new()
	if lib.has_animation(name):
		return fail("Animation '%s' already exists" % name)
	var anim := Animation.new()
	anim.length = maxf(0.001, float(args.get("length", 1.0)))
	anim.loop_mode = ["none", "linear", "pingpong"].find(str(args.get("loop", "none"))) as Animation.LoopMode
	var full := name if lib_name == "" else "%s/%s" % [lib_name, name]
	var ur := undo_redo()
	ur.create_action("GodotPilot: Create animation " + name, UndoRedo.MERGE_DISABLE, scene_root())
	if new_lib:
		ur.add_do_method(ap, "add_animation_library", lib_name, lib)
		ur.add_undo_method(ap, "remove_animation_library", lib_name)
	ur.add_do_method(lib, "add_animation", name, anim)
	ur.add_undo_method(lib, "remove_animation", name)
	if args.get("autoplay", false):
		ur.add_do_property(ap, "autoplay", full)
		ur.add_undo_property(ap, "autoplay", ap.autoplay)
	ur.add_do_reference(anim)
	ur.commit_action()
	return ok({"player": node_path(ap), "animation": full, "length": anim.length})


func _find_animation(ap: AnimationPlayer, name: String) -> Animation:
	return ap.get_animation(name) if ap.has_animation(name) else null


func _add_track(args: Dictionary) -> Dictionary:
	var p: Variant = _player(str(args.path))
	if typeof(p) == TYPE_DICTIONARY:
		return p
	var ap: AnimationPlayer = p
	var anim := _find_animation(ap, str(args.animation))
	if anim == null:
		return fail("No animation '%s' (see list_animations)" % args.animation)
	var type_name := str(args.get("type", "value"))
	var type: int = TRACK_TYPES[type_name]
	var target := str(args.target)
	var np := NodePath(target)
	var base := ap.get_node_or_null(ap.root_node)
	if base == null:
		return fail("The AnimationPlayer's root node is missing")
	var node_part := NodePath(target.get_slice(":", 0)) if target.contains(":") else np
	var target_node := base.get_node_or_null(node_part)
	if target_node == null:
		return fail("No node '%s' relative to %s (the player's root node)" % [node_part, node_path(base)])
	var prop := target.substr(target.find(":") + 1) if target.contains(":") else ""
	if type != Animation.TYPE_METHOD and prop == "":
		return fail("Value tracks need a property: \"%s:position\"" % target)
	var keys: Array = []
	var max_time := 0.0
	for k in args["keys"]:
		if typeof(k) != TYPE_DICTIONARY or not k.has("time"):
			return fail("Each key needs a time")
		var time := float(k.time)
		max_time = maxf(max_time, time)
		if type == Animation.TYPE_METHOD:
			keys.append([time, {"method": str(k.get("method", "")), "args": k.get("args", [])}])
			continue
		var current: Variant = target_node.get_indexed(NodePath(prop))
		var r := JsonConvert.from_json_like(k.get("value"), current) if current != null else {"ok": true, "value": k.get("value")}
		if not r.ok:
			return fail("Key at %ss: %s" % [time, r.error])
		var v: Variant = r.value
		if type == Animation.TYPE_BEZIER:
			v = float(v)
		keys.append([time, v])
	var opts := {
		"interpolation": INTERPOLATIONS.get(str(args.get("interpolation", "linear")), Animation.INTERPOLATION_LINEAR),
		"update": UPDATE_MODES.get(str(args.get("update_mode", "continuous")), Animation.UPDATE_CONTINUOUS),
	}
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add track " + target, UndoRedo.MERGE_DISABLE, scene_root())
	ur.add_do_method(self, "_insert_track", anim, type, np, keys, opts)
	ur.add_undo_method(self, "_remove_last_track", anim)
	if max_time > anim.length:
		ur.add_do_property(anim, "length", max_time)
		ur.add_undo_property(anim, "length", anim.length)
	ur.commit_action()
	return ok({"animation": args.animation, "track": anim.get_track_count() - 1, "target": target, "keys": keys.size(), "length": anim.length})


func _insert_track(anim: Animation, type: int, path: NodePath, keys: Array, opts: Dictionary) -> void:
	var i := anim.add_track(type)
	anim.track_set_path(i, path)
	anim.track_set_interpolation_type(i, opts.interpolation)
	if type == Animation.TYPE_VALUE:
		anim.value_track_set_update_mode(i, opts.update)
	for k: Array in keys:
		if type == Animation.TYPE_BEZIER:
			anim.bezier_track_insert_key(i, k[0], k[1])
		else:
			anim.track_insert_key(i, k[0], k[1])


func _remove_last_track(anim: Animation) -> void:
	if anim.get_track_count() > 0:
		anim.remove_track(anim.get_track_count() - 1)


func _remove_animation(args: Dictionary) -> Dictionary:
	var p: Variant = _player(str(args.path))
	if typeof(p) == TYPE_DICTIONARY:
		return p
	var ap: AnimationPlayer = p
	var full := str(args.animation)
	var anim := _find_animation(ap, full)
	if anim == null:
		return fail("No animation '%s'" % full)
	var lib_name := full.get_slice("/", 0) if full.contains("/") else ""
	var name := full.get_slice("/", 1) if full.contains("/") else full
	var lib := ap.get_animation_library(lib_name)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Remove animation " + full, UndoRedo.MERGE_DISABLE, scene_root())
	ur.add_do_method(lib, "remove_animation", name)
	ur.add_undo_method(lib, "add_animation", name, anim)
	ur.add_undo_reference(anim)
	if ap.autoplay == full:
		ur.add_do_property(ap, "autoplay", "")
		ur.add_undo_property(ap, "autoplay", full)
	ur.commit_action()
	return ok({"removed": full})


# ---------------------------------------------------------------- AnimatedSprite

func _setup_animated_sprite(args: Dictionary) -> Dictionary:
	if scene_root() == null:
		return no_scene_error()
	var n := find_node(args.path)
	if n == null:
		return node_not_found(args.path)
	if not (n is AnimatedSprite2D or n is AnimatedSprite3D):
		return fail("%s is a %s, not an AnimatedSprite2D/3D" % [n.name, n.get_class()])
	var textures: Array[Texture2D] = []
	if typeof(args.get("frames")) == TYPE_ARRAY and not (args.frames as Array).is_empty():
		for f in args.frames:
			var tex := _load_texture(str(f))
			if tex == null:
				return fail("Cannot load image %s (is it imported? try refresh_filesystem)" % f)
			textures.append(tex)
	elif str(args.get("sheet", "")) != "":
		var sheet := _load_texture(str(args.sheet))
		if sheet == null:
			return fail("Cannot load image %s" % args.sheet)
		var h := int(args.get("hframes", 0))
		var v := maxi(1, int(args.get("vframes", 1)))
		if h <= 0:
			return fail("Pass hframes (columns of the sheet)")
		var size := Vector2(sheet.get_width() / float(h), sheet.get_height() / float(v))
		var indices: Array = args.get("sheet_frames", []) if typeof(args.get("sheet_frames")) == TYPE_ARRAY else []
		if indices.is_empty():
			indices = range(h * v)
		for idx in indices:
			var i := int(idx)
			if i < 0 or i >= h * v:
				return fail("Sheet frame %d is outside the %dx%d grid" % [i, h, v])
			var at := AtlasTexture.new()
			at.atlas = sheet
			at.region = Rect2(Vector2(i % h, i / h) * size, size)
			textures.append(at)
	else:
		return fail("Pass frames (image paths) or sheet + hframes")
	var old: SpriteFrames = n.get("sprite_frames")
	var frames: SpriteFrames = old.duplicate() if old != null else SpriteFrames.new()
	var anim := StringName(str(args.animation))
	if frames.has_animation(anim):
		frames.clear(anim)
	else:
		frames.add_animation(anim)
	frames.set_animation_speed(anim, float(args.get("fps", 10.0)))
	frames.set_animation_loop(anim, bool(args.get("loop", true)))
	for t in textures:
		frames.add_frame(anim, t)
	if old == null and frames.has_animation("default") and anim != &"default" and frames.get_frame_count("default") == 0:
		frames.remove_animation("default")
	var save_path := str(args.get("save_path", ""))
	if save_path == "" and old != null and old.resource_path.begins_with("res://") and not old.resource_path.contains("::"):
		save_path = old.resource_path
	var before := {}
	var after := {}
	if save_path != "":
		var err := check_path(save_path, true)
		if err != "":
			return fail(err)
		before = snapshot([save_path])
		var serr := ResourceSaver.save(frames, save_path)
		if serr != OK:
			return fail("Saving %s failed: %s" % [save_path, error_string(serr)])
		frames.take_over_path(save_path)
		refresh_file(save_path)
		after = snapshot([save_path])
	var ur := undo_redo()
	ur.create_action("GodotPilot: Sprite animation " + str(anim), UndoRedo.MERGE_DISABLE, scene_root())
	if save_path != "":
		ur.add_do_method(self, "_restore_files", after)
		ur.add_undo_method(self, "_restore_files", before)
	ur.add_do_property(n, "sprite_frames", frames)
	ur.add_undo_property(n, "sprite_frames", old)
	if args.get("play", false):
		ur.add_do_property(n, "animation", anim)
		ur.add_undo_property(n, "animation", n.get("animation"))
		ur.add_do_property(n, "autoplay", str(anim))
		ur.add_undo_property(n, "autoplay", n.get("autoplay"))
	ur.commit_action()
	return ok({"path": node_path(n), "animation": str(anim), "frames": textures.size(), "sprite_frames": save_path if save_path != "" else "(embedded in the scene)"})


static func _load_texture(path: String) -> Texture2D:
	if check_path(path) != "" or not ResourceLoader.exists(path):
		return null
	return load(path) as Texture2D


func group_title() -> String:
	return "Animation"


func relevant_classes() -> Array:
	return ["AnimationPlayer", "AnimatedSprite2D", "AnimatedSprite3D"]
