extends Node
## Autoload added by GodotPilot while the plugin is enabled. It does nothing unless the game
## was started from the editor with the debugger attached; then it answers requests sent by
## the editor (see debugger_plugin.gd): screenshots, simulated input for playtesting, the
## live scene tree, reading/writing properties, calling methods and performance sampling.
## It is inert in exported games.

const CAPTURE := "godot_pilot"
const MAX_TREE_NODES := 400


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	if EngineDebugger.is_active() and not EngineDebugger.has_capture(CAPTURE):
		EngineDebugger.register_message_capture(CAPTURE, _on_message)


func _exit_tree() -> void:
	if EngineDebugger.is_active() and EngineDebugger.has_capture(CAPTURE):
		EngineDebugger.unregister_message_capture(CAPTURE)


func _on_message(message: String, data: Array) -> bool:
	var msg := message.trim_prefix(CAPTURE + ":")
	if msg == "capture":
		var max_size: int = int(data[0]) if data.size() > 0 else 1024
		_capture.call_deferred(max_size)
		return true
	if msg == "request" and data.size() >= 3:
		_handle.call_deferred(int(data[0]), str(data[1]), str(data[2]))
		return true
	return false


func _reply(id: int, result: Dictionary) -> void:
	EngineDebugger.send_message(CAPTURE + ":reply", [id, JSON.stringify(result)])


func _capture(max_size: int) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	if img == null or img.is_empty():
		EngineDebugger.send_message(CAPTURE + ":capture_result", ["", 0, 0])
		return
	var longest := maxi(img.get_width(), img.get_height())
	if longest > max_size:
		var s := float(max_size) / float(longest)
		img.resize(maxi(1, roundi(img.get_width() * s)), maxi(1, roundi(img.get_height() * s)), Image.INTERPOLATE_BILINEAR)
	var png := img.save_png_to_buffer()
	EngineDebugger.send_message(CAPTURE + ":capture_result", [Marshalls.raw_to_base64(png), img.get_width(), img.get_height()])


# ---------------------------------------------------------------- requests

func _handle(id: int, method: String, args_json: String) -> void:
	var args: Variant = JSON.parse_string(args_json)
	if typeof(args) != TYPE_DICTIONARY:
		args = {}
	var result: Dictionary
	match method:
		"input":
			result = await _input_events(args)
		"tree":
			result = _tree(args)
		"get":
			result = _get_prop(args)
		"set":
			result = _set_prop(args)
		"call":
			result = await _call(args)
		"perf":
			result = await _perf(args)
		_:
			result = {"ok": false, "error": "unknown request " + method}
	_reply(id, result)


func _node(path: String) -> Node:
	var scene := get_tree().current_scene
	if path == "" or path == ".":
		return scene
	if path.begins_with("/root"):
		return get_tree().root.get_node_or_null(NodePath(path))
	return scene.get_node_or_null(NodePath(path)) if scene != null else null


## Simulated input: keys, actions, mouse buttons and motion, each optionally held for a time.
func _input_events(args: Dictionary) -> Dictionary:
	var done := 0
	for e in args.get("events", []):
		if typeof(e) != TYPE_DICTIONARY:
			continue
		var hold := float(e.get("hold", 0.1))
		match str(e.get("type", "")):
			"key":
				var code := OS.find_keycode_from_string(str(e.get("key", "")))
				if code == KEY_NONE:
					return {"ok": false, "error": "Unknown key '%s'" % e.get("key", "")}
				_key(code, true)
				await get_tree().create_timer(hold, true, false, true).timeout
				_key(code, false)
			"action":
				var action := StringName(str(e.get("action", "")))
				if not InputMap.has_action(action):
					return {"ok": false, "error": "Unknown input action '%s'" % action}
				Input.action_press(action, float(e.get("strength", 1.0)))
				await get_tree().create_timer(hold, true, false, true).timeout
				Input.action_release(action)
			"mouse_button", "click":
				var pos := Vector2(float(e.get("x", 0)), float(e.get("y", 0)))
				var btn: MouseButton = {"left": MOUSE_BUTTON_LEFT, "right": MOUSE_BUTTON_RIGHT, "middle": MOUSE_BUTTON_MIDDLE}.get(str(e.get("button", "left")), MOUSE_BUTTON_LEFT)
				_mouse_motion(pos)
				_mouse_button(btn, pos, true)
				await get_tree().create_timer(hold, true, false, true).timeout
				_mouse_button(btn, pos, false)
			"mouse_motion", "move":
				_mouse_motion(Vector2(float(e.get("x", 0)), float(e.get("y", 0))))
			"wait":
				await get_tree().create_timer(float(e.get("seconds", hold)), true, false, true).timeout
			_:
				return {"ok": false, "error": "Unknown event type '%s'" % e.get("type", "")}
		done += 1
	return {"ok": true, "events": done}


