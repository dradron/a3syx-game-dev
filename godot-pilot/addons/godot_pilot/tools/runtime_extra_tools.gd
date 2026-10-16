@tool
extends "tool_group.gd"
## More running-game tools: evaluating expressions on live nodes, waiting for a condition,
## time scale and pause, searching the live tree, screenshots over time and watching values.
## Handled by the GodotPilotRuntime autoload (see runtime/pilot_runtime.gd). Changes only
## affect the running game and end when it stops; they are not part of the undo history.

const CAPTURE_TIMEOUT_MS := 5000

## Calls game_wait_for may make in its condition: getters and pure helpers only, so a polling
## condition cannot change the game. Anything else needs game_eval (which asks first).
const READ_ONLY_CALL_PREFIXES := ["is_", "get_", "has_", "can_"]
const READ_ONLY_CALLS := [
	"get", "has", "size", "is_empty", "length", "length_squared", "distance_to", "distance_squared_to",
	"abs", "absf", "absi", "min", "max", "minf", "maxf", "mini", "maxi", "clamp", "clampf", "clampi",
	"floor", "ceil", "round", "sqrt", "pow", "snapped", "snappedf", "lerp", "is_equal_approx",
	"is_zero_approx", "find", "contains", "begins_with", "ends_with", "to_lower", "to_upper",
	"str", "int", "float", "bool", "len", "dot", "angle", "angle_to", "normalized", "keys", "values",
	"count", "typeof", "is_instance_valid",
]


func get_tools() -> Array:
	var path := s_str("Node path relative to the running scene's root (\"\" = root), or an absolute /root/... path.")
	return [
		dangerous(_tool("game_eval", ToolBase.KIND_WRITE,
			"Evaluate a Godot Expression in the running game with the node as self, e.g. \"position.x + 10\" or \"get_node(\\\"Player\\\").health * 2\", and return the value. Expressions can call any method on the node and on objects it returns (even replace its script), so this asks first.",
			{"expression": s_str("Godot Expression (not full GDScript: no assignments or statements)."), "path": path},
			["expression"], _eval)),
		_tool("game_wait_for", ToolBase.KIND_READ,
			"Wait until an expression on a node in the running game is truthy (checked every frame), e.g. \"is_on_floor()\" or \"health <= 0\". Returns the elapsed seconds, or an error with the last value on timeout. Only property reads and getter-style calls (is_*, get_*, has_*, math helpers) are allowed.",
			{
				"expression": s_str("Godot Expression evaluated with the node as self."),
				"path": path.duplicate(),
				"timeout_seconds": s_num("Give up after this many seconds (default 10, max 120)."),
			},
			["expression"], _wait_for),
		_tool("game_set_time_scale", ToolBase.KIND_WRITE,
			"Speed up or slow down the running game (Engine.time_scale; 1 = normal, 0.25 = slow motion, 0 = frozen, max 100). Returns the previous value.",
			{"scale": s_num("New time scale, 0-100.")},
			["scale"], _set_time_scale),
		_tool("game_pause", ToolBase.KIND_WRITE,
			"Pause or unpause the running game's scene tree (get_tree().paused; nodes with process_mode Always keep running). Returns the previous value.",
			{"paused": s_bool("true to pause, false to resume.")},
			["paused"], _pause),
		_tool("game_find_nodes", ToolBase.KIND_READ,
			"Search the running game's live tree (runtime-spawned nodes included) by name pattern (wildcards * ?, case-insensitive), class or script class_name, and/or group. Returns paths usable by the other game_* tools.",
			{
				"name": s_str("Name pattern, e.g. \"enemy*\"."),
				"type": s_str("Class or class_name; subclasses match, e.g. \"CharacterBody2D\"."),
				"group": s_str("Group name."),
				"path": s_str("Search below this node (default: the running scene's root; \"/root\" includes autoloads)."),
				"limit": s_int("Maximum results (default 200)."),
			},
			[], _find_nodes),
		_tool("game_capture_frames", ToolBase.KIND_READ,
			"Take several screenshots of the running game over time (to see motion or animation). Images are returned to vision-capable models.",
			{
				"count": s_int("Number of frames, 2-8 (default 4)."),
				"interval_seconds": s_num("Time between frames (default 0.5, 0.05-5)."),
				"max_size": s_int("Longest side in pixels (default 512)."),
			},
			[], _capture_frames),
		_tool("game_watch", ToolBase.KIND_READ,
			"Sample property values of a node in the running game over time, e.g. position and velocity for 2 seconds. Returns {times, values: {property: [...]}}.",
			{
				"path": path.duplicate(),
				"properties": s_arr("Property names (indexed paths like \"position:y\" allowed)."),
				"seconds": s_num("How long to watch (default 2, max 30)."),
				"samples": s_int("Number of samples, evenly spaced (default 10, 2-60)."),
			},
			["properties"], _watch),
	]


func group_title() -> String:
	return "Running-game extras"


func is_relevant(_project_classes: Dictionary) -> bool:
	return EditorInterface.is_playing_scene()


func _request(method: String, args: Dictionary, timeout_ms: int = 15000) -> Dictionary:
	var dbg: Variant = plugin.get("debugger_plugin")
	if dbg == null:
		return fail("The runtime channel is not available")
	var r: Dictionary = await dbg.request(method, args, timeout_ms)
	if not r.get("ok", false):
		return fail(str(r.get("error", "The game reported an error")))
	r.erase("ok")
	return ok(r)


