@tool
extends "tool_group.gd"
## Audio: adding AudioStreamPlayer / 2D / 3D nodes, assigning streams, and inspecting audio
## files (format, length, loop and import settings). Looping is an import setting of the audio
## file, so turning it on rewrites the file's .import and reimports it (undoable).

const PLAYER_TYPES := {"none": "AudioStreamPlayer", "2d": "AudioStreamPlayer2D", "3d": "AudioStreamPlayer3D"}
const WAV_FORMATS := ["8_bits", "16_bits", "ima_adpcm", "qoa"]
const WAV_LOOP_MODES := ["disabled", "forward", "pingpong", "backward"]


func get_tools() -> Array:
	var stream := s_str("Audio file path (res://...wav/.ogg/.mp3) or an AudioStream resource.")
	var loop := s_bool("Loop the sound. Changes the audio file's import settings (affects every user of the file) and reimports it.")
	return [
		_tool("add_audio_player", ToolBase.KIND_WRITE,
			"Add an AudioStreamPlayer (dimension none), AudioStreamPlayer2D or AudioStreamPlayer3D with a stream, bus, volume and autoplay.",
			{
				"parent": s_str("Parent node path (default: scene root)."),
				"dimension": s_enum("none (UI/music, default), 2d or 3d (positional).", PLAYER_TYPES.keys()),
				"stream": stream,
				"name": s_str("Node name (default from the stream file, e.g. JumpSound)."),
				"bus": s_str("Audio bus (default Master)."),
				"volume_db": s_num("Volume in dB (default 0)."),
				"pitch_scale": s_num("Pitch scale (default 1)."),
				"autoplay": s_bool("Play when the scene starts (default false)."),
				"loop": loop,
				"max_distance": s_num("2D/3D: distance at which the sound is no longer heard (pixels in 2D, meters in 3D)."),
				"position": s_arr("2D/3D position [x, y] or [x, y, z].", {"type": "number"}),
			},
			[], _add_player),
		_tool("set_audio_stream", ToolBase.KIND_WRITE,
			"Change an audio player's stream, volume, pitch, bus, autoplay or looping.",
			{
				"path": s_str("AudioStreamPlayer / 2D / 3D node path."),
				"stream": stream.duplicate(),
				"volume_db": s_num("Volume in dB."),
				"pitch_scale": s_num("Pitch scale."),
				"bus": s_str("Audio bus name."),
				"autoplay": s_bool("Play when the scene starts."),
				"loop": loop.duplicate(),
			},
			["path"], _set_stream),
		_tool("get_audio_info", ToolBase.KIND_READ,
			"Describe an audio file: stream type, length in seconds, sample format and mix rate, loop settings and import parameters.",
			{"path": s_str("Audio file path, e.g. res://sfx/jump.wav.")},
			["path"], _audio_info),
	]


# ---------------------------------------------------------------- helpers

func _load_stream(path: String) -> Variant:
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not ResourceLoader.exists(path):
		if FileAccess.file_exists(path) and needs_import(path):
			return fail("%s is not imported yet; call refresh_filesystem and retry" % path)
		return fail("Audio file not found: " + path)
	var s := load(path) as AudioStream
	if s == null:
		return fail("%s is not an AudioStream" % path)
	return s


func _check_bus(bus: String) -> String:
	if AudioServer.get_bus_index(bus) >= 0:
		return ""
	var names: Array = []
	for i in AudioServer.bus_count:
		names.append(AudioServer.get_bus_name(i))
	return "No audio bus '%s' (buses: %s; add one with set_audio_bus)" % [bus, ", ".join(names)]


## Builds the new .import content that turns looping on or off. Returns
## { "import": path, "before": PackedByteArray, "after": PackedByteArray } (empty when nothing
## changes) or an error String.
func _loop_import(stream_path: String, loop: bool) -> Variant:
	var import_path := stream_path + ".import"
	if not FileAccess.file_exists(import_path):
		return "%s is not an imported audio file, so looping cannot be set through its import settings" % stream_path
	var cf := ConfigFile.new()
	if cf.load(import_path) != OK:
		return "Cannot read " + import_path
	var importer := str(cf.get_value("remap", "importer", ""))
	var key := ""
	var value: Variant
	if importer == "wav":
		key = "edit/loop_mode"
		value = 2 if loop else 1  # Forward / Disabled
	elif importer in ["oggvorbisstr", "mp3"]:
		key = "loop"
		value = loop
	else:
		return "Looping is not supported for the '%s' importer" % importer
	if cf.has_section_key("params", key) and cf.get_value("params", key) == value:
		return {}
	cf.set_value("params", key, value)
	return {"import": import_path, "before": FileAccess.get_file_as_bytes(import_path), "after": cf.encode_to_text().to_utf8_buffer()}


