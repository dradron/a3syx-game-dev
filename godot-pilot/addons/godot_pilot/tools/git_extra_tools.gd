@tool
extends "tool_group.gd"
## More git for the project's repository: branches, checkout, stash, restoring files, showing
## commits, blame and pull. Builds on git_tools.gd (same git runner and repository check).
## After anything that changes files on disk (checkout, stash, restore, pull) the editor is
## told: the FileSystem dock is rescanned and open scenes and scripts that changed are reloaded.
## Pulling uses the same opt-in as pushing ("Allow git push" in GodotPilot settings).

const GitTools = preload("git_tools.gd")
const Settings = preload("../settings.gd")

const MAX_SHOW_BYTES := 40 * 1024
const MAX_BLAME_LINES := 400
const MAX_LIST := 200

var _git: RefCounted = null


func get_tools() -> Array:
	return [
		_tool("git_branch", ToolBase.KIND_WRITE,
			"List, create or delete git branches. create makes the branch without switching to it (use git_checkout). delete refuses the current branch and branches with unmerged commits unless force=true. Not part of editor undo.",
			{
				"action": s_enum("What to do (default list).", ["list", "create", "delete"]),
				"name": s_str("Branch name (create/delete)."),
				"from": s_str("Start point for create: branch, tag or commit (default HEAD)."),
				"force": s_bool("delete: also delete a branch whose commits are not merged (default false)."),
			},
			[], _git_branch),
		_tool("git_checkout", ToolBase.KIND_WRITE,
			"Switch to a branch or commit. Refuses when tracked files have uncommitted changes unless allow_dirty=true. Changed files are reloaded in the editor. Not part of editor undo (check out the previous branch to go back).",
			{
				"target": s_str("Branch name or commit hash."),
				"create": s_bool("Create a new branch named target from the current commit and switch to it (default false)."),
				"allow_dirty": s_bool("Switch even with uncommitted changes; git keeps them if they don't conflict (default false). Only pass this when the user agreed."),
			},
			["target"], _git_checkout),
		_tool("git_stash", ToolBase.KIND_WRITE,
			"Stash work in progress: push saves uncommitted changes and cleans the working tree, pop re-applies a stash, list shows stashes, drop deletes one. Files are reloaded in the editor.",
			{
				"action": s_enum("What to do (default list).", ["push", "pop", "list", "drop"]),
				"message": s_str("push: description of the stash."),
				"index": s_int("pop/drop: stash index from list (default 0 = newest)."),
				"include_untracked": s_bool("push: also stash new untracked files (default false)."),
			},
			[], _git_stash),
		_tool("git_restore_file", ToolBase.KIND_WRITE,
			"Discard working changes of files by restoring them from a commit (default HEAD). Destructive, but undoable with editor undo: the current contents are kept in the undo history.",
			{
				"paths": s_arr("res:// file paths to restore."),
				"source": s_str("Commit, branch or tag to restore from (default HEAD)."),
			},
			["paths"], _git_restore_file),
		_tool("git_show", ToolBase.KIND_READ,
			"Show a commit: hash, author, date, message, changed files and the diff (truncated if large). Pass path to limit the diff to one file or folder.",
			{
				"commit": s_str("Commit, branch or tag (default HEAD)."),
				"path": s_str("Optional res:// path to limit the diff."),
			},
			[], _git_show),
		_tool("git_blame", ToolBase.KIND_READ,
			"Show who last changed each line of a file: commit, author, date and the line. Limit with start_line/end_line (1-based, max 400 lines).",
			{
				"path": s_str("res:// file path."),
				"start_line": s_int("First line (default 1)."),
				"end_line": s_int("Last line (default start_line + 99)."),
			},
			["path"], _git_blame),
		_tool("git_pull", ToolBase.KIND_WRITE,
			"Pull (fetch and merge) from a remote into the current branch; changed files are reloaded in the editor. Only works if the user enabled \"Allow git push\" in GodotPilot settings (the same opt-in as git_push); otherwise tell the user how to enable it. Never rebases or forces.",
			{
				"remote": s_str("Remote name (default: the branch's upstream, or \"origin\")."),
				"branch": s_str("Remote branch to pull (default: the upstream branch, or the current branch's name)."),
			},
			[], _git_pull),
	]


