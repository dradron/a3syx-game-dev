@tool
extends RefCounted
## Reads the editor's Output panel and Debugger error list. These are not exposed through a
## public API, so the editor UI tree is searched by class name; every step degrades to "".


static func editor_log_text() -> String:
	var base := EditorInterface.get_base_control()
	if base == null:
		return ""
	var logs := base.find_children("*", "EditorLog", true, false)
	if logs.is_empty():
		return ""
	var labels := logs[0].find_children("*", "RichTextLabel", true, false)
	if labels.is_empty():
		return ""
	return (labels[0] as RichTextLabel).get_parsed_text()


static func tail(text: String, n: int) -> String:
	var lines := text.strip_edges(false, true).split("\n")
	if lines.size() <= n:
		return "\n".join(lines)
	return "... (%d earlier lines)\n" % (lines.size() - n) + "\n".join(lines.slice(lines.size() - n))


static func error_lines(text: String) -> Array:
	var out: Array = []
	var lines := text.split("\n")
	for i in lines.size():
		var l := lines[i].strip_edges()
		if l.begins_with("ERROR") or l.begins_with("SCRIPT ERROR") or l.begins_with("WARNING") \
				or l.begins_with("USER ERROR") or l.begins_with("E ") or l.begins_with("W ") \
				or l.contains("Parse Error") or l.contains("Invalid call") or l.contains("Invalid access"):
			var entry := l
			if i + 1 < lines.size() and lines[i + 1].strip_edges().begins_with("at:"):
				entry += "  " + lines[i + 1].strip_edges()
			out.append(entry)
	return out.slice(maxi(0, out.size() - 60))

## When a script error stops the game, the debugger "breaks": the message is shown above the
## Stack Trace and (on Godot 4.3) does not appear in the Errors list. Returns "" if not stopped.
static func debugger_break() -> String:
	var base := EditorInterface.get_base_control()
	if base == null:
		return ""
	for dbg in base.find_children("*", "ScriptEditorDebugger", true, false):
		for st in dbg.find_children("Stack Trace", "", true, false):
			var reason := ""
			for hb in st.get_children():
				if not hb is HBoxContainer:
					continue
				for l in hb.get_children():
					var txt := ""
					if l is RichTextLabel:
						txt = (l as RichTextLabel).get_parsed_text()
					elif l is Label:
						txt = (l as Label).text
					if txt.strip_edges() != "":
						reason = txt.strip_edges()
						break
				if reason != "":
					break
			if reason == "":
				continue
			var frames: Array = []
			for t: Tree in st.find_children("*", "Tree", true, false):
				var root := t.get_root()
				var item := root.get_first_child() if root != null else null
				if item == null or not item.get_text(0).contains("res://"):
					continue
				while item != null and frames.size() < 6:
					frames.append(item.get_text(0))
					item = item.get_next()
			# The same label also shows status text ("Debug session started."); a real
			# break always has stack frames.
			if frames.is_empty():
				continue
			return "Game stopped at an error: %s  [%s]" % [reason, "; ".join(frames)]
	return ""


## Rows of the Debugger > Errors tab (runtime errors and warnings from the game), preceded by
## the error the game is stopped at and any break errors recorded during the last run
## (`recorded`, kept by the debugger plugin because the break text vanishes when the game stops).
static func debugger_errors(limit: int, recorded: Array = []) -> Array:
	var base := EditorInterface.get_base_control()
	if base == null:
		return recorded.duplicate()
	var out: Array = []
	var stopped := debugger_break()
	if stopped != "":
		out.append(stopped)
	for e in recorded:
		if not e in out:
			out.append(e)
	for dbg in base.find_children("*", "ScriptEditorDebugger", true, false):
		for tree: Tree in dbg.find_children("*", "Tree", true, false):
			if not _is_error_tree(tree):
				continue
			var root := tree.get_root()
			if root == null:
				continue
			var item := root.get_first_child()
			while item != null and out.size() < limit:
				var line := "%s %s" % [item.get_text(0), item.get_text(1)]
				var child := item.get_first_child()
				var details: Array = []
				while child != null and details.size() < 4:
					details.append(("%s %s" % [child.get_text(0), child.get_text(1)]).strip_edges())
					child = child.get_next()
				if not details.is_empty():
					line += "  [" + "; ".join(details) + "]"
				out.append(line.strip_edges())
				item = item.get_next()
	return out


static func _is_error_tree(tree: Tree) -> bool:
	var n: Node = tree
	for i in 3:
		if n == null:
			return false
		if str(n.name).to_lower().contains("error"):
			return true
		n = n.get_parent()
	return false

## The game's own log file (user://logs/godot.log), written by desktop builds by default.
static func game_log_tail(n: int) -> String:
	var path := "user://logs/godot.log"
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	return tail(f.get_as_text(), n)
