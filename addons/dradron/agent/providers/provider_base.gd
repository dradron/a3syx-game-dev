@tool
extends RefCounted
## Base class for LLM providers.
##
## Conversation format (provider-neutral, Anthropic-shaped):
##   { "role": "user", "content": [ blocks ] }
##     blocks: {type:"text", text} | {type:"image", media_type, data}
##             | {type:"tool_result", tool_use_id, content: String, is_error: bool, images: [{data, mime_type}]}
##   { "role": "assistant", "provider": "<id>", "content": [ blocks ] }
##     blocks: {type:"text", text} | {type:"tool_use", id, name, input}
##             plus provider-specific blocks (e.g. Anthropic "thinking") replayed verbatim to the
##             provider that produced them. Keys starting with "_" are local-only.
##
## send() streams the reply and emits `stream_event` as it arrives:
##   {type:"text", text} | {type:"thinking"} | {type:"tool_start", id, name}
## and returns:
##   { ok, message, stop_reason, error, status, retryable, retry_after, streamed, cancelled }

const JsonConvert = preload("../../tools/json_convert.gd")

signal stream_event(event: Dictionary)

const CONNECT_TIMEOUT_MS := 30000
const IDLE_TIMEOUT_MS := 180000
## A local model can take minutes before its first word: loading into memory, then reading a
## long request partly on the CPU. It is slow, not stuck, so it gets much longer.
const LOCAL_IDLE_TIMEOUT_MS := 600000


func idle_timeout_ms() -> int:
	return LOCAL_IDLE_TIMEOUT_MS if bool(config.get("local", false)) else IDLE_TIMEOUT_MS

var config: Dictionary = {}
var _cancelled := false
var _client: HTTPClient = null


func _init(p_config: Dictionary = {}) -> void:
	config = p_config


func id() -> String:
	return "base"


func cancel() -> void:
	_cancelled = true
	if _client != null:
		_client.close()


## Override.
func send(_tree: SceneTree, _system: String, _messages: Array, _tools: Array) -> Dictionary:
	return result_error("not implemented")


## Override: returns { ok, models: Array[String], error }.
func fetch_models(_tree: SceneTree) -> Dictionary:
	return {"ok": true, "models": [], "error": ""}


# ---------------------------------------------------------------- results

static func result_ok(message: Dictionary, stop_reason: String) -> Dictionary:
	return {"ok": true, "message": message, "stop_reason": stop_reason, "error": "", "status": 200,
		"retryable": false, "retry_after": 0.0, "streamed": true, "cancelled": false}


static func result_error(msg: String, status: int = 0, retryable: bool = false, retry_after: float = 0.0) -> Dictionary:
	return {"ok": false, "message": {}, "stop_reason": "", "error": msg, "status": status,
		"retryable": retryable, "retry_after": retry_after, "streamed": false, "cancelled": false}


## Builds an error result from an HTTP status and response body.
static func http_error(status: int, body: String, headers: Dictionary) -> Dictionary:
	var detail := body.strip_edges()
	var parsed: Variant = JSON.parse_string(body)
	if typeof(parsed) == TYPE_DICTIONARY:
		var e: Variant = parsed.get("error")
		if typeof(e) == TYPE_DICTIONARY:
			detail = str(e.get("message", detail))
		elif typeof(e) == TYPE_STRING:
			detail = e
	var retry_after := 0.0
	if headers.has("retry-after") and str(headers["retry-after"]).is_valid_float():
		retry_after = str(headers["retry-after"]).to_float()
	var retryable := status == 429 or status == 408 or status >= 500
	var hint := ""
	match status:
		401: hint = " Check the API key in Dradron settings."
		403: hint = " The key may not have access to this model."
		404: hint = " Check the base URL and model name."
	var res := result_error("HTTP %d: %s%s" % [status, detail.left(800), hint], status, retryable, retry_after)
	# A usage or rate limit: the run can continue by itself once it resets. Not for an account
	# that is out of credit or quota, which waiting does not fix.
	var no_credit := RegEx.create_from_string("(?i)insufficient_quota|billing|credit balance|payment").search(detail) != null
	if status == 429 and not no_credit:
		res["limit"] = {"resets_at": reset_time(headers), "kind": ""}
	return res


