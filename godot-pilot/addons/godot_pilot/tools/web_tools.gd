@tool
extends "tool_group.gd"
## Reading web pages, for models that have no web access of their own (OpenAI-compatible,
## Ollama). Claude subscription mode uses Claude Code's web tools and the Anthropic API uses
## Anthropic's server-side web search instead. Turned off by the "Web access" setting.

const Settings = preload("../settings.gd")
const HttpBase = preload("../agent/providers/provider_base.gd")

const MAX_BYTES := 2 * 1024 * 1024
const MAX_TEXT := 30000
const MAX_REDIRECTS := 5


func get_tools() -> Array:
	return [
		_tool("fetch_url", ToolBase.KIND_READ,
			"Fetch a web page (http/https) and return its readable text, e.g. Godot documentation, an asset's license page or an error message you are researching.",
			{"url": s_str("Full URL starting with https:// or http://.")},
			["url"], _fetch_url),
	]


func _fetch_url(args: Dictionary) -> Dictionary:
	if not bool(Settings.get_value("web_access")):
		return fail("Web access is turned off in GodotPilot settings.")
	var url := str(args.url).strip_edges()
	if HttpBase.parse_url(url).is_empty():
		return fail("Only http:// and https:// URLs can be fetched.")
	var host: String = HttpBase.parse_url(url).host
	if host in ["localhost", "127.0.0.1", "::1", "0.0.0.0"] or host.begins_with("192.168.") or host.begins_with("10.") or host.ends_with(".local"):
		return fail("Local network addresses are not fetched.")
	var http := HttpBase.new()
	var tree := plugin.get_tree()
	for hop in MAX_REDIRECTS + 1:
		var buf := PackedByteArray()
		var headers := PackedStringArray(["User-Agent: GodotPilot/0.5 (Godot editor plugin)", "Accept: text/html,text/plain,application/json;q=0.9,*/*;q=0.5"])
		var r: Dictionary = await http.http_stream(tree, HTTPClient.METHOD_GET, url, headers, "", func(chunk: PackedByteArray) -> void:
			if buf.size() < MAX_BYTES:
				buf.append_array(chunk))
		var status := int(r.status)
		if status in [301, 302, 303, 307, 308] and r.headers.has("location"):
			url = _resolve(url, str(r.headers.location))
			continue
		if not r.ok:
			return fail("Could not fetch %s: %s" % [url, r.error if r.error != "" else "HTTP %d" % status])
		var ctype := str(r.headers.get("content-type", ""))
		var raw := buf.get_string_from_utf8()
		var title := ""
		var text := raw
		if ctype.contains("html") or raw.strip_edges().begins_with("<"):
			title = _title(raw)
			text = html_to_text(raw)
		var truncated := text.length() > MAX_TEXT
		return ok({
			"url": url,
			"title": title,
			"content_type": ctype,
			"text": text.left(MAX_TEXT) + ("\n[truncated]" if truncated else ""),
		})
	return fail("Too many redirects.")


static func _resolve(base: String, location: String) -> String:
	if location.begins_with("http://") or location.begins_with("https://"):
		return location
	var u := HttpBase.parse_url(base)
	var origin := ("https://" if u.tls else "http://") + str(u.host)
	if location.begins_with("/"):
		return origin + location
	return base.get_base_dir() + "/" + location


static func _title(html: String) -> String:
	var m := RegEx.create_from_string("(?is)<title[^>]*>(.*?)</title>").search(html)
	return _entities(m.get_string(1)).strip_edges() if m != null else ""


## Rough HTML to text: drops scripts/styles, keeps paragraph and line breaks, decodes entities.
static func html_to_text(html: String) -> String:
	var s := html
	s = RegEx.create_from_string("(?is)<(script|style|noscript|svg|head)[^>]*>.*?</\\1>").sub(s, " ", true)
	s = RegEx.create_from_string("(?is)<!--.*?-->").sub(s, " ", true)
	s = RegEx.create_from_string("(?i)<br\\s*/?>").sub(s, "\n", true)
	s = RegEx.create_from_string("(?i)</(p|div|li|h[1-6]|tr|pre|section|article|blockquote)>").sub(s, "\n", true)
	s = RegEx.create_from_string("(?i)<li[^>]*>").sub(s, "\n- ", true)
	s = RegEx.create_from_string("(?s)<[^>]+>").sub(s, "", true)
	s = _entities(s)
	s = RegEx.create_from_string("[ \\t\\x{00A0}]+").sub(s, " ", true)
	s = RegEx.create_from_string("\\n\\s*\\n+").sub(s, "\n\n", true)
	return s.strip_edges()


static func _entities(s: String) -> String:
	return s.replace("&nbsp;", " ").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"") \
		.replace("&#39;", "'").replace("&apos;", "'").replace("&amp;", "&")


func group_title() -> String:
	return "Web"


func is_core() -> bool:
	return true
