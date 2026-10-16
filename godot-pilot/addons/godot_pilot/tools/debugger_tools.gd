@tool
extends "tool_group.gd"
## Script debugging of the running game: breakpoints, the paused call stack with its local and
## member variables, and continue / step / break. Breakpoints live in the Script editor (the red
## dots), so they show there and apply to the current and every later run. While paused, the game
## sits in its debug loop and only talks to the editor's debugger, so the state is read from the
## Debugger panel (ScriptEditorDebugger), found by class name rather than fixed node paths.
## Breakpoints and stepping are editor/runtime state and are not part of the undo history.

const STOP_TIMEOUT_MS := 3000
const VARS_TIMEOUT_MS := 2000
const MAX_VARS := 80

## Debugger buttons: editor icon (language independent) and English tooltip as a fallback.
const BUTTONS := {
	"continue": ["DebugContinue", "Continue"],
	"break": ["Pause", "Break"],
	"step_over": ["DebugNext", "Step Over"],
	"step_into": ["DebugStep", "Step Into"],
}


func get_tools() -> Array:
	var state_note := " Returns the new state like debug_get_state."
	return [
		_tool("set_breakpoint", ToolBase.KIND_WRITE,
			"Add (or remove with enabled=false) a breakpoint on a script line (1-based). It shows in the Script editor and applies to the running game and to later runs. Not undoable; use clear_breakpoints.",
			{
				"path": s_str("Script path, e.g. res://player.gd."),
				"line": s_int("Line number (1-based); GDScript only stops on lines with code."),
				"enabled": s_bool("true to add (default), false to remove."),
			},
			["path", "line"], _set_breakpoint),
		_tool("list_breakpoints", ToolBase.KIND_READ,
			"List the breakpoints set in the Script editor as {path, line} (1-based).",
			{}, [], _list_breakpoints),
		_tool("clear_breakpoints", ToolBase.KIND_WRITE,
			"Remove all breakpoints, or only those in one script. Not undoable.",
			{"path": s_str("Only clear this script's breakpoints (default: all scripts).")},
			[], _clear_breakpoints),
		_tool("debug_get_state", ToolBase.KIND_READ,
			"Debugger state of the running game: running, paused (at a breakpoint, step, break or error), the reason, the call stack [{frame, function, file, line}] and the locals and members of the top frame (or `frame`). Object values look like \"<Node2D#123>\".",
			{
				"frame": s_int("Stack frame to inspect (0 = innermost, default)."),
				"include_globals": s_bool("Also return global variables (autoloads); default false."),
			},
			[], _get_state),
		_tool("debug_continue", ToolBase.KIND_WRITE,
			"Resume the game paused in the debugger.",
			{}, [], _continue),
		_tool("debug_step_over", ToolBase.KIND_WRITE,
			"While paused, run the current line and stop at the next one in the same function." + state_note,
			{}, [], _step_over),
		_tool("debug_step_into", ToolBase.KIND_WRITE,
			"While paused, step into the function called on the current line (or to the next line)." + state_note,
			{}, [], _step_into),
		_tool("debug_break", ToolBase.KIND_WRITE,
			"Pause the running game in the debugger now (like the Break button)." + state_note,
			{}, [], _break),
	]


func group_title() -> String:
	return "Debugger"


func is_relevant(_project_classes: Dictionary) -> bool:
	return EditorInterface.is_playing_scene()


# ---------------------------------------------------------------- breakpoints

