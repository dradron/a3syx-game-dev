@tool
extends "tool_group.gd"
## Resource files (.tres): creating them, reading and changing their properties, and shader
## materials. Every change is undoable (Ctrl+Z restores the file).

const MAX_PROPS := 150


func get_tools() -> Array:
	return [
		_tool("create_resource", ToolBase.KIND_WRITE,
			"Create a resource file (.tres) of any Resource class, e.g. a Theme, Curve, Gradient, StandardMaterial3D, LabelSettings or a custom Resource script class, with initial properties.",
			{
				"path": s_str("res:// path ending in .tres."),
				"type": s_str("Resource class, e.g. \"StandardMaterial3D\" or a class_name."),
				"properties": s_obj("Initial property values (same formats as set_node_property)."),
				"overwrite": s_bool("Replace an existing file (default false)."),
			},
			["path", "type"], _create_resource),
		_tool("get_resource_properties", ToolBase.KIND_READ,
			"Read the properties of a resource file (.tres/.res, materials, themes, imported textures...).",
			{
				"path": s_str("res:// path of the resource."),
				"filter": s_str("Only properties whose name contains this text."),
				"changed_only": s_bool("Only properties that differ from the class default (default false)."),
			},
			["path"], _get_resource_properties),
		_tool("set_resource_property", ToolBase.KIND_WRITE,
			"Change properties of a resource file and save it. Pass property+value, or properties for several at once.",
			{
				"path": s_str("res:// path of a .tres/.res file."),
				"property": s_str("Property name (may be indexed, e.g. \"albedo_color:a\")."),
				"value": s_any("New value."),
				"properties": s_obj("Several properties at once: {\"name\": value}."),
			},
			["path"], _set_resource_property),
		_tool("create_shader_material", ToolBase.KIND_WRITE,
			"Create a ShaderMaterial for a shader (an existing .gdshader, or new code that is saved to shader_path) and optionally assign it to a node's material.",
			{
				"shader_path": s_str("res:// path of the .gdshader (created when shader_code is given)."),
				"shader_code": s_str("Shader source to write to shader_path."),
				"material_path": s_str("Save the material as this .tres (otherwise it is embedded in the node)."),
				"node_path": s_str("Assign the material to this node (\"material\", or \"material_override\" for 3D geometry)."),
				"parameters": s_obj("Initial shader parameter values: {\"name\": value}."),
			},
			["shader_path"], _create_shader_material),
		_tool("set_shader_parameter", ToolBase.KIND_WRITE,
			"Set a uniform of a ShaderMaterial, given its .tres path or a node using it. Call without value to list the uniforms.",
			{
				"material_path": s_str("res:// path of a ShaderMaterial .tres."),
				"node_path": s_str("Or: node whose material is a ShaderMaterial."),
				"parameter": s_str("Uniform name."),
				"value": s_any("New value (numbers, [x,y], \"#rrggbb\", res:// texture...)."),
			},
			[], _set_shader_parameter),
	]


func _resource_path_check(path: String, must_exist: bool) -> String:
	var err := check_path(path, true)
	if err != "":
		return err
	if not path.get_extension() in ["tres", "res"]:
		return "Resource path must end with .tres (or .res)"
	if must_exist and not FileAccess.file_exists(path):
		return "File not found: " + path
	return ""


