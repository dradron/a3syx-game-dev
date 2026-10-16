@tool
extends "tool_group.gd"
## Git for the project's repository: status, diff, log and commit.
## Deliberately limited: no pull, reset, rebase, force-push or branch deletion. Pushing is
## off unless the user turns on "Allow git push" in settings.

const Settings = preload("../settings.gd")

const MAX_DIFF_BYTES := 40 * 1024
const MAX_STATUS_FILES := 300


func get_tools() -> Array:
	return [
		_tool("git_status", ToolBase.KIND_READ,
			"Show the project's git status: branch, upstream ahead/behind, and staged, modified and untracked files (paths relative to the repository root).",
			{}, [], _git_status),
		_tool("git_diff", ToolBase.KIND_READ,
			"Show what changed: a per-file summary plus the diff (truncated if large). Use staged=true for what a commit would include.",
			{
				"staged": s_bool("Diff of staged changes instead of unstaged ones (default false)."),
				"paths": s_arr("Limit to these res:// paths (optional)."),
			},
			[], _git_diff),
		_tool("git_log", ToolBase.KIND_READ,
			"List recent commits (hash, date, author, subject).",
			{"count": s_int("How many commits (default 10, max 50).")},
			[], _git_log),
		_tool("git_commit", ToolBase.KIND_WRITE,
			"Stage and commit changes in the project's git repository. Pass paths (res:// files or folders) to commit only those; otherwise every change inside the project folder is staged. Never pushes. Check git_status/git_diff first and write a clear message.",
			{
				"message": s_str("Commit message: a short summary line, optionally followed by a blank line and details."),
				"paths": s_arr("res:// paths to stage (optional; default: all changes in the project folder)."),
			},
			["message"], _git_commit),
		_tool("git_push", ToolBase.KIND_WRITE,
			"Push the current branch to its remote (sets the upstream on first push). Never force-pushes. Only works if the user enabled \"Allow git push\" in GodotPilot settings; otherwise tell the user how to enable it.",
			{"remote": s_str("Remote name (default: the branch's upstream remote, or \"origin\").")},
			[], _git_push),
	]


# ---------------------------------------------------------------- running git

## Runs git in the project folder. Returns { ok, code, output }.
## OS.execute on the main thread: git calls are short, and this avoids worker threads.
static func run_git(args: Array) -> Dictionary:
	var root := ProjectSettings.globalize_path("res://")
	var cli := PackedStringArray(["-C", root, "-c", "core.quotepath=false", "--no-pager"])
	cli.append_array(PackedStringArray(args))
	var out: Array = []
	var code := OS.execute("git", cli, out, true)
	var text := "\n".join(PackedStringArray(out)).replace("\r", "").strip_edges(false, true)
	if code == -1:
		return {"ok": false, "code": -1, "output": "git was not found. Install Git (git-scm.com) and make sure it is on PATH."}
	return {"ok": code == 0, "code": code, "output": text}


static func _repo_check() -> String:
	var r := run_git(["rev-parse", "--show-toplevel"])
	if r.code == -1:
		return r.output
	if not r.ok:
		return "This project is not inside a git repository. Create one first (e.g. git init in the project folder, or clone the repo)."
	return ""


static func _abs_paths(paths: Array) -> Dictionary:
	var out := PackedStringArray()
	for p in paths:
		var s := str(p)
		var err := check_path(s)
		if err != "":
			return {"error": err}
		out.append(ProjectSettings.globalize_path(s))
	return {"paths": out}


# ---------------------------------------------------------------- tools