## When a rate limit resets (Unix time), from the response headers: retry-after (seconds),
## retry-after-ms, Anthropic's anthropic-ratelimit-*-reset (RFC 3339) and OpenAI-style
## x-ratelimit-reset-* ("1s", "6m0s", "1h2m3.5s"). The latest one wins; 0 when none is given.
static func reset_time(headers: Dictionary, now: float = -1.0) -> int:
	if now < 0.0:
		now = Time.get_unix_time_from_system()
	var wait := 0.0
	for key: String in headers:
		var v := str(headers[key]).strip_edges()
		if key == "retry-after" and v.is_valid_float():
			wait = maxf(wait, v.to_float())
		elif key == "retry-after-ms" and v.is_valid_float():
			wait = maxf(wait, v.to_float() / 1000.0)
		elif key.begins_with("anthropic-ratelimit-") and key.ends_with("-reset"):
			var stamp := v.get_slice(".", 0).trim_suffix("Z").replace(" ", "T")
			var at := Time.get_unix_time_from_datetime_string(stamp)
			if at > 0:
				wait = maxf(wait, at - now)
		elif key.begins_with("x-ratelimit-reset"):
			wait = maxf(wait, duration_seconds(v))
	return int(ceil(now + wait)) if wait > 0.0 else 0


## "1h2m3.5s" / "6m0s" / "250ms" / "20" -> seconds.
static func duration_seconds(text: String) -> float:
	if text.is_valid_float():
		return text.to_float()
	var total := 0.0
	for m in RegEx.create_from_string("([0-9.]+)(ms|h|m|s)").search_all(text):
		var n := m.get_string(1).to_float()
		match m.get_string(2):
			"h": total += n * 3600.0
			"m": total += n * 60.0
			"s": total += n
			"ms": total += n / 1000.0
	return total


# ---------------------------------------------------------------- HTTP

## POSTs `body` and feeds the response body to `on_chunk(bytes)` as it arrives (2xx only).
## Returns { ok, status, headers, body, error, cancelled }. `body` holds non-2xx responses.
func http_stream(tree: SceneTree, method: int, url: String, headers: PackedStringArray, body: String, on_chunk: Callable) -> Dictionary:
	var out := {"ok": false, "status": 0, "headers": {}, "body": "", "error": "", "cancelled": false}
	var u := parse_url(url)
	if u.is_empty():
		out.error = "Invalid URL: " + url
		return out
	_client = HTTPClient.new()
	var client := _client
	var tls: TLSOptions = TLSOptions.client() if u.tls else null
	# "localhost" can resolve to IPv6 (::1) first, while local servers such as Ollama listen on
	# 127.0.0.1 only; Godot does not fall back, so connect to 127.0.0.1 directly.
	var host: String = "127.0.0.1" if str(u.host).to_lower() == "localhost" else str(u.host)
	var err := client.connect_to_host(host, u.port, tls)
	if err != OK:
		out.error = "Cannot connect to %s: %s" % [u.host, error_string(err)]
		return out
	var started := Time.get_ticks_msec()
	while client.get_status() in [HTTPClient.STATUS_RESOLVING, HTTPClient.STATUS_CONNECTING]:
		client.poll()
		if _cancelled:
			return _cancelled_result(out)
		if Time.get_ticks_msec() - started > CONNECT_TIMEOUT_MS:
			out.error = "Timed out connecting to " + u.host
			return out
		await tree.process_frame
	if client.get_status() != HTTPClient.STATUS_CONNECTED:
		out.error = "Could not connect to %s (status %d). Is the server running and the URL correct?" % [u.host, client.get_status()]
		return out
	err = client.request(method, u.path, headers, body)
	if err != OK:
		out.error = "Request failed: " + error_string(err)
		return out
	var asked := Time.get_ticks_msec()
	while client.get_status() == HTTPClient.STATUS_REQUESTING:
		client.poll()
		if _cancelled:
			return _cancelled_result(out)
		if Time.get_ticks_msec() - asked > idle_timeout_ms():
			out.error = "No answer from %s within %d s" % [u.host, idle_timeout_ms() / 1000]
			client.close()
			return out
		await tree.process_frame
	if not client.has_response():
		out.error = "No response from %s (status %d)" % [u.host, client.get_status()]
		return out
	out.status = client.get_response_code()
	var raw_headers := client.get_response_headers_as_dictionary()
	for k in raw_headers:
		out.headers[str(k).to_lower()] = raw_headers[k]
	var success: bool = out.status >= 200 and out.status < 300
	var error_body := PackedByteArray()
	var last_data := Time.get_ticks_msec()
	while client.get_status() == HTTPClient.STATUS_BODY:
		client.poll()
		var got_any := false
		while not _cancelled and client.get_status() == HTTPClient.STATUS_BODY:
			var chunk := client.read_response_body_chunk()
			if chunk.is_empty():
				break
			got_any = true
			if success:
				on_chunk.call(chunk)
			else:
				error_body.append_array(chunk)
		if _cancelled:
			return _cancelled_result(out)
		if got_any:
			last_data = Time.get_ticks_msec()
		elif Time.get_ticks_msec() - last_data > idle_timeout_ms():
			out.error = "The response stream stalled for %d s" % (idle_timeout_ms() / 1000)
			client.close()
			return out
		else:
			await tree.process_frame
	client.close()
	_client = null
	out.body = error_body.get_string_from_utf8()
	out.ok = success
	return out


