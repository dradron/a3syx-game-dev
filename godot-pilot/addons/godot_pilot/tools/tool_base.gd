@tool
extends RefCounted
## One tool: name, description, JSON Schema for its input, read/write kind and a handler.
## Handlers take the argument Dictionary and return (or await to) a result Dictionary:
##   { "ok": bool, "result": Variant, "error": String }
## A result may also carry "images": [{ "data": base64, "mime_type": "image/png" }].

const KIND_READ := "read"
const KIND_WRITE := "write"

var name: String
var description: String
var input_schema: Dictionary
var kind: String
var handler: Callable
## Dangerous tools (terminal commands, running editor scripts) ask before running even when
## Auto-approve is on, unless the user also allowed them ("auto_approve_dangerous").
var dangerous := false


func _init(p_name: String, p_kind: String, p_description: String, p_schema: Dictionary, p_handler: Callable) -> void:
	name = p_name
	kind = p_kind
	description = p_description
	input_schema = p_schema
	handler = p_handler


func is_write() -> bool:
	return kind == KIND_WRITE


func to_dict() -> Dictionary:
	return {"name": name, "description": description, "input_schema": input_schema, "kind": kind}


static func ok(result: Variant = null) -> Dictionary:
	return {"ok": true, "result": result, "error": ""}


static func fail(message: String, result: Variant = null) -> Dictionary:
	return {"ok": false, "result": result, "error": message}
