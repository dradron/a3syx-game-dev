@tool
extends "tool_group.gd"
## C# support: creating C# scripts from a Godot 4 template (and attaching them in the .NET
## editor), and building the C# project with the dotnet CLI.

const Health = preload("project_health_tools.gd")

const BUILD_TIMEOUT_MS := 600000
const MAX_BUILD_ERRORS := 50

var _relevant_cache := false
var _relevant_at := -100000


func get_tools() -> Array:
	return [
		_tool("create_csharp_script", ToolBase.KIND_WRITE,
			"Create a C# script (public partial class named after the file, no namespace) extending a Godot class, and attach it to a node when the editor is the .NET build. Undoable.",
			{
				"path": s_str("res:// path ending in .cs, e.g. \"res://scripts/Player.cs\"."),
				"class_name": s_str("Class name; must match the file name (default: the file name)."),
				"base": s_str("Godot class to extend (default Node)."),
				"attach_to": s_str("Node path in the open scene to attach the script to (optional, .NET editor only)."),
			},
			["path"], _create_csharp_script),
		dangerous(_tool("build_csharp", ToolBase.KIND_WRITE,
			"Build the project's C# code with `dotnet build` and return the errors and warnings as file:line: message. Needs the .NET SDK and a .csproj in the project.",
			{
				"configuration": s_enum("Build configuration (default Debug).", ["Debug", "ExportDebug", "ExportRelease", "Release"]),
				"timeout_seconds": s_int("Give up after this many seconds (default 600)."),
			},
			[], _build_csharp)),
	]


func group_title() -> String:
	return "C#"


func is_relevant(_project_classes: Dictionary) -> bool:
	if Time.get_ticks_msec() - _relevant_at > 10000:
		_relevant_at = Time.get_ticks_msec()
		_relevant_cache = Health.any_file(func(f: String) -> bool: return f.ends_with(".cs") or f.ends_with(".csproj"))
	return _relevant_cache


static func is_dotnet_editor() -> bool:
	return ClassDB.class_exists("CSharpScript")


# ---------------------------------------------------------------- create

static func build_template(cls: String, base: String) -> String:
	var is_node := ClassDB.is_parent_class(base, "Node")
	var body := ""
	if is_node:
		body = """	// Called when the node enters the scene tree for the first time.
	public override void _Ready()
	{
	}

	// Called every frame. 'delta' is the elapsed time since the previous frame.
	public override void _Process(double delta)
	{
	}
"""
	var head := "using Godot;\nusing System;\n\n"
	if ClassDB.is_parent_class(base, "Resource"):
		head += "[GlobalClass]\n"
	return head + "public partial class %s : %s\n{\n%s}\n" % [cls, base, body]


