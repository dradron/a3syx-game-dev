@tool
extends "provider_base.gd"
## OpenAI-compatible Chat Completions (/chat/completions with tools and streaming).
## A configurable base URL makes this work with OpenAI, OpenRouter, LM Studio, vLLM, etc.


func id() -> String:
	return "openai"


func _headers() -> PackedStringArray:
	var h := PackedStringArray(["Content-Type: application/json", "Accept: text/event-stream"])
	var key := str(config.get("api_key", ""))
	if key != "":
		h.append("Authorization: Bearer " + key)
	if str(config.get("base_url", "")).contains("openrouter.ai"):
		h.append("X-Title: GodotPilot")
	return h


func build_body(system: String, messages: Array, tools: Array) -> Dictionary:
	var body := {
		"model": str(config.get("model", "")),
		"stream": true,
		"messages": [{"role": "system", "content": system}] + convert_messages(messages),
	}
	var api_tools: Array = []
	for t in tools:
		api_tools.append({"type": "function", "function": {"name": t.name, "description": t.description, "parameters": t.input_schema}})
	if not api_tools.is_empty():
		body["tools"] = api_tools
	var max_tokens := int(config.get("max_tokens", 0))
	if max_tokens > 0:
		# api.openai.com renamed the field; most compatible servers still use max_tokens.
		var key := "max_completion_tokens" if str(config.get("base_url", "")).contains("api.openai.com") else "max_tokens"
		body[key] = max_tokens
	if config.has("temperature"):
		body["temperature"] = float(config.temperature)
	return body


static func convert_messages(messages: Array) -> Array:
	var out: Array = []
	for m in messages:
		if m.role == "assistant":
			var msg := {"role": "assistant", "content": text_of(m.content)}
			var calls: Array = []
			for b in m.content:
				if b.get("type") == "tool_use":
					calls.append({"id": b.id, "type": "function", "function": {"name": b.name, "arguments": JsonConvert.stringify(b.get("input", {}))}})
			if not calls.is_empty():
				msg["tool_calls"] = calls
				if msg.content == "":
					msg.content = null
			if msg.content == "" and calls.is_empty():
				continue
			out.append(msg)
			continue
		# User turn: tool results become "tool" messages (which must directly follow the
		# assistant's tool_calls); text and images follow as one user message.
		var parts: Array = []
		for b in m.content:
			match b.get("type", ""):
				"tool_result":
					var text := str(b.get("content", ""))
					if b.get("is_error", false):
						text = "ERROR: " + text
					out.append({"role": "tool", "tool_call_id": b.tool_use_id, "content": text if text != "" else "(no output)"})
					for img in b.get("images", []):
						parts.append({"type": "text", "text": "Image returned by the tool call %s:" % b.tool_use_id})
						parts.append({"type": "image_url", "image_url": {"url": "data:%s;base64,%s" % [img.get("mime_type", "image/png"), img.data]}})
				"text":
					if str(b.get("text", "")) != "":
						parts.append({"type": "text", "text": b.text})
				"image":
					parts.append({"type": "image_url", "image_url": {"url": "data:%s;base64,%s" % [b.get("media_type", "image/png"), b.data]}})
		if parts.is_empty():
			continue
		var only_text := parts.all(func(p: Dictionary) -> bool: return p.type == "text")
		if only_text:
			var texts := PackedStringArray()
			for p in parts:
				texts.append(p.text)
			out.append({"role": "user", "content": "\n\n".join(texts)})
		else:
			out.append({"role": "user", "content": parts})
	return out


