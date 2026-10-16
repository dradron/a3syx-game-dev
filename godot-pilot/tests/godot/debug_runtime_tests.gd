@tool
extends RefCounted
## In-editor tests for the Debugger tools (breakpoints, stack and variables, stepping) and the
## running-game extras (eval, wait_for, time scale, pause, live search, frames, watch). Run with:
##   node scripts/godot-test.mjs debug_runtime_tests.gd

const SCRIPT := "res://t4/" + "game.gd"
## Line numbers below refer to this source (1-based).
const SOURCE := "extends Node2D\n\nvar count := 0\nvar label := \"hi\"\n\n\nfunc _process(_delta: float) -> void:\n\tvar local_a := 5\n\tcount += 1\n\t_helper(local_a)\n\n\nfunc _helper(v: int) -> void:\n\tvar inner := v * 2\n\tcount += inner - inner\n\n\nfunc boom() -> int:\n\tvar arr := []\n\treturn arr[3]\n"
const LINE_COUNT := 9      # count += 1
const LINE_CALL := 10      # _helper(local_a)
const LINE_HELPER := 14    # var inner := v * 2
const LINE_HELPER_2 := 15  # count += inner - inner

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
	print("\n=== GodotPilot debugger and runtime extras tests (Godot %s) ===" % Engine.get_version_info().string)
	await _test_not_running()
	await _test_breakpoints()
	await _test_extras()
	await t("stop_project")
	await frames(10)
	await _test_after_stop()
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


func top(state: Dictionary) -> Dictionary:
	var stack: Array = state.get("stack", [])
	return stack[0] if not stack.is_empty() else {}


## Polls debug_get_state until the game is paused (a breakpoint can take a frame or two).
func wait_paused(seconds: float = 3.0) -> Dictionary:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000.0)
	var st: Dictionary = {}
	while Time.get_ticks_msec() < deadline:
		st = await t("debug_get_state")
		if st.ok and st.result.paused and not st.result.get("stack", []).is_empty():
			return st
		await frames(5)
	return st


# ---------------------------------------------------------------- tests

func _test_not_running() -> void:
	print("\n-- not running")
	var st: Dictionary = await t("debug_get_state")
	check(st.ok and st.result.running == false and st.result.paused == false, "debug_get_state when nothing runs", st)
	var cont: Dictionary = await t("debug_continue")
	check(not cont.ok and "not running" in cont.error, "debug_continue needs a running game", cont.error)
	var brk: Dictionary = await t("debug_break")
	check(not brk.ok, "debug_break needs a running game")
	var ev: Dictionary = await t("game_eval", {"expression": "1 + 1"})
	check(not ev.ok and "not running" in ev.error, "game_eval needs a running game", ev.error)
	var eval_tool: RefCounted = plugin.registry.get_tool("game_eval")
	check(eval_tool != null and eval_tool.dangerous, "game_eval is marked dangerous")
	var wait_tool: RefCounted = plugin.registry.get_tool("game_wait_for")
	check(wait_tool != null and not wait_tool.dangerous, "game_wait_for is not")