func _set_breakpoint(args: Dictionary) -> Dictionary:
	var path := str(args.get("path", ""))
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not FileAccess.file_exists(path) or not ResourceLoader.load(path) is Script:
		return fail("%s is not a script file" % path)
	var line := int(args.get("line", 0))
	var enabled := bool(args.get("enabled", true))
	var code := await _code_edit_for(path, true)
	if code == null:
		return fail("Could not open %s in the Script editor" % path)
	if line < 1 or line > code.get_line_count():
		return fail("Line %d is outside %s (1-%d)" % [line, path, code.get_line_count()])
	if code.is_line_breakpointed(line - 1) != enabled:
		# The editor forwards the toggle to running sessions and sends it on every later run.
		code.set_line_as_breakpoint(line - 1, enabled)
	var session := _session()
	if session != null and session.has_method("set_breakpoint"):
		session.call("set_breakpoint", path, line, enabled)
	var result := {"path": path, "line": line, "enabled": enabled, "breakpoints": await _breakpoints(), "game_running": session != null}
	var text := code.get_line(line - 1).strip_edges()
	if enabled and (text == "" or text.begins_with("#")):
		result["warning"] = "Line %d has no code; GDScript only stops on lines that execute." % line
	if enabled and _skip_breakpoints_on():
		result["warning"] = "\"Skip Breakpoints\" is turned on in the Debugger, so breakpoints are ignored."
	return ok(result)


func _list_breakpoints(_args: Dictionary) -> Dictionary:
	var list := await _breakpoints()
	return ok({"breakpoints": list, "count": list.size()})


func _clear_breakpoints(args: Dictionary) -> Dictionary:
	var only := str(args.get("path", ""))
	if only != "":
		var err := check_path(only)
		if err != "":
			return fail(err)
	var session := _session()
	var removed: Array = []
	var current := await _breakpoints()
	for bp: Dictionary in current:
		if only != "" and bp.path != only:
			continue
		var code := await _code_edit_for(bp.path, true)
		if code != null and bp.line - 1 < code.get_line_count():
			code.set_line_as_breakpoint(bp.line - 1, false)
		if session != null and session.has_method("set_breakpoint"):
			session.call("set_breakpoint", bp.path, bp.line, false)
		removed.append(bp)
	return ok({"removed": removed, "count": removed.size(), "remaining": await _breakpoints()})


## Every breakpoint as {path, line}: the open Script editor tabs, plus (Godot 4.4+) closed
## scripts the editor still remembers.
func _breakpoints() -> Array:
	var seen := {}
	var out: Array = []
	var se := EditorInterface.get_script_editor()
	if se == null:
		return out
	var tabs := _script_tabs(se)
	for path: String in tabs:
		var code := _base(tabs[path])
		if code == null:
			continue
		for l in code.get_breakpointed_lines():
			_add_bp(out, seen, path, int(l) + 1)
	if se.has_method("get_breakpoints"):
		for entry in se.call("get_breakpoints"):
			var s := str(entry)
			var cut := s.rfind(":")
			if cut > 0 and s.substr(cut + 1).is_valid_int():
				_add_bp(out, seen, s.left(cut), int(s.substr(cut + 1)))
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.path < b.path or (a.path == b.path and a.line < b.line))
	return out


static func _add_bp(out: Array, seen: Dictionary, path: String, line: int) -> void:
	var key := "%s:%d" % [path, line]
	if not seen.has(key):
		seen[key] = true
		out.append({"path": path, "line": line})


## Script path -> its Script editor tab, from the script list (tooltip = path, metadata = tab index).
static func _script_tabs(se: ScriptEditor) -> Dictionary:
	var out := {}
	var editors := se.get_open_script_editors()
	if editors.is_empty():
		return out
	var tabs: Node = editors[0].get_parent()
	for list: ItemList in se.find_children("*", "ItemList", true, false):
		for i in list.item_count:
			var path := list.get_item_tooltip(i)
			var idx: Variant = list.get_item_metadata(i)
			if not path.begins_with("res://") or typeof(idx) != TYPE_INT:
				continue
			if idx >= 0 and idx < tabs.get_child_count() and tabs.get_child(idx) is ScriptEditorBase:
				out[path] = tabs.get_child(idx)
	return out


static func _base(editor: Variant) -> CodeEdit:
	if editor == null or not editor is ScriptEditorBase:
		return null
	return (editor as ScriptEditorBase).get_base_editor() as CodeEdit