## Undo/redo target: writes the .import file and reimports the audio file.
func _apply_import(stream_path: String, import_path: String, bytes: PackedByteArray) -> void:
	var f := FileAccess.open(import_path, FileAccess.WRITE)
	if f == null:
		return
	f.store_buffer(bytes)
	f.close()
	var efs := EditorInterface.get_resource_filesystem()
	if efs != null:
		efs.reimport_files(PackedStringArray([stream_path]))


func _add_loop_steps(ur: EditorUndoRedoManager, stream_path: String, change: Dictionary) -> void:
	if change.is_empty():
		return
	ur.add_do_method(self, "_apply_import", stream_path, change.import, change.after)
	ur.add_undo_method(self, "_apply_import", stream_path, change.import, change.before)


# ---------------------------------------------------------------- add / set

func _add_player(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var parent := find_node(str(args.get("parent", ".")))
	if parent == null:
		return node_not_found(str(args.get("parent", ".")))
	var dim := str(args.get("dimension", "none"))
	if not PLAYER_TYPES.has(dim):
		return fail("dimension must be none, 2d or 3d")
	var player: Node = ClassDB.instantiate(PLAYER_TYPES[dim])
	var stream_path := str(args.get("stream", ""))
	var loop_change: Variant = {}
	if stream_path != "":
		var s: Variant = _load_stream(stream_path)
		if typeof(s) == TYPE_DICTIONARY:
			player.free()
			return s
		player.set("stream", s)
		if args.has("loop"):
			loop_change = _loop_import(stream_path, bool(args.loop))
			if typeof(loop_change) == TYPE_STRING:
				player.free()
				return fail(loop_change)
	elif args.has("loop"):
		player.free()
		return fail("loop needs a stream")
	player.name = str(args.get("name", stream_path.get_file().get_basename().to_pascal_case() + "Sound" if stream_path != "" else PLAYER_TYPES[dim]))
	var bus := str(args.get("bus", "Master"))
	var bus_err := _check_bus(bus)
	if bus_err != "":
		player.free()
		return fail(bus_err)
	player.set("bus", StringName(bus))
	player.set("volume_db", float(args.get("volume_db", 0.0)))
	player.set("pitch_scale", maxf(0.01, float(args.get("pitch_scale", 1.0))))
	player.set("autoplay", bool(args.get("autoplay", false)))
	if dim != "none":
		if args.has("max_distance"):
			player.set("max_distance", maxf(0.0, float(args.max_distance)))
		if args.has("position"):
			var r := JsonConvert.from_json(args.position, {"type": TYPE_VECTOR3 if dim == "3d" else TYPE_VECTOR2})
			if not r.ok:
				player.free()
				return fail("position: " + r.error)
			player.set("position", r.value)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Add " + str(player.name), UndoRedo.MERGE_DISABLE, root)
	_add_loop_steps(ur, stream_path, loop_change)
	ur.add_do_method(parent, "add_child", player, true)
	ur.add_do_method(player, "set_owner", root)
	ur.add_do_reference(player)
	ur.add_undo_method(parent, "remove_child", player)
	ur.commit_action()
	var out := {"path": node_path(player), "type": PLAYER_TYPES[dim], "stream": stream_path, "bus": bus}
	if args.has("loop"):
		out["loop"] = bool(args.loop)
	return ok(out)


func _set_stream(args: Dictionary) -> Dictionary:
	if scene_root() == null:
		return no_scene_error()
	var player := find_node(str(args.path))
	if player == null:
		return node_not_found(str(args.path))
	if not (player is AudioStreamPlayer or player is AudioStreamPlayer2D or player is AudioStreamPlayer3D):
		return fail("%s is a %s, not an AudioStreamPlayer" % [player.name, player.get_class()])
	var props := {}
	var stream_path := str(args.get("stream", ""))
	if args.has("stream"):
		if stream_path == "":
			props["stream"] = null
		else:
			var s: Variant = _load_stream(stream_path)
			if typeof(s) == TYPE_DICTIONARY:
				return s
			props["stream"] = s
	if args.has("volume_db"):
		props["volume_db"] = float(args.volume_db)
	if args.has("pitch_scale"):
		props["pitch_scale"] = maxf(0.01, float(args.pitch_scale))
	if args.has("autoplay"):
		props["autoplay"] = bool(args.autoplay)
	if args.has("bus"):
		var bus_err := _check_bus(str(args.bus))
		if bus_err != "":
			return fail(bus_err)
		props["bus"] = StringName(str(args.bus))
	var loop_change: Variant = {}
	if args.has("loop"):
		var current: AudioStream = props.get("stream", player.get("stream"))
		var loop_path := stream_path if stream_path != "" else (current.resource_path if current != null else "")
		if loop_path == "":
			return fail("loop needs a stream loaded from a file")
		loop_change = _loop_import(loop_path, bool(args.loop))
		if typeof(loop_change) == TYPE_STRING:
			return fail(loop_change)
		stream_path = loop_path
	if props.is_empty() and (loop_change as Dictionary).is_empty():
		return fail("Nothing to change: pass stream, volume_db, pitch_scale, bus, autoplay or loop")
	var ur := undo_redo()
	ur.create_action("GodotPilot: Audio settings " + str(player.name), UndoRedo.MERGE_DISABLE, scene_root())
	_add_loop_steps(ur, stream_path, loop_change)
	for k: String in props:
		ur.add_do_property(player, k, props[k])
		ur.add_undo_property(player, k, player.get(k))
	ur.commit_action()
	var changed: Array = props.keys()
	if args.has("loop"):
		changed.append("loop")
	return ok({"path": node_path(player), "changed": changed})


# ---------------------------------------------------------------- info

func _audio_info(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var s: Variant = _load_stream(path)
	if typeof(s) == TYPE_DICTIONARY:
		return s
	var stream: AudioStream = s
	var out := {"path": path, "type": stream.get_class(), "length_seconds": snappedf(stream.get_length(), 0.001)}
	if FileAccess.file_exists(path):
		var f := FileAccess.open(path, FileAccess.READ)
		if f != null:
			out["file_bytes"] = f.get_length()
	if stream is AudioStreamWAV:
		var w := stream as AudioStreamWAV
		out["format"] = WAV_FORMATS[w.format] if w.format < WAV_FORMATS.size() else str(w.format)
		out["mix_rate"] = w.mix_rate
		out["stereo"] = w.stereo
		out["loop_mode"] = WAV_LOOP_MODES[w.loop_mode] if w.loop_mode < WAV_LOOP_MODES.size() else str(w.loop_mode)
		out["loop_begin_frame"] = w.loop_begin
		out["loop_end_frame"] = w.loop_end
		out["loops"] = w.loop_mode != AudioStreamWAV.LOOP_DISABLED
	elif "loop" in stream:
		out["loops"] = bool(stream.get("loop"))
		for k in ["loop_offset", "bpm", "beat_count", "bar_beats"]:
			if k in stream:
				out[k] = stream.get(k)
		var seq: Variant = stream.get("packet_sequence") if "packet_sequence" in stream else null
		if seq is Object and "sampling_rate" in seq:
			out["mix_rate"] = seq.get("sampling_rate")
	var import_path := path + ".import"
	if FileAccess.file_exists(import_path):
		var cf := ConfigFile.new()
		if cf.load(import_path) == OK:
			out["importer"] = str(cf.get_value("remap", "importer", ""))
			var params := {}
			if cf.has_section("params"):
				for key in cf.get_section_keys("params"):
					params[key] = JsonConvert.to_json(cf.get_value("params", key))
			out["import_params"] = params
	return ok(out)


func group_title() -> String:
	return "Audio"


func relevant_classes() -> Array:
	return ["AudioStreamPlayer", "AudioStreamPlayer2D", "AudioStreamPlayer3D"]
