@tool
extends RefCounted
## Keeps requests small and informative.
##
## editor_state(): a compact snapshot of the editor (project, edited scene tree, selection,
## open script, game status, recent errors) sent with each user message, so the model starts
## with the facts instead of spending tool calls (and tokens) to discover them.
##
## compact(): once a chat grows past a budget, older turns are sent in a shortened form (tool
## results, large tool inputs and images trimmed). The cut-off only moves forward in steps,
## so the request prefix stays stable between steps and prompt caching keeps working.

const LogReader = preload("../tools/log_reader.gd")

const TREE_MAX_LINES := 40
const TREE_MAX_DEPTH := 4
## Compact when the estimated request size passes this many characters (~4 chars per token).
const COMPACT_AT_CHARS := 120000
## Turns (user messages with text) kept in full when compacting.
const KEEP_RECENT_TURNS := 2
const OLD_RESULT_CHARS := 400
const OLD_INPUT_CHARS := 300
const IMAGE_CHARS := 6000  # rough cost of an image, for the size estimate


# ---------------------------------------------------------------- editor state

static func editor_state(registry: RefCounted) -> String:
	var lines := PackedStringArray()
	var v := Engine.get_version_info()
	var main_scene := str(ProjectSettings.get_setting("application/run/main_scene", ""))
	lines.append("Project: %s (Godot %d.%d.%d, %s renderer). Main scene: %s" % [
		ProjectSettings.get_setting("application/config/name", "?"), v.major, v.minor, v.patch,
		ProjectSettings.get_setting("rendering/renderer/rendering_method", "?"),
		main_scene if main_scene != "" else "(none)"])
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		lines.append("Edited scene: none open.")
	else:
		var path := root.scene_file_path if root.scene_file_path != "" else "(never saved)"
		var count := [0]
		var tree := PackedStringArray()
		_tree_lines(root, root, 0, tree, count)
		lines.append("Edited scene: %s, %d nodes (paths relative to the root \".\"):" % [path, _count_nodes(root, root)])
		lines.append_array(tree)
	var others: Array = []
	for s in EditorInterface.get_open_scenes():
		if s != "" and (root == null or s != root.scene_file_path):
			others.append(s)
	if not others.is_empty():
		lines.append("Other open scenes: " + ", ".join(others.slice(0, 8)))
	if root != null:
		var sel: Array = []
		for n in EditorInterface.get_selection().get_selected_nodes():
			if n == root or root.is_ancestor_of(n):
				sel.append(str(root.get_path_to(n)))
		if not sel.is_empty():
			lines.append("Selected: " + ", ".join(sel.slice(0, 10)))
	var se := EditorInterface.get_script_editor()
	if se != null and se.get_current_script() != null and se.get_current_script().resource_path != "":
		lines.append("Script editor: " + se.get_current_script().resource_path)
	lines.append("Game: " + ("running" if EditorInterface.is_playing_scene() else "not running"))
	var errors := LogReader.error_lines(LogReader.tail(LogReader.editor_log_text(), 200))
	if not errors.is_empty():
		lines.append("Recent errors in Output (%d), latest: %s" % [errors.size(), str(errors[-1]).left(200)])
	# The tool groups that are not listed are named in find_tools' description (tool_registry.gd),
	# which is cached with the tools instead of being repeated in every message.
	return "<editor_state>\n%s\n</editor_state>" % "\n".join(lines)


static func _count_nodes(n: Node, root: Node) -> int:
	var c := 1
	for child in n.get_children():
		if child.owner == root:
			c += _count_nodes(child, root)
	return c


## One line per node: indentation, name, type, and script/instance when present.
static func _tree_lines(n: Node, root: Node, depth: int, out: PackedStringArray, count: Array) -> void:
	if count[0] >= TREE_MAX_LINES:
		return
	count[0] += 1
	var line := "  ".repeat(depth + 1) + "%s (%s)" % ["." if n == root else str(n.name), n.get_class()]
	var script: Script = n.get_script()
	if script != null and script.resource_path != "":
		line += " " + script.resource_path.get_file()
	if n != root and n.scene_file_path != "":
		line += " [instance of %s]" % n.scene_file_path
	var kids: Array = []
	for child in n.get_children():
		if child.owner == root:
			kids.append(child)
	if depth >= TREE_MAX_DEPTH and not kids.is_empty():
		line += " +%d children" % kids.size()
		out.append(line)
		return
	out.append(line)
	for child: Node in kids:
		if count[0] >= TREE_MAX_LINES:
			out.append("  ".repeat(depth + 2) + "... (more nodes; use get_open_scene)")
			return
		_tree_lines(child, root, depth + 1, out, count)