func _create_resource(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := _resource_path_check(path, false)
	if err != "":
		return fail(err)
	if FileAccess.file_exists(path) and not args.get("overwrite", false):
		return fail("%s already exists. Pass overwrite=true or use set_resource_property." % path)
	var type := str(args.type)
	if not JsonConvert.class_inherits(type, "Resource") and type != "Resource":
		return fail("'%s' is not a Resource class" % type, {"did_you_mean": _similar(type)})
	var res: Object = JsonConvert.instantiate_class(type)
	if res == null or not res is Resource:
		return fail("Cannot create a '%s' (abstract class?)" % type)
	var props: Dictionary = args.get("properties", {}) if typeof(args.get("properties")) == TYPE_DICTIONARY else {}
	for key: String in props:
		var r := JsonConvert.apply_property(res, key, props[key])
		if not r.ok:
			return fail("%s: %s" % [key, r.error])
	return _save_resource(res as Resource, path, "Create " + path.get_file(), {"path": path, "type": type})


func _save_resource(res: Resource, path: String, action: String, result: Dictionary) -> Dictionary:
	var before := snapshot([path])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var save_err := ResourceSaver.save(res, path)
	if save_err != OK:
		return fail("Saving %s failed: %s" % [path, error_string(save_err)])
	if res.resource_path != path:
		res.take_over_path(path)
	refresh_file(path)
	record_files(action, before)
	return ok(result)


func _get_resource_properties(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not ResourceLoader.exists(path):
		return fail("Resource not found: " + path)
	var res := load(path)
	if res == null:
		return fail("Could not load " + path)
	var filter := str(args.get("filter", "")).to_lower()
	var changed_only: bool = args.get("changed_only", false)
	var out: Array = []
	for p in res.get_property_list():
		if not (int(p.usage) & PROPERTY_USAGE_EDITOR) or int(p.usage) & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP | PROPERTY_USAGE_CATEGORY):
			continue
		var pname := str(p.name)
		if pname.begins_with("resource_") or (filter != "" and not pname.to_lower().contains(filter)):
			continue
		var value: Variant = res.get(pname)
		var is_default := JsonConvert.values_equal(value, default_value(res, pname))
		if changed_only and is_default:
			continue
		var entry := {"name": pname, "type": type_string(int(p.type)), "value": JsonConvert.to_json(value, 1)}
		if int(p.hint) in [PROPERTY_HINT_ENUM, PROPERTY_HINT_FLAGS] and int(p.type) == TYPE_INT:
			entry["options"] = p.hint_string
		out.append(entry)
		if out.size() >= MAX_PROPS:
			break
	var result := {"path": path, "type": res.get_class(), "properties": out}
	if res is ShaderMaterial and (res as ShaderMaterial).shader != null:
		result["shader_parameters"] = shader_uniforms(res as ShaderMaterial)
	return ok(result)


func _set_resource_property(args: Dictionary) -> Dictionary:
	var path := str(args.path)
	var err := _resource_path_check(path, true)
	if err != "":
		return fail(err)
	var res := load(path)
	if res == null:
		return fail("Could not load " + path)
	var props := {}
	if typeof(args.get("properties")) == TYPE_DICTIONARY:
		props = (args.properties as Dictionary).duplicate()
	if args.has("property"):
		if not args.has("value"):
			return fail("'value' is required when 'property' is given")
		props[str(args.property)] = args.value
	if props.is_empty():
		return fail("Pass property+value or a properties object")
	var converted := {}
	for key: String in props:
		var r := JsonConvert.convert_for(res, key, props[key])
		if not r.ok:
			return fail("%s: %s" % [key, r.error])
		converted[key] = r.value
	for key: String in converted:
		if key.contains(":"):
			res.set_indexed(NodePath(key), converted[key])
		else:
			res.set(key, converted[key])
	var values := {}
	for key: String in converted:
		values[key] = JsonConvert.to_json(res.get_indexed(NodePath(key)), 1)
	return _save_resource(res, path, "Edit " + path.get_file(), {"path": path, "values": values})


# ---------------------------------------------------------------- shaders

func _create_shader_material(args: Dictionary) -> Dictionary:
	var shader_path := str(args.shader_path)
	var err := check_path(shader_path, args.has("shader_code"))
	if err != "":
		return fail(err)
	if shader_path.get_extension() != "gdshader":
		return fail("shader_path must end with .gdshader")
	var touched: Array = [shader_path]
	var material_path := str(args.get("material_path", ""))
	if material_path != "":
		var merr := _resource_path_check(material_path, false)
		if merr != "":
			return fail(merr)
		touched.append(material_path)
	var node: Node = null
	if str(args.get("node_path", "")) != "":
		if scene_root() == null:
			return no_scene_error()
		node = find_node(args.node_path)
		if node == null:
			return node_not_found(args.node_path)
		if not ("material" in node or "material_override" in node):
			return fail("%s (%s) has no material property" % [node.name, node.get_class()])
	var before := snapshot(touched)
	var shader: Shader
	if args.has("shader_code"):
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(shader_path.get_base_dir()))
		var werr := _store_text(shader_path, str(args.shader_code))
		if werr != OK:
			return fail("Writing %s failed: %s" % [shader_path, error_string(werr)])
		sync_after_write(shader_path, str(args.shader_code))
		shader = ResourceLoader.load(shader_path, "Shader", ResourceLoader.CACHE_MODE_REPLACE)
	else:
		if not FileAccess.file_exists(shader_path):
			return fail("Shader not found: %s (pass shader_code to create it)" % shader_path)
		shader = load(shader_path)
	if shader == null:
		return fail("Could not load the shader " + shader_path)
	var mat := ShaderMaterial.new()
	mat.shader = shader
	var params: Dictionary = args.get("parameters", {}) if typeof(args.get("parameters")) == TYPE_DICTIONARY else {}
	for pname: String in params:
		var r := _convert_uniform(mat, pname, params[pname])
		if not r.ok:
			return fail(r.error)
		mat.set_shader_parameter(pname, r.value)
	if material_path != "":
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(material_path.get_base_dir()))
		var serr := ResourceSaver.save(mat, material_path)
		if serr != OK:
			return fail("Saving %s failed: %s" % [material_path, error_string(serr)])
		mat.take_over_path(material_path)
		refresh_file(material_path)
	var after := snapshot(touched)
	var ur := undo_redo()
	var root := scene_root()
	if root != null and node != null:
		ur.create_action("GodotPilot: Shader material", UndoRedo.MERGE_DISABLE, root)
	else:
		ur.create_action("GodotPilot: Shader material")
	ur.add_do_method(self, "_restore_files", after)
	ur.add_undo_method(self, "_restore_files", before)
	var prop := ""
	if node != null:
		prop = "material_override" if "material_override" in node else "material"
		ur.add_do_property(node, prop, mat)
		ur.add_undo_property(node, prop, node.get(prop))
	ur.commit_action()
	var result := {"shader_path": shader_path, "material_path": material_path, "uniforms": shader_uniforms(mat)}
	if node != null:
		result["assigned_to"] = "%s.%s" % [node_path(node), prop]
	return ok(result)


