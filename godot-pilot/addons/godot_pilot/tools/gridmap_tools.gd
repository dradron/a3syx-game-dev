@tool
extends "tool_group.gd"
## 3D grid maps: inspecting a GridMap and its MeshLibrary, placing items in cells, filling
## boxes, erasing and reading cells, and building a MeshLibrary from a scene's meshes (like
## Scene > Export As > MeshLibrary). Each cell edit is one undo step.

const MAX_CELLS := 50000
const MAX_LIST := 2000
const INVALID := -1


func get_tools() -> Array:
	var node := s_str("GridMap node path.")
	var item := s_any("MeshLibrary item: id (integer) or item name (default: the first item).")
	var orientation := s_any("Cell orientation: 0-23 (Godot's orthogonal index), or a rotation around Y in degrees as \"90deg\"/{\"y\": 90} (default 0).")
	var cell := {"type": "array", "items": {"type": "integer"}}
	return [
		_tool("gridmap_info", ToolBase.KIND_READ,
			"Describe a GridMap: cell size, MeshLibrary items (id, name, mesh), used cell count and bounds.",
			{"path": node},
			["path"], _gridmap_info),
		_tool("gridmap_set_cells", ToolBase.KIND_WRITE,
			"Place MeshLibrary items in cells. Cells are [x, y, z] or {x, y, z, item?, orientation?} to override per cell.",
			{
				"path": node.duplicate(),
				"cells": s_arr("Cells to set.", {}),
				"item": item,
				"orientation": orientation,
			},
			["path", "cells"], _set_cells),
		_tool("gridmap_fill_box", ToolBase.KIND_WRITE,
			"Fill a box of cells between two corners (inclusive) with one item. hollow leaves the inside empty; floor_only fills only the lowest layer.",
			{
				"path": node.duplicate(),
				"from": s_arr("First corner [x, y, z].", cell),
				"to": s_arr("Opposite corner [x, y, z].", cell.duplicate()),
				"item": item.duplicate(),
				"orientation": orientation.duplicate(),
				"hollow": s_bool("Only the shell of the box (default false)."),
				"floor_only": s_bool("Only the bottom layer (lowest y) of the box (default false)."),
			},
			["path", "from", "to"], _fill_box),
		_tool("gridmap_erase", ToolBase.KIND_WRITE,
			"Erase cells: a list of [x, y, z] cells, a box {from, to}, or all=true.",
			{
				"path": node.duplicate(),
				"cells": s_arr("Cells as [x, y, z].", {}),
				"from": s_arr("Box corner [x, y, z] (with to).", cell.duplicate()),
				"to": s_arr("Opposite box corner [x, y, z].", cell.duplicate()),
				"all": s_bool("Erase every cell."),
			},
			["path"], _erase),
		_tool("gridmap_get_cells", ToolBase.KIND_READ,
			"List used cells with their item (id and name) and orientation, optionally only inside a box.",
			{
				"path": node.duplicate(),
				"from": s_arr("Box corner [x, y, z] (with to).", cell.duplicate()),
				"to": s_arr("Opposite box corner [x, y, z].", cell.duplicate()),
				"max": s_int("Maximum cells to return (default 500, at most 2000)."),
			},
			["path"], _get_cells),
		_tool("create_mesh_library", ToolBase.KIND_WRITE,
			"Build a MeshLibrary .tres from a scene whose top-level MeshInstance3D nodes become items (like Scene > Export As > MeshLibrary). Collision comes from StaticBody3D shapes under each mesh, or is generated from the mesh. Optionally assigns it to a GridMap.",
			{
				"source_scene": s_str("res:// .tscn whose root's MeshInstance3D children become items."),
				"source_node": s_str("Or a node path in the open scene whose MeshInstance3D children become items."),
				"save_path": s_str("res:// path ending in .tres or .res."),
				"with_collision": s_bool("Add collision shapes to the items (default true)."),
				"merge": s_bool("Keep items of an existing library at save_path and replace those with the same name (default false)."),
				"assign_to": s_str("GridMap node path to assign the library to (separate scene undo step)."),
			},
			["save_path"], _create_mesh_library),
	]


