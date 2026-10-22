@tool
extends RefCounted
## Tests for the token savers in agent/context_builder.gd (editor snapshot, history
## compaction) and a size report of the tool list. Run with:
##   node scripts/godot-test.mjs context_tests.gd

const Settings = preload("res://addons/dradron/settings.gd")
const ContextBuilder = preload("res://addons/dradron/agent/context_builder.gd")
const AgentLoop = preload("res://addons/dradron/agent/agent_loop.gd")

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
	print("\n=== Dradron context tests (Godot %s) ===" % Engine.get_version_info().string)
	await _test_editor_state()
	_test_compaction()
	_test_tool_list_size()
	await _test_guidelines()
	_test_local_model_setup()
	_test_text_tool_calls()
	_test_per_project_model()
	print("\n=== %d passed, %d failed ===" % [passes, failures.size()])
	for f in failures:
		print("FAILED: ", f)
	plugin.get_tree().quit(1 if not failures.is_empty() else 0)


func t(tool_name: String, args: Dictionary = {}) -> Dictionary:
	return await plugin.executor.execute(tool_name, args, "mcp")


func check(cond: bool, what: String, detail: Variant = null) -> void:
	if cond:
		passes += 1
		print("  ok   ", what)
	else:
		failures.append(what + ("" if detail == null else "  -> " + str(detail)))
		print("  FAIL ", what, "" if detail == null else "  -> " + str(detail))


func _test_editor_state() -> void:
	print("\n-- editor state")
	var empty := ContextBuilder.editor_state(plugin.registry)
	check(empty.begins_with("<editor_state>") and empty.contains("Edited scene: none open"), "snapshot without a scene", empty)
	await t("create_scene", {"path": "res://ctx/level.tscn", "root_type": "Node2D", "root_name": "Level"})
	await t("add_node", {"type": "CharacterBody2D", "name": "Player"})
	await t("add_node", {"type": "Sprite2D", "parent": "Player", "properties": {"texture": "res://icon.svg"}})
	await t("set_selection", {"paths": ["Player"]})
	var s := ContextBuilder.editor_state(plugin.registry)
	check(s.contains("Edited scene: res://ctx/level.tscn, 3 nodes"), "scene path and node count", s)
	check(s.contains(". (Node2D)") and s.contains("Player (CharacterBody2D)") and s.contains("Sprite2D (Sprite2D)"), "tree lines", s)
	check(s.contains("Selected: Player"), "selection", s)
	check(s.contains("Game: not running") and s.contains("Dradron Demo"), "project and game status", s)
	check(not s.contains("find_tools"), "hidden groups are not repeated in the snapshot", s)
	var ft: Array = plugin.registry.list().filter(func(d: Dictionary) -> bool: return d.name == "find_tools")
	check(ft.size() == 1 and str(ft[0].description).contains("Groups not listed now (pass as group):") and str(ft[0].description).contains("gridmap"), "find_tools names the hidden groups", ft)
	check(s.length() < 2500, "snapshot stays small", s.length())
	for i in 60:
		await t("add_node", {"type": "Node2D", "name": "N%d" % i})
	var big := ContextBuilder.editor_state(plugin.registry)
	check(big.contains("use get_open_scene") and big.length() < 4000, "large trees are capped", big.length())

	var loop := AgentLoop.new(plugin.registry, plugin.executor, plugin.get_tree())
	Settings.set_value("agent/editor_context", true)
	var msgs := ContextBuilder.messages_for_send([{"role": "user", "content": [{"type": "text", "text": "hi"}], "editor_context": "<editor_state>x</editor_state>"}], 0)
	check(msgs[0].content.size() == 2 and msgs[0].content[0].text == "<editor_state>x</editor_state>" and msgs[0].content[1].text == "hi", "context is sent first in the user message")
	check(not msgs[0].content[0].has("editor_context"), "the stored message is unchanged")
	# Unchanged snapshots are not repeated; the latest one rides along past a compaction cut-off.
	var hist: Array = [{"role": "user", "content": [{"type": "text", "text": "a"}], "editor_context": "<editor_state>x</editor_state>"}]
	check(ContextBuilder.editor_context_for(hist, "<editor_state>x</editor_state>") == "", "an unchanged snapshot is not attached again")
	check(ContextBuilder.editor_context_for(hist, "<editor_state>y</editor_state>") == "<editor_state>y</editor_state>", "a changed snapshot is attached")
	hist.append({"role": "assistant", "content": [{"type": "text", "text": "ok"}]})
	hist.append({"role": "user", "content": [{"type": "text", "text": "b"}]})
	var sent := ContextBuilder.messages_for_send(hist, 2)
	check(sent[0].content.size() == 1 and sent[2].content[0].text == "<editor_state>x</editor_state>", "the latest snapshot is carried past the cut-off", sent)
	sent = ContextBuilder.messages_for_send(hist, 0)
	check(sent[2].content.size() == 1, "no copy when the snapshot is still in the full part", sent)
	var JC = preload("res://addons/dradron/tools/json_convert.gd")
	check(JSON.stringify(JC.to_json(Vector2(0.785398185253143, 3))) in ["[0.7854,3.0]", "[0.7854,3]"], "float noise is rounded in results", JSON.stringify(JC.to_json(Vector2(0.785398185253143, 3))))
	check(JC.to_json(0.0000123) == 0.0000123 and JC.to_json(7) == 7, "tiny floats and ints are kept")
	# Terminal colour codes in tool output must not produce JSON that strict parsers reject.
	var esc := char(27)
	var raw := "ok " + esc + "[92m[ DONE ]" + esc + "[0m " + char(1) + " tab\tline\n"
	var wire: String = JC.stringify({"text": raw})
	var bad := false
	for i in wire.length():
		var u := wire.unicode_at(i)
		if u < 32:
			bad = true
	check(not bad and wire.contains("\\u001b"), "control characters are escaped on the wire", wire)
	check(JSON.parse_string(wire) is Dictionary and JSON.parse_string(wire).text == raw, "escaped JSON parses back to the same text")
	check(JC.strip_ansi(esc + "[92m[ DONE ]" + esc + "[39m done") == "[ DONE ] done", "terminal colour codes are stripped from output", JC.strip_ansi(esc + "[92m[ DONE ]" + esc + "[39m done"))
	loop = null


