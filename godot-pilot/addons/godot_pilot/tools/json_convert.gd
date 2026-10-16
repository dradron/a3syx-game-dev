@tool
extends RefCounted
## Converts between JSON-friendly values and Godot Variants.
##
## to_json():   Variant -> JSON-safe value (vectors become arrays, resources become dicts).
## from_json(): JSON value + target property info -> Variant of the right type.
##
## Accepted JSON shapes when writing:
##   Vector2/3/4(i): [x, y(, z, w)] or {"x":..,"y":..} or "Vector2(1, 2)"
##   Color:          "#ff8800", "#ff8800cc", "red", [r, g, b(, a)] or {"r":..,"g":..,"b":..}
##   NodePath:       "../Camera2D"
##   enums:          the integer value or the option name ("Always")
##   Resource:       "res://path.tres" to load, or {"_type": "RectangleShape2D", "size": [32, 32]}
##                   to create an inline resource, or null to clear.

const MAX_DEPTH := 4
const MAX_ARRAY := 256


# ---------------------------------------------------------------- Variant -> JSON

## Drops float32 noise (0.785398185253143 -> 0.7854) so results cost fewer tokens. Ints and
## integer components pass through unchanged; tiny values keep their precision.
static func num(v: Variant) -> Variant:
	if typeof(v) != TYPE_FLOAT:
		return v
	var f: float = v
	if f == 0.0 or absf(f) < 0.001 or absf(f) >= 1e15:
		return f
	return snappedf(f, 0.0001)

static func to_json(value: Variant, depth: int = 0) -> Variant:
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return value
		TYPE_FLOAT:
			if is_nan(value) or is_inf(value):
				return str(value)
			return num(value)
		TYPE_STRING_NAME, TYPE_NODE_PATH:
			return str(value)
		TYPE_VECTOR2, TYPE_VECTOR2I:
			return [num(value.x), num(value.y)]
		TYPE_VECTOR3, TYPE_VECTOR3I:
			return [num(value.x), num(value.y), num(value.z)]
		TYPE_VECTOR4, TYPE_VECTOR4I:
			return [num(value.x), num(value.y), num(value.z), num(value.w)]
		TYPE_COLOR:
			return "#" + value.to_html(value.a < 1.0)
		TYPE_RECT2, TYPE_RECT2I:
			return {"position": [num(value.position.x), num(value.position.y)], "size": [num(value.size.x), num(value.size.y)]}
		TYPE_ARRAY, TYPE_PACKED_BYTE_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, \
		TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_STRING_ARRAY, \
		TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_COLOR_ARRAY:
			if depth >= MAX_DEPTH:
				return "<%s of %d items>" % [type_string(typeof(value)), value.size()]
			var out: Array = []
			for i in mini(value.size(), MAX_ARRAY):
				out.append(to_json(value[i], depth + 1))
			if value.size() > MAX_ARRAY:
				out.append("... %d more" % (value.size() - MAX_ARRAY))
			return out
		TYPE_DICTIONARY:
			if depth >= MAX_DEPTH:
				return "<Dictionary of %d keys>" % value.size()
			var d := {}
			for k in value:
				d[str(k)] = to_json(value[k], depth + 1)
			return d
		TYPE_OBJECT:
			return _object_to_json(value, depth)
	# Transforms, Basis, Quaternion, Plane, AABB, Projection, Callable, Signal, RID...
	return var_to_str(value)


static func _object_to_json(obj: Object, depth: int) -> Variant:
	if obj == null or not is_instance_valid(obj):
		return null
	if obj is Node:
		return {"_node": str(obj.name), "_type": obj.get_class()}
	if obj is Resource:
		var res := obj as Resource
		var d := {"_type": _class_of(res)}
		var path := res.resource_path
		var embedded := path == "" or path.contains("::")
		if not embedded:
			d["path"] = path
			return d
		if depth >= 2:
			return d
		# Inline (sub-)resource: include its stored, editor-visible properties.
		for p in res.get_property_list():
			if not _is_editor_value(p):
				continue
			var pname: String = p.name
			if pname.begins_with("resource_") or pname == "script":
				continue
			var v: Variant = res.get(pname)
			if values_equal(v, ClassDB.class_get_property_default_value(res.get_class(), pname)):
				continue
			d[pname] = to_json(v, depth + 1)
		return d
	return {"_type": obj.get_class()}


