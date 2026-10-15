@tool
extends RefCounted
## Single source of truth for every tool. The chat agent reads schemas from here and the
## bridge serves `list_tools` from here, so the MCP server never hard-codes a tool.

var _tools: Dictionary = {}  # name -> ToolBase
var _order: Array[String] = []
var _groups: Array = []  # keeps group objects (and their undo callbacks) alive


func register(tool: RefCounted) -> void:
	if _tools.has(tool.name):
		push_warning("GodotPilot: duplicate tool '%s' ignored" % tool.name)
		return
	_tools[tool.name] = tool
	_order.append(tool.name)


func register_group(group: RefCounted) -> void:
	_groups.append(group)
	for tool: RefCounted in group.get_tools():
		register(tool)


func get_tool(tool_name: String) -> RefCounted:
	return _tools.get(tool_name)


func has_tool(tool_name: String) -> bool:
	return _tools.has(tool_name)


func names() -> Array[String]:
	return _order.duplicate()


func list() -> Array:
	var out: Array = []
	for n in _order:
		out.append(_tools[n].to_dict())
	return out


func clear() -> void:
	_tools.clear()
	_order.clear()
	_groups.clear()