func send(tree: SceneTree, system: String, messages: Array, tools: Array) -> Dictionary:
	_cancelled = false
	if str(config.get("model", "")) == "":
		return result_error("No model is set for the OpenAI-compatible provider. Choose one in GodotPilot settings.")
	var url := join_url(str(config.get("base_url", "https://api.openai.com/v1")), "/chat/completions")
	var state := {"text": "", "calls": {}, "finish": "", "error": "", "streamed": false, "done": false}
	var lines := LineBuffer.new()
	var on_chunk := func(bytes: PackedByteArray) -> void:
		for line in lines.feed(bytes):
			_line(line, state)
	var r := await http_stream(tree, HTTPClient.METHOD_POST, url, _headers(), JsonConvert.stringify(build_body(system, messages, tools)), on_chunk)
	_line(lines.flush(), state)
	var message := _assemble(state)
	if r.cancelled:
		var res := result_error("Cancelled")
		res.cancelled = true
		res.message = message
		res.streamed = state.streamed
		return res
	if not r.ok:
		if r.status == 0:
			return result_error(r.error, 0, true)
		return http_error(r.status, r.body, r.headers)
	if state.error != "":
		var res2 := result_error("Stream error: " + state.error)
		res2.streamed = state.streamed
		return res2
	var stop := "tool_use" if not state.calls.is_empty() else ("max_tokens" if state.finish == "length" else "end_turn")
	return result_ok(message, stop)


func _line(line: String, state: Dictionary) -> void:
	line = line.strip_edges()
	if not line.begins_with("data:"):
		return
	var payload := line.substr(5).strip_edges()
	if payload == "[DONE]":
		state.done = true
		return
	var ev: Variant = JSON.parse_string(payload)
	if typeof(ev) != TYPE_DICTIONARY:
		return
	if ev.has("error"):
		var e: Variant = ev.error
		state.error = str(e.get("message", e)) if typeof(e) == TYPE_DICTIONARY else str(e)
		return
	var choices: Array = ev.get("choices", [])
	if choices.is_empty():
		return
	var choice: Dictionary = choices[0]
	var delta: Dictionary = choice.get("delta", {}) if typeof(choice.get("delta")) == TYPE_DICTIONARY else {}
	var content: Variant = delta.get("content")
	if typeof(content) == TYPE_STRING and content != "":
		state.text += content
		state.streamed = true
		stream_event.emit({"type": "text", "text": content})
	for tc in delta.get("tool_calls", []) if typeof(delta.get("tool_calls")) == TYPE_ARRAY else []:
		var idx := int(tc.get("index", state.calls.size()))
		if not state.calls.has(idx):
			state.calls[idx] = {"id": "", "name": "", "args": ""}
		var call: Dictionary = state.calls[idx]
		if tc.get("id") != null and str(tc.get("id", "")) != "":
			call.id = str(tc.id)
		var fn: Dictionary = tc.get("function", {}) if typeof(tc.get("function")) == TYPE_DICTIONARY else {}
		if fn.get("name") != null and str(fn.get("name", "")) != "":
			var was_empty: bool = call.name == ""
			call.name += str(fn.name)
			if was_empty:
				state.streamed = true
				stream_event.emit({"type": "tool_start", "id": call.id, "name": call.name})
		if fn.get("arguments") != null:
			call.args += str(fn.arguments)
	var finish: Variant = choice.get("finish_reason")
	if finish != null:
		state.finish = str(finish)


func _assemble(state: Dictionary) -> Dictionary:
	var content: Array = []
	if state.text != "":
		content.append({"type": "text", "text": state.text})
	var keys: Array = state.calls.keys()
	keys.sort()
	for k in keys:
		var c: Dictionary = state.calls[k]
		var block := {"type": "tool_use", "id": c.id if c.id != "" else "call_%d_%d" % [Time.get_ticks_msec(), k], "name": c.name, "input": {}}
		var raw: String = c.args
		if raw.strip_edges() != "":
			var json := JSON.new()
			if json.parse(raw) == OK and typeof(json.data) == TYPE_DICTIONARY:
				block.input = json.data
			else:
				block["_input_error"] = "INVALID_JSON: the tool arguments were not valid JSON. Raw start: " + raw.left(200)
		content.append(block)
	return {"role": "assistant", "provider": id(), "model": str(config.get("model", "")), "content": content}


func fetch_models(tree: SceneTree) -> Dictionary:
	var url := join_url(str(config.get("base_url", "https://api.openai.com/v1")), "/models")
	var h := PackedStringArray()
	if str(config.get("api_key", "")) != "":
		h.append("Authorization: Bearer " + str(config.api_key))
	var r := await http_get_json(tree, url, h)
	if not r.ok:
		return {"ok": false, "models": [], "error": r.error}
	var models: Array = []
	for m in r.data.get("data", []):
		models.append(str(m.get("id", "")))
	models.sort()
	return {"ok": true, "models": models, "error": ""}