func _cancelled_result(out: Dictionary) -> Dictionary:
	if _client != null:
		_client.close()
		_client = null
	out.cancelled = true
	out.error = "Cancelled"
	return out


## Simple GET returning parsed JSON, used for model lists.
func http_get_json(tree: SceneTree, url: String, headers: PackedStringArray) -> Dictionary:
	var buf := PackedByteArray()
	var r := await http_stream(tree, HTTPClient.METHOD_GET, url, headers, "", func(c: PackedByteArray) -> void: buf.append_array(c))
	if not r.ok:
		if r.error != "":
			return {"ok": false, "data": null, "error": r.error}
		return {"ok": false, "data": null, "error": http_error(r.status, r.body, r.headers).error}
	var data: Variant = JSON.parse_string(buf.get_string_from_utf8())
	return {"ok": data != null, "data": data, "error": "" if data != null else "Invalid JSON response"}


## Returns { tls, host, port, path } or {} if the URL is not http(s).
static func parse_url(url: String) -> Dictionary:
	var tls := url.begins_with("https://")
	if not tls and not url.begins_with("http://"):
		return {}
	var rest := url.substr(8 if tls else 7)
	var slash := rest.find("/")
	var hostport := rest if slash == -1 else rest.substr(0, slash)
	var path := "/" if slash == -1 else rest.substr(slash)
	var port := 443 if tls else 80
	var colon := hostport.rfind(":")
	if colon != -1 and hostport.substr(colon + 1).is_valid_int():
		port = hostport.substr(colon + 1).to_int()
		hostport = hostport.substr(0, colon)
	if hostport == "":
		return {}
	return {"tls": tls, "host": hostport, "port": port, "path": path}


static func join_url(base: String, path: String) -> String:
	return base.trim_suffix("/") + path


# ---------------------------------------------------------------- helpers for subclasses

## Splits a byte stream into text lines without breaking multi-byte UTF-8 characters.
class LineBuffer:
	var _buf := PackedByteArray()

	func feed(bytes: PackedByteArray) -> PackedStringArray:
		_buf.append_array(bytes)
		var lines := PackedStringArray()
		var start := 0
		var i := _buf.find(10)
		while i != -1:
			lines.append(_buf.slice(start, i).get_string_from_utf8().trim_suffix("\r"))
			start = i + 1
			i = _buf.find(10, start)
		_buf = _buf.slice(start)
		return lines

	func flush() -> String:
		var s := _buf.get_string_from_utf8().trim_suffix("\r")
		_buf = PackedByteArray()
		return s


## Merges consecutive messages with the same role (APIs expect alternation).
static func merge_roles(messages: Array) -> Array:
	var out: Array = []
	for m in messages:
		if not out.is_empty() and out[-1].role == m.role:
			var merged: Dictionary = out[-1].duplicate()
			merged.content = (out[-1].content as Array) + (m.content as Array)
			out[-1] = merged
		else:
			out.append(m)
	return out


