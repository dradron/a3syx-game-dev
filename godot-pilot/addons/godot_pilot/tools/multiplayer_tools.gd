@tool
extends "tool_group.gd"
## High-level multiplayer setup: MultiplayerSpawner and MultiplayerSynchronizer nodes (with
## their SceneReplicationConfig), and a ready-to-use network manager autoload script.
## Node edits are one undo step each; the network manager script and its autoload are one
## undo step together.

const REPLICATION_MODES := ["sync", "watch", "spawn"]


func get_tools() -> Array:
	return [
		_tool("setup_multiplayer_spawner", ToolBase.KIND_WRITE,
			"Add a MultiplayerSpawner to the edited scene. It replicates instances of the listed scenes that the server adds under spawn_path to every client.",
			{
				"parent": s_str("Node to add the spawner under (default: scene root)."),
				"spawn_path": s_str("Node (path from the scene root) the spawned instances are added to (default: parent)."),
				"scenes": s_arr("res:// .tscn files that may be spawned, e.g. [\"res://player.tscn\"]."),
				"spawn_limit": s_int("Maximum spawned nodes, 0 = unlimited (default 0)."),
				"name": s_str("Name of the new node (default \"MultiplayerSpawner\")."),
			},
			[], _setup_spawner),
		_tool("setup_multiplayer_synchronizer", ToolBase.KIND_WRITE,
			"Add a MultiplayerSynchronizer under a node and fill its replication config. Each property is \"position\" (on the synced node) or \"Sprite2D:modulate\" (on a child), or {\"property\": ..., \"mode\": \"sync\"|\"watch\"|\"spawn\"}: sync sends every interval, watch sends on change, spawn only when spawned.",
			{
				"path": s_str("Node whose properties are synchronized (default: scene root)."),
				"properties": s_arr("Properties to replicate, e.g. [\"position\", \"velocity\"].", {}),
				"root_path": s_str("Node property paths are relative to, as a path from the scene root (default: the synced node)."),
				"replication_interval": s_num("Seconds between sync updates, 0 = every network frame (default 0)."),
				"delta_interval": s_num("Seconds between watch (on change) updates, 0 = every network frame (default 0)."),
				"visibility": s_enum("public: visible to all peers (default); private: only peers you enable with set_visibility_for.", ["public", "private"]),
				"default_mode": s_enum("Mode for plain property names (default sync).", REPLICATION_MODES),
			},
			["properties"], _setup_synchronizer),
		_tool("create_network_manager", ToolBase.KIND_WRITE,
			"Write a commented network manager script (host(), join(address), leave(), player list and peer connected/disconnected signals) and register it as an autoload. Undoable.",
			{
				"path": s_str("res:// path of the .gd file (default res://network/network_manager.gd)."),
				"autoload": s_bool("Register it as an autoload (default true)."),
				"autoload_name": s_str("Autoload name (default \"Network\")."),
				"transport": s_enum("ENet (UDP, desktop/mobile) or WebSocket (works on web exports). Default enet.", ["enet", "websocket"]),
				"port": s_int("Port (default 7000)."),
				"max_clients": s_int("Maximum connected clients (default 8)."),
				"overwrite": s_bool("Replace an existing file (default false)."),
			},
			[], _create_network_manager),
	]


# ---------------------------------------------------------------- helpers

## Path from `from` (a node that will be a child of `parent`) to `target`.
static func _path_from_child(parent: Node, target: Node) -> NodePath:
	if target == parent:
		return NodePath("..")
	return NodePath("../" + str(parent.get_path_to(target)))


func _add_node_undoable(action: String, parent: Node, node: Node) -> void:
	var root := scene_root()
	var ur := undo_redo()
	ur.create_action("GodotPilot: " + action, UndoRedo.MERGE_DISABLE, root)
	ur.add_do_method(parent, "add_child", node, true)
	ur.add_do_method(node, "set_owner", root)
	ur.add_do_reference(node)
	ur.add_undo_method(parent, "remove_child", node)
	ur.commit_action()