# ---------------------------------------------------------------- helpers

static func run_git(args: Array) -> Dictionary:
	return GitTools.run_git(args)


## Instance of git_tools.gd, for its non-blocking runner (run_git_async).
func _git_group() -> RefCounted:
	if _git == null:
		_git = GitTools.new(plugin)
	return _git


## Rejects values git could read as options (e.g. "--upload-pack=...").
static func _bad_ref(value: String) -> bool:
	return value.begins_with("-") or value.contains(" ") or value.contains("\n")


## Files with uncommitted changes to tracked files (untracked files don't count).
static func _dirty_files() -> Array:
	var r := run_git(["status", "--porcelain=v1", "--untracked-files=no"])
	return Array(r.output.split("\n", false)) if r.ok else []


## The project folder relative to the repository root, e.g. "game/" or "".
static func _project_prefix() -> String:
	var r := run_git(["rev-parse", "--show-prefix"])
	return r.output.strip_edges() if r.ok else ""


## Maps repository-relative paths to res:// paths, dropping files outside the project.
static func _to_res(repo_paths: Array) -> Array:
	var prefix := _project_prefix()
	var out: Array = []
	for p in repo_paths:
		var s := str(p).strip_edges()
		if s == "" or not s.begins_with(prefix):
			continue
		out.append("res://" + s.substr(prefix.length()))
	return out


## res:// paths of files that differ between two commits (or a commit and the working tree).
static func _changed_between(a: String, b: String = "") -> Array:
	var args: Array = ["diff", "--name-only", a]
	if b != "":
		args.append(b)
	var r := run_git(args)
	return _to_res(Array(r.output.split("\n", false))) if r.ok else []


## Text of the given script/scene files, read before git changes them, so open Script editor
## tabs can be matched to the old text afterwards.
static func _read_texts(paths: Array) -> Dictionary:
	var out := {}
	for p: String in paths:
		if p.get_extension() in ["gd", "gdshader", "tscn", "tres", "cfg", "json", "txt", "md"] and FileAccess.file_exists(p):
			out[p] = read_text(p)
	return out


## Tells the editor files changed on disk: reloads open scenes and scripts, then rescans.
static func _reload_changed(paths: Array, old_texts: Dictionary) -> Array:
	var reloaded: Array = []
	var open_scenes := EditorInterface.get_open_scenes()
	for p: String in paths:
		if p.begins_with(PLUGIN_DIR) or p.begins_with("res://.godot/"):
			continue
		if not FileAccess.file_exists(p):
			continue
		var was_open := p in open_scenes
		var cached := ResourceLoader.has_cached(p)
		if old_texts.has(p):
			sync_after_write(p, read_text(p), str(old_texts[p]))
		else:
			refresh_file(p)
			if cached and not needs_import(p):
				ResourceLoader.load(p, "", ResourceLoader.CACHE_MODE_REPLACE)
		if was_open or cached:
			reloaded.append(p)
	request_scan()
	return reloaded


func _repo_or_fail() -> String:
	return GitTools._repo_check()


static func _head() -> String:
	var r := run_git(["rev-parse", "HEAD"])
	return r.output if r.ok else ""


static func _current_branch() -> String:
	var r := run_git(["rev-parse", "--abbrev-ref", "HEAD"])
	return r.output if r.ok else ""


# ---------------------------------------------------------------- branches