func _git_status(_args: Dictionary) -> Dictionary:
	var why := _repo_check()
	if why != "":
		return fail(why)
	var r := run_git(["status", "--porcelain=v1", "--branch", "--untracked-files=all"])
	if not r.ok:
		return fail("git status failed: " + r.output)
	var branch := ""
	var tracking := ""
	var staged: Array = []
	var modified: Array = []
	var untracked: Array = []
	var conflicts: Array = []
	var status_text: String = r.output
	for line: String in status_text.split("\n", false):
		if line.begins_with("## "):
			var info := line.substr(3)
			branch = info.get_slice("...", 0).replace("No commits yet on ", "")
			if info.contains("..."):
				tracking = info.get_slice("...", 1)
			continue
		if line.length() < 4:
			continue
		var x := line[0]
		var y := line[1]
		var path := line.substr(3)
		if x == "?" and y == "?":
			untracked.append(path)
		elif x == "U" or y == "U" or (x == "A" and y == "A") or (x == "D" and y == "D"):
			conflicts.append(path)
		else:
			if x != " ":
				staged.append("%s %s" % [x, path])
			if y != " ":
				modified.append("%s %s" % [y, path])
	var last := run_git(["log", "-1", "--format=%h %s"])
	var result := {
		"branch": branch,
		"upstream": tracking,
		"staged": staged.slice(0, MAX_STATUS_FILES),
		"modified": modified.slice(0, MAX_STATUS_FILES),
		"untracked": untracked.slice(0, MAX_STATUS_FILES),
		"last_commit": last.output if last.ok else "(no commits yet)",
		"clean": staged.is_empty() and modified.is_empty() and untracked.is_empty(),
	}
	if not conflicts.is_empty():
		result["conflicts"] = conflicts
	var total := staged.size() + modified.size() + untracked.size()
	if total > MAX_STATUS_FILES:
		result["note"] = "%d entries; lists are truncated to %d each." % [total, MAX_STATUS_FILES]
	return ok(result)


func _git_diff(args: Dictionary) -> Dictionary:
	var why := _repo_check()
	if why != "":
		return fail(why)
	var base: Array = ["diff"]
	if args.get("staged", false):
		base.append("--cached")
	var tail: Array = []
	if args.has("paths") and not args.paths.is_empty():
		var conv := _abs_paths(args.paths)
		if conv.has("error"):
			return fail(conv.error)
		tail = ["--"] + Array(conv.paths)
	var stat := run_git(base + ["--stat"] + tail)
	var full := run_git(base + tail)
	if not full.ok:
		return fail("git diff failed: " + full.output)
	var diff: String = full.output
	var note := ""
	if diff.to_utf8_buffer().size() > MAX_DIFF_BYTES:
		diff = diff.to_utf8_buffer().slice(0, MAX_DIFF_BYTES).get_string_from_utf8()
		note = "Diff truncated to %d KB; pass paths to see specific files." % (MAX_DIFF_BYTES / 1024)
	var result := {"summary": stat.output, "diff": diff if diff != "" else "(no changes)"}
	if note != "":
		result["note"] = note
	return ok(result)


func _git_log(args: Dictionary) -> Dictionary:
	var why := _repo_check()
	if why != "":
		return fail(why)
	var n := clampi(int(args.get("count", 10)), 1, 50)
	var r := run_git(["log", "-%d" % n, "--date=short", "--format=%h %ad %an: %s"])
	if not r.ok:
		if r.output.contains("does not have any commits"):
			return ok({"commits": [], "note": "No commits yet."})
		return fail("git log failed: " + r.output)
	return ok({"commits": Array(r.output.split("\n", false))})