func _history(turns: int, result_chars: int) -> Array:
	var h: Array = []
	var big := "x".repeat(result_chars)
	for i in turns:
		h.append({"role": "user", "content": [{"type": "text", "text": "turn %d" % i}, {"type": "image", "data": "AAAA", "media_type": "image/png"}], "editor_context": "<editor_state>%d</editor_state>" % i})
		h.append({"role": "assistant", "content": [{"type": "tool_use", "id": "t%d" % i, "name": "write_file", "input": {"path": "res://a.gd", "content": big}}]})
		h.append({"role": "user", "content": [{"type": "tool_result", "tool_use_id": "t%d" % i, "content": big, "images": [{"data": "AAAA"}]}]})
		h.append({"role": "assistant", "content": [{"type": "text", "text": "done %d" % i}]})
	return h


func _test_compaction() -> void:
	print("\n-- compaction")
	var small := _history(3, 1000)
	check(ContextBuilder.next_cutoff(small, 0) == 0, "short chats are not compacted")
	var h := _history(12, 20000)
	var cut := ContextBuilder.next_cutoff(h, 0)
	check(cut == 40, "cutoff keeps the last two turns in full", cut)
	var sent := ContextBuilder.messages_for_send(h, cut)
	var before := 0
	var after := 0
	for m in h:
		before += ContextBuilder.estimate(m)
	for m in sent:
		after += ContextBuilder.estimate(m)
	check(after < before / 4, "compaction shrinks the request", "%d -> %d chars" % [before, after])
	var old_result: Dictionary = sent[2].content[0]
	check(str(old_result.content).length() < 600 and str(old_result.content).contains("trimmed") and not old_result.has("images"), "old tool results trimmed, images dropped")
	check(str(sent[1].content[0].input.content).length() < 400, "old tool inputs trimmed")
	check(sent[0].content[1].type == "text" and str(sent[0].content[1].text).contains("omitted"), "old user images replaced by a note")
	check(sent[0].content.size() == 2, "old editor snapshots are not sent")
	check(str(sent[42].content[0].content).length() == 20000 and sent[42].content[0].has("images"), "recent turns stay complete")
	check(str(h[2].content[0].content).length() == 20000, "stored history is untouched")
	# Stable prefix: one more small exchange does not move the cutoff.
	h.append({"role": "user", "content": [{"type": "text", "text": "small follow-up"}]})
	h.append({"role": "assistant", "content": [{"type": "text", "text": "ok"}]})
	check(ContextBuilder.next_cutoff(h, cut) == cut, "cutoff stays put until the budget is exceeded again")
	var sent2 := ContextBuilder.messages_for_send(h, cut)
	check(JSON.stringify(sent2.slice(0, cut)) == JSON.stringify(sent.slice(0, cut)), "compacted prefix is identical between requests (cache friendly)")