func _git_branch(args: Dictionary) -> Dictionary:
	var why := _repo_or_fail()
	if why != "":
		return fail(why)
	var action := str(args.get("action", "list"))
	var name := str(args.get("name", "")).strip_edges()
	match action:
		"list":
			var r := run_git(["branch", "--list", "--format=%(HEAD)|%(refname:short)|%(objectname:short)|%(upstream:short)|%(contents:subject)"])
			if not r.ok:
				return fail("git branch failed: " + r.output)
			var branches: Array = []
			for line in r.output.split("\n", false):
				var parts: PackedStringArray = str(line).split("|", true, 4)
				if parts.size() < 5:
					continue
				var b := {"name": parts[1], "commit": parts[2], "subject": parts[4]}
				if parts[3] != "":
					b["upstream"] = parts[3]
				if parts[0] == "*":
					b["current"] = true
				branches.append(b)
			return ok({"current": _current_branch(), "branches": branches.slice(0, MAX_LIST)})
		"create":
			if name == "" or _bad_ref(name):
				return fail("Pass a valid branch name.")
			if not run_git(["check-ref-format", "--branch", name]).ok:
				return fail("'%s' is not a valid branch name." % name)
			if run_git(["rev-parse", "--verify", "--quiet", "refs/heads/" + name]).ok:
				return fail("A branch named '%s' already exists." % name)
			var from := str(args.get("from", "")).strip_edges()
			if _bad_ref(from):
				return fail("Invalid start point '%s'." % from)
			var cmd: Array = ["branch", name]
			if from != "":
				cmd.append(from)
			var c := run_git(cmd)
			if not c.ok:
				return fail("git branch failed: " + c.output)
			var at := run_git(["rev-parse", "--short", name])
			return ok({"created": name, "at": at.output, "note": "Created but not checked out. Use git_checkout to switch to it."})
		"delete":
			if name == "" or _bad_ref(name):
				return fail("Pass the name of the branch to delete.")
			if not run_git(["rev-parse", "--verify", "--quiet", "refs/heads/" + name]).ok:
				return fail("No branch named '%s'." % name)
			if name == _current_branch():
				return fail("'%s' is the current branch. Check out another branch first." % name)
			var tip: String = run_git(["rev-parse", name]).output
			var merged := run_git(["branch", "--merged", "HEAD", "--format=%(refname:short)"])
			var is_merged := name in Array(merged.output.split("\n", false))
			var force: bool = args.get("force", false)
			if not is_merged and not force:
				return fail("Branch '%s' has commits that are not merged into the current branch. Deleting it would lose them; pass force=true only if the user confirmed." % name)
			var d := run_git(["branch", "-D" if force else "-d", name])
			if not d.ok:
				return fail("git branch -d failed: " + d.output)
			return ok({"deleted": name, "was_at": tip, "note": "To recreate it: git_branch create name=%s from=%s" % [name, tip]})
	return fail("Unknown action '%s' (use list, create or delete)." % action)


# ---------------------------------------------------------------- checkout

func _git_checkout(args: Dictionary) -> Dictionary:
	var why := _repo_or_fail()
	if why != "":
		return fail(why)
	var target := str(args.target).strip_edges()
	if target == "" or _bad_ref(target):
		return fail("Pass a branch name or commit hash.")
	var create: bool = args.get("create", false)
	var dirty := _dirty_files()
	if not dirty.is_empty() and not args.get("allow_dirty", false):
		return fail("There are uncommitted changes. Commit them (git_commit), stash them (git_stash push) or ask the user before passing allow_dirty=true.", {"changed": dirty.slice(0, 30)})
	if create:
		if not run_git(["check-ref-format", "--branch", target]).ok:
			return fail("'%s' is not a valid branch name." % target)
		if run_git(["rev-parse", "--verify", "--quiet", "refs/heads/" + target]).ok:
			return fail("A branch named '%s' already exists. Check it out without create." % target)
	elif not run_git(["rev-parse", "--verify", "--quiet", target + "^{commit}"]).ok:
		return fail("No branch or commit named '%s'. Use git_branch list to see branches." % target)
	var old_head := _head()
	var changed: Array = [] if create else _changed_between(old_head, target)
	var old_texts := _read_texts(changed)
	var cmd: Array = ["checkout", "-b", target] if create else ["checkout", target]
	var r := run_git(cmd)
	if not r.ok:
		return fail("git checkout failed: " + r.output.left(1500))
	var reloaded := _reload_changed(changed, old_texts)
	var branch := _current_branch()
	var result := {
		"branch": branch if branch != "HEAD" else "(detached HEAD)",
		"commit": run_git(["log", "-1", "--format=%h %s"]).output,
		"changed_files": changed.slice(0, MAX_LIST),
		"reloaded": reloaded,
		"previous_commit": old_head,
	}
	if branch == "HEAD":
		result["note"] = "Detached HEAD: new commits won't belong to a branch. Create one with git_checkout create=true to keep work."
	return ok(result)


