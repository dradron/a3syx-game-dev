@tool
extends Node
## WebSocket JSON-RPC 2.0 server for the MCP bridge. Listens on 127.0.0.1 only.
##
## Protocol:
##   1. The client's first message must be {"jsonrpc":"2.0","id":1,"method":"auth","params":{"token":"..."}}.
##      Anything else, or a wrong token, closes the connection with code 4001.
##   2. Methods: ping, list_tools, call_tool {name, arguments}.
##
## Polling and tool execution happen in _process, i.e. on the editor's main thread,
## which is required because editor APIs are not thread-safe.

signal status_changed(status: String)

const Settings = preload("../settings.gd")
const JsonConvert = preload("../tools/json_convert.gd")
const AUTH_TIMEOUT_MS := 5000
const CLOSE_UNAUTHORIZED := 4001

var registry: RefCounted
var executor: RefCounted

var _server: TCPServer = null
var _clients: Array[Dictionary] = []  # { ws: WebSocketPeer, authed: bool, since: int, peer: String }
var _token := ""
var _port := 0
var _status := "stopped"


func setup(p_registry: RefCounted, p_executor: RefCounted) -> void:
	registry = p_registry
	executor = p_executor


func get_status() -> String:
	return _status


func is_listening() -> bool:
	return _server != null and _server.is_listening()


func client_count() -> int:
	var n := 0
	for c in _clients:
		if c.authed:
			n += 1
	return n


func start(port: int, token: String) -> Error:
	stop()
	_token = token
	_port = port
	_server = TCPServer.new()
	var err := _server.listen(port, "127.0.0.1")
	if err != OK:
		_server = null
		_set_status("error: port %d unavailable (%s)" % [port, error_string(err)])
		return err
	_write_discovery_file()
	_set_status("listening on 127.0.0.1:%d" % port)
	return OK


func stop() -> void:
	for c in _clients:
		c.ws.close(1001, "GodotPilot stopped")
	_clients.clear()
	if _server != null:
		_server.stop()
		_server = null
	if _port != 0:
		_remove_discovery_file()
	_set_status("stopped")


func _exit_tree() -> void:
	stop()


func _process(_delta: float) -> void:
	if _server == null:
		return
	while _server.is_connection_available():
		var tcp := _server.take_connection()
		var ws := WebSocketPeer.new()
		ws.inbound_buffer_size = 8 * 1024 * 1024
		ws.outbound_buffer_size = 32 * 1024 * 1024
		ws.max_queued_packets = 4096
		var err := ws.accept_stream(tcp)
		if err != OK:
			continue
		_clients.append({"ws": ws, "authed": false, "since": Time.get_ticks_msec(), "peer": "%s:%d" % [tcp.get_connected_host(), tcp.get_connected_port()]})
	var changed := false
	for c in _clients.duplicate():
		var ws: WebSocketPeer = c.ws
		ws.poll()
		match ws.get_ready_state():
			WebSocketPeer.STATE_OPEN:
				while ws.get_available_packet_count() > 0:
					var text := ws.get_packet().get_string_from_utf8()
					_handle(c, text)
			WebSocketPeer.STATE_CLOSED:
				_clients.erase(c)
				changed = true
				continue
		if not c.authed and Time.get_ticks_msec() - int(c.since) > AUTH_TIMEOUT_MS:
			ws.close(CLOSE_UNAUTHORIZED, "authentication timeout")
	if changed:
		_refresh_status()


func _handle(client: Dictionary, text: String) -> void:
	var msg: Variant = JSON.parse_string(text)
	if typeof(msg) != TYPE_DICTIONARY:
		_send(client, {"jsonrpc": "2.0", "id": null, "error": {"code": -32700, "message": "Parse error"}})
		return
	var id: Variant = msg.get("id")
	var method := str(msg.get("method", ""))
	var params: Variant = msg.get("params", {})
	if typeof(params) != TYPE_DICTIONARY:
		params = {}
	if not client.authed:
		if method == "auth" and _token != "" and _constant_time_equals(str(params.get("token", "")), _token):
			client.authed = true
			_reply(client, id, {"ok": true, "godot_version": Engine.get_version_info().string, "project": ProjectSettings.get_setting("application/config/name", "")})
			_refresh_status()
		else:
			_send(client, {"jsonrpc": "2.0", "id": id, "error": {"code": -32001, "message": "Unauthorized: send {method: 'auth', params: {token}} first with the token from GodotPilot settings."}})
			client.ws.close(CLOSE_UNAUTHORIZED, "unauthorized")
		return
	match method:
		"ping":
			_reply(client, id, {"pong": true, "project": ProjectSettings.get_setting("application/config/name", "")})
		"list_tools":
			_reply(client, id, {"tools": registry.list()})
		"call_tool":
			var tool_name := str(params.get("name", ""))
			var result: Dictionary = await executor.execute(tool_name, params.get("arguments", {}), "mcp")
			_reply(client, id, result)
		_:
			_send(client, {"jsonrpc": "2.0", "id": id, "error": {"code": -32601, "message": "Method not found: " + method}})


func _reply(client: Dictionary, id: Variant, result: Variant) -> void:
	_send(client, {"jsonrpc": "2.0", "id": id, "result": result})


func _send(client: Dictionary, payload: Dictionary) -> void:
	var ws: WebSocketPeer = client.ws
	if ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	ws.send_text(JsonConvert.stringify(payload))


static func _constant_time_equals(a: String, b: String) -> bool:
	var x := a.to_utf8_buffer()
	var y := b.to_utf8_buffer()
	var diff := x.size() ^ y.size()
	for i in mini(x.size(), y.size()):
		diff |= x[i] ^ y[i]
	return diff == 0


func _refresh_status() -> void:
	if _server == null:
		return
	var n := client_count()
	if n > 0:
		_set_status("client connected (%d) on 127.0.0.1:%d" % [n, _port])
	else:
		_set_status("listening on 127.0.0.1:%d" % _port)


func _set_status(s: String) -> void:
	if s == _status:
		return
	_status = s
	status_changed.emit(s)


# ---------------------------------------------------------------- discovery file

## Writes port + token to the user's config folder (outside the project) so the MCP server
## can connect without the token being pasted into a config file.
func _write_discovery_file() -> void:
	if not bool(Settings.get_value("bridge/write_token_file")):
		return
	DirAccess.make_dir_recursive_absolute(Settings.discovery_dir())
	var f := FileAccess.open(Settings.discovery_file(_port), FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify({
		"port": _port,
		"token": _token,
		"pid": OS.get_process_id(),
		"project": ProjectSettings.globalize_path("res://"),
	}, "  "))


func _remove_discovery_file() -> void:
	var path := Settings.discovery_file(_port)
	if not FileAccess.file_exists(path):
		return
	# Only remove the file if it still belongs to this editor process.
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(data) == TYPE_DICTIONARY and int(data.get("pid", -1)) == OS.get_process_id():
		DirAccess.remove_absolute(path)