func _test_guidelines() -> void:
	print("\n-- best-practice guidelines")
	var listed: Dictionary = await t("get_godot_guidelines")
	var topics: Array = listed.result.topics if listed.ok else []
	check(listed.ok and topics.size() >= 10 and "performance" in topics and "project_structure" in topics, "topics listed", topics)
	var g: Dictionary = await t("get_godot_guidelines", {"topics": ["performance", "code", "file structure"]})
	var text: String = str(g.result.guidelines) if g.ok else ""
	check(text.contains("_physics_process") and text.contains("Static typing") and text.contains("snake_case"), "topics and their aliases return guidance", text.left(200))
	check(not text.contains("# performance"), "section headings are stripped")
	var bad: Dictionary = await t("get_godot_guidelines", {"topics": ["cooking"]})
	check(not bad.ok and bad.result.topics.size() >= 10, "unknown topic lists the valid ones")
	var prompt: String = AgentLoop.new(plugin.registry, plugin.executor, plugin.get_tree()).system_prompt()
	check(prompt.contains("Quality bar") and prompt.contains("get_godot_guidelines"), "system prompt carries the quality bar")
	check("get_godot_guidelines" in plugin.registry.listed_names(), "guidelines tool is always offered")


func _test_tool_list_size() -> void:
	print("\n-- tool list size")
	var reg: RefCounted = plugin.registry
	var keep: Variant = Settings.get_value("tools/profile")
	Settings.set_value("tools/profile", "smart")
	var listed := JSON.stringify(reg.list()).length()
	var all := JSON.stringify(reg.list_all()).length()
	Settings.set_value("tools/profile", keep)
	print("     tools listed: %d (~%d tokens), all tools: %d (~%d tokens)" % [reg.listed_names().size(), listed / 4, reg.names().size(), all / 4])
	check(listed < all, "smart profile sends a smaller tool list")
	var longest := ""
	for d in reg.list_all():
		if d.description.length() > 420:
			longest += "%s (%d) " % [d.name, d.description.length()]
	check(longest == "", "tool descriptions stay short", longest)