# ---------------------------------------------------------------- stash

func _git_stash(args: Dictionary) -> Dictionary:
	var why := _repo_or_fail()
	if why != "":
		return fail(why)
	var action := str(args.get("action", "list"))
	var index := int(args.get("index", 0))
	if index < 0:
		return fail("index must be 0 or more.")
	var ref := "stash@{%d}" % index
	match action:
		"list":
			var r := run_git(["stash", "list", "--format=%gd|%h|%cr|%gs"])
			var stashes: Array = []
			for line in r.output.split("\n", false):
				var parts: PackedStringArray = str(line).split("|", true, 3)
				if parts.size() == 4:
					stashes.append({"ref": parts[0], "commit": parts[1], "when": parts[2], "message": parts[3]})
			return ok({"stashes": stashes})
		"push":
			var include_untracked: bool = args.get("include_untracked", false)
			var changed := _changed_between("HEAD")
			if include_untracked:
				var u := run_git(["ls-files", "--others", "--exclude-standard"])
				changed.append_array(_to_res(Array(u.output.split("\n", false))))
			if changed.is_empty():
				return ok({"stashed": false, "note": "Nothing to stash: no uncommitted changes."})
			var old_texts := _read_texts(changed)
			var cmd: Array = ["stash", "push"]
			if include_untracked:
				cmd.append("--include-untracked")
			var message := str(args.get("message", "")).strip_edges()
			if message != "":
				cmd.append_array(["-m", message])
			var p := run_git(cmd)
			if not p.ok:
				return fail("git stash failed: " + p.output.left(1500))
			var reloaded := _reload_changed(changed, old_texts)
			return ok({"stashed": true, "ref": "stash@{0}", "files": changed.slice(0, MAX_LIST), "reloaded": reloaded,
				"note": "Saved and removed from the working tree. Restore with git_stash pop."})
		"pop", "drop":
			if not run_git(["rev-parse", "--verify", "--quiet", ref]).ok:
				return fail("No stash %s. Use git_stash list." % ref)
			if action == "drop":
				var d := run_git(["stash", "drop", ref])
				if not d.ok:
					return fail("git stash drop failed: " + d.output)
				return ok({"dropped": ref, "note": d.output})
			var files := run_git(["stash", "show", "--name-only", "--include-untracked", ref])
			if not files.ok:
				files = run_git(["stash", "show", "--name-only", ref])
			var changed := _to_res(Array(files.output.split("\n", false)))
			var old_texts := _read_texts(changed)
			var pop := run_git(["stash", "pop", ref])
			var reloaded := _reload_changed(changed, old_texts)
			if not pop.ok:
				var hint := " Resolve the conflicts, then drop the stash with git_stash drop." if pop.output.contains("CONFLICT") else ""
				return fail("git stash pop failed: " + pop.output.left(1500) + hint)
			return ok({"popped": ref, "files": changed.slice(0, MAX_LIST), "reloaded": reloaded})
	return fail("Unknown action '%s' (use push, pop, list or drop)." % action)


# ---------------------------------------------------------------- restore