# ---------------------------------------------------------------- compaction

## Rough size of a canonical message in characters.
static func estimate(m: Dictionary) -> int:
	var n := 0
	for b in m.get("content", []):
		match str(b.get("type", "")):
			"text":
				n += str(b.get("text", "")).length()
			"tool_use":
				n += JSON.stringify(b.get("input", {})).length() + 40
			"tool_result":
				n += str(b.get("content", "")).length() + IMAGE_CHARS * (b.get("images", []) as Array).size()
			"image":
				n += IMAGE_CHARS
			_:
				n += 200
	n += str(m.get("editor_context", "")).length()
	return n


## Index of the first message to keep in full when compacting, or `current` when not needed.
static func next_cutoff(history: Array, current: int, budget_chars: int = COMPACT_AT_CHARS) -> int:
	var total := 0
	for i in history.size():
		total += estimate(history[i]) if i >= current else estimate(compact_message(history[i]))
	if total < budget_chars:
		return current
	var turns := 0
	for i in range(history.size() - 1, -1, -1):
		if _is_user_turn(history[i]):
			turns += 1
			if turns == KEEP_RECENT_TURNS:
				return maxi(current, i)
	return current


static func _is_user_turn(m: Dictionary) -> bool:
	if m.get("role") != "user":
		return false
	for b in m.get("content", []):
		if b.get("type") == "text":
			return true
	return false


## The editor state to attach to a new user message: the full snapshot, or "" when it is the
## same as the latest one already in the history (the model still has that one).
static func editor_context_for(history: Array, state: String) -> String:
	for i in range(history.size() - 1, -1, -1):
		if history[i].has("editor_context"):
			return "" if str(history[i].editor_context) == state else state
	return state


## The history as it is sent: messages before `cutoff` shortened, editor context attached.
## Unchanged editor states are not repeated (see editor_context_for), so when the cut-off
## passes the latest snapshot, it is carried onto the first full user turn instead.
static func messages_for_send(history: Array, cutoff: int) -> Array:
	var carried := ""
	for i in mini(cutoff, history.size()):
		if history[i].has("editor_context"):
			carried = str(history[i].editor_context)
	var out: Array = []
	for i in history.size():
		var m: Dictionary = history[i]
		var ctx := ""
		if i < cutoff:
			m = compact_message(m)
		elif m.has("editor_context"):
			ctx = str(m.editor_context)
			carried = ""
		elif carried != "" and _is_user_turn(m):
			ctx = carried
			carried = ""
		if ctx != "":
			m = m.duplicate()
			var content: Array = (m.content as Array).duplicate()
			content.push_front({"type": "text", "text": ctx})
			m["content"] = content
		out.append(m)
	return out


static func compact_message(m: Dictionary) -> Dictionary:
	var c := m.duplicate()
	c.erase("editor_context")
	var blocks: Array = []
	for b in m.get("content", []):
		var t := str(b.get("type", ""))
		if t == "tool_result":
			var nb: Dictionary = b.duplicate()
			var text := str(b.get("content", ""))
			if text.length() > OLD_RESULT_CHARS:
				nb["content"] = text.left(OLD_RESULT_CHARS) + " ... [older result trimmed to save tokens; call the tool again if needed]"
			if nb.has("images"):
				nb.erase("images")
				nb["content"] = str(nb.content) + " [image omitted]"
			blocks.append(nb)
		elif t == "tool_use":
			var nu: Dictionary = b.duplicate()
			nu["input"] = _short_input(b.get("input", {}))
			blocks.append(nu)
		elif t == "image":
			blocks.append({"type": "text", "text": "[image the user attached earlier, omitted]"})
		else:
			blocks.append(b)
	c["content"] = blocks
	return c


static func _short_input(input: Variant) -> Variant:
	if typeof(input) == TYPE_STRING:
		var s: String = input
		return s if s.length() <= OLD_INPUT_CHARS else s.left(OLD_INPUT_CHARS) + "... [trimmed]"
	if typeof(input) == TYPE_DICTIONARY:
		var d := {}
		for k in input:
			d[k] = _short_input(input[k])
		return d
	if typeof(input) == TYPE_ARRAY:
		return (input as Array).map(func(x: Variant) -> Variant: return _short_input(x))
	return input
