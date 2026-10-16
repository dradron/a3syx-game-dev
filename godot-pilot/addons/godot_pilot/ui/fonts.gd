@tool
extends RefCounted
## Roboto for the chat UI (Google Fonts, SIL Open Font License; see fonts/OFL.txt).
##
## The variable font files are loaded at runtime (the fonts folder has a .gdignore, so Godot
## does not import them) and given weights with FontVariation. Characters Roboto lacks
## (arrows, emoji, CJK...) fall back to the editor's own font.

const DIR := "res://addons/godot_pilot/fonts/"

static var _fonts := {}  # "regular" / "bold" / "italic" / "bold_italic" / "medium" -> Font
static var _theme: Theme = null


static func _make(file: String, weight: int) -> Font:
	var ff := FontFile.new()
	if ff.load_dynamic_font(DIR + file) != OK:
		return null
	var base := EditorInterface.get_editor_theme().default_font if Engine.is_editor_hint() and EditorInterface.get_editor_theme() != null else null
	if base != null:
		ff.fallbacks = [base]
	var v := FontVariation.new()
	v.base_font = ff
	var ts := TextServerManager.get_primary_interface()
	v.variation_opentype = {ts.name_to_tag("wght"): weight}
	return v


static func get_font(style: String) -> Font:
	if _fonts.has(style):
		return _fonts[style]
	var f: Font = null
	match style:
		"regular":
			f = _make("Roboto-Variable.ttf", 400)
		"medium":
			f = _make("Roboto-Variable.ttf", 500)
		"bold":
			f = _make("Roboto-Variable.ttf", 600)
		"italic":
			f = _make("Roboto-Italic-Variable.ttf", 400)
		"bold_italic":
			f = _make("Roboto-Italic-Variable.ttf", 600)
	_fonts[style] = f
	return f


## A theme that makes everything under a control use Roboto (code blocks keep their own
## monospace font). Returns null if the font files are missing.
static func chat_theme() -> Theme:
	if _theme != null:
		return _theme
	var regular := get_font("regular")
	if regular == null:
		return null
	var t := Theme.new()
	t.default_font = regular
	t.set_font("normal_font", "RichTextLabel", regular)
	t.set_font("bold_font", "RichTextLabel", get_font("bold"))
	t.set_font("italics_font", "RichTextLabel", get_font("italic"))
	t.set_font("bold_italics_font", "RichTextLabel", get_font("bold_italic"))
	_theme = t
	return t