func _git_push(args: Dictionary) -> Dictionary:
	if not bool(Settings.get_value("git/allow_push")):
		return fail("Pushing is turned off. The user can allow it in GodotPilot Settings > Agent > Allow git push. Until then, tell the user the commit is local and they can push it themselves.")
	var why := _repo_check()
	if why != "":
		return fail(why)
	var branch := run_git(["rev-parse", "--abbrev-ref", "HEAD"])
	if not branch.ok or branch.output == "HEAD":
		return fail("Not on a branch (detached HEAD); nothing to push.")
	var upstream := run_git(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"])
	var remote := str(args.get("remote", ""))
	var push_args: Array = ["push"]
	if upstream.ok and remote == "":
		pass  # push to the configured upstream
	else:
		if remote == "":
			remote = "origin"
		var remotes := run_git(["remote"])
		if not remote in Array(remotes.output.split("\n", false)):
			return fail("This repository has no remote named '%s'. Add one first (e.g. publish it from GitHub Desktop or git remote add)." % remote)
		push_args.append_array(["--set-upstream", remote, branch.output])
	# Run without blocking the editor; never wait on a terminal password prompt.
	var r: Dictionary = await run_git_async(push_args, plugin.get_tree(), 180000)
	if not r.ok:
		var hint := ""
		var out: String = r.output
		if out.contains("Authentication failed") or out.contains("could not read Username") or out.contains("403"):
			hint = " Git could not authenticate. Sign in to GitHub on this computer (for example with GitHub Desktop or 'gh auth login'), then try again."
		elif out.contains("rejected") or out.contains("fetch first") or out.contains("non-fast-forward"):
			hint = " The remote has commits you don't have. Pull and merge them first (GodotPilot never force-pushes)."
		return fail("git push failed: " + out.left(1500) + hint)
	return ok({"pushed": true, "branch": branch.output, "output": r.output.left(1500)})


## Like run_git, but polls the process from the main thread so slow network calls (and
## credential windows) don't freeze the editor. Uses pipes read after exit, no worker threads.
func run_git_async(args: Array, tree: SceneTree, timeout_ms: int) -> Dictionary:
	var root := ProjectSettings.globalize_path("res://")
	var cli := PackedStringArray(["-C", root, "-c", "core.quotepath=false"])
	cli.append_array(PackedStringArray(args))
	OS.set_environment("GIT_TERMINAL_PROMPT", "0")
	var p := OS.execute_with_pipe("git", cli)
	if p.is_empty():
		return {"ok": false, "code": -1, "output": "Could not start git. Is Git installed and on PATH?"}
	var pid := int(p.pid)
	var deadline := Time.get_ticks_msec() + timeout_ms
	while OS.is_process_running(pid):
		if Time.get_ticks_msec() > deadline:
			OS.kill(pid)
			return {"ok": false, "code": -1, "output": "git timed out."}
		await tree.process_frame
	var out_pipe: FileAccess = p.stdio
	var err_pipe: FileAccess = p.stderr
	var text := (out_pipe.get_buffer(1 << 20).get_string_from_utf8() + "
" + err_pipe.get_buffer(1 << 20).get_string_from_utf8()).replace("
", "").strip_edges()
	var code := int(OS.call("get_process_exit_code", pid)) if OS.has_method("get_process_exit_code") else 0
	var failed := text.contains("fatal:") or text.contains("error: failed to push") or text.contains("[rejected]")
	return {"ok": code == 0 and not failed, "code": code, "output": text}


func _git_commit(args: Dictionary) -> Dictionary:
	var why := _repo_check()
	if why != "":
		return fail(why)
	var message := str(args.message).strip_edges()
	if message == "":
		return fail("A commit message is required.")
	var status := run_git(["status", "--porcelain=v1"])
	for line in status.output.split("\n", false):
		if line.length() >= 2 and (line[0] == "U" or line[1] == "U"):
			return fail("The repository has merge conflicts; resolve them before committing.")
	# Stage: the given paths, or every change inside the project folder.
	var add_args: Array = ["add", "-A", "--"]
	if args.has("paths") and not args.paths.is_empty():
		var conv := _abs_paths(args.paths)
		if conv.has("error"):
			return fail(conv.error)
		add_args.append_array(Array(conv.paths))
	else:
		add_args.append(ProjectSettings.globalize_path("res://"))
	var add := run_git(add_args)
	if not add.ok:
		return fail("git add failed: " + add.output)
	var staged := run_git(["diff", "--cached", "--name-status"])
	if staged.output.strip_edges() == "":
		return ok({"committed": false, "note": "Nothing to commit: there are no changes in those paths."})
	var commit := run_git(["commit", "-m", message])
	if not commit.ok:
		var hint := ""
		if commit.output.contains("Please tell me who you are") or commit.output.contains("user.email"):
			hint = " Git needs your name and email: git config --global user.name \"Your Name\" and git config --global user.email you@example.com."
		return fail("git commit failed: " + commit.output.left(1500) + hint)
	var head := run_git(["log", "-1", "--format=%h %s"])
	var branch := run_git(["rev-parse", "--abbrev-ref", "HEAD"])
	return ok({
		"committed": true,
		"commit": head.output,
		"branch": branch.output,
		"files": Array(staged.output.split("\n", false)),
		"note": "Committed locally. Not pushed.",
	})


func group_title() -> String:
	return "Git"


func is_core() -> bool:
	return true