func _test_breakpoints() -> void:
	print("\n-- breakpoints and stepping")
	ok(await t("create_scene", {"path": "res://t4/game.tscn", "root_type": "Node2D", "root_name": "Game"}), "create game scene")
	await t("create_script", {"path": SCRIPT, "content": SOURCE, "attach_to": "."})
	await t("add_node", {"type": "Node2D", "name": "Child", "properties": {"position": [3, 4]}})
	await t("add_node", {"type": "Sprite2D", "name": "Enemy1"})
	await t("add_node", {"type": "Sprite2D", "name": "Enemy2"})
	await t("add_to_group", {"paths": ["Enemy1", "Enemy2"], "group": "enemies"})
	ok(await t("save_scene"), "save game scene")
	await t("clear_breakpoints")

	# Set before the run: must be picked up when the game starts.
	var sb: Dictionary = await t("set_breakpoint", {"path": SCRIPT, "line": LINE_COUNT})
	ok(sb, "set_breakpoint before running")
	check(sb.ok and sb.result.breakpoints.has({"path": SCRIPT, "line": LINE_COUNT}), "breakpoint listed in the result", sb.get("result"))
	var lb: Dictionary = await t("list_breakpoints")
	check(lb.ok and lb.result.breakpoints == [{"path": SCRIPT, "line": LINE_COUNT}], "list_breakpoints", lb.get("result"))
	var se := EditorInterface.get_script_editor()
	var shown := false
	for ed in se.get_open_script_editors():
		var ce := ed.get_base_editor() as CodeEdit
		if ce != null and ce.text.strip_edges() == SOURCE.strip_edges() and ce.is_line_breakpointed(LINE_COUNT - 1):
			shown = true
	check(shown, "the Script editor shows the breakpoint")
	var blank: Dictionary = await t("set_breakpoint", {"path": SCRIPT, "line": 2})
	check(blank.ok and blank.result.has("warning"), "breakpoint on an empty line warns", blank.get("result"))
	await t("set_breakpoint", {"path": SCRIPT, "line": 2, "enabled": false})
	lb = await t("list_breakpoints")
	check(lb.ok and lb.result.count == 1, "enabled=false removes it", lb.get("result"))
	var bad_line: Dictionary = await t("set_breakpoint", {"path": SCRIPT, "line": 999})
	check(not bad_line.ok and "outside" in bad_line.error, "line out of range rejected", bad_line.error)
	var bad_path: Dictionary = await t("set_breakpoint", {"path": "res://t4/nope.gd", "line": 1})
	check(not bad_path.ok, "missing script rejected")
	var escape: Dictionary = await t("set_breakpoint", {"path": "res://../x.gd", "line": 1})
	check(not escape.ok, "path outside the project rejected")
	var no_step: Dictionary = await t("debug_step_over")
	check(not no_step.ok, "stepping needs a paused game")

	ok(await t("open_in_editor", {"path": "res://t4/game.tscn"}), "back to the scene")
	await t("run_current_scene", {"wait_seconds": 1})
	var st := await wait_paused()
	if not ok(st, "debug_get_state while paused") or not st.result.paused:
		check(false, "the breakpoint paused the game", st)
		return
	var r: Dictionary = st.result
	check(r.reason == "Breakpoint", "reason is Breakpoint", r.reason)
	check(top(r).get("line") == LINE_COUNT and top(r).get("function") == "_process" and top(r).get("file") == SCRIPT, "stopped at the breakpoint line", top(r))
	check(r.locals.get("local_a") == 5 and r.members.get("count") == 0 and r.members.get("label") == "hi", "locals and members of the top frame", r)
	check(r.can_step == true and not r.has("globals"), "can step; globals only on request")
	var with_globals: Dictionary = await t("debug_get_state", {"include_globals": true})
	check(with_globals.ok and with_globals.result.get("globals", {}).has("GodotPilotRuntime"), "include_globals lists autoloads", with_globals.get("result"))

	var busy: Dictionary = await t("game_get_property", {"properties": ["count"]})
	check(not busy.ok and "paused in the debugger" in busy.error, "runtime requests fail fast while paused", busy.error)
	var again: Dictionary = await t("debug_break")
	check(not again.ok and "already paused" in again.error, "debug_break while paused fails")

	var so: Dictionary = await t("debug_step_over")
	check(so.ok and so.result.paused and top(so.result).get("line") == LINE_CALL and so.result.members.get("count") == 1, "debug_step_over moves one line", so.get("result"))
	var si: Dictionary = await t("debug_step_into")
	check(si.ok and top(si.result).get("function") == "_helper" and top(si.result).get("line") == LINE_HELPER and si.result.stack.size() == 2, "debug_step_into enters _helper", si.get("result"))
	check(si.ok and si.result.locals.get("v") == 5, "locals of the new frame", si.get("result"))
	var f1: Dictionary = await t("debug_get_state", {"frame": 1})
	check(f1.ok and f1.result.frame == 1 and f1.result.locals.get("local_a") == 5 and not f1.result.locals.has("v"), "variables of another frame", f1.get("result"))
	var f9: Dictionary = await t("debug_get_state", {"frame": 9})
	check(f9.ok and f9.result.has("error"), "missing frame reported", f9.get("result"))

	# Clear and continue: the game must keep running.
	var cl: Dictionary = await t("clear_breakpoints", {"path": SCRIPT})
	check(cl.ok and cl.result.count == 1 and cl.result.remaining.is_empty(), "clear_breakpoints", cl.get("result"))
	var cont: Dictionary = await t("debug_continue")
	check(cont.ok and cont.result.running and not cont.result.paused, "debug_continue resumes", cont.get("result"))
	await frames(20)
	var still: Dictionary = await t("debug_get_state")
	check(still.ok and not still.result.paused, "cleared breakpoint no longer pauses", still.get("result"))
	var counted: Dictionary = await t("game_get_property", {"properties": ["count"]})
	check(counted.ok and int(counted.result.values.count) > 1, "game runs again after continue", counted.get("result"))

	# A breakpoint added during the run applies to the current session.
	ok(await t("set_breakpoint", {"path": SCRIPT, "line": LINE_HELPER_2}), "set_breakpoint while running")
	st = await wait_paused()
	check(st.ok and st.result.paused and top(st.result).get("line") == LINE_HELPER_2, "breakpoint added at runtime pauses the game", st.get("result"))
	await t("clear_breakpoints")
	await t("debug_continue")

	# Break button.
	var brk: Dictionary = await t("debug_break")
	check(brk.ok and brk.result.paused, "debug_break pauses the game", brk.get("result"))
	ok(await t("debug_continue"), "continue after break")

	# A script error stops the game too; the request that triggered it fails instead of hanging.
	var started := Time.get_ticks_msec()
	var boom: Dictionary = await t("game_call_method", {"method": "boom"})
	check(not boom.ok and Time.get_ticks_msec() - started < 8000, "a call that hits an error fails fast", boom.error)
	st = await wait_paused()
	check(st.ok and st.result.paused and top(st.result).get("function") == "boom" and st.result.reason != "" and st.result.reason != "Breakpoint", "error break: reason and stack", st.get("result"))
	ok(await t("debug_continue"), "continue after the error")
	await frames(10)