func _git_restore_file(args: Dictionary) -> Dictionary:
	var why := _repo_or_fail()
	if why != "":
		return fail(why)
	var paths: Array = []
	for p in args.paths:
		var s := str(p)
		var err := check_path(s, true)
		if err != "":
			return fail(err)
		if DirAccess.dir_exists_absolute(s):
			return fail("%s is a folder; pass file paths." % s)
		if not s in paths:
			paths.append(s)
	if paths.is_empty():
		return fail("Pass at least one file path.")
	var source := str(args.get("source", "HEAD")).strip_edges()
	if source == "" or _bad_ref(source):
		return fail("Invalid source '%s'." % source)
	if not run_git(["rev-parse", "--verify", "--quiet", source + "^{commit}"]).ok:
		return fail("No commit or branch named '%s'." % source)
	var abs_paths := PackedStringArray()
	for p: String in paths:
		abs_paths.append(ProjectSettings.globalize_path(p))
	var before := snapshot(paths)
	var old_texts := _read_texts(paths)
	# Only the working tree changes; anything already staged stays staged.
	var cmd: Array = ["restore", "--source=" + source, "--worktree", "--"] + Array(abs_paths)
	var r := run_git(cmd)
	if not r.ok:
		return fail("git could not restore: " + r.output.left(1500) + " (each file must exist in %s)" % source)
	var unchanged: Array = []
	for p: String in paths:
		if before[p] != null and FileAccess.get_file_as_bytes(p) == before[p]:
			unchanged.append(p)
	var reloaded := _reload_changed(paths, old_texts)
	record_files("Restore %d file(s) from %s" % [paths.size(), source], before)
	var result := {"restored": paths, "source": source, "reloaded": reloaded, "note": "Use editor_undo (global) to get the discarded changes back."}
	if not unchanged.is_empty():
		result["unchanged"] = unchanged
	return ok(result)


# ---------------------------------------------------------------- show / blame

func _git_show(args: Dictionary) -> Dictionary:
	var why := _repo_or_fail()
	if why != "":
		return fail(why)
	var commit := str(args.get("commit", "HEAD")).strip_edges()
	if commit == "" or _bad_ref(commit):
		return fail("Invalid commit '%s'." % commit)
	if not run_git(["rev-parse", "--verify", "--quiet", commit + "^{commit}"]).ok:
		return fail("No commit named '%s'. Use git_log to find hashes." % commit)
	var tail: Array = []
	var path := str(args.get("path", ""))
	if path != "":
		var err := check_path(path)
		if err != "":
			return fail(err)
		tail = ["--", ProjectSettings.globalize_path(path)]
	var info := run_git(["show", "-s", "--date=iso", "--format=%H%n%an <%ae>%n%ad%n%B", commit])
	if not info.ok:
		return fail("git show failed: " + info.output)
	var lines: PackedStringArray = str(info.output).split("\n")
	var stat := run_git(["show", "--format=", "--stat", commit] + tail)
	var diff := run_git(["show", "--format=", "--patch", commit] + tail)
	var text: String = diff.output
	var result := {
		"commit": lines[0] if lines.size() > 0 else "",
		"author": lines[1] if lines.size() > 1 else "",
		"date": lines[2] if lines.size() > 2 else "",
		"message": "\n".join(lines.slice(3)).strip_edges(),
		"files": stat.output,
	}
	if text.to_utf8_buffer().size() > MAX_SHOW_BYTES:
		text = text.to_utf8_buffer().slice(0, MAX_SHOW_BYTES).get_string_from_utf8()
		result["note"] = "Diff truncated to %d KB; pass path to see one file." % (MAX_SHOW_BYTES / 1024)
	result["diff"] = text if text != "" else "(no changes)"
	return ok(result)


func _git_blame(args: Dictionary) -> Dictionary:
	var why := _repo_or_fail()
	if why != "":
		return fail(why)
	var path := str(args.path)
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not FileAccess.file_exists(path):
		return fail("File not found: " + path)
	var start := maxi(1, int(args.get("start_line", 1)))
	var end_line := int(args.get("end_line", start + 99))
	if end_line < start:
		return fail("end_line must be >= start_line.")
	end_line = mini(end_line, start + MAX_BLAME_LINES - 1)
	var total := read_text(path).split("\n").size()
	end_line = mini(end_line, total)
	if start > total:
		return fail("%s has only %d lines." % [path, total])
	var r := run_git(["blame", "--porcelain", "-L", "%d,%d" % [start, end_line], "--", ProjectSettings.globalize_path(path)])
	if not r.ok:
		if r.output.contains("no such path") or r.output.contains("no such ref"):
			return fail("%s is not committed yet, so it has no history." % path)
		return fail("git blame failed: " + r.output.left(1500))
	return ok({"path": path, "lines": _parse_blame(r.output)})