## Equality that never errors on mismatched types (GDScript 4 raises on e.g. Vector2 == int).
static func values_equal(a: Variant, b: Variant) -> bool:
	var ta := typeof(a)
	var tb := typeof(b)
	if ta != tb:
		return ta in [TYPE_INT, TYPE_FLOAT] and tb in [TYPE_INT, TYPE_FLOAT] and a == b
	return a == b


static func _class_of(obj: Object) -> String:
	var s: Script = obj.get_script()
	if s != null and s.get_global_name() != &"":
		return str(s.get_global_name())
	return obj.get_class()


static func _is_editor_value(p: Dictionary) -> bool:
	var usage: int = p.usage
	if usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP):
		return false
	return (usage & PROPERTY_USAGE_EDITOR) != 0


# ---------------------------------------------------------------- JSON -> Variant

## Returns { "ok": bool, "value": Variant, "error": String }.
static func from_json(value: Variant, prop: Dictionary) -> Dictionary:
	var type: int = prop.get("type", TYPE_NIL)
	var hint: int = prop.get("hint", PROPERTY_HINT_NONE)
	var hint_string: String = prop.get("hint_string", "")

	if value == null:
		if type == TYPE_OBJECT or type == TYPE_NIL:
			return _ok(null)
		return _err("null is not valid for a %s property" % type_string(type))

	# Allow Godot literal syntax for any type, e.g. "Vector2(1, 2)" or "Transform2D(...)".
	if typeof(value) == TYPE_STRING and type not in [TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH, TYPE_OBJECT, TYPE_NIL, TYPE_COLOR, TYPE_INT]:
		var parsed: Variant = str_to_var(value)
		if parsed != null and typeof(parsed) == type:
			return _ok(parsed)

	match type:
		TYPE_NIL:
			return _ok(value)
		TYPE_BOOL:
			if typeof(value) == TYPE_BOOL:
				return _ok(value)
			if typeof(value) in [TYPE_INT, TYPE_FLOAT]:
				return _ok(value != 0)
			if typeof(value) == TYPE_STRING and value.to_lower() in ["true", "false"]:
				return _ok(value.to_lower() == "true")
			return _err("expected a boolean")
		TYPE_INT:
			return _to_int(value, hint, hint_string)
		TYPE_FLOAT:
			if typeof(value) in [TYPE_INT, TYPE_FLOAT]:
				return _ok(float(value))
			if typeof(value) == TYPE_STRING and value.is_valid_float():
				return _ok(value.to_float())
			return _err("expected a number")
		TYPE_STRING:
			return _ok(value if typeof(value) == TYPE_STRING else JSON.stringify(value))
		TYPE_STRING_NAME:
			return _ok(StringName(str(value)))
		TYPE_NODE_PATH:
			return _ok(NodePath(str(value)))
		TYPE_VECTOR2, TYPE_VECTOR2I, TYPE_VECTOR3, TYPE_VECTOR3I, TYPE_VECTOR4, TYPE_VECTOR4I:
			return _to_vector(value, type)
		TYPE_COLOR:
			return _to_color(value)
		TYPE_RECT2, TYPE_RECT2I:
			if typeof(value) == TYPE_DICTIONARY and value.has("position") and value.has("size"):
				var pos := _nums(value.position, 2)
				var size := _nums(value.size, 2)
				if pos.size() == 2 and size.size() == 2:
					var r := Rect2(pos[0], pos[1], size[0], size[1])
					return _ok(Rect2i(r) if type == TYPE_RECT2I else r)
			var n := _nums(value, 4)
			if n.size() == 4:
				var r2 := Rect2(n[0], n[1], n[2], n[3])
				return _ok(Rect2i(r2) if type == TYPE_RECT2I else r2)
			return _err("expected {\"position\": [x, y], \"size\": [w, h]} or [x, y, w, h]")
		TYPE_OBJECT:
			return _to_resource(value, hint_string)
		TYPE_ARRAY:
			if typeof(value) != TYPE_ARRAY:
				return _err("expected an array")
			if hint == PROPERTY_HINT_ARRAY_TYPE and hint_string != "":
				return _to_typed_array(value, hint_string)
			return _ok(value)
		TYPE_DICTIONARY:
			if typeof(value) != TYPE_DICTIONARY:
				return _err("expected an object")
			return _ok(value)
		TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_VECTOR3_ARRAY, TYPE_PACKED_COLOR_ARRAY, \
		TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_INT32_ARRAY, \
		TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_BYTE_ARRAY:
			return _to_packed(value, type)
	if typeof(value) == type:
		return _ok(value)
	return _err("cannot convert %s to %s; use Godot literal syntax such as \"%s(...)\"" % [
		type_string(typeof(value)), type_string(type), type_string(type)])


