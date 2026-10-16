@tool
extends "tool_group.gd"
## Painting TileMapLayer nodes (and layers of the older TileMap node): inspecting the TileSet,
## placing tiles, filling rectangles, terrain painting, erasing and reading cells.
## Each change is one undo step.

const MAX_CELLS := 20000
const MAX_LIST := 2000


func get_tools() -> Array:
	var node := s_str("TileMapLayer (or TileMap) node path.")
	var layer := s_int("Layer index when the node is a TileMap (default 0).")
	var tile := {
		"source_id": s_int("TileSet source ID (see tilemap_info; default: the first source)."),
		"atlas": s_arr("Atlas coordinates [x, y] of the tile in the source (default [0, 0]).", {"type": "integer"}),
		"alternative": s_int("Alternative tile ID (default 0)."),
	}
	var set_props := {"path": node, "layer": layer, "cells": s_arr("Cells to set: [x, y] pairs, or {x, y, source_id?, atlas?, alternative?} to override the tile per cell.", {})}
	set_props.merge(tile)
	var fill_props := {"path": node.duplicate(), "layer": layer.duplicate(), "x": s_int("Left cell."), "y": s_int("Top cell."), "width": s_int("Width in cells."), "height": s_int("Height in cells."), "outline_only": s_bool("Only the border of the rectangle (default false).")}
	fill_props.merge(tile.duplicate(true))
	return [
		_tool("tilemap_info", ToolBase.KIND_READ,
			"Describe a tile map: tile size, TileSet sources (atlas textures and their tiles), terrains, used area and cell count.",
			{"path": node.duplicate(), "layer": layer.duplicate()},
			["path"], _tilemap_info),
		_tool("tilemap_set_cells", ToolBase.KIND_WRITE,
			"Place tiles on specific cells.",
			set_props, ["path", "cells"], _set_cells),
		_tool("tilemap_fill_rect", ToolBase.KIND_WRITE,
			"Fill a rectangle of cells with one tile (or draw its outline).",
			fill_props, ["path", "x", "y", "width", "height"], _fill_rect),
		_tool("tilemap_paint_terrain", ToolBase.KIND_WRITE,
			"Paint cells with a terrain so Godot picks matching connected tiles (autotiling).",
			{
				"path": node.duplicate(), "layer": layer.duplicate(),
				"cells": s_arr("Cells as [x, y] pairs.", {}),
				"terrain_set": s_int("Terrain set index (default 0)."),
				"terrain": s_int("Terrain index within the set."),
				"mode": s_enum("connect (default) joins neighbours; path treats the cells as an ordered path.", ["connect", "path"]),
			},
			["path", "cells", "terrain"], _paint_terrain),
		_tool("tilemap_erase", ToolBase.KIND_WRITE,
			"Erase cells, a rectangle, or the whole map.",
			{
				"path": node.duplicate(), "layer": layer.duplicate(),
				"cells": s_arr("Cells as [x, y] pairs.", {}),
				"rect": s_arr("Or a rectangle [x, y, width, height].", {"type": "integer"}),
				"all": s_bool("Erase every cell."),
			},
			["path"], _erase),
		_tool("tilemap_get_cells", ToolBase.KIND_READ,
			"List painted cells with their tile (source, atlas coords, alternative), optionally in a rectangle.",
			{"path": node.duplicate(), "layer": layer.duplicate(), "rect": s_arr("Only cells in [x, y, width, height].", {"type": "integer"})},
			["path"], _get_cells),
	]


# ---------------------------------------------------------------- access helpers

## Returns [node, layer] or a failure Dictionary.
func _target(args: Dictionary) -> Variant:
	if scene_root() == null:
		return no_scene_error()
	var n := find_node(str(args.path))
	if n == null:
		return node_not_found(str(args.path))
	if n.is_class("TileMapLayer"):
		return [n, -1]
	if n is TileMap:
		var layer := int(args.get("layer", 0))
		if layer < 0 or layer >= (n as TileMap).get_layers_count():
			return fail("TileMap has %d layers" % (n as TileMap).get_layers_count())
		return [n, layer]
	return fail("%s is a %s, not a TileMapLayer" % [n.name, n.get_class()])


static func _get_cell(t: Array, c: Vector2i) -> Array:
	var n: Node = t[0]
	if int(t[1]) < 0:
		return [n.call("get_cell_source_id", c), n.call("get_cell_atlas_coords", c), n.call("get_cell_alternative_tile", c)]
	var tm := n as TileMap
	return [tm.get_cell_source_id(t[1], c), tm.get_cell_atlas_coords(t[1], c), tm.get_cell_alternative_tile(t[1], c)]


static func _used_cells(t: Array) -> Array:
	if int(t[1]) < 0:
		return t[0].call("get_used_cells")
	return (t[0] as TileMap).get_used_cells(t[1])


static func _tile_set(t: Array) -> TileSet:
	return t[0].get("tile_set")