## The CodeEdit showing `path`, opening the script in the Script editor when `open` is true.
func _code_edit_for(path: String, open: bool) -> CodeEdit:
	var se := EditorInterface.get_script_editor()
	if se == null:
		return null
	var current: Script = se.get_current_script()
	if current != null and current.resource_path == path:
		return _base(se.get_current_editor())
	var tabs := _script_tabs(se)
	if tabs.has(path):
		return _base(tabs[path])
	if not open:
		return null
	var script := ResourceLoader.load(path) as Script
	if script == null:
		return null
	EditorInterface.edit_script(script)
	for i in 3:
		await plugin.get_tree().process_frame
	current = se.get_current_script()
	if current != null and current.resource_path == path:
		return _base(se.get_current_editor())
	return null


# ---------------------------------------------------------------- state

func _get_state(args: Dictionary) -> Dictionary:
	var frame := int(args.get("frame", -1))
	return ok(await _state(frame, bool(args.get("include_globals", false))))


func _continue(_args: Dictionary) -> Dictionary:
	var err := _require_paused(false)
	if err != "":
		return fail(err)
	_press("continue")
	var session := _session()
	var deadline := Time.get_ticks_msec() + STOP_TIMEOUT_MS
	while session != null and session.is_breaked() and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().process_frame
	return ok(await _state(-1, false))


func _step_over(_args: Dictionary) -> Dictionary:
	return await _step("step_over")


func _step_into(_args: Dictionary) -> Dictionary:
	return await _step("step_into")


func _step(action: String) -> Dictionary:
	var err := _require_paused(true)
	if err != "":
		return fail(err)
	var before := _break_count()
	if not _press(action):
		return fail("Could not find the debugger's %s button" % BUTTONS[action][1])
	await _await_stop(before)
	return ok(await _state(-1, false))


func _break(_args: Dictionary) -> Dictionary:
	if not EditorInterface.is_playing_scene() or _session() == null:
		return fail("The game is not running. Start it with run_project or run_current_scene.")
	if _session().is_breaked():
		return fail("The game is already paused in the debugger. Use debug_get_state or debug_continue.")
	var before := _break_count()
	if not _press("break"):
		return fail("Could not find the debugger's Break button")
	await _await_stop(before)
	return ok(await _state(-1, false))


func _require_paused(need_step: bool) -> String:
	var session := _session()
	if not EditorInterface.is_playing_scene() or session == null:
		return "The game is not running. Start it with run_project or run_current_scene."
	if not session.is_breaked():
		return "The game is running, not paused in the debugger. Set a breakpoint or use debug_break first."
	if need_step and not session.is_debuggable():
		return "The game stopped at an error that cannot be stepped through; use debug_continue or stop_project."
	return ""


## Waits for the next debugger stop after `before` (see debugger_plugin.break_count) and for
## the Debugger panel to show its stack and variables.
func _await_stop(before: int) -> void:
	var tree := plugin.get_tree()
	var deadline := Time.get_ticks_msec() + STOP_TIMEOUT_MS
	while _break_count() <= before and Time.get_ticks_msec() < deadline:
		if _session() == null:
			return
		await tree.process_frame
	if _break_count() > before:
		await _await_vars("")


## Waits until the stack panel shows frames and the variables differ from `previous`
## (a signature from _vars_signature), then until they stop changing.
func _await_vars(previous: String) -> void:
	var tree := plugin.get_tree()
	var deadline := Time.get_ticks_msec() + VARS_TIMEOUT_MS
	var parts := _panel_parts()
	while Time.get_ticks_msec() < deadline:
		parts = _panel_parts()
		var sig := _vars_signature(parts.get("inspector"))
		if not _frames(parts.get("stack")).is_empty() and sig != "" and sig != previous:
			break
		await tree.process_frame
	# Variables arrive one message each; wait until the list is stable.
	var last := ""
	var stable := 0
	while stable < 3 and Time.get_ticks_msec() < deadline + 500:
		await tree.process_frame
		var sig := _vars_signature(_panel_parts().get("inspector"))
		stable = stable + 1 if sig == last else 0
		last = sig