## Convert using the type of the property's current value (for indexed paths like "position:x").
static func from_json_like(value: Variant, current: Variant) -> Dictionary:
	var prop := {"type": typeof(current)}
	if current is Resource:
		prop["hint_string"] = (current as Resource).get_class()
	return from_json(value, prop)


static func _to_int(value: Variant, hint: int, hint_string: String) -> Dictionary:
	if typeof(value) == TYPE_BOOL:
		return _ok(int(value))
	if typeof(value) in [TYPE_INT, TYPE_FLOAT]:
		return _ok(int(value))
	if typeof(value) == TYPE_STRING:
		if value.is_valid_int():
			return _ok(value.to_int())
		if hint in [PROPERTY_HINT_ENUM, PROPERTY_HINT_FLAGS] and hint_string != "":
			var opts := enum_options(hint_string)
			var wanted: String = value.to_lower().replace(" ", "").replace("_", "")
			for opt_name: String in opts:
				if opt_name.to_lower().replace(" ", "").replace("_", "") == wanted:
					return _ok(opts[opt_name])
			return _err("unknown option '%s'; valid options: %s" % [value, ", ".join(opts.keys())])
	return _err("expected an integer")


## Parses "A,B:5,C" enum hint strings into { "A": 0, "B": 5, "C": 6 }.
static func enum_options(hint_string: String) -> Dictionary:
	var out := {}
	var next := 0
	for part in hint_string.split(","):
		var item := part.strip_edges()
		if item == "":
			continue
		var pieces := item.split(":")
		var label := pieces[0]
		var v := next
		if pieces.size() > 1 and pieces[1].is_valid_int():
			v = pieces[1].to_int()
		out[label] = v
		next = v + 1
	return out


static func _nums(value: Variant, n: int) -> Array:
	var out: Array = []
	if typeof(value) == TYPE_ARRAY:
		for v in value:
			if typeof(v) not in [TYPE_INT, TYPE_FLOAT]:
				return []
			out.append(float(v))
	elif typeof(value) == TYPE_DICTIONARY:
		for k in ["x", "y", "z", "w"].slice(0, n):
			if not value.has(k) or typeof(value[k]) not in [TYPE_INT, TYPE_FLOAT]:
				return []
			out.append(float(value[k]))
	elif typeof(value) in [TYPE_INT, TYPE_FLOAT]:
		for i in n:
			out.append(float(value))
	if out.size() != n:
		return []
	return out


static func _to_vector(value: Variant, type: int) -> Dictionary:
	var dims := {TYPE_VECTOR2: 2, TYPE_VECTOR2I: 2, TYPE_VECTOR3: 3, TYPE_VECTOR3I: 3, TYPE_VECTOR4: 4, TYPE_VECTOR4I: 4}
	var n: int = dims[type]
	var a := _nums(value, n)
	if a.is_empty():
		return _err("expected %s as an array of %d numbers" % [type_string(type), n])
	match type:
		TYPE_VECTOR2: return _ok(Vector2(a[0], a[1]))
		TYPE_VECTOR2I: return _ok(Vector2i(roundi(a[0]), roundi(a[1])))
		TYPE_VECTOR3: return _ok(Vector3(a[0], a[1], a[2]))
		TYPE_VECTOR3I: return _ok(Vector3i(roundi(a[0]), roundi(a[1]), roundi(a[2])))
		TYPE_VECTOR4: return _ok(Vector4(a[0], a[1], a[2], a[3]))
	return _ok(Vector4i(roundi(a[0]), roundi(a[1]), roundi(a[2]), roundi(a[3])))


static func _to_color(value: Variant) -> Dictionary:
	if typeof(value) == TYPE_STRING:
		var s: String = value.strip_edges()
		if s.begins_with("Color("):
			var parsed: Variant = str_to_var(s)
			if typeof(parsed) == TYPE_COLOR:
				return _ok(parsed)
		var sentinel := Color(0, 0, 0, -1)
		var c := Color.from_string(s, sentinel)
		if c != sentinel:
			return _ok(c)
		return _err("unknown color '%s'; use \"#rrggbb\", a color name or [r, g, b, a]" % s)
	if typeof(value) == TYPE_DICTIONARY and value.has("r"):
		return _ok(Color(float(value.r), float(value.get("g", 0)), float(value.get("b", 0)), float(value.get("a", 1))))
	if typeof(value) == TYPE_ARRAY and value.size() in [3, 4]:
		var a := _nums(value, value.size())
		if not a.is_empty():
			var alpha: float = a[3] if a.size() == 4 else 1.0
			var col := Color(a[0], a[1], a[2], alpha)
			if a.max() > 1.0:  # 0-255 style
				col = Color8(int(a[0]), int(a[1]), int(a[2]), int(alpha * 255.0) if a.size() == 3 else int(a[3]))
			return _ok(col)
	return _err("expected a color")