## Undo/redo target: applies {Vector2i: [source, atlas, alt]} (source -1 erases).
func _apply_cells(n: Node, layer: int, cells: Dictionary) -> void:
	for c: Vector2i in cells:
		var v: Array = cells[c]
		if layer < 0:
			n.call("set_cell", c, v[0], v[1], v[2])
		else:
			(n as TileMap).set_cell(layer, c, v[0], v[1], v[2])


func _snapshot_cells(t: Array) -> Dictionary:
	var out := {}
	for c: Vector2i in _used_cells(t):
		out[c] = _get_cell(t, c)
	return out


## Runs `change` (which edits the map directly) and records the difference as one undo step.
func _record(t: Array, action: String, change: Callable) -> Dictionary:
	var before := _snapshot_cells(t)
	change.call()
	var after := _snapshot_cells(t)
	var do_cells := {}
	var undo_cells := {}
	var empty := [-1, Vector2i(-1, -1), -1]
	for c in after:
		if not before.has(c) or before[c] != after[c]:
			do_cells[c] = after[c]
			undo_cells[c] = before.get(c, empty)
	for c in before:
		if not after.has(c):
			do_cells[c] = empty
			undo_cells[c] = before[c]
	if not do_cells.is_empty():
		var ur := undo_redo()
		ur.create_action("GodotPilot: " + action, UndoRedo.MERGE_DISABLE, scene_root())
		ur.add_do_method(self, "_apply_cells", t[0], t[1], do_cells)
		ur.add_undo_method(self, "_apply_cells", t[0], t[1], undo_cells)
		ur.commit_action(false)
	return ok({"path": node_path(t[0]), "changed_cells": do_cells.size(), "used_cells": after.size()})


static func _cell(v: Variant) -> Variant:
	if typeof(v) == TYPE_ARRAY and (v as Array).size() >= 2:
		return Vector2i(int(v[0]), int(v[1]))
	if typeof(v) == TYPE_DICTIONARY and v.has("x") and v.has("y"):
		return Vector2i(int(v.x), int(v.y))
	return null


## Default tile from the arguments: [source, atlas, alternative] or an error String.
func _tile_from(args: Dictionary, ts: TileSet) -> Variant:
	if ts == null or ts.get_source_count() == 0:
		return "The node has no TileSet with sources; assign a TileSet first."
	var source := int(args.get("source_id", ts.get_source_id(0)))
	if not ts.has_source(source):
		return "TileSet has no source %d" % source
	var atlas := Vector2i.ZERO
	if typeof(args.get("atlas")) == TYPE_ARRAY and (args.atlas as Array).size() >= 2:
		atlas = Vector2i(int(args.atlas[0]), int(args.atlas[1]))
	var alt := int(args.get("alternative", 0))
	var src := ts.get_source(source)
	if src is TileSetAtlasSource and not (src as TileSetAtlasSource).has_tile(atlas):
		return "Source %d has no tile at atlas %s (see tilemap_info)" % [source, atlas]
	return [source, atlas, alt]


# ---------------------------------------------------------------- tools

func _tilemap_info(args: Dictionary) -> Dictionary:
	var t: Variant = _target(args)
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var ts := _tile_set(t)
	var used := _used_cells(t)
	var rect: Rect2i = t[0].call("get_used_rect") if int(t[1]) < 0 else (t[0] as TileMap).get_used_rect()
	var info := {"path": node_path(t[0]), "type": t[0].get_class(), "used_cells": used.size(), "used_rect": [rect.position.x, rect.position.y, rect.size.x, rect.size.y]}
	if t[0] is TileMap:
		info["layers"] = (t[0] as TileMap).get_layers_count()
	if ts == null:
		info["tile_set"] = null
		return ok(info)
	info["tile_size"] = [ts.tile_size.x, ts.tile_size.y]
	var sources: Array = []
	for i in ts.get_source_count():
		var id := ts.get_source_id(i)
		var src := ts.get_source(id)
		var entry := {"source_id": id, "type": src.get_class()}
		if src is TileSetAtlasSource:
			var a := src as TileSetAtlasSource
			entry["texture"] = a.texture.resource_path if a.texture != null else ""
			var tiles: Array = []
			for k in a.get_tiles_count():
				var coords := a.get_tile_id(k)
				tiles.append([coords.x, coords.y])
				if tiles.size() >= 256:
					break
			entry["tiles"] = tiles
			entry["tile_count"] = a.get_tiles_count()
		elif src is TileSetScenesCollectionSource:
			var sc := src as TileSetScenesCollectionSource
			var scenes: Array = []
			for k in sc.get_scene_tiles_count():
				var sid := sc.get_scene_tile_id(k)
				var ps := sc.get_scene_tile_scene(sid)
				scenes.append({"alternative": sid, "scene": ps.resource_path if ps != null else ""})
			entry["scenes"] = scenes
		sources.append(entry)
	info["sources"] = sources
	var terrains: Array = []
	for s in ts.get_terrain_sets_count():
		var names: Array = []
		for k in ts.get_terrains_count(s):
			names.append({"terrain": k, "name": ts.get_terrain_name(s, k)})
		terrains.append({"terrain_set": s, "terrains": names})
	info["terrain_sets"] = terrains
	return ok(info)