func _create_csharp_script(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := check_path(path, true)
	if err != "":
		return fail(err)
	if path.get_extension() != "cs":
		return fail("C# script path must end with .cs")
	if FileAccess.file_exists(path):
		return fail("%s already exists" % path)
	var file_class := path.get_file().get_basename()
	var cls := str(args.get("class_name", file_class)).strip_edges()
	if cls == "":
		cls = file_class
	if not cls.is_valid_identifier():
		return fail("'%s' is not a valid C# class name; rename the file (e.g. Player.cs)" % cls)
	if cls != file_class:
		return fail("Godot requires the C# class name to match the file name: use class_name \"%s\" or name the file %s.cs" % [file_class, cls])
	var base := str(args.get("base", "Node")).strip_edges()
	if not ClassDB.class_exists(base):
		return fail("Unknown Godot class '%s'" % base)
	var source := build_template(cls, base)
	var werr := write_text_undoable(path, source, "Create " + path.get_file())
	if werr != OK:
		return fail("Writing %s failed: %s" % [path, error_string(werr)])
	var result := {"path": path, "class_name": cls, "base": base, "dotnet_editor": is_dotnet_editor()}
	if _find_csproj() == "":
		result["note"] = "The project has no .csproj yet. In the .NET editor use Project > Tools > C# > Create C# solution before building."
	var target := str(args.get("attach_to", ""))
	if target == "":
		return ok(result)
	if not is_dotnet_editor():
		result["attached"] = false
		result["attach_note"] = "Attaching C# scripts needs the .NET (mono) build of the Godot editor; this editor cannot load C# scripts. The file was written."
		return ok(result)
	var root := scene_root()
	if root == null:
		return fail("Script created, but no scene is open to attach it to.", result)
	var node := find_node(target)
	if node == null:
		return fail("Script created, but node '%s' was not found." % target, result)
	if not node.is_class(base):
		return fail("Script created, but %s is a %s, not a %s." % [node.name, node.get_class(), base], result)
	refresh_file(path)
	var script := load(path) as Script
	if script == null:
		return fail("Script created, but it could not be loaded; build the C# project first (build_csharp).", result)
	var ur := undo_redo()
	ur.create_action("GodotPilot: Attach %s to %s" % [path.get_file(), node.name], UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(node, "set_script", script)
	ur.add_undo_method(node, "set_script", node.get_script())
	ur.commit_action()
	result["attached_to"] = node_path(node)
	result["attach_note"] = "Build the C# project (build_csharp) so the editor picks up the new class."
	return ok(result)


# ---------------------------------------------------------------- build

## First .csproj in the project root, else anywhere outside addons; "" if none.
static func _find_csproj() -> String:
	var da := DirAccess.open("res://")
	if da != null:
		for f in da.get_files():
			if f.ends_with(".csproj"):
				return "res://" + f
	for f in Health.walk_files("res://", false, 5000):
		if f.ends_with(".csproj"):
			return f
	return ""


## Parses MSBuild/dotnet output lines such as
## "C:\proj\Player.cs(12,5): error CS1002: ; expected [C:\proj\Game.csproj]".
static func parse_build_output(text: String) -> Array:
	var re := RegEx.create_from_string("(?m)^\\s*(.+?)\\((\\d+),(\\d+)\\): (error|warning) ([A-Z]+[0-9]+): (.+?)(?: \\[[^\\]]+\\])?\\s*$")
	var root := ProjectSettings.globalize_path("res://").replace("\\", "/").to_lower()
	var seen := {}
	var out: Array = []
	for m in re.search_all(text):
		var file := m.get_string(1).strip_edges().replace("\\", "/")
		if file.to_lower().begins_with(root):
			file = "res://" + file.substr(root.length())
		var key := "%s:%s:%s:%s" % [file, m.get_string(2), m.get_string(5), m.get_string(6)]
		if seen.has(key):
			continue
		seen[key] = true
		out.append({
			"file": file,
			"line": m.get_string(2).to_int(),
			"column": m.get_string(3).to_int(),
			"severity": m.get_string(4),
			"code": m.get_string(5),
			"message": m.get_string(6),
		})
	return out


func _build_csharp(args: Dictionary) -> Dictionary:
	var csproj := _find_csproj()
	if csproj == "":
		return fail("No .csproj found in the project. Create one in the .NET editor with Project > Tools > C# > Create C# solution.")
	var configuration := str(args.get("configuration", "Debug"))
	if not configuration in ["Debug", "ExportDebug", "ExportRelease", "Release"]:
		return fail("configuration must be Debug, ExportDebug, ExportRelease or Release")
	var timeout := clampi(int(args.get("timeout_seconds", BUILD_TIMEOUT_MS / 1000)), 10, 1800)
	var rel := csproj.substr(6)
	var r: Dictionary = await run_shell("dotnet build \"%s\" -c %s -nologo -v q" % [rel, configuration], timeout * 1000)
	var output := str(r.output)
	var low := output.to_lower()
	if r.code != 0 and (low.contains("is not recognized") or low.contains("command not found") or low.contains("not found") and low.contains("dotnet")) and not low.contains("error cs"):
		return fail("The dotnet command was not found. Install the .NET SDK (https://dotnet.microsoft.com/download) and restart the editor.", {"output": tail_text(output, 1500)})
	var diagnostics := parse_build_output(output)
	var errors: Array = diagnostics.filter(func(d: Dictionary) -> bool: return d.severity == "error")
	var warnings: Array = diagnostics.filter(func(d: Dictionary) -> bool: return d.severity == "warning")
	var lines: Array = []
	for d: Dictionary in errors.slice(0, MAX_BUILD_ERRORS):
		lines.append("%s:%d: %s %s" % [d.file, d.line, d.code, d.message])
	var result := {
		"project": csproj,
		"configuration": configuration,
		"succeeded": r.code == 0 and not r.timed_out,
		"exit_code": r.code,
		"errors": lines,
		"error_count": errors.size(),
		"warning_count": warnings.size(),
		"warnings": warnings.slice(0, 20).map(func(d: Dictionary) -> String: return "%s:%d: %s %s" % [d.file, d.line, d.code, d.message]),
	}
	if r.timed_out:
		result["timed_out"] = true
	if not result.succeeded and errors.is_empty():
		result["output"] = tail_text(output, 4000)
	return ok(result)