func _test_extras() -> void:
	print("\n-- running-game extras")
	var st: Dictionary = await t("debug_get_state")
	if not (st.ok and st.result.running and not st.result.paused):
		check(false, "game running for the extras", st)
		return
	var ev: Dictionary = await t("game_eval", {"expression": "count > 0"})
	check(ev.ok and ev.result.value == true, "game_eval on the scene root", ev.get("result"))
	var ev2: Dictionary = await t("game_eval", {"expression": "position + Vector2(1, 1)", "path": "Child"})
	check(ev2.ok and ev2.result.value == [4.0, 5.0], "game_eval with a node path", ev2.get("result"))
	var ev_bad: Dictionary = await t("game_eval", {"expression": "count +* 2"})
	check(not ev_bad.ok and "Parse" in ev_bad.error, "game_eval parse error", ev_bad.error)
	var ev_fail: Dictionary = await t("game_eval", {"expression": "no_such_method()"})
	check(not ev_fail.ok, "game_eval execution error", ev_fail.error)
	var ev_node: Dictionary = await t("game_eval", {"expression": "1", "path": "Nope"})
	check(not ev_node.ok and "not found" in ev_node.error, "game_eval missing node")

	var w: Dictionary = await t("game_wait_for", {"expression": "count > %d" % (int(ev.ok) + 30)})
	check(w.ok and w.result.elapsed_seconds >= 0.0 and w.result.value == true, "game_wait_for", w.get("result"))
	var w2: Dictionary = await t("game_wait_for", {"expression": "get_child_count() >= 3 and get_node(\"Child\").position.x > 0"})
	check(w2.ok and w2.result.checks == 1, "game_wait_for with getter calls, true at once", w2.get("result"))
	var wt: Dictionary = await t("game_wait_for", {"expression": "count < 0", "timeout_seconds": 0.5})
	check(not wt.ok and "Timed out" in wt.error and "false" in wt.error, "game_wait_for timeout reports the last value", wt.error)
	var unsafe: Dictionary = await t("game_wait_for", {"expression": "get_tree().quit()"})
	check(not unsafe.ok and "quit" in unsafe.error, "game_wait_for rejects calls that change the game", unsafe.error)
	var in_string: Dictionary = await t("game_wait_for", {"expression": "label != \"quit()\""})
	check(in_string.ok, "calls inside string literals are ignored", in_string.get("error"))

	var ts: Dictionary = await t("game_set_time_scale", {"scale": 2.0})
	check(ts.ok and is_equal_approx(float(ts.result.previous), 1.0) and is_equal_approx(float(ts.result.time_scale), 2.0), "game_set_time_scale", ts.get("result"))
	var ts_bad: Dictionary = await t("game_set_time_scale", {"scale": -1})
	check(not ts_bad.ok, "negative time scale rejected")
	var ts_back: Dictionary = await t("game_set_time_scale", {"scale": 1.0})
	check(ts_back.ok and is_equal_approx(float(ts_back.result.previous), 2.0), "the game kept the new time scale", ts_back.get("result"))

	var ps: Dictionary = await t("game_pause", {"paused": true})
	check(ps.ok and ps.result.paused == true and ps.result.previous == false, "game_pause", ps.get("result"))
	var frozen: Dictionary = await t("game_watch", {"properties": ["count"], "seconds": 0.4, "samples": 3})
	var fv: Array = frozen.result.values.count if frozen.ok else []
	check(fv.size() == 3 and fv[0] == fv[2], "paused game does not process", frozen.get("result"))
	ok(await t("game_pause", {"paused": false}), "unpause")

	var watch: Dictionary = await t("game_watch", {"properties": ["count", "label"], "seconds": 0.5, "samples": 5})
	var wv: Array = watch.result.values.count if watch.ok else []
	check(watch.ok and watch.result.times.size() == 5 and wv.size() == 5 and int(wv[4]) > int(wv[0]) and watch.result.values.label[0] == "hi", "game_watch time series", watch.get("result"))
	var watch_bad: Dictionary = await t("game_watch", {"path": "Nope", "properties": ["position"]})
	check(not watch_bad.ok, "game_watch missing node")
	var watch_empty: Dictionary = await t("game_watch", {"properties": []})
	check(not watch_empty.ok, "game_watch needs properties")

	var fn: Dictionary = await t("game_find_nodes", {"name": "enemy*"})
	check(fn.ok and fn.result.count == 2 and fn.result.nodes[0].path == "Enemy1", "game_find_nodes by name", fn.get("result"))
	var ft: Dictionary = await t("game_find_nodes", {"type": "Node2D"})
	check(ft.ok and ft.result.count == 4 and ft.result.nodes[0].path == ".", "game_find_nodes by base class", ft.get("result"))
	var fg: Dictionary = await t("game_find_nodes", {"group": "enemies", "type": "Sprite2D"})
	check(fg.ok and fg.result.count == 2, "game_find_nodes by group", fg.get("result"))
	var fa: Dictionary = await t("game_find_nodes", {"name": "GodotPilot*", "path": "/root"})
	check(fa.ok and fa.result.count == 1 and fa.result.nodes[0].path == "/root/GodotPilotRuntime", "game_find_nodes from /root reaches autoloads", fa.get("result"))
	var fnone: Dictionary = await t("game_find_nodes", {"name": "zzz*"})
	check(fnone.ok and fnone.result.count == 0, "no matches is an empty list")
	var fbad: Dictionary = await t("game_find_nodes")
	check(not fbad.ok, "game_find_nodes needs a criterion")

	var cap: Dictionary = await t("game_capture_frames", {"count": 3, "interval_seconds": 0.1, "max_size": 128})
	if cap.ok:
		check(cap.images.size() == 3 and cap.result.frames.size() == 3 and cap.result.frames[2].seconds >= 0.2, "game_capture_frames returns 3 images", cap.get("result"))
	else:
		# A game started by the headless test editor may have no renderer.
		check("empty frame" in cap.error or "in time" in cap.error, "game_capture_frames reports why it got no image", cap.error)
	var cap_n: Dictionary = await t("game_capture_frames", {"count": 99, "interval_seconds": 0.05, "max_size": 64})
	check(not cap_n.ok or cap_n.result.count == 8, "frame count is capped at 8", cap_n.get("result"))


func _test_after_stop() -> void:
	print("\n-- after stop")
	var st: Dictionary = await t("debug_get_state")
	check(st.ok and not st.result.running, "not running after stop_project", st.get("result"))
	var fn: Dictionary = await t("game_find_nodes", {"name": "*"})
	check(not fn.ok and "not running" in fn.error, "extras need a running game", fn.error)
	var cap: Dictionary = await t("game_capture_frames")
	check(not cap.ok and "not running" in cap.error, "capture needs a running game", cap.error)
	await t("clear_breakpoints")
	var lb: Dictionary = await t("list_breakpoints")
	check(lb.ok and lb.result.count == 0, "no breakpoints left", lb.get("result"))