func _key(code: Key, pressed: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.physical_keycode = code
	ev.pressed = pressed
	Input.parse_input_event(ev)


func _mouse_button(btn: MouseButton, pos: Vector2, pressed: bool) -> void:
	var ev := InputEventMouseButton.new()
	ev.button_index = btn
	ev.position = pos
	ev.global_position = pos
	ev.pressed = pressed
	Input.parse_input_event(ev)


func _mouse_motion(pos: Vector2) -> void:
	var ev := InputEventMouseMotion.new()
	ev.position = pos
	ev.global_position = pos
	Input.parse_input_event(ev)


func _tree(args: Dictionary) -> Dictionary:
	var start := _node(str(args.get("path", "")))
	if start == null:
		return {"ok": false, "error": "Node not found: " + str(args.get("path", ""))}
	var count := [0]
	return {"ok": true, "tree": _describe(start, int(args.get("max_depth", 6)), 0, count), "truncated": count[0] >= MAX_TREE_NODES}


func _describe(n: Node, max_depth: int, depth: int, count: Array) -> Dictionary:
	count[0] += 1
	var d := {"name": str(n.name), "type": n.get_class()}
	if n is Node2D:
		d["position"] = _jsonish((n as Node2D).global_position)
	elif n is Node3D:
		d["position"] = _jsonish((n as Node3D).global_position)
	elif n is Control:
		d["position"] = _jsonish((n as Control).global_position)
	if n is CanvasItem and not (n as CanvasItem).visible:
		d["visible"] = false
	if n.get_script() != null:
		d["script"] = str(n.get_script().resource_path)
	if depth < max_depth and count[0] < MAX_TREE_NODES:
		var kids: Array = []
		for c in n.get_children():
			if count[0] >= MAX_TREE_NODES:
				break
			kids.append(_describe(c, max_depth, depth + 1, count))
		if not kids.is_empty():
			d["children"] = kids
	elif n.get_child_count() > 0:
		d["children_omitted"] = n.get_child_count()
	return d


func _get_prop(args: Dictionary) -> Dictionary:
	var n := _node(str(args.get("path", "")))
	if n == null:
		return {"ok": false, "error": "Node not found: " + str(args.get("path", ""))}
	var props: Array = args.get("properties", [args.get("property", "")])
	var out := {}
	for p in props:
		out[str(p)] = _jsonish(n.get_indexed(NodePath(str(p))))
	return {"ok": true, "values": out}


func _set_prop(args: Dictionary) -> Dictionary:
	var n := _node(str(args.get("path", "")))
	if n == null:
		return {"ok": false, "error": "Node not found: " + str(args.get("path", ""))}
	var prop := str(args.get("property", ""))
	var current: Variant = n.get_indexed(NodePath(prop))
	var value: Variant = _from_json(args.get("value"), current)
	n.set_indexed(NodePath(prop), value)
	return {"ok": true, "value": _jsonish(n.get_indexed(NodePath(prop)))}


func _call(args: Dictionary) -> Dictionary:
	var n := _node(str(args.get("path", "")))
	if n == null:
		return {"ok": false, "error": "Node not found: " + str(args.get("path", ""))}
	var method := str(args.get("method", ""))
	if not n.has_method(method):
		return {"ok": false, "error": "%s has no method '%s'" % [n.name, method]}
	var r: Variant = await n.callv(method, args.get("args", []))
	return {"ok": true, "result": _jsonish(r)}


## Samples performance monitors for a few seconds (FPS, frame/physics time, objects, draws).
func _perf(args: Dictionary) -> Dictionary:
	var seconds := clampf(float(args.get("seconds", 3.0)), 0.5, 30.0)
	var fps: Array[float] = []
	var proc: Array[float] = []
	var phys: Array[float] = []
	var end := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < end:
		await get_tree().process_frame
		fps.append(Performance.get_monitor(Performance.TIME_FPS))
		proc.append(Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0)
		phys.append(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
	var stats := func(a: Array[float]) -> Dictionary:
		if a.is_empty():
			return {}
		var s := 0.0
		for v in a:
			s += v
		var sorted := a.duplicate()
		sorted.sort()
		return {"avg": snappedf(s / a.size(), 0.01), "min": snappedf(sorted[0], 0.01), "max": snappedf(sorted[-1], 0.01)}
	return {
		"ok": true,
		"seconds": seconds,
		"frames": fps.size(),
		"fps": stats.call(fps),
		"process_ms": stats.call(proc),
		"physics_ms": stats.call(phys),
		"objects": Performance.get_monitor(Performance.OBJECT_COUNT),
		"nodes": Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
		"orphan_nodes": Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT),
		"draw_calls": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		"static_memory_mb": snappedf(Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0, 0.1),
	}


# ---------------------------------------------------------------- values

static func _jsonish(v: Variant) -> Variant:
	match typeof(v):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING:
			return v
		TYPE_VECTOR2, TYPE_VECTOR2I:
			return [snappedf(v.x, 0.01), snappedf(v.y, 0.01)]
		TYPE_VECTOR3, TYPE_VECTOR3I:
			return [snappedf(v.x, 0.01), snappedf(v.y, 0.01), snappedf(v.z, 0.01)]
		TYPE_COLOR:
			return "#" + v.to_html()
		TYPE_ARRAY:
			return (v as Array).slice(0, 100).map(func(x: Variant) -> Variant: return _jsonish(x))
		TYPE_OBJECT:
			if v == null:
				return null
			if v is Node:
				return {"node": str((v as Node).get_path())}
			if v is Resource:
				return {"resource": (v as Resource).get_class(), "path": (v as Resource).resource_path}
			return {"object": (v as Object).get_class()}
	return var_to_str(v)


static func _from_json(v: Variant, like: Variant) -> Variant:
	if typeof(v) == TYPE_STRING and typeof(like) != TYPE_STRING:
		var parsed: Variant = str_to_var(v)
		if parsed != null:
			return parsed
	if typeof(v) == TYPE_ARRAY:
		match typeof(like):
			TYPE_VECTOR2:
				return Vector2(v[0], v[1])
			TYPE_VECTOR3:
				return Vector3(v[0], v[1], v[2])
			TYPE_COLOR:
				return Color(v[0], v[1], v[2], v[3] if v.size() > 3 else 1.0)
	if typeof(like) == TYPE_INT and typeof(v) == TYPE_FLOAT:
		return int(v)
	return v