static func _to_packed(value: Variant, type: int) -> Dictionary:
	if typeof(value) != TYPE_ARRAY:
		return _err("expected an array")
	match type:
		TYPE_PACKED_VECTOR2_ARRAY:
			var pv2 := PackedVector2Array()
			for item in value:
				var r := _to_vector(item, TYPE_VECTOR2)
				if not r.ok:
					return r
				pv2.append(r.value)
			return _ok(pv2)
		TYPE_PACKED_VECTOR3_ARRAY:
			var pv3 := PackedVector3Array()
			for item in value:
				var r := _to_vector(item, TYPE_VECTOR3)
				if not r.ok:
					return r
				pv3.append(r.value)
			return _ok(pv3)
		TYPE_PACKED_COLOR_ARRAY:
			var pc := PackedColorArray()
			for item in value:
				var r := _to_color(item)
				if not r.ok:
					return r
				pc.append(r.value)
			return _ok(pc)
		TYPE_PACKED_STRING_ARRAY:
			var ps := PackedStringArray()
			for item in value:
				ps.append(str(item))
			return _ok(ps)
	# Numeric packed arrays: let Godot convert from a plain Array of numbers.
	for item in value:
		if typeof(item) not in [TYPE_INT, TYPE_FLOAT]:
			return _err("expected an array of numbers")
	match type:
		TYPE_PACKED_FLOAT32_ARRAY: return _ok(PackedFloat32Array(value))
		TYPE_PACKED_FLOAT64_ARRAY: return _ok(PackedFloat64Array(value))
		TYPE_PACKED_INT32_ARRAY: return _ok(PackedInt32Array(value))
		TYPE_PACKED_INT64_ARRAY: return _ok(PackedInt64Array(value))
	return _ok(PackedByteArray(value))


static func _to_typed_array(value: Array, hint_string: String) -> Dictionary:
	# hint_string looks like "Vector2", "int", "Texture2D" or "24/17:Shape2D".
	var elem := hint_string
	if elem.contains(":"):
		elem = elem.get_slice(":", elem.get_slice_count(":") - 1)
	var elem_prop := {}
	var builtin := _builtin_type_from_name(elem)
	if builtin != TYPE_NIL:
		elem_prop = {"type": builtin}
	else:
		elem_prop = {"type": TYPE_OBJECT, "hint_string": elem}
	var out: Array = []
	for item in value:
		var r := from_json(item, elem_prop)
		if not r.ok:
			return _err("array element: " + r.error)
		out.append(r.value)
	return _ok(out)


static func _builtin_type_from_name(type_name: String) -> int:
	for t in TYPE_MAX:
		if type_string(t) == type_name:
			return t
	return TYPE_NIL


static func _to_resource(value: Variant, hint_string: String) -> Dictionary:
	var allowed := hint_string.split(",", false) if hint_string != "" else PackedStringArray()
	var res: Resource = null
	if typeof(value) == TYPE_STRING:
		var path: String = value
		if not path.begins_with("res://") and not path.begins_with("uid://"):
			return _err("resource values must be a res:// path or {\"_type\": \"ClassName\", ...}")
		if not ResourceLoader.exists(path):
			return _err("resource not found: " + path)
		res = load(path)
		if res == null:
			return _err("failed to load " + path)
	elif typeof(value) == TYPE_DICTIONARY:
		var d: Dictionary = value
		if d.has("path") and not d.has("_type"):
			return _to_resource(d.path, hint_string)
		var cls := str(d.get("_type", d.get("class", "")))
		if cls == "":
			return _err("inline resources need a \"_type\" key, e.g. {\"_type\": \"RectangleShape2D\"}")
		var created := instantiate_class(cls)
		if created == null or not created is Resource:
			return _err("'%s' is not an instantiable Resource class" % cls)
		res = created
		for key: String in d:
			if key in ["_type", "class"]:
				continue
			var r := apply_property(res, key, d[key])
			if not r.ok:
				return _err("%s.%s: %s" % [cls, key, r.error])
	else:
		return _err("expected a res:// path, an object with \"_type\", or null")
	if not allowed.is_empty():
		var matches := false
		for a in allowed:
			if res.is_class(a.strip_edges()) or _class_of(res) == a.strip_edges():
				matches = true
		if not matches:
			return _err("expected a %s, got %s" % [" or ".join(allowed), _class_of(res)])
	return _ok(res)