static func text_of(blocks: Array) -> String:
	var parts := PackedStringArray()
	for b in blocks:
		if b.get("type") == "text" and str(b.get("text", "")) != "":
			parts.append(b.text)
	return "\n\n".join(parts)


## Strips local-only keys (prefixed with "_") from a block before sending it.
static func clean_block(block: Dictionary) -> Dictionary:
	var out := {}
	for k in block:
		if not str(k).begins_with("_"):
			out[k] = block[k]
	return out


# ---------------------------------------------------------------- tool calls written as text
# Local models sometimes write a tool call into their reply instead of returning it as a tool
# call (Ollama's parser then misses it and the reply looks finished). These are recognised and
# turned into real tool calls; only names of tools that were offered are accepted.

## Where a text tool call starts in `text`, or -1.
static func text_call_start(text: String) -> int:
	var best := -1
	for marker in ["<tool_call", "<function="]:
		var i := text.find(marker)
		if i != -1 and (best == -1 or i < best):
			best = i
	return best


## Returns {text: the reply without the tool calls, calls: [{name, input}]}.
static func parse_text_tool_calls(text: String, tools: Array) -> Dictionary:
	var schemas := {}
	for t in tools:
		schemas[str(t.name)] = t.get("input_schema", {})
	var calls: Array = []
	# Qwen3-Coder style: <function=name> <parameter=key>value</parameter> ... </function>
	var fn_re := RegEx.create_from_string("(?s)<function=([A-Za-z0-9_-]+)>(.*?)(?:</function>|$)")
	var param_re := RegEx.create_from_string("(?s)<parameter=([A-Za-z0-9_-]+)>(.*?)(?:</parameter>|(?=<parameter=)|$)")
	for m in fn_re.search_all(text):
		var name := m.get_string(1)
		if not schemas.has(name):
			continue
		var props: Dictionary = schemas[name].get("properties", {})
		var input := {}
		for pm in param_re.search_all(m.get_string(2)):
			var key := pm.get_string(1)
			input[key] = _text_param_value(pm.get_string(2), props.get(key, {}))
		calls.append({"name": name, "input": input})
	# Hermes / Qwen JSON style: <tool_call>{"name": ..., "arguments": {...}}</tool_call>
	if calls.is_empty():
		var json_re := RegEx.create_from_string("(?s)<tool_call>[ \t\r\n]*([{].*?[}])[ \t\r\n]*(?:</tool_call>|$)")
		for m in json_re.search_all(text):
			var c := _json_call(m.get_string(1), schemas)
			if not c.is_empty():
				calls.append(c)
	var cut := text_call_start(text)
	# A reply that is nothing but a JSON tool call (optionally in a ```json block).
	if calls.is_empty():
		var body := text.strip_edges().trim_prefix("```json").trim_prefix("```").trim_suffix("```").strip_edges()
		if body.begins_with("{") and body.ends_with("}"):
			var c2 := _json_call(body, schemas)
			if not c2.is_empty():
				calls.append(c2)
				cut = 0
	if calls.is_empty():
		return {"text": text, "calls": []}
	return {"text": text.substr(0, cut).strip_edges() if cut >= 0 else text, "calls": calls}


static func _json_call(json_text: String, schemas: Dictionary) -> Dictionary:
	var d: Variant = JSON.parse_string(json_text)
	if typeof(d) != TYPE_DICTIONARY or not schemas.has(str(d.get("name", ""))):
		return {}
	var args: Variant = d.get("arguments", d.get("parameters", {}))
	if typeof(args) == TYPE_STRING:
		args = JSON.parse_string(args)
	return {"name": str(d.name), "input": args if typeof(args) == TYPE_DICTIONARY else {}}


## A <parameter> value as the tool expects it: text stays text, anything else is read as JSON.
static func _text_param_value(raw: String, prop: Dictionary) -> Variant:
	var v := raw.trim_prefix("\n").trim_suffix("\n")
	var kind := str(prop.get("type", "string"))
	if kind == "string":
		return v
	var parsed: Variant = JSON.parse_string(v.strip_edges())
	if parsed == null and v.strip_edges() != "null":
		return v.strip_edges()
	if kind == "integer" and typeof(parsed) == TYPE_FLOAT:
		return int(parsed)
	return parsed