# ---------------------------------------------------------------- spawner

func _setup_spawner(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var parent_path := str(args.get("parent", ""))
	var parent := find_node(parent_path)
	if parent == null:
		return node_not_found(parent_path)
	var target := parent
	if args.has("spawn_path") and str(args.spawn_path) != "":
		target = find_node(str(args.spawn_path))
		if target == null:
			return node_not_found(str(args.spawn_path))
	var spawn_limit := int(args.get("spawn_limit", 0))
	if spawn_limit < 0:
		return fail("spawn_limit must be 0 or more.")
	var scenes: Array = []
	for s in args.get("scenes", []):
		var p := str(s)
		var err := check_path(p)
		if err != "":
			return fail(err)
		if not p.get_extension() in ["tscn", "scn"] or not ResourceLoader.exists(p):
			return fail("Spawnable scene not found: %s (must be an existing .tscn)." % p)
		if not p in scenes:
			scenes.append(p)
	var spawner := MultiplayerSpawner.new()
	spawner.name = str(args.get("name", "MultiplayerSpawner")).validate_node_name()
	if str(spawner.name) == "":
		spawner.name = "MultiplayerSpawner"
	spawner.spawn_path = _path_from_child(parent, target)
	spawner.spawn_limit = spawn_limit
	for p: String in scenes:
		spawner.add_spawnable_scene(p)
	_add_node_undoable("Add MultiplayerSpawner", parent, spawner)
	var result := {
		"node_path": node_path(spawner),
		"spawn_path": str(spawner.spawn_path),
		"spawns_into": node_path(target),
		"scenes": scenes,
		"spawn_limit": spawn_limit,
		"note": "On the server, add instances of these scenes as children of %s (with add_child(node, true)); clients get them automatically." % (node_path(target) if node_path(target) != "." else "the scene root"),
	}
	if scenes.is_empty():
		result["warning"] = "No spawnable scenes yet; nothing will replicate until you add some."
	return ok(result)


# ---------------------------------------------------------------- synchronizer

func _setup_synchronizer(args: Dictionary) -> Dictionary:
	var root := scene_root()
	if root == null:
		return no_scene_error()
	var node_path_str := str(args.get("path", ""))
	var node := find_node(node_path_str)
	if node == null:
		return node_not_found(node_path_str)
	var base := node
	if args.has("root_path") and str(args.root_path) != "":
		base = find_node(str(args.root_path))
		if base == null:
			return node_not_found(str(args.root_path))
	var default_mode := str(args.get("default_mode", "sync"))
	if not default_mode in REPLICATION_MODES:
		return fail("default_mode must be sync, watch or spawn.")
	var props: Array = args.get("properties", [])
	if props.is_empty():
		return fail("Pass at least one property, e.g. [\"position\"].")
	var config := SceneReplicationConfig.new()
	var added: Array = []
	for entry in props:
		var prop_text := ""
		var mode := default_mode
		if typeof(entry) == TYPE_DICTIONARY:
			prop_text = str(entry.get("property", ""))
			mode = str(entry.get("mode", default_mode))
		else:
			prop_text = str(entry)
		if not mode in REPLICATION_MODES:
			return fail("Mode for '%s' must be sync, watch or spawn." % prop_text)
		var parsed := _parse_property(base, prop_text)
		if parsed.has("error"):
			return fail(parsed.error)
		var path: NodePath = parsed.path
		if config.has_property(path):
			continue
		config.add_property(path)
		config.property_set_spawn(path, true)
		if config.has_method("property_set_replication_mode"):
			var rm: int = SceneReplicationConfig.REPLICATION_MODE_ALWAYS
			if mode == "watch":
				rm = SceneReplicationConfig.REPLICATION_MODE_ON_CHANGE
			elif mode == "spawn":
				rm = SceneReplicationConfig.REPLICATION_MODE_NEVER
			config.call("property_set_replication_mode", path, rm)
		added.append({"property": str(path), "mode": mode})
	var interval := float(args.get("replication_interval", 0.0))
	var delta_interval := float(args.get("delta_interval", 0.0))
	if interval < 0.0 or delta_interval < 0.0:
		return fail("Intervals must be 0 or more seconds.")
	var sync := MultiplayerSynchronizer.new()
	sync.name = "MultiplayerSynchronizer"
	sync.root_path = _path_from_child(node, base)
	sync.replication_config = config
	sync.replication_interval = interval
	sync.delta_interval = delta_interval
	sync.public_visibility = str(args.get("visibility", "public")) != "private"
	_add_node_undoable("Add MultiplayerSynchronizer", node, sync)
	return ok({
		"node_path": node_path(sync),
		"root_path": str(sync.root_path),
		"properties": added,
		"replication_interval": interval,
		"public_visibility": sync.public_visibility,
		"note": "Only the multiplayer authority sends updates. For a player owned by a client, call set_multiplayer_authority(peer_id) on %s when it spawns." % node.name,
	})


## "position" -> ".:position"; "Sprite2D:modulate" -> "Sprite2D:modulate". Checks that the node
## and property exist (relative to `base`).
static func _parse_property(base: Node, text: String) -> Dictionary:
	var t := text.strip_edges()
	if t == "":
		return {"error": "Empty property name."}
	var node_part := "."
	var prop_part := t
	var colon := t.find(":")
	if colon != -1:
		node_part = t.substr(0, colon)
		prop_part = t.substr(colon + 1)
		if node_part == "":
			node_part = "."
	var target := base.get_node_or_null(NodePath(node_part))
	if target == null:
		return {"error": "No node '%s' under %s for property '%s'." % [node_part, base.name, t]}
	var top := prop_part.get_slice(":", 0)
	var found := false
	for p in target.get_property_list():
		if str(p.name) == top:
			found = true
			break
	if not found:
		return {"error": "%s (%s) has no property '%s'." % [target.name, target.get_class(), top]}
	return {"path": NodePath(node_part + ":" + prop_part)}


# ---------------------------------------------------------------- network manager

func _create_network_manager(args: Dictionary) -> Dictionary:
	var path := str(args.get("path", "res://network/network_manager.gd"))
	var err := check_path(path, true)
	if err != "":
		return fail(err)
	if path.get_extension() != "gd":
		return fail("path must end with .gd")
	if FileAccess.file_exists(path) and not args.get("overwrite", false):
		return fail("%s already exists. Pass overwrite=true to replace it." % path)
	var transport := str(args.get("transport", "enet"))
	if not transport in ["enet", "websocket"]:
		return fail("transport must be enet or websocket.")
	var port := int(args.get("port", 7000))
	if port < 1 or port > 65535:
		return fail("port must be between 1 and 65535.")
	var max_clients := int(args.get("max_clients", 8))
	if max_clients < 1 or max_clients > 4095:
		return fail("max_clients must be between 1 and 4095.")
	var autoload: bool = args.get("autoload", true)
	var name := str(args.get("autoload_name", "Network"))
	if autoload:
		if not name.is_valid_identifier():
			return fail("'%s' is not a valid autoload name." % name)
		if ClassDB.class_exists(name) or Engine.has_singleton(name):
			return fail("'%s' would hide a built-in class or singleton." % name)
		if ProjectSettings.has_setting("autoload/" + name):
			return fail("An autoload named '%s' already exists (%s)." % [name, ProjectSettings.get_setting("autoload/" + name)])
	var source := build_network_script(transport, port, max_clients, name if autoload else "")
	var before := snapshot([path])
	var previous := read_text(path)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var werr := _store_text(path, source)
	if werr != OK:
		return fail("Writing %s failed: %s" % [path, error_string(werr)])
	sync_after_write(path, source, previous)
	# The autoload is set through ProjectSettings ("*" = global singleton) so file and
	# autoload are one undo step; the editor's autoload API would record its own action.
	var key := "autoload/" + name
	var value := "*" + path
	if autoload:
		ProjectSettings.set_setting(key, value)
		ProjectSettings.save()
	var after := snapshot([path])
	var ur := undo_redo()
	ur.create_action("GodotPilot: Create network manager")
	ur.add_do_method(self, "_restore_files", after)
	if autoload:
		ur.add_do_method(ProjectSettings, "set_setting", key, value)
		ur.add_do_method(ProjectSettings, "save")
		ur.add_undo_method(ProjectSettings, "set_setting", key, null)
		ur.add_undo_method(ProjectSettings, "save")
	ur.add_undo_method(self, "_restore_files", before)
	ur.commit_action(false)
	var who := name if autoload else "the node using this script"
	return ok({
		"path": path,
		"autoload": name if autoload else "",
		"transport": transport,
		"port": port,
		"max_clients": max_clients,
		"next_steps": [
			"Host: %s.host() (e.g. from a Host button)." % who,
			"Join: %s.join(\"127.0.0.1\") from another instance (Debug > Customize Run Instances runs several)." % who,
			"Add a MultiplayerSpawner (setup_multiplayer_spawner) for players and a MultiplayerSynchronizer (setup_multiplayer_synchronizer) for their position.",
			"Spawn a player per peer on the server in the player_connected handler.",
		],
	})


static func build_network_script(transport: String, port: int, max_clients: int, autoload_name: String) -> String:
	var ws := transport == "websocket"
	var usage := autoload_name if autoload_name != "" else "this node"
	var lines: Array[String] = [
		"extends Node",
		"## Network manager: hosts or joins a game using Godot's high-level multiplayer API over %s." % ("WebSocket" if ws else "ENet"),
		"##",
		"## Usage (%s):" % ("autoload \"" + autoload_name + "\"" if autoload_name != "" else "attach to a node"),
		"##   %s.host()               # start a server on DEFAULT_PORT (the host is peer 1)" % usage,
		"##   %s.join(\"127.0.0.1\")    # connect to a server" % usage,
		"##   %s.leave()              # disconnect" % usage,
		"## Listen to player_connected / player_disconnected to spawn or remove players.",
		"",
		"## Emitted on every peer when a peer (including the host) joins. On the host, also for itself.",
		"signal player_connected(peer_id: int)",
		"## Emitted when a peer leaves.",
		"signal player_disconnected(peer_id: int)",
		"## Emitted on a client once it is connected to the server.",
		"signal connection_succeeded",
		"## Emitted on a client when it could not connect.",
		"signal connection_failed",
		"## Emitted on clients when the server closed or the connection dropped.",
		"signal server_disconnected",
		"",
		"const DEFAULT_PORT: int = %d" % port,
		"const MAX_CLIENTS: int = %d" % max_clients,
		"",
		"## Connected peer ids (including this one while connected), each with a free-form info dictionary.",
		"var players: Dictionary = {}",
		"",
		"",
		"func _ready() -> void:",
		"\tmultiplayer.peer_connected.connect(_on_peer_connected)",
		"\tmultiplayer.peer_disconnected.connect(_on_peer_disconnected)",
		"\tmultiplayer.connected_to_server.connect(_on_connected_to_server)",
		"\tmultiplayer.connection_failed.connect(_on_connection_failed)",
		"\tmultiplayer.server_disconnected.connect(_on_server_disconnected)",
		"",
		"",
		"## Starts a server. Returns OK or the error (e.g. the port is already in use).",
		"func host(port: int = DEFAULT_PORT) -> Error:",
	]
	if ws:
		lines.append_array([
			"\tvar peer := WebSocketMultiplayerPeer.new()",
			"\tvar err := peer.create_server(port)",
		])
	else:
		lines.append_array([
			"\tvar peer := ENetMultiplayerPeer.new()",
			"\tvar err := peer.create_server(port, MAX_CLIENTS)",
		])
	lines.append_array([
		"\tif err != OK:",
		"\t\tpush_warning(\"Could not host on port %d: %s\" % [port, error_string(err)])",
		"\t\treturn err",
		"\tmultiplayer.multiplayer_peer = peer",
		"\tplayers.clear()",
		"\tplayers[1] = {}",
		"\tplayer_connected.emit(1)",
		"\treturn OK",
		"",
		"",
		"## Connects to a server. connection_succeeded or connection_failed tells how it went.",
		"func join(address: String = \"127.0.0.1\", port: int = DEFAULT_PORT) -> Error:",
	])
	if ws:
		lines.append_array([
			"\tvar peer := WebSocketMultiplayerPeer.new()",
			"\t# Use wss:// and TLSOptions for servers behind HTTPS.",
			"\tvar url := address if address.contains(\"://\") else \"ws://%s:%d\" % [address, port]",
			"\tvar err := peer.create_client(url)",
		])
	else:
		lines.append_array([
			"\tvar peer := ENetMultiplayerPeer.new()",
			"\tvar err := peer.create_client(address, port)",
		])
	lines.append_array([
		"\tif err != OK:",
		"\t\tpush_warning(\"Could not connect to %s: %s\" % [address, error_string(err)])",
		"\t\treturn err",
		"\tmultiplayer.multiplayer_peer = peer",
		"\treturn OK",
		"",
		"",
		"## Closes the connection (or stops the server) and goes back to offline mode.",
		"func leave() -> void:",
		"\tif multiplayer.multiplayer_peer != null:",
		"\t\tmultiplayer.multiplayer_peer.close()",
		"\tmultiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()",
		"\tplayers.clear()",
		"",
		"",
		"## True while hosting or connected.",
		"func is_online() -> bool:",
		"\tvar peer := multiplayer.multiplayer_peer",
		"\treturn peer != null and not (peer is OfflineMultiplayerPeer) \\",
		"\t\t\tand peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED",
		"",
		"",
		"## True on the server (and when offline, where this peer has authority over everything).",
		"func is_host() -> bool:",
		"\treturn multiplayer.is_server()",
		"",
		"",
		"func _on_peer_connected(id: int) -> void:",
	])
	if ws:
		lines.append_array([
			"\t# WebSocket servers have no built-in client limit, so enforce MAX_CLIENTS here.",
			"\tif multiplayer.is_server() and players.size() > MAX_CLIENTS:",
			"\t\tmultiplayer.multiplayer_peer.disconnect_peer(id)",
			"\t\treturn",
		])
	lines.append_array([
		"\tplayers[id] = {}",
		"\tplayer_connected.emit(id)",
		"",
		"",
		"func _on_peer_disconnected(id: int) -> void:",
		"\tplayers.erase(id)",
		"\tplayer_disconnected.emit(id)",
		"",
		"",
		"func _on_connected_to_server() -> void:",
		"\tvar id := multiplayer.get_unique_id()",
		"\tplayers[id] = {}",
		"\tconnection_succeeded.emit()",
		"\tplayer_connected.emit(id)",
		"",
		"",
		"func _on_connection_failed() -> void:",
		"\tmultiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()",
		"\tconnection_failed.emit()",
		"",
		"",
		"func _on_server_disconnected() -> void:",
		"\tmultiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()",
		"\tplayers.clear()",
		"\tserver_disconnected.emit()",
		"",
	])
	return "\n".join(lines)


func group_title() -> String:
	return "Multiplayer"


func relevant_classes() -> Array:
	return ["MultiplayerSpawner", "MultiplayerSynchronizer"]