# ---------------------------------------------------------------- helpers

## Returns the GridMap or a failure Dictionary.
func _target(args: Dictionary) -> Variant:
	if scene_root() == null:
		return no_scene_error()
	var n := find_node(str(args.get("path", "")))
	if n == null:
		return node_not_found(str(args.get("path", "")))
	if not n is GridMap:
		return fail("%s is a %s, not a GridMap" % [n.name, n.get_class()])
	return n


static func _cell(v: Variant) -> Variant:
	if typeof(v) == TYPE_ARRAY and (v as Array).size() >= 3:
		return Vector3i(int(v[0]), int(v[1]), int(v[2]))
	if typeof(v) == TYPE_DICTIONARY and v.has("x") and v.has("y") and v.has("z"):
		return Vector3i(int(v.x), int(v.y), int(v.z))
	return null


## Resolves an item id or name; returns the id or an error String.
static func _item_id(gm: GridMap, v: Variant) -> Variant:
	var lib := gm.mesh_library
	if lib == null or lib.get_item_list().is_empty():
		return "The GridMap has no MeshLibrary with items; use create_mesh_library or assign one."
	if v == null:
		return lib.get_item_list()[0]
	if typeof(v) == TYPE_INT or typeof(v) == TYPE_FLOAT:
		var id := int(v)
		if not id in lib.get_item_list():
			return "MeshLibrary has no item %d (see gridmap_info)" % id
		return id
	var wanted := str(v)
	if wanted.is_valid_int() and int(wanted) in lib.get_item_list():
		return int(wanted)
	for id in lib.get_item_list():
		if lib.get_item_name(id) == wanted:
			return id
	return "MeshLibrary has no item named '%s' (see gridmap_info)" % wanted


## Orientation index from 0-23, "90deg", "90", or {"y": 90}; returns int or an error String.
static func _orientation(gm: GridMap, v: Variant) -> Variant:
	if v == null:
		return 0
	var degrees := NAN
	if typeof(v) == TYPE_DICTIONARY:
		degrees = float(v.get("y", 0))
	elif typeof(v) == TYPE_STRING:
		var s := str(v).strip_edges().to_lower()
		if s.ends_with("deg") or s.ends_with("°"):
			degrees = float(s.trim_suffix("deg").trim_suffix("°"))
		elif s.is_valid_int():
			return _orientation(gm, int(s))
		else:
			return "Bad orientation '%s'; use 0-23 or e.g. \"90deg\"" % s
	else:
		var idx := int(v)
		if idx < 0 or idx > 23:
			return "Orientation index must be 0-23 (or use \"90deg\")"
		return idx
	var b := Basis(Vector3.UP, deg_to_rad(snappedf(degrees, 90.0)))
	return gm.get_orthogonal_index_from_basis(b)


static func _box(from_v: Variant, to_v: Variant) -> Variant:
	var a: Variant = _cell(from_v)
	var b: Variant = _cell(to_v)
	if a == null or b == null:
		return null
	var lo := Vector3i(mini(a.x, b.x), mini(a.y, b.y), mini(a.z, b.z))
	var hi := Vector3i(maxi(a.x, b.x), maxi(a.y, b.y), maxi(a.z, b.z))
	return [lo, hi]


static func _in_box(c: Vector3i, box: Array) -> bool:
	var lo: Vector3i = box[0]
	var hi: Vector3i = box[1]
	return c.x >= lo.x and c.y >= lo.y and c.z >= lo.z and c.x <= hi.x and c.y <= hi.y and c.z <= hi.z


func _snapshot_cells(gm: GridMap) -> Dictionary:
	var out := {}
	for c: Vector3i in gm.get_used_cells():
		out[c] = [gm.get_cell_item(c), gm.get_cell_item_orientation(c)]
	return out


## Undo/redo target: applies {Vector3i: [item, orientation]} (item -1 erases).
func _apply_cells(gm: GridMap, cells: Dictionary) -> void:
	for c: Vector3i in cells:
		var v: Array = cells[c]
		gm.set_cell_item(c, v[0], v[1])