func _set_cells(args: Dictionary) -> Dictionary:
	var t: Variant = _target(args)
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var ts := _tile_set(t)
	var base: Variant = _tile_from(args, ts)
	if typeof(base) == TYPE_STRING:
		return fail(base)
	var cells := {}
	for v in args.cells:
		var c: Variant = _cell(v)
		if c == null:
			return fail("Bad cell %s; use [x, y] or {x, y}" % str(v))
		var tile: Array = base
		if typeof(v) == TYPE_DICTIONARY and (v.has("source_id") or v.has("atlas") or v.has("alternative")):
			var own: Variant = _tile_from(v, ts)
			if typeof(own) == TYPE_STRING:
				return fail(own)
			tile = own
		cells[c] = tile
	if cells.size() > MAX_CELLS:
		return fail("Too many cells (max %d)" % MAX_CELLS)
	return _record(t, "Set %d tiles" % cells.size(), func() -> void: _apply_cells(t[0], t[1], cells))


func _fill_rect(args: Dictionary) -> Dictionary:
	var t: Variant = _target(args)
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var tile: Variant = _tile_from(args, _tile_set(t))
	if typeof(tile) == TYPE_STRING:
		return fail(tile)
	var x := int(args.x)
	var y := int(args.y)
	var w := int(args.width)
	var h := int(args.height)
	if w <= 0 or h <= 0 or w * h > MAX_CELLS:
		return fail("Width and height must be positive and cover at most %d cells" % MAX_CELLS)
	var outline: bool = args.get("outline_only", false)
	var cells := {}
	for cy in range(y, y + h):
		for cx in range(x, x + w):
			if outline and cx != x and cx != x + w - 1 and cy != y and cy != y + h - 1:
				continue
			cells[Vector2i(cx, cy)] = tile
	return _record(t, "Fill tiles", func() -> void: _apply_cells(t[0], t[1], cells))


func _paint_terrain(args: Dictionary) -> Dictionary:
	var t: Variant = _target(args)
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var ts := _tile_set(t)
	var terrain_set := int(args.get("terrain_set", 0))
	var terrain := int(args.terrain)
	if ts == null or terrain_set >= ts.get_terrain_sets_count() or terrain >= ts.get_terrains_count(terrain_set):
		return fail("No terrain %d in terrain set %d (see tilemap_info)" % [terrain, terrain_set])
	var cells: Array[Vector2i] = []
	for v in args.cells:
		var c: Variant = _cell(v)
		if c == null:
			return fail("Bad cell %s" % str(v))
		cells.append(c)
	var path_mode := str(args.get("mode", "connect")) == "path"
	var n: Node = t[0]
	var layer: int = t[1]
	var paint := func() -> void:
		var method := "set_cells_terrain_path" if path_mode else "set_cells_terrain_connect"
		if layer < 0:
			n.call(method, cells, terrain_set, terrain)
		else:
			n.call(method, layer, cells, terrain_set, terrain)
	return _record(t, "Paint terrain", paint)


func _erase(args: Dictionary) -> Dictionary:
	var t: Variant = _target(args)
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var cells := {}
	var empty := [-1, Vector2i(-1, -1), -1]
	if args.get("all", false):
		for c in _used_cells(t):
			cells[c] = empty
	if typeof(args.get("cells")) == TYPE_ARRAY:
		for v in args.cells:
			var c: Variant = _cell(v)
			if c != null:
				cells[c] = empty
	if typeof(args.get("rect")) == TYPE_ARRAY and (args.rect as Array).size() == 4:
		var r: Array = args.rect
		for cy in range(int(r[1]), int(r[1]) + int(r[3])):
			for cx in range(int(r[0]), int(r[0]) + int(r[2])):
				cells[Vector2i(cx, cy)] = empty
	if cells.is_empty():
		return fail("Pass cells, rect or all=true")
	return _record(t, "Erase tiles", func() -> void: _apply_cells(t[0], t[1], cells))


func _get_cells(args: Dictionary) -> Dictionary:
	var t: Variant = _target(args)
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var rect := Rect2i()
	var has_rect := typeof(args.get("rect")) == TYPE_ARRAY and (args.rect as Array).size() == 4
	if has_rect:
		rect = Rect2i(int(args.rect[0]), int(args.rect[1]), int(args.rect[2]), int(args.rect[3]))
	var out: Array = []
	for c: Vector2i in _used_cells(t):
		if has_rect and not rect.has_point(c):
			continue
		var v := _get_cell(t, c)
		out.append({"x": c.x, "y": c.y, "source_id": v[0], "atlas": [v[1].x, v[1].y], "alternative": v[2]})
		if out.size() >= MAX_LIST:
			break
	return ok({"cells": out, "count": out.size(), "truncated": out.size() >= MAX_LIST})


func group_title() -> String:
	return "Tile maps"


func relevant_classes() -> Array:
	return ["TileMapLayer", "TileMap"]
