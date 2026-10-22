@tool
extends "provider_base.gd"
## Ollama native chat API (POST /api/chat, newline-delimited JSON streaming, tools).

var _call_counter := 0
const DEFAULT_MAX_REPLY := 8192


func id() -> String:
	return "ollama"


func build_body(system: String, messages: Array, tools: Array) -> Dictionary:
	var api_tools: Array = []
	for t in tools:
		api_tools.append({"type": "function", "function": {"name": t.name, "description": t.description, "parameters": t.input_schema}})
	var options := {}
	if config.has("temperature"):
		options["temperature"] = float(config.temperature)
	# Ollama keeps generating past the end of the context unless told to stop; a model stuck
	# repeating itself once ran for 48 minutes. Unless the user set Max tokens, a reply is
	# capped at DEFAULT_MAX_REPLY tokens (plenty for a whole script).
	options["num_predict"] = int(config.max_tokens) if int(config.get("max_tokens", 0)) > 0 else DEFAULT_MAX_REPLY
	if int(config.get("context_length", 0)) > 0:
		options["num_ctx"] = int(config.context_length)
	var body := {
		"model": str(config.get("model", "")),
		"stream": true,
		"messages": [{"role": "system", "content": system}] + convert_messages(messages),
		"options": options,
	}
	if not api_tools.is_empty():
		body["tools"] = api_tools
	if config.has("think") and not bool(config.think):
		body["think"] = false  # thinking models answer straight away (much faster)
	return body


static func convert_messages(messages: Array) -> Array:
	var out: Array = []
	for m in messages:
		if m.role == "assistant":
			var msg := {"role": "assistant", "content": text_of(m.content)}
			var calls: Array = []
			for b in m.content:
				if b.get("type") == "tool_use":
					calls.append({"function": {"name": b.name, "arguments": b.get("input", {})}})
			if not calls.is_empty():
				msg["tool_calls"] = calls
			if msg.content == "" and calls.is_empty():
				continue
			out.append(msg)
			continue
		var texts := PackedStringArray()
		var images: Array = []
		for b in m.content:
			match b.get("type", ""):
				"tool_result":
					var text := str(b.get("content", ""))
					if b.get("is_error", false):
						text = "ERROR: " + text
					out.append({"role": "tool", "content": text if text != "" else "(no output)", "tool_name": str(b.get("_tool_name", ""))})
					for img in b.get("images", []):
						images.append(img.data)
					if not b.get("images", []).is_empty():
						texts.append("Image(s) returned by the previous tool call are attached.")
				"text":
					if str(b.get("text", "")) != "":
						texts.append(b.text)
				"image":
					images.append(b.data)
		if texts.is_empty() and images.is_empty():
			continue
		var user := {"role": "user", "content": "\n\n".join(texts)}
		if not images.is_empty():
			user["images"] = images
		out.append(user)
	return out


func send(tree: SceneTree, system: String, messages: Array, tools: Array) -> Dictionary:
	_cancelled = false
	if str(config.get("model", "")) == "":
		return result_error("No Ollama model is set. Choose one in Dradron settings (use \"Fetch models\").")
	var url := join_url(str(config.get("base_url", "http://localhost:11434")), "/api/chat")
	var state := {"text": "", "emitted": 0, "calls": [], "done_reason": "", "error": "", "streamed": false}
	var lines := LineBuffer.new()
	var on_chunk := func(bytes: PackedByteArray) -> void:
		for line in lines.feed(bytes):
			_line(line, state)
	var r := await http_stream(tree, HTTPClient.METHOD_POST, url, PackedStringArray(["Content-Type: application/json"]), JsonConvert.stringify(build_body(system, messages, tools)), on_chunk)
	_line(lines.flush(), state)
	_finish_text(state, tools)
	var message := _assemble(state)
	if r.cancelled:
		var res := result_error("Cancelled")
		res.cancelled = true
		res.message = message
		res.streamed = state.streamed
		return res
	if not r.ok:
		if r.status == 0:
			return result_error(r.error + " (is Ollama running? `ollama serve`)", 0, true)
		return http_error(r.status, r.body, r.headers)
	if state.error != "":
		return result_error("Ollama error: " + state.error)
	var stop := "tool_use" if not state.calls.is_empty() else ("max_tokens" if state.done_reason == "length" else "end_turn")
	return result_ok(message, stop)