## Applies `cells` and records the difference against the previous state as one undo step.
func _record(gm: GridMap, action: String, cells: Dictionary) -> Dictionary:
	var before := _snapshot_cells(gm)
	_apply_cells(gm, cells)
	var after := _snapshot_cells(gm)
	var empty := [INVALID, 0]
	var do_cells := {}
	var undo_cells := {}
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
		ur.add_do_method(self, "_apply_cells", gm, do_cells)
		ur.add_undo_method(self, "_apply_cells", gm, undo_cells)
		ur.commit_action(false)
	return ok({"path": node_path(gm), "changed_cells": do_cells.size(), "used_cells": after.size()})


# ---------------------------------------------------------------- tools

func _gridmap_info(args: Dictionary) -> Dictionary:
	var t: Variant = _target(args)
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var gm: GridMap = t
	var used := gm.get_used_cells()
	var info := {
		"path": node_path(gm),
		"cell_size": [gm.cell_size.x, gm.cell_size.y, gm.cell_size.z],
		"cell_center": [gm.cell_center_x, gm.cell_center_y, gm.cell_center_z],
		"used_cells": used.size(),
	}
	if not used.is_empty():
		var lo: Vector3i = used[0]
		var hi: Vector3i = used[0]
		for c: Vector3i in used:
			lo = Vector3i(mini(lo.x, c.x), mini(lo.y, c.y), mini(lo.z, c.z))
			hi = Vector3i(maxi(hi.x, c.x), maxi(hi.y, c.y), maxi(hi.z, c.z))
		info["bounds"] = {"from": [lo.x, lo.y, lo.z], "to": [hi.x, hi.y, hi.z]}
	var lib := gm.mesh_library
	if lib == null:
		info["mesh_library"] = null
		return ok(info)
	info["mesh_library"] = lib.resource_path
	var items: Array = []
	for id in lib.get_item_list():
		var mesh := lib.get_item_mesh(id)
		items.append({
			"id": id,
			"name": lib.get_item_name(id),
			"mesh": (mesh.resource_path if mesh.resource_path != "" else mesh.get_class()) if mesh != null else null,
			"shapes": lib.get_item_shapes(id).size() / 2,
		})
		if items.size() >= 500:
			break
	info["items"] = items
	return ok(info)


func _set_cells(args: Dictionary) -> Dictionary:
	var t: Variant = _target(args)
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var gm: GridMap = t
	if typeof(args.get("cells")) != TYPE_ARRAY:
		return fail("cells must be an array of [x, y, z]")
	var base_item: Variant = _item_id(gm, args.get("item"))
	if typeof(base_item) == TYPE_STRING:
		return fail(base_item)
	var base_orient: Variant = _orientation(gm, args.get("orientation"))
	if typeof(base_orient) == TYPE_STRING:
		return fail(base_orient)
	var cells := {}
	for v in args.cells:
		var c: Variant = _cell(v)
		if c == null:
			return fail("Bad cell %s; use [x, y, z] or {x, y, z}" % str(v))
		var it: Variant = base_item
		var o: Variant = base_orient
		if typeof(v) == TYPE_DICTIONARY:
			if v.has("item"):
				it = _item_id(gm, v.item)
				if typeof(it) == TYPE_STRING:
					return fail(it)
			if v.has("orientation"):
				o = _orientation(gm, v.orientation)
				if typeof(o) == TYPE_STRING:
					return fail(o)
		cells[c] = [it, o]
	if cells.is_empty():
		return fail("No cells given")
	if cells.size() > MAX_CELLS:
		return fail("Too many cells (max %d)" % MAX_CELLS)
	return _record(gm, "Set %d grid cells" % cells.size(), cells)