func _eval(args: Dictionary) -> Dictionary:
	var expr := str(args.get("expression", "")).strip_edges()
	if expr == "":
		return fail("expression is empty")
	return await _request("eval", {"expression": expr, "path": str(args.get("path", ""))})


func _wait_for(args: Dictionary) -> Dictionary:
	var expr := str(args.get("expression", "")).strip_edges()
	if expr == "":
		return fail("expression is empty")
	var bad := _non_read_only_call(expr)
	if bad != "":
		return fail("game_wait_for only allows reads and getter calls; '%s(...)' could change the game. Use game_eval for that." % bad)
	var timeout := clampf(float(args.get("timeout_seconds", 10.0)), 0.1, 120.0)
	return await _request("wait_for", {"expression": expr, "path": str(args.get("path", "")), "timeout": timeout}, int(timeout * 1000.0) + 10000)


## The first called name in `expr` that is not a getter or pure helper ("" if none). String
## literals are ignored; capitalised names are constructors (Vector2(...), Color(...)).
static func _non_read_only_call(expr: String) -> String:
	var strings := RegEx.create_from_string("\"(?:[^\"\\\\]|\\\\.)*\"|'(?:[^'\\\\]|\\\\.)*'")
	var code := strings.sub(expr, "\"\"", true)
	var calls := RegEx.create_from_string("([A-Za-z_][A-Za-z0-9_]*)\\s*\\(")
	for m in calls.search_all(code):
		var fname := m.get_string(1)
		if fname[0] == fname[0].to_upper() and fname[0] != "_":
			continue
		if fname in READ_ONLY_CALLS:
			continue
		var allowed := false
		for prefix: String in READ_ONLY_CALL_PREFIXES:
			if fname.begins_with(prefix):
				allowed = true
		if not allowed:
			return fname
	return ""


func _set_time_scale(args: Dictionary) -> Dictionary:
	var scale := float(args.get("scale", 1.0))
	if scale < 0.0 or scale > 100.0:
		return fail("scale must be between 0 and 100 (got %s)" % scale)
	return await _request("time_scale", {"scale": scale})


func _pause(args: Dictionary) -> Dictionary:
	return await _request("pause", {"paused": bool(args.get("paused", true))})


func _find_nodes(args: Dictionary) -> Dictionary:
	var query := {}
	for k in ["name", "type", "group"]:
		if str(args.get(k, "")) != "":
			query[k] = str(args[k])
	if query.is_empty():
		return fail("Give at least one of name, type or group")
	query["path"] = str(args.get("path", ""))
	query["limit"] = int(args.get("limit", 200))
	return await _request("find", query)


func _watch(args: Dictionary) -> Dictionary:
	var props: Variant = args.get("properties", [])
	if typeof(props) != TYPE_ARRAY or (props as Array).is_empty():
		return fail("properties must be a non-empty array of property names")
	var seconds := clampf(float(args.get("seconds", 2.0)), 0.1, 30.0)
	var samples := clampi(int(args.get("samples", 10)), 2, 60)
	return await _request("watch", {"path": str(args.get("path", "")), "properties": props, "seconds": seconds, "samples": samples}, int(seconds * 1000.0) + 10000)


func _capture_frames(args: Dictionary) -> Dictionary:
	var count := clampi(int(args.get("count", 4)), 2, 8)
	var interval := clampf(float(args.get("interval_seconds", 0.5)), 0.05, 5.0)
	var max_size := clampi(int(args.get("max_size", 512)), 64, 2048)
	if not EditorInterface.is_playing_scene():
		return fail("The game is not running. Use run_project or run_current_scene first.")
	var dbg: Variant = plugin.get("debugger_plugin")
	if dbg == null:
		return fail("The runtime channel is not available")
	var session: EditorDebuggerSession = dbg.active_session()
	if session != null and session.is_breaked():
		return fail("The game is paused in the debugger and cannot render. Use debug_continue first.")
	var images: Array = []
	var frames: Array = []
	var start := Time.get_ticks_msec()
	for i in count:
		var due := start + int(i * interval * 1000.0)
		while Time.get_ticks_msec() < due:
			await plugin.get_tree().process_frame
		var shot := await _grab(dbg, max_size)
		if not shot.ok:
			return shot
		frames.append({"index": i, "seconds": snappedf((Time.get_ticks_msec() - start) / 1000.0, 0.01), "width": shot.result.width, "height": shot.result.height})
		images.append({"data": shot.result.png, "mime_type": "image/png"})
	var result := ok({"frames": frames, "count": frames.size()})
	result["images"] = images
	return result


## One screenshot from the game: {png (base64), width, height}.
func _grab(dbg: Variant, max_size: int) -> Dictionary:
	var holder := {"data": null}
	var on_result := func(data: Dictionary) -> void: holder.data = data
	dbg.capture_received.connect(on_result)
	if not dbg.request_capture(max_size):
		dbg.capture_received.disconnect(on_result)
		return fail("No active debug session. Make sure the GodotPilotRuntime autoload is enabled and the game was started from the editor.")
	var deadline := Time.get_ticks_msec() + CAPTURE_TIMEOUT_MS
	while holder.data == null and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().process_frame
	dbg.capture_received.disconnect(on_result)
	if holder.data == null:
		return fail("The game did not answer the screenshot request in time.")
	if str(holder.data.png) == "":
		return fail("The game returned an empty frame (is it running headless or minimized?).")
	return ok(holder.data)