func _test_local_model_setup() -> void:
	print("\n-- local models (Ollama) get a lean setup")
	var reg: RefCounted = plugin.registry
	var keep_provider: Variant = Settings.get_value("provider")
	var keep_profile: Variant = Settings.get_value("tools/profile")
	Settings.set_value("tools/profile", "smart")
	Settings.set_value("provider", "anthropic")
	var cloud_chars := JSON.stringify(reg.list()).length()
	var cloud_count: int = reg.list().size()
	Settings.set_value("provider", "ollama")
	var local_list: Array = reg.list()
	var local_chars := JSON.stringify(local_list).length()
	print("     tools: cloud %d (~%d tokens), local %d (~%d tokens)" % [cloud_count, cloud_chars / 4, local_list.size(), local_chars / 4])
	check(local_chars < cloud_chars * 0.8, "a local model gets a smaller tool list", [local_chars, cloud_chars])
	var names: Array = local_list.map(func(t: Dictionary) -> String: return t.name)
	check("find_tools" in names and "add_node" in names and "edit_file" in names and not "git_commit" in names, "core tools stay, extras are left to find_tools")
	var Ollama = load("res://addons/dradron/agent/providers/ollama_provider.gd")
	var body: Dictionary = Ollama.new({"model": "m", "context_length": 32768}).build_body("sys", [], [])
	check(int(body.options.get("num_ctx", 0)) == 32768, "Ollama is told the context length (num_ctx)", body.options)
	check(int(body.options.get("num_predict", 0)) == 8192, "a local reply is capped (a looping model cannot run forever)", body.options)
	var capped = Ollama.new({"model": "m"})
	var st := {"text": "Writing it now.
<function=write_file>
<parameter=path>
res://a.gd
</parameter>
<parameter=content>
extends Node
func _ready():", "emitted": 0, "calls": [], "done_reason": "length", "error": "", "streamed": true}
	capped._finish_text(st, plugin.registry.list_all())
	check(st.calls.is_empty() and st.text == "Writing it now.", "a tool call cut off at the limit is not run", st)
	check(AgentLoop.result_limit_bytes() == 8 * 1024, "tool results are capped at 8 KB for a local model", AgentLoop.result_limit_bytes())
	check(Settings.local_context_chars() == 32768 * 2, "compaction budget follows the context length")
	var keep_steps: Variant = Settings.get_value("max_iterations")
	Settings.set_value("max_iterations", 25)
	check(AgentLoop.step_limit() == 60, "a local model gets at least 60 steps per message", AgentLoop.step_limit())
	var keep_model: Variant = Settings.get_value("ollama/model")
	Settings.set_value("ollama/model", "kimi-k2.7-code:cloud")
	check(not Settings.is_local_model() and reg.list().size() == cloud_count, "an Ollama Cloud model (:cloud) gets the full setup, not the lean local one")
	var cloud_cfg_ok: bool = not AgentLoop.make_provider("ollama").config.has("context_length")
	check(cloud_cfg_ok, "no local context size is forced on a cloud model")
	Settings.set_value("ollama/model", keep_model)
	Settings.set_value("provider", "openai")
	var keep_url: Variant = Settings.get_value("openai/base_url")
	Settings.set_value("openai/base_url", "http://localhost:1234/v1")
	check(Settings.is_local_model(), "an OpenAI-compatible server on localhost counts as local (LM Studio)")
	Settings.set_value("openai/base_url", keep_url)
	Settings.set_value("provider", "anthropic")
	check(not Settings.is_local_model() and reg.list().size() == cloud_count, "cloud providers are unchanged")
	check(AgentLoop.step_limit() == 25, "cloud providers keep the user's step limit", AgentLoop.step_limit())
	Settings.set_value("max_iterations", keep_steps)
	Settings.set_value("provider", keep_provider)
	Settings.set_value("tools/profile", keep_profile)


func _test_text_tool_calls() -> void:
	print("\n-- tool calls a local model writes as text are recognised")
	var Base = load("res://addons/dradron/agent/providers/provider_base.gd")
	var tools: Array = plugin.registry.list_all()
	# Exactly what qwen3-coder wrote in the chat (no opening <tool_call>).
	var seen: Dictionary = Base.parse_text_tool_calls("First, I'll check what files we have in the project:\n\n<function=list_files>\n</function>\n</tool_call>", tools)
	check(seen.calls.size() == 1 and seen.calls[0].name == "list_files" and seen.text == "First, I'll check what files we have in the project:", "Qwen3-Coder XML call without the opening tag", seen)
	var xml: Dictionary = Base.parse_text_tool_calls("<tool_call>\n<function=add_node>\n<parameter=type>\nSprite2D\n</parameter>\n<parameter=properties>\n{\"position\": [10, 20]}\n</parameter>\n</function>\n</tool_call>", tools)
	check(xml.calls.size() == 1 and xml.calls[0].input.type == "Sprite2D" and typeof(xml.calls[0].input.properties) == TYPE_DICTIONARY, "XML parameters follow the tool's schema (text stays text, objects are parsed)", xml)
	var js: Dictionary = Base.parse_text_tool_calls("Let me look.\n<tool_call>\n{\"name\": \"read_file\", \"arguments\": {\"path\": \"res://main.gd\"}}\n</tool_call>", tools)
	check(js.calls.size() == 1 and js.calls[0].input.path == "res://main.gd" and js.text == "Let me look.", "Hermes-style JSON call", js)
	var bare: Dictionary = Base.parse_text_tool_calls("```json\n{\"name\": \"get_project_info\", \"arguments\": {}}\n```", tools)
	check(bare.calls.size() == 1 and bare.text == "", "a reply that is only a JSON tool call", bare)
	var none: Dictionary = Base.parse_text_tool_calls("Use <function=not_a_tool> in your code.", tools)
	check(none.calls.is_empty(), "unknown names are left as text")


func _test_per_project_model() -> void:
	print("\n-- provider and model are saved for this project, not for every project")
	var es := EditorInterface.get_editor_settings()
	var keep_global: Variant = es.get_setting("dradron/provider") if es.has_setting("dradron/provider") else null
	es.set_project_metadata("dradron", "provider", null)
	es.set_project_metadata("dradron", "ollama/model", null)
	es.set_setting("dradron/provider", "claude_code")
	check(Settings.provider() == "claude_code", "a project that has not chosen uses the shared choice")
	Settings.set_value("provider", "ollama")
	Settings.set_value("ollama/model", "qwen3.6:35b")
	check(Settings.provider() == "ollama" and Settings.get_value("ollama/model") == "qwen3.6:35b", "choosing a provider applies to this project")
	check(str(es.get_setting("dradron/provider")) == "claude_code", "the shared choice (other projects) is unchanged", es.get_setting("dradron/provider"))
	Settings.set_value("tool_result_limit_kb", int(Settings.get_value("tool_result_limit_kb")))
	check(es.has_setting("dradron/tool_result_limit_kb"), "other settings stay shared")
	es.set_project_metadata("dradron", "provider", null)
	es.set_project_metadata("dradron", "ollama/model", null)
	if keep_global != null:
		es.set_setting("dradron/provider", keep_global)