## Parses `git blame --porcelain`: header lines per commit, then one tab-prefixed source line.
static func _parse_blame(text: String) -> Array:
	var commits := {}
	var out: Array = []
	var current := ""
	var line_no := 0
	for line: String in text.split("\n"):
		if line.begins_with("\t"):
			var c: Dictionary = commits.get(current, {})
			out.append("%d %s %s %s: %s" % [line_no, current.left(8), c.get("date", ""), c.get("author", ""), line.substr(1)])
			continue
		var parts: PackedStringArray = line.split(" ")
		if parts.size() >= 3 and parts[0].length() == 40 and parts[0].is_valid_hex_number():
			current = parts[0]
			line_no = parts[2].to_int()
			if not commits.has(current):
				commits[current] = {}
		elif line.begins_with("author ") and current != "":
			commits[current]["author"] = line.substr(7)
		elif line.begins_with("author-time ") and current != "":
			commits[current]["date"] = Time.get_date_string_from_unix_time(line.substr(12).to_int())
	return out


# ---------------------------------------------------------------- pull

func _git_pull(args: Dictionary) -> Dictionary:
	if not bool(Settings.get_value("git/allow_push")):
		return fail("Pulling is turned off. It uses the same opt-in as pushing: the user can allow it in GodotPilot Settings > Agent > Allow git push.")
	var why := _repo_or_fail()
	if why != "":
		return fail(why)
	var branch := _current_branch()
	if branch == "" or branch == "HEAD":
		return fail("Not on a branch (detached HEAD); check out a branch first.")
	var dirty := _dirty_files()
	if not dirty.is_empty():
		return fail("There are uncommitted changes. Commit or stash them before pulling.", {"changed": dirty.slice(0, 30)})
	var remote := str(args.get("remote", "")).strip_edges()
	var remote_branch := str(args.get("branch", "")).strip_edges()
	if _bad_ref(remote) or _bad_ref(remote_branch):
		return fail("Invalid remote or branch name.")
	var cmd: Array = ["pull", "--no-rebase", "--no-edit"]
	var upstream := run_git(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"])
	if remote == "" and remote_branch == "" and upstream.ok:
		pass  # pull the configured upstream
	else:
		if remote == "":
			remote = upstream.output.get_slice("/", 0) if upstream.ok else "origin"
		var remotes := Array(run_git(["remote"]).output.split("\n", false))
		if not remote in remotes:
			return fail("This repository has no remote named '%s'." % remote)
		if remote_branch == "":
			remote_branch = upstream.output.substr(upstream.output.find("/") + 1) if upstream.ok else branch
		cmd.append_array([remote, remote_branch])
	var old_head := _head()
	var r: Dictionary = await _git_group().run_git_async(cmd, plugin.get_tree(), 180000)
	var out: String = r.output
	var new_head := _head()
	var changed: Array = _changed_between(old_head, new_head) if old_head != "" and new_head != old_head else []
	var reloaded: Array = _reload_changed(changed, {}) if not changed.is_empty() else []
	if not r.ok or out.contains("CONFLICT"):
		var hint := ""
		if out.contains("CONFLICT"):
			hint = " There are merge conflicts: resolve them in the files, then git_commit. git_status lists the conflicted files."
		elif out.contains("Authentication failed") or out.contains("could not read Username"):
			hint = " Git could not authenticate. Sign in to the git host on this computer, then try again."
		return fail("git pull failed: " + out.left(1500) + hint, {"changed_files": changed.slice(0, MAX_LIST)})
	return ok({
		"branch": branch,
		"updated": new_head != old_head,
		"commit": run_git(["log", "-1", "--format=%h %s"]).output,
		"changed_files": changed.slice(0, MAX_LIST),
		"reloaded": reloaded,
		"output": out.left(1500),
	})


# ---------------------------------------------------------------- group

func group_title() -> String:
	return "Git extras"


## Relevant when the project folder (or a parent) holds a git repository.
func is_relevant(_project_classes: Dictionary) -> bool:
	var dir := ProjectSettings.globalize_path("res://").simplify_path()
	for i in 64:
		if DirAccess.dir_exists_absolute(dir.path_join(".git")) or FileAccess.file_exists(dir.path_join(".git")):
			return true
		var parent := dir.get_base_dir()
		if parent == dir or parent == "":
			break
		dir = parent
	return false