func _line(line: String, state: Dictionary) -> void:
	if line.strip_edges() == "":
		return
	var ev: Variant = JSON.parse_string(line)
	if typeof(ev) != TYPE_DICTIONARY:
		return
	if ev.has("error"):
		state.error = str(ev.error)
		return
	var msg: Dictionary = ev.get("message", {}) if typeof(ev.get("message")) == TYPE_DICTIONARY else {}
	# Thinking models (e.g. qwen3.6) stream their reasoning in "thinking" first: show the
	# thinking indicator so the chat does not look stuck.
	if str(msg.get("thinking", "")) != "" and not state.get("thinking", false):
		state["thinking"] = true
		state.streamed = true
		stream_event.emit({"type": "thinking"})
	elif str(msg.get("thinking", "")) != "":
		stream_event.emit({"type": "activity"})  # still thinking: not silent (see agent_loop watchdog)
	var content := str(msg.get("content", ""))
	if content != "":
		state.text += content
		state.streamed = true
		_emit_visible(state, false)
		# Count everything the model writes, also a tool call written as text that is not shown,
		# so the token counter keeps moving while it works.
		stream_event.emit({"type": "tokens", "output": str(state.text).length() / 4})
	for tc in msg.get("tool_calls", []) if typeof(msg.get("tool_calls")) == TYPE_ARRAY else []:
		var fn: Dictionary = tc.get("function", {})
		_call_counter += 1
		var call := {"id": "ollama_call_%d_%d" % [Time.get_ticks_msec(), _call_counter], "name": str(fn.get("name", "")), "input": {}}
		var args: Variant = fn.get("arguments", {})
		if typeof(args) == TYPE_STRING:
			args = JSON.parse_string(args)
		if typeof(args) == TYPE_DICTIONARY:
			call.input = args
		else:
			call["_input_error"] = "INVALID_JSON: the tool arguments were not a JSON object."
		state.calls.append(call)
		state.streamed = true
		stream_event.emit({"type": "tool_start", "id": call.id, "name": call.name})
	if ev.get("done", false):
		state.done_reason = str(ev.get("done_reason", ""))
		if ev.has("eval_count"):
			stream_event.emit({"type": "tokens", "output": int(ev.eval_count)})


## Streams the reply up to where a tool call written as text starts (that part is never shown).
## A trailing "<..." that could be the start of one is held back until it is clear.
func _emit_visible(state: Dictionary, final: bool) -> void:
	var text: String = state.text
	var end := text_call_start(text)
	if end == -1:
		end = text.length()
		var lt := text.rfind("<")
		if not final and lt != -1 and lt >= text.length() - 12 and text.find(">", lt) == -1:
			end = lt
	if end > int(state.emitted):
		stream_event.emit({"type": "text", "text": text.substr(state.emitted, end - int(state.emitted))})
		state.emitted = end


## End of the reply: show any held-back text, and turn tool calls written as text into real
## ones when the model returned none the normal way.
func _finish_text(state: Dictionary, tools: Array) -> void:
	_emit_visible(state, true)
	if not state.calls.is_empty() or text_call_start(state.text) == -1 and not str(state.text).strip_edges().begins_with("{") and not str(state.text).strip_edges().begins_with("```"):
		return
	if state.done_reason == "length":
		# Cut off at the reply limit: a tool call written as text is incomplete (half a script,
		# say) and must not run. The visible part stays; the loop reports the cut-off.
		var cut := text_call_start(state.text)
		if cut != -1:
			state.text = str(state.text).substr(0, cut).strip_edges()
		return
	var parsed := parse_text_tool_calls(state.text, tools)
	if parsed.calls.is_empty():
		if int(state.emitted) < str(state.text).length():
			stream_event.emit({"type": "text", "text": str(state.text).substr(state.emitted)})
		return
	state.text = parsed.text
	for c in parsed.calls:
		_call_counter += 1
		var call := {"id": "ollama_call_%d_%d" % [Time.get_ticks_msec(), _call_counter], "name": c.name, "input": c.input}
		state.calls.append(call)
		stream_event.emit({"type": "tool_start", "id": call.id, "name": call.name})


func _assemble(state: Dictionary) -> Dictionary:
	var content: Array = []
	if state.text != "":
		content.append({"type": "text", "text": state.text})
	for c in state.calls:
		var block := {"type": "tool_use", "id": c.id, "name": c.name, "input": c.input}
		if c.has("_input_error"):
			block["_input_error"] = c._input_error
		content.append(block)
	return {"role": "assistant", "provider": id(), "model": str(config.get("model", "")), "content": content}


func fetch_models(tree: SceneTree) -> Dictionary:
	var r := await http_get_json(tree, join_url(str(config.get("base_url", "http://localhost:11434")), "/api/tags"), PackedStringArray())
	if not r.ok:
		return {"ok": false, "models": [], "error": r.error + " (is Ollama running?)"}
	var models: Array = []
	for m in r.data.get("models", []):
		models.append(str(m.get("name", "")))
	return {"ok": true, "models": models, "error": ""}