## Creates an instance of a built-in class or a global script class (class_name).
static func instantiate_class(cls: String) -> Object:
	if ClassDB.class_exists(cls):
		if not ClassDB.can_instantiate(cls):
			return null
		return ClassDB.instantiate(cls)
	for entry in ProjectSettings.get_global_class_list():
		if str(entry["class"]) == cls:
			var script: Script = load(entry.path)
			if script != null and script.can_instantiate():
				return script.new()
	return null


## Returns true if `cls` names a built-in or script class that inherits `base`.
static func class_inherits(cls: String, base: String) -> bool:
	if ClassDB.class_exists(cls):
		return ClassDB.is_parent_class(cls, base)
	for entry in ProjectSettings.get_global_class_list():
		if str(entry["class"]) == cls:
			return class_inherits(str(entry.base), base)
	return false


static func find_property(obj: Object, prop_name: String) -> Dictionary:
	for p in obj.get_property_list():
		if p.name == prop_name:
			return p
	return {}


## Converts `value` for obj.prop_name. Returns { ok, value, error } without assigning.
static func convert_for(obj: Object, prop_name: String, value: Variant) -> Dictionary:
	if prop_name.contains(":"):
		var current: Variant = obj.get_indexed(NodePath(prop_name))
		if current == null and not _has_base_property(obj, prop_name):
			return _err("unknown property '%s' on %s" % [prop_name, obj.get_class()])
		return from_json_like(value, current)
	var prop := find_property(obj, prop_name)
	if prop.is_empty():
		return _err("unknown property '%s' on %s" % [prop_name, _class_of(obj)])
	if prop.type == TYPE_NIL:
		var current2: Variant = obj.get(prop_name)
		if current2 != null:
			return from_json_like(value, current2)
	return from_json(value, prop)


static func _has_base_property(obj: Object, indexed: String) -> bool:
	return not find_property(obj, indexed.get_slice(":", 0)).is_empty()


## Converts and assigns directly (used for objects that are not in the scene yet).
static func apply_property(obj: Object, prop_name: String, value: Variant) -> Dictionary:
	var r := convert_for(obj, prop_name, value)
	if not r.ok:
		return r
	if prop_name.contains(":"):
		obj.set_indexed(NodePath(prop_name), r.value)
	else:
		obj.set(prop_name, r.value)
	return r


static func _ok(v: Variant) -> Dictionary:
	return {"ok": true, "value": v, "error": ""}


static func _err(msg: String) -> Dictionary:
	return {"ok": false, "value": null, "error": msg}


# ---------------------------------------------------------------- safe text for the wire

static var _ctrl_re: RegEx
static var _ansi_re: RegEx


## JSON.stringify, but valid for strict parsers. Godot leaves control characters (ESC from
## terminal colours, \x01, ...) raw inside strings; Node and the model APIs reject that JSON
## (Claude Code then drops the MCP connection). They are escaped as \u00XX here.
static func stringify(value: Variant, indent: String = "") -> String:
	var s := JSON.stringify(value, indent)
	if _ctrl_re == null:
		_ctrl_re = RegEx.create_from_string("[%s-%s%s%s%s-%s]" % [char(1), char(8), char(11), char(12), char(14), char(31)])
	var matches := _ctrl_re.search_all(s)
	if matches.is_empty():
		return s
	var out := PackedStringArray()
	var last := 0
	for m in matches:
		out.append(s.substr(last, m.get_start() - last))
		out.append("\\u%04x" % s.unicode_at(m.get_start()))
		last = m.get_end()
	out.append(s.substr(last))
	return "".join(out)


## Command output without terminal colour and cursor codes (noise for the model, and tokens).
static func strip_ansi(text: String) -> String:
	if not text.contains(char(27)):
		return text
	if _ansi_re == null:
		# ESC then a CSI sequence (colours, cursor), an OSC sequence ending in BEL, or one character.
		_ansi_re = RegEx.create_from_string(char(27) + "(\\[[0-9;?]*[ -/]*[@-~]|\\][^%s]*%s|[@-Z\\\\_-])" % [char(7), char(7)])
	return _ansi_re.sub(text, "", true)