func _state(frame: int, include_globals: bool) -> Dictionary:
	var session := _session()
	if not EditorInterface.is_playing_scene() or session == null:
		return {"running": false, "paused": false}
	if not session.is_breaked():
		return {"running": true, "paused": false}
	var parts := _panel_parts()
	# Right after a stop the stack and variables are still arriving from the game.
	if _vars_signature(parts.get("inspector")) == "":
		await _await_vars("")
		parts = _panel_parts()
	var out := {"running": true, "paused": true, "can_step": session.is_debuggable(), "reason": parts.get("reason", "")}
	var stack := _frames(parts.get("stack"))
	out["stack"] = stack
	if stack.is_empty():
		out["note"] = "Paused outside script code (no GDScript was running), so there is no call stack."
		return out
	var tree: Tree = parts.stack
	var selected := 0
	var sel_item := tree.get_selected()
	if sel_item != null and typeof(sel_item.get_metadata(0)) == TYPE_DICTIONARY:
		selected = int(sel_item.get_metadata(0).get("frame", 0))
	if frame >= 0 and frame != selected:
		if frame >= stack.size():
			out["error"] = "Frame %d does not exist (stack has %d frames)" % [frame, stack.size()]
		else:
			var before := _vars_signature(parts.get("inspector"))
			var item := tree.get_root().get_child(frame)
			# Selecting a frame makes the debugger request that frame's variables.
			tree.set_selected(item, 0)
			await _await_vars(before)
			selected = frame
			parts = _panel_parts()
	out["frame"] = selected
	out.merge(_read_vars(parts.get("inspector"), include_globals))
	return out


## Stack frames from the stack Tree: each item's metadata is {frame, file, function, line}.
static func _frames(tree: Variant) -> Array:
	var out: Array = []
	if tree == null or not is_instance_valid(tree) or (tree as Tree).get_root() == null:
		return out
	var item := (tree as Tree).get_root().get_first_child()
	while item != null:
		var m: Variant = item.get_metadata(0)
		if typeof(m) == TYPE_DICTIONARY:
			out.append({"frame": int(m.get("frame", out.size())), "function": str(m.get("function", "")), "file": str(m.get("file", "")), "line": int(m.get("line", 0))})
		else:
			out.append({"frame": out.size(), "text": item.get_text(0)})
		item = item.get_next()
	return out


## Locals, members (and optionally globals) of the inspected frame. The debugger's inspector
## edits an object whose properties are named "Locals/x", "Members/y", "Globals/z".
static func _read_vars(inspector: Variant, include_globals: bool) -> Dictionary:
	var sections := {"Locals": {}, "Members": {}, "Globals": {}}
	var obj := _vars_object(inspector)
	if obj == null:
		return {"locals": {}, "members": {}}
	var count := 0
	for p in obj.get_property_list():
		var pname: String = p.name
		var cut := pname.find("/")
		if cut < 0:
			continue
		var section := pname.left(cut)
		if not sections.has(section) or (section == "Globals" and not include_globals):
			continue
		var key := pname.substr(cut + 1)
		if key == "self":
			continue
		var v: Variant = obj.get(pname)
		if int(p.get("hint", 0)) == PROPERTY_HINT_OBJECT_ID:
			v = "<%s#%s>" % [str(p.get("hint_string", "Object")), str(v)]
		else:
			v = JsonConvert.to_json(v)
		sections[section][key] = v
		count += 1
		if count >= MAX_VARS:
			break
	var out := {"locals": sections.Locals, "members": sections.Members}
	if include_globals:
		out["globals"] = sections.Globals
	return out


static func _vars_object(inspector: Variant) -> Object:
	if inspector == null or not is_instance_valid(inspector) or not inspector.has_method("get_edited_object"):
		return null
	return inspector.call("get_edited_object")


