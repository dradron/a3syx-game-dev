@tool
extends "tool_group.gd"
## Playtesting the running game (started with run_project / run_current_scene): simulated
## input, the live scene tree, reading and changing properties, calling methods and sampling
## performance. Talks to the GodotPilotRuntime autoload through the debugger.


func get_tools() -> Array:
	var path := s_str("Node path relative to the running scene's root (\"\" = root), or an absolute /root/... path (e.g. an autoload).")
	return [
		_tool("game_send_input", ToolBase.KIND_WRITE,
			"Play the running game: send a sequence of input events. Each event is {type, ...}: {type:\"action\", action:\"jump\", hold:0.3}, {type:\"key\", key:\"D\", hold:1.0}, {type:\"click\", x, y, button:\"left\"}, {type:\"move\", x, y}, {type:\"wait\", seconds:0.5}. Follow with capture_viewport or game_get_property to see the effect.",
			{"events": s_arr("Events, run in order.", {"type": "object"})},
			["events"], _send_input),
		_tool("game_get_scene_tree", ToolBase.KIND_READ,
			"The running game's live scene tree (nodes spawned at runtime included) with types, positions and visibility.",
			{"path": path, "max_depth": s_int("Depth limit (default 6).")},
			[], _get_tree),
		_tool("game_get_property", ToolBase.KIND_READ,
			"Read live property values from a node in the running game, e.g. position, velocity, health.",
			{"path": path.duplicate(), "properties": s_arr("Property names (indexed paths like \"position:x\" allowed).")},
			["properties"], _get_property),
		_tool("game_set_property", ToolBase.KIND_WRITE,
			"Change a property on a node in the running game (temporary: not saved to the scene).",
			{"path": path.duplicate(), "property": s_str("Property name."), "value": s_any("New value ([x, y] for vectors).")},
			["property", "value"], _set_property),
		_tool("game_call_method", ToolBase.KIND_WRITE,
			"Call a method on a node in the running game and return its result, e.g. take_damage(10).",
			{"path": path.duplicate(), "method": s_str("Method name."), "args": s_arr("Arguments.", {})},
			["method"], _call_method),
		_tool("game_get_performance", ToolBase.KIND_READ,
			"Measure the running game for a few seconds: FPS (avg/min/max), process and physics frame time, node and object counts, orphan nodes, draw calls and memory.",
			{"seconds": s_num("How long to sample (default 3, max 30).")},
			[], _get_performance),
	]


func _request(method: String, args: Dictionary, timeout_ms: int = 15000) -> Dictionary:
	var dbg = plugin.get("debugger_plugin")
	if dbg == null:
		return fail("The runtime channel is not available")
	var r: Dictionary = await dbg.request(method, args, timeout_ms)
	if not r.get("ok", false):
		return fail(str(r.get("error", "The game reported an error")))
	r.erase("ok")
	return ok(r)


func _send_input(args: Dictionary) -> Dictionary:
	var total := 0.5
	for e in args.events:
		if typeof(e) == TYPE_DICTIONARY:
			total += float(e.get("hold", 0.1)) + float(e.get("seconds", 0.0))
	return await _request("input", {"events": args.events}, int(total * 1000.0) + 10000)


func _get_tree(args: Dictionary) -> Dictionary:
	return await _request("tree", {"path": str(args.get("path", "")), "max_depth": int(args.get("max_depth", 6))})


func _get_property(args: Dictionary) -> Dictionary:
	return await _request("get", {"path": str(args.get("path", "")), "properties": args.properties})


func _set_property(args: Dictionary) -> Dictionary:
	return await _request("set", {"path": str(args.get("path", "")), "property": str(args.property), "value": args.value})


func _call_method(args: Dictionary) -> Dictionary:
	return await _request("call", {"path": str(args.get("path", "")), "method": str(args.method), "args": args.get("args", [])}, 30000)


func _get_performance(args: Dictionary) -> Dictionary:
	var seconds := clampf(float(args.get("seconds", 3.0)), 0.5, 30.0)
	return await _request("perf", {"seconds": seconds}, int(seconds * 1000.0) + 10000)


func group_title() -> String:
	return "Running-game control (input, live values)"


func is_relevant(_project_classes: Dictionary) -> bool:
	return EditorInterface.is_playing_scene()