func _fill_box(args: Dictionary) -> Dictionary:
	var t: Variant = _target(args)
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var gm: GridMap = t
	var box: Variant = _box(args.get("from"), args.get("to"))
	if box == null:
		return fail("from and to must be [x, y, z]")
	var it: Variant = _item_id(gm, args.get("item"))
	if typeof(it) == TYPE_STRING:
		return fail(it)
	var o: Variant = _orientation(gm, args.get("orientation"))
	if typeof(o) == TYPE_STRING:
		return fail(o)
	var lo: Vector3i = box[0]
	var hi: Vector3i = box[1]
	var floor_only: bool = args.get("floor_only", false)
	var hollow: bool = args.get("hollow", false)
	var top := lo.y if floor_only else hi.y
	var size := Vector3i(hi.x - lo.x + 1, top - lo.y + 1, hi.z - lo.z + 1)
	if size.x * size.y * size.z > MAX_CELLS:
		return fail("The box covers more than %d cells" % MAX_CELLS)
	var cells := {}
	for y in range(lo.y, top + 1):
		for z in range(lo.z, hi.z + 1):
			for x in range(lo.x, hi.x + 1):
				if hollow and not floor_only and x != lo.x and x != hi.x and y != lo.y and y != hi.y and z != lo.z and z != hi.z:
					continue
				cells[Vector3i(x, y, z)] = [it, o]
	return _record(gm, "Fill grid box", cells)


func _erase(args: Dictionary) -> Dictionary:
	var t: Variant = _target(args)
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var gm: GridMap = t
	var cells := {}
	var empty := [INVALID, 0]
	if args.get("all", false):
		for c in gm.get_used_cells():
			cells[c] = empty
	if typeof(args.get("cells")) == TYPE_ARRAY:
		for v in args.cells:
			var c: Variant = _cell(v)
			if c == null:
				return fail("Bad cell %s; use [x, y, z]" % str(v))
			cells[c] = empty
	if args.has("from") or args.has("to"):
		var box: Variant = _box(args.get("from"), args.get("to"))
		if box == null:
			return fail("from and to must be [x, y, z]")
		# Only used cells matter, so a huge box costs nothing.
		for c: Vector3i in gm.get_used_cells():
			if _in_box(c, box):
				cells[c] = empty
	if cells.is_empty() and not (args.get("all", false) or args.has("from")):
		return fail("Pass cells, from/to or all=true")
	return _record(gm, "Erase grid cells", cells)


func _get_cells(args: Dictionary) -> Dictionary:
	var t: Variant = _target(args)
	if typeof(t) == TYPE_DICTIONARY:
		return t
	var gm: GridMap = t
	var box: Variant = null
	if args.has("from") or args.has("to"):
		box = _box(args.get("from"), args.get("to"))
		if box == null:
			return fail("from and to must be [x, y, z]")
	var limit := clampi(int(args.get("max", 500)), 1, MAX_LIST)
	var lib := gm.mesh_library
	var out: Array = []
	var total := 0
	for c: Vector3i in gm.get_used_cells():
		if box != null and not _in_box(c, box):
			continue
		total += 1
		if out.size() >= limit:
			continue
		var id := gm.get_cell_item(c)
		var entry := {"cell": [c.x, c.y, c.z], "item": id, "orientation": gm.get_cell_item_orientation(c)}
		if lib != null and id in lib.get_item_list():
			entry["name"] = lib.get_item_name(id)
		out.append(entry)
	return ok({"cells": out, "count": total, "truncated": total > out.size()})


# ---------------------------------------------------------------- mesh library