static func _vars_signature(inspector: Variant) -> String:
	var obj := _vars_object(inspector)
	if obj == null:
		return ""
	var parts: PackedStringArray = []
	for p in obj.get_property_list():
		var pname: String = p.name
		if pname.contains("/"):
			parts.append("%s=%s" % [pname, str(obj.get(pname))])
	return ";".join(parts)


# ---------------------------------------------------------------- Debugger panel UI

func _session() -> EditorDebuggerSession:
	var dbg: Variant = plugin.get("debugger_plugin")
	return dbg.active_session() if dbg != null else null


func _break_count() -> int:
	var dbg: Variant = plugin.get("debugger_plugin")
	return int(dbg.break_count) if dbg != null else 0


## The ScriptEditorDebugger panel of the running game: one per session; prefer the one that
## is paused (its Continue button is enabled).
static func _panel() -> Node:
	var base := EditorInterface.get_base_control()
	if base == null:
		return null
	var all := base.find_children("*", "ScriptEditorDebugger", true, false)
	if all.is_empty():
		return null
	for p in all:
		var b := _find_button(p, "continue")
		if b != null and not b.disabled:
			return p
	return all[0]


## {panel, stack (Tree), inspector (EditorDebuggerInspector), reason (String)}. The stack Tree and
## the variables inspector share a split container in the "Stack Trace" tab.
static func _panel_parts() -> Dictionary:
	var out := {}
	var panel := _panel()
	if panel == null:
		return out
	out["panel"] = panel
	for ins in panel.find_children("*", "EditorDebuggerInspector", true, false):
		var split: Node = ins.get_parent().get_parent() if ins.get_parent() != null else null
		if split == null:
			continue
		var stack: Tree = null
		for t: Tree in split.find_children("*", "Tree", true, false):
			var root := t.get_root()
			var first := root.get_first_child() if root != null else null
			if first != null and typeof(first.get_metadata(0)) == TYPE_DICTIONARY and first.get_metadata(0).has("frame"):
				stack = t
				break
			if stack == null and t.get_parent() != split:
				stack = t  # empty stack list (the breakpoint list is a direct child of the split)
		if stack == null:
			continue
		out["stack"] = stack
		out["inspector"] = ins
		# The status line sits above the splits, in the tab page itself (a TabContainer child).
		var page: Node = split
		while page.get_parent() != null and page.get_parent() != panel and not page.get_parent() is TabContainer:
			page = page.get_parent()
		out["reason"] = _reason(page)
		break
	return out


## The status text above the stack ("Breakpoint", an error message, ...).
static func _reason(container: Node) -> String:
	if container == null:
		return ""
	for hb in container.get_children():
		if not hb is HBoxContainer:
			continue
		for l in hb.get_children():
			var text := ""
			if l is RichTextLabel:
				text = (l as RichTextLabel).get_parsed_text().strip_edges()
			elif l is Label:
				text = (l as Label).text.strip_edges()
			if text != "":
				return text
	return ""


static func _find_button(panel: Node, action: String) -> Button:
	var spec: Array = BUTTONS[action]
	var theme := EditorInterface.get_editor_theme()
	var icon: Texture2D = theme.get_icon(spec[0], "EditorIcons") if theme != null and theme.has_icon(spec[0], "EditorIcons") else null
	for b: Button in panel.find_children("*", "Button", true, false):
		if icon != null and b.icon == icon:
			return b
	for b: Button in panel.find_children("*", "Button", true, false):
		if b.tooltip_text == spec[1] or (b.shortcut != null and b.shortcut.resource_name == spec[1]):
			return b
	return null


## Presses one of the debugger's own buttons, as the user would.
static func _press(action: String) -> bool:
	var panel := _panel()
	var b := _find_button(panel, action) if panel != null else null
	if b == null:
		return false
	b.pressed.emit()
	return true


static func _skip_breakpoints_on() -> bool:
	var panel := _panel()
	if panel == null:
		return false
	for b: Button in panel.find_children("*", "Button", true, false):
		if b.toggle_mode and b.tooltip_text == "Skip Breakpoints":
			return b.button_pressed
	return false