func _set_shader_parameter(args: Dictionary) -> Dictionary:
	var mat: ShaderMaterial
	var material_path := str(args.get("material_path", ""))
	var node: Node = null
	if material_path != "":
		var err := _resource_path_check(material_path, true)
		if err != "":
			return fail(err)
		mat = load(material_path) as ShaderMaterial
	elif str(args.get("node_path", "")) != "":
		if scene_root() == null:
			return no_scene_error()
		node = find_node(args.node_path)
		if node == null:
			return node_not_found(args.node_path)
		var m: Variant = node.get("material_override") if node.get("material_override") != null else node.get("material")
		mat = m as ShaderMaterial
		if mat != null and mat.resource_path.begins_with("res://") and not mat.resource_path.contains("::"):
			material_path = mat.resource_path
			node = null
	else:
		return fail("Pass material_path or node_path")
	if mat == null or mat.shader == null:
		return fail("That is not a ShaderMaterial with a shader")
	if not args.has("parameter"):
		return ok({"uniforms": shader_uniforms(mat)})
	var pname := str(args.parameter)
	if not args.has("value"):
		return ok({"parameter": pname, "value": JsonConvert.to_json(mat.get_shader_parameter(pname), 1), "uniforms": shader_uniforms(mat)})
	var r := _convert_uniform(mat, pname, args.value)
	if not r.ok:
		return fail(r.error, {"uniforms": shader_uniforms(mat)})
	if material_path != "":
		mat.set_shader_parameter(pname, r.value)
		return _save_resource(mat, material_path, "Shader parameter " + pname, {"material_path": material_path, "parameter": pname, "value": JsonConvert.to_json(r.value, 1)})
	var ur := undo_redo()
	ur.create_action("GodotPilot: Shader parameter " + pname, UndoRedo.MERGE_DISABLE, scene_root())
	ur.add_do_method(mat, "set_shader_parameter", pname, r.value)
	ur.add_undo_method(mat, "set_shader_parameter", pname, mat.get_shader_parameter(pname))
	ur.commit_action()
	return ok({"node_path": node_path(node), "parameter": pname, "value": JsonConvert.to_json(r.value, 1)})


static func shader_uniforms(mat: ShaderMaterial) -> Array:
	var out: Array = []
	if mat.shader == null:
		return out
	for u in mat.shader.get_shader_uniform_list(true):
		if int(u.usage) & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP | PROPERTY_USAGE_CATEGORY):
			continue
		var uname := str(u.name)
		out.append({"name": uname, "type": type_string(int(u.type)), "value": JsonConvert.to_json(mat.get_shader_parameter(uname), 1)})
	return out


static func _convert_uniform(mat: ShaderMaterial, pname: String, value: Variant) -> Dictionary:
	for u in mat.shader.get_shader_uniform_list(true):
		if str(u.name) == pname:
			return JsonConvert.from_json(value, u)
	var names: Array = shader_uniforms(mat).map(func(e: Dictionary) -> String: return e.name)
	return {"ok": false, "value": null, "error": "The shader has no uniform '%s' (has: %s)" % [pname, ", ".join(names)]}


static func _similar(type: String) -> Array:
	var out: Array = []
	for c in ClassDB.get_inheriters_from_class("Resource"):
		if c.to_lower().contains(type.to_lower()) or type.to_lower().similarity(c.to_lower()) > 0.6:
			out.append(c)
	return out.slice(0, 8)


func group_title() -> String:
	return "Resources and shader materials"


func relevant_classes() -> Array:
	return ["ShaderMaterial", "Shader"]