func _create_mesh_library(args: Dictionary) -> Dictionary:
	var save_path := str(args.get("save_path", ""))
	var err := check_path(save_path, true)
	if err != "":
		return fail(err)
	if not save_path.get_extension() in ["tres", "res"]:
		return fail("save_path must end in .tres or .res")
	var grid: GridMap = null
	if str(args.get("assign_to", "")) != "":
		var g: Variant = _target({"path": args.assign_to})
		if typeof(g) == TYPE_DICTIONARY:
			return g
		grid = g

	# Find the node whose children become items.
	var source: Node = null
	var temp: Node = null
	if str(args.get("source_scene", "")) != "":
		var scene_path := str(args.source_scene)
		err = check_path(scene_path)
		if err != "":
			return fail(err)
		var packed := load(scene_path) as PackedScene if ResourceLoader.exists(scene_path) else null
		if packed == null:
			return fail("Scene not found: " + scene_path)
		temp = packed.instantiate()
		source = temp
	elif str(args.get("source_node", "")) != "":
		if scene_root() == null:
			return no_scene_error()
		source = find_node(str(args.source_node))
		if source == null:
			return node_not_found(str(args.source_node))
	else:
		return fail("Pass source_scene or source_node")

	var lib: MeshLibrary = null
	if args.get("merge", false) and ResourceLoader.exists(save_path):
		lib = load(save_path) as MeshLibrary
	if lib == null:
		lib = MeshLibrary.new()
	var with_collision: bool = args.get("with_collision", true)
	var names: Array = []
	var meshes: Array[Mesh] = []
	var ids: Array = []
	for child in source.get_children():
		var mi := child as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		var item_name := str(mi.name)
		var id := lib.find_item_by_name(item_name)
		if id < 0:
			id = lib.get_last_unused_item_id()
			lib.create_item(id)
		lib.set_item_name(id, item_name)
		lib.set_item_mesh(id, mi.mesh)
		if lib.has_method("set_item_mesh_transform"):
			lib.call("set_item_mesh_transform", id, Transform3D(mi.transform.basis, Vector3.ZERO))
		lib.set_item_shapes(id, _item_shapes(mi) if with_collision else [])
		var navs := _item_navigation(mi)
		if not navs.is_empty():
			lib.set_item_navigation_mesh(id, navs[0])
			lib.set_item_navigation_mesh_transform(id, navs[1])
		names.append(item_name)
		meshes.append(mi.mesh)
		ids.append(id)
	if temp != null:
		temp.free()
	if names.is_empty():
		return fail("No MeshInstance3D children with a mesh were found under the source node.")

	# Palette previews need a renderer; the GridMap palette falls back to names without them.
	if DisplayServer.get_name() != "headless":
		var previews: Array = EditorInterface.make_mesh_previews(meshes, 64)
		for i in mini(previews.size(), ids.size()):
			if previews[i] != null:
				lib.set_item_preview(ids[i], previews[i])

	var before := snapshot([save_path])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(save_path.get_base_dir()))
	var save_err := ResourceSaver.save(lib, save_path)
	if save_err != OK:
		return fail("Could not save %s (%s)" % [save_path, error_string(save_err)])
	lib.take_over_path(save_path)
	record_files("Create MeshLibrary " + save_path.get_file(), before)
	refresh_file(save_path)

	var result := {"path": save_path, "items": names, "item_count": lib.get_item_list().size()}
	if grid != null:
		var ur := undo_redo()
		ur.create_action("GodotPilot: Assign MeshLibrary", UndoRedo.MERGE_DISABLE, scene_root())
		ur.add_do_property(grid, "mesh_library", lib)
		ur.add_undo_property(grid, "mesh_library", grid.mesh_library)
		ur.commit_action()
		result["assigned_to"] = node_path(grid)
	return ok(result)


## Collision shapes for an item as [shape, transform, ...]: StaticBody3D/CollisionShape3D
## children of the mesh (like the editor's export), else a trimesh shape from the mesh.
static func _item_shapes(mi: MeshInstance3D) -> Array:
	var shapes: Array = []
	var basis_only := Transform3D(mi.transform.basis, Vector3.ZERO)
	for body in mi.get_children():
		if not body is StaticBody3D:
			continue
		for cs in body.get_children():
			if cs is CollisionShape3D and (cs as CollisionShape3D).shape != null:
				shapes.append((cs as CollisionShape3D).shape)
				shapes.append(basis_only * (body as Node3D).transform * (cs as Node3D).transform)
	if shapes.is_empty():
		var generated := mi.mesh.create_trimesh_shape()
		if generated != null:
			shapes.append(generated)
			shapes.append(basis_only)
	return shapes


## [NavigationMesh, Transform3D] from a NavigationRegion3D child of the mesh, or [].
static func _item_navigation(mi: MeshInstance3D) -> Array:
	for c in mi.get_children():
		if c is NavigationRegion3D and (c as NavigationRegion3D).navigation_mesh != null:
			return [(c as NavigationRegion3D).navigation_mesh, (c as Node3D).transform]
	return []


func group_title() -> String:
	return "GridMap"


func relevant_classes() -> Array:
	return ["GridMap", "MeshLibrary"]
