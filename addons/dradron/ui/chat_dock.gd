@tool
extends VBoxContainer
## The Dradron dock: chat transcript, input, model picker, context chips, approvals,
## "Fix errors", chat history and the bridge status footer.

const Settings = preload("../settings.gd")
const AgentLoop = preload("../agent/agent_loop.gd")
const MessageView = preload("message_view.gd")
const SettingsDialog = preload("settings_dialog.gd")
const ClaudeCodeSession = preload("../agent/claude_code_session.gd")
const ModelPicker = preload("model_picker.gd")
const Icons = preload("icons.gd")
const Fonts = preload("fonts.gd")
const PromptRail = preload("prompt_rail.gd")
const SmoothScroll = preload("smooth_scroll.gd")
const ImagePreview = preload("image_preview.gd")
const VoiceInput = preload("voice_input.gd")
const ToolGroup = preload("../tools/tool_group.gd")
const HistoryPanel = preload("history_panel.gd")

const CHAT_DIR := "user://dradron/chats"
const MAX_HISTORY_MENU := 100
const CONTEXT_LIMIT := 20000
const FETCH_MODELS_ITEM := "Fetch models…"

const CHIPS := [
	["scene", "Scene tree", "Attach the edited scene's node tree"],
	["selection", "Selection", "Attach the selected nodes and their changed properties"],
	["script", "Open script", "Attach the script open in the Script editor"],
	["errors", "Errors", "Attach the latest errors from the Output panel and Debugger"],
]
## Icon for each context chip in the + menu (see ui/icons.gd).
const CHIP_ICONS := {"scene": "account_tree", "selection": "arrow_selector_tool", "script": "code", "errors": "error"}

var plugin: EditorPlugin
var agent: RefCounted

var _scale := 1.0
var _model_select: ModelPicker
var _new_btn: Button
var _history_btn: IconButton
var _history_panel: Control = null
var _settings_btn: Button
var _scroll: ScrollContainer
var _messages: MessageView
var _chips := {}  # context key -> attached to the next message
var _images: Array = []  # [{data, media_type, texture, label}] attached to the next message
var _file_dialog: EditorFileDialog
var _prompt: TextEdit
var _send_btn: Button
var _stop_btn: Button
var _auto_approve: Button
var _footer: Label  # status line: activity while running (hidden when idle)
var _status_row: HBoxContainer
var _conn_dot: Label
var _spinner: Label
var _status_meta: Label
var _tip: Label
var _attach_row: HFlowContainer
## Messages typed while the agent works; each is sent when the previous run finishes.
## Each item: {text, images (as in _images), chips (context keys)}: what was attached when the
## message was queued goes with it.
var _queue: Array[Dictionary] = []
var _queue_box: VBoxContainer
## A queued message the user chose to "Send now": sent as soon as the stopped run ends.
var _send_now: Dictionary = {}
var _plus_btn: PlusButton
var _usage_ring: Control
var _usage_label: Label
var _run_started := 0
var _run_tokens := 0
var _run_tokens_estimated := true
var _phase := ""
var _settings_dialog: SettingsDialog

var _bubble: MessageView.AssistantBubble = null
var _cards := {}  # tool call id -> ToolCard
var _chat_id := ""
var _chat_title := ""
var _stick_to_bottom := true
var _save_pending := false
const SAVE_INTERVAL_MS := 1500
var _last_save_ms := -SAVE_INTERVAL_MS
## A reply being written is saved at most this often (each save writes the whole chat).
const LIVE_SAVE_MS := 5000
## Reply text streamed since the history last changed: the step Godot would lose in a crash.
var _live_text := ""
## How the editor is going away, saved with the chat: "" (still running, so finding it on the
## next start means a crash), "closed" or "restart" (Dradron restarted it).
var _exit_kind := ""
## After a crash the task continues by itself after AUTO_RESUME_SECONDS, but at most
## MAX_AUTO_RESUMES times in a row, so a step that crashes Godot every time is not repeated.
const AUTO_RESUME_SECONDS := 5
const MAX_AUTO_RESUMES := 2
var _auto_resumes := 0
var _active_model := ""  # exact model id reported for the latest reply


func setup(p_plugin: EditorPlugin) -> void:
	plugin = p_plugin


func _ready() -> void:
	if plugin == null:
		return  # opened as a scene in the editor, not as the dock
	_scale = EditorInterface.get_editor_scale()
	custom_minimum_size = Vector2(300, 300) * _scale
	# Roboto for all chat text (code keeps its monospace font).
	var chat_theme := Fonts.chat_theme()
	if chat_theme != null:
		theme = chat_theme
	_build_ui()
	# Pointing-hand cursor on everything clickable, including buttons created later (tool
	# cards, Copy buttons, approvals, settings) and the popovers opened from the dock.
	_apply_pointer_cursor(self)
	get_tree().node_added.connect(_on_node_added)
	if Engine.has_meta("dradron_updated_to"):
		var v := str(Engine.get_meta("dradron_updated_to"))
		Engine.remove_meta("dradron_updated_to")
		_messages.add_notice.call_deferred("Dradron updated to %s." % v)
	if Engine.has_meta("dradron_migrated"):
		_messages.add_notice.call_deferred(str(Engine.get_meta("dradron_migrated")))
		Engine.remove_meta("dradron_migrated")
	agent = AgentLoop.new(plugin.registry, plugin.executor, get_tree())
	agent.plugin = plugin
	agent.turn_started.connect(_on_turn_started)
	agent.text_delta.connect(_on_text_delta)
	agent.thinking.connect(_on_thinking)
	agent.tool_call_streaming.connect(_on_tool_streaming)
	agent.tool_call_ready.connect(_on_tool_ready)
	agent.tool_call_result.connect(_on_tool_result)
	agent.notice.connect(_on_notice)
	agent.finished.connect(_on_finished)
	agent.history_changed.connect(_on_history_changed)
	agent.model_used.connect(_on_model_used)
	agent.output_tokens.connect(_on_output_tokens)
	plugin.executor.approval_handler = _on_approval_requested
	plugin.executor.tool_started.connect(_on_executor_started)
	plugin.executor.tool_finished.connect(_on_executor_finished)
	plugin.bridge.status_changed.connect(func(_s: String) -> void: _update_footer())
	_settings_dialog = SettingsDialog.new()
	_settings_dialog.setup(plugin)
	_settings_dialog.settings_saved.connect(_on_settings_saved)
	add_child(_settings_dialog)
	_file_dialog = EditorFileDialog.new()
	_file_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILES
	_file_dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	_file_dialog.title = "Attach images"
	_file_dialog.add_filter("*.png, *.jpg, *.jpeg, *.webp, *.bmp, *.tga", "Images")
	_file_dialog.files_selected.connect(_on_image_files_selected)
	add_child(_file_dialog)
	for target in [_prompt, _scroll]:
		target.set_drag_forwarding(Callable(), _can_drop_images, _drop_images)
	get_window().files_dropped.connect(_on_os_files_dropped)
	set_process(false)
	_refresh_models()
	_apply_text_size()
	_restore_last_chat()


## Marks a popover (which lives outside the dock) as part of Dradron's UI.
const UI_META := "dradron_ui"


func _apply_pointer_cursor(root: Node) -> void:
	if root is BaseButton:
		(root as Control).mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	for c in root.get_children():
		_apply_pointer_cursor(c)


func _on_node_added(n: Node) -> void:
	if not n is BaseButton:
		return
	var p := n
	while p != null:
		if p == self or p.has_meta(UI_META):
			(n as Control).mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			return
		p = p.get_parent()


func shutdown() -> void:
	if get_tree() != null and get_tree().node_added.is_connected(_on_node_added):
		get_tree().node_added.disconnect(_on_node_added)
	_close_history()
	if agent != null:
		if _exit_kind == "":
			_exit_kind = "closed"
		_save_chat()
		agent.shutdown()
	_limit_serial += 1  # stops the countdown; the wait itself stays saved with the chat
	_set_keep_awake(false)
	for card in _cards.values():
		if is_instance_valid(card) and card.is_awaiting():
			card.resolve("reject")
	if plugin != null and plugin.executor != null:
		if plugin.executor.tool_started.is_connected(_on_executor_started):
			plugin.executor.tool_started.disconnect(_on_executor_started)
		if plugin.executor.tool_finished.is_connected(_on_executor_finished):
			plugin.executor.tool_finished.disconnect(_on_executor_finished)
	if is_inside_tree() and get_window().files_dropped.is_connected(_on_os_files_dropped):
		get_window().files_dropped.disconnect(_on_os_files_dropped)


# ---------------------------------------------------------------- layout

const PLUS_FIX_ERRORS := 100
const PLUS_ATTACH_IMAGE := 101
const PLUS_ATTACH_SCREENSHOT := 102
const MAX_IMAGES := 8
const MAX_IMAGE_SIDE := 1568  # longest side Claude reads at full detail
const IMAGE_EXTENSIONS := ["png", "jpg", "jpeg", "webp", "bmp", "tga", "svg"]
const SPINNER := ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
const TIPS := [
	"Tip: press + to attach the scene tree, the selection, the open script or recent errors.",
	"Tip: every change Dradron makes can be undone with Ctrl+Z.",
	"Tip: after running your game, + then Fix errors sends the errors to Dradron.",
	"Tip: ask Dradron to run the scene and check its own work.",
	"Tip: turn on Auto to let changes run without asking.",
	"Tip: unsure about an API? Dradron can read Godot's class reference for you.",
]


func _icon(icon_name: String) -> Texture2D:
	var theme := EditorInterface.get_editor_theme()
	return theme.get_icon(icon_name, "EditorIcons") if theme != null and theme.has_icon(icon_name, "EditorIcons") else null


func _color(color_name: String, fallback: Color) -> Color:
	var theme := EditorInterface.get_editor_theme()
	return theme.get_color(color_name, "Editor") if theme != null and theme.has_color(color_name, "Editor") else fallback


func _build_ui() -> void:
	add_theme_constant_override("separation", int(6 * _scale))

	# Top bar: connection dot, title, new chat, history, settings.
	var top := HBoxContainer.new()
	add_child(top)
	_conn_dot = Label.new()
	_conn_dot.text = "●"
	_conn_dot.mouse_filter = Control.MOUSE_FILTER_STOP
	top.add_child(_conn_dot)
	var title := Label.new()
	title.text = "Dradron"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.add_theme_color_override("font_color", Color(0.78, 0.82, 0.9))
	top.add_child(title)
	var icon_size := Vector2(24, 24) * _scale
	_new_btn = IconButton.new("plus")
	_new_btn.tooltip_text = "New chat"
	_new_btn.custom_minimum_size = icon_size
	_new_btn.pressed.connect(_on_new_chat_pressed)
	top.add_child(_new_btn)
	_history_btn = IconButton.new("history")
	_history_btn.tooltip_text = "Previous chats in this project"
	_history_btn.custom_minimum_size = icon_size
	_history_btn.pressed.connect(_toggle_history)
	top.add_child(_history_btn)
	_settings_btn = IconButton.new("gear")
	_settings_btn.tooltip_text = "Settings"
	_settings_btn.custom_minimum_size = icon_size
	_settings_btn.pressed.connect(func() -> void: _settings_dialog.open())
	top.add_child(_settings_btn)

	# Transcript.
	# Transcript plus, on its right, the rail of the user's prompts.
	var transcript_row := HBoxContainer.new()
	transcript_row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	transcript_row.add_theme_constant_override("separation", 0)
	add_child(transcript_row)
	_scroll = ScrollContainer.new()
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	# The prompt rail beside the chat is its scrollbar; the wheel still scrolls the chat.
	_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER
	transcript_row.add_child(_scroll)
	var pad := MarginContainer.new()
	pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pad.add_theme_constant_override("margin_left", int(4 * _scale))
	pad.add_theme_constant_override("margin_right", int(4 * _scale))
	pad.add_theme_constant_override("margin_top", int(6 * _scale))
	pad.add_theme_constant_override("margin_bottom", int(6 * _scale))
	_scroll.add_child(pad)
	_messages = MessageView.new()
	_messages.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pad.add_child(_messages)
	_smooth_scroll = SmoothScroll.new()
	_smooth_scroll.setup(_scroll, _scale)
	add_child(_smooth_scroll)
	_prompt_rail = PromptRail.new()
	_prompt_rail.setup(_scroll, _messages, _scale)
	_prompt_rail.smooth = _smooth_scroll
	transcript_row.add_child(_prompt_rail)
	_messages.set_text_size(int(Settings.get_value("ui/font_size")))
	_scroll.get_v_scroll_bar().changed.connect(_on_scroll_range_changed)
	_scroll.get_v_scroll_bar().value_changed.connect(_on_scroll_value_changed)
	pad.item_rect_changed.connect(_check_window)

	# Status line: what the agent is doing (spinner, elapsed time, tokens), or model info when idle.
	var status_box := VBoxContainer.new()
	status_box.add_theme_constant_override("separation", 0)
	add_child(status_box)
	var status_row := HBoxContainer.new()
	status_row.add_theme_constant_override("separation", int(6 * _scale))
	status_row.visible = false
	status_box.add_child(status_row)
	_status_row = status_row
	_spinner = Label.new()
	_spinner.visible = false
	_spinner.add_theme_color_override("font_color", _color("accent_color", Color(0.45, 0.65, 1.0)))
	status_row.add_child(_spinner)
	_footer = Label.new()
	_footer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_footer.clip_text = true
	_footer.mouse_filter = Control.MOUSE_FILTER_STOP
	_footer.add_theme_font_size_override("font_size", int(12 * _scale))
	_footer.add_theme_color_override("font_color", Color(0.62, 0.68, 0.78))
	status_row.add_child(_footer)
	_status_meta = Label.new()
	_status_meta.add_theme_font_size_override("font_size", int(12 * _scale))
	_status_meta.add_theme_color_override("font_color", Color(0.55, 0.6, 0.7))
	status_row.add_child(_status_meta)
	_tip = Label.new()
	_tip.visible = false
	_tip.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tip.add_theme_font_size_override("font_size", int(11 * _scale))
	_tip.add_theme_color_override("font_color", Color(0.5, 0.55, 0.64))
	status_box.add_child(_tip)

	# Composer: attached context, the input, then + / model / usage / auto / send.
	var composer := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, 0.05)
	sb.border_color = Color(1, 1, 1, 0.13)
	sb.set_border_width_all(maxi(1, int(_scale)))
	sb.set_corner_radius_all(int(12 * _scale))
	sb.set_content_margin_all(8 * _scale)
	composer.add_theme_stylebox_override("panel", sb)
	add_child(composer)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", int(4 * _scale))
	composer.add_child(col)
	# Grip on top of the input: drag to resize it, double-click to reset.
	var grip := ResizeHandle.new()
	grip.setup(_scale)
	grip.dragged.connect(func(dy: float) -> void: _set_prompt_height(_prompt.custom_minimum_size.y - dy))
	grip.reset.connect(_reset_prompt_height)
	col.add_child(grip)
	_queue_box = VBoxContainer.new()
	_queue_box.add_theme_constant_override("separation", int(2 * _scale))
	_queue_box.visible = false
	col.add_child(_queue_box)
	_attach_row = HFlowContainer.new()
	_attach_row.visible = false
	col.add_child(_attach_row)
	_prompt = TextEdit.new()
	# Always opens at the compact default; dragging the grip resizes it for this session only.
	_prompt.custom_minimum_size.y = PROMPT_HEIGHT * _scale
	_prompt.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	# Indent the text to the left edge of the "+" glyph below it (drawn centred in a 28 px
	# button, arms 0.22 of its size), so the input and the toolbar line up.
	var text_box := StyleBoxEmpty.new()
	text_box.content_margin_left = roundf(28.0 * (0.5 - 0.22)) * _scale
	text_box.content_margin_right = text_box.content_margin_left
	for state in ["normal", "focus", "read_only"]:
		_prompt.add_theme_stylebox_override(state, text_box)
	_prompt.gui_input.connect(_on_input_gui)
	col.add_child(_prompt)

	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", int(6 * _scale))
	col.add_child(bar)
	_plus_btn = PlusButton.new()
	_plus_btn.custom_minimum_size = Vector2(28, 28) * _scale
	_plus_btn.tooltip_text = "Attach images, context, or fix errors"
	var pm := _plus_btn.get_popup()
	for i in CHIPS.size():
		pm.add_check_item("Attach " + str(CHIPS[i][1]).to_lower(), i)
		pm.set_item_tooltip(pm.get_item_index(i), CHIPS[i][2])
		pm.set_item_metadata(pm.get_item_index(i), CHIP_ICONS.get(CHIPS[i][0], ""))
	pm.add_separator()
	pm.add_item("Attach image…", PLUS_ATTACH_IMAGE)
	pm.set_item_metadata(pm.get_item_index(PLUS_ATTACH_IMAGE), "image")
	pm.set_item_tooltip(pm.get_item_index(PLUS_ATTACH_IMAGE), "Pick PNG / JPG / WebP files. You can also paste with Ctrl+V or drag images onto the chat.")
	pm.add_item("Attach editor screenshot", PLUS_ATTACH_SCREENSHOT)
	pm.set_item_metadata(pm.get_item_index(PLUS_ATTACH_SCREENSHOT), "screenshot_monitor")
	pm.set_item_tooltip(pm.get_item_index(PLUS_ATTACH_SCREENSHOT), "The running game if any, otherwise the 2D/3D editor view")
	pm.add_separator()
	pm.add_item("Fix errors", PLUS_FIX_ERRORS)
	pm.set_item_metadata(pm.get_item_index(PLUS_FIX_ERRORS), "bug_report")
	pm.set_item_tooltip(pm.get_item_index(PLUS_FIX_ERRORS), "Read the latest errors and ask Dradron to fix them")
	pm.hide_on_checkable_item_selection = false
	pm.id_pressed.connect(_on_plus_item)
	_plus_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.add_child(_plus_btn)
	_model_select = ModelPicker.new()
	_model_select.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_model_select.custom_minimum_size.x = 60 * _scale
	_model_select.add_theme_font_size_override("font_size", int(12 * _scale))
	_model_select.item_selected.connect(_on_model_selected)
	_model_select.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.add_child(_model_select)
	_usage_ring = UsageRing.new()
	_usage_ring.custom_minimum_size = Vector2(16, 16) * _scale
	_usage_ring.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_usage_ring.ring_color = _color("accent_color", Color(0.45, 0.65, 1.0))
	_usage_ring.visible = false
	bar.add_child(_usage_ring)
	_usage_label = Label.new()
	_usage_label.add_theme_font_size_override("font_size", int(12 * _scale))
	_usage_label.add_theme_color_override("font_color", Color(0.65, 0.7, 0.8))
	_usage_label.mouse_filter = Control.MOUSE_FILTER_STOP
	_usage_label.visible = false
	_usage_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.add_child(_usage_label)
	# Voice input through Windows voice typing (Win+H): speech lands in the input box.
	if OS.get_name() == "Windows" or VoiceInput.find_browser() != "":
		_mic_btn = IconButton.new("mic")
		_mic_btn.custom_minimum_size = Vector2(24, 24) * _scale
		_mic_btn.tooltip_text = "Speak: your words appear in the box"
		_mic_btn.pressed.connect(_on_mic_pressed)
		bar.add_child(_mic_btn)
	_auto_approve = Button.new()
	_auto_approve.text = "Auto"
	_auto_approve.toggle_mode = true
	_auto_approve.flat = true
	_auto_approve.tooltip_text = "Auto-approve.\nOn: Dradron runs every change without asking (you can still undo with Ctrl+Z).\nOff: each change waits for Approve / Reject."
	_auto_approve.add_theme_font_size_override("font_size", int(12 * _scale))
	var accent := _color("accent_color", Color(0.45, 0.65, 1.0))
	_auto_approve.add_theme_color_override("font_pressed_color", accent)
	_auto_approve.add_theme_color_override("font_hover_pressed_color", accent)
	_auto_approve.button_pressed = bool(Settings.get_value("auto_approve"))
	_auto_approve.toggled.connect(_on_auto_approve_toggled)
	_auto_approve.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.add_child(_auto_approve)
	var send := SendButton.new()
	send.accent = accent
	send.custom_minimum_size = Vector2(28, 28) * _scale
	send.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	send.size_flags_horizontal = Control.SIZE_SHRINK_END
	send.focus_mode = Control.FOCUS_NONE
	send.pressed.connect(_on_send_pressed)
	_send_btn = send
	bar.add_child(_send_btn)
	# Left: + / model / Auto. Right: usage, mic and send together.
	_model_select.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_model_select.clip_text = false
	bar.move_child(_auto_approve, _model_select.get_index() + 1)
	var push := Control.new()
	push.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	push.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar.add_child(push)
	bar.move_child(push, _auto_approve.get_index() + 1)
	_bar = bar
	_build_voice_row(col)
	_prompt.text_changed.connect(_update_send_button)
	_prompt.text_changed.connect(_on_prompt_edited)
	_stop_btn = _send_btn  # one button: send when idle, stop while running
	_update_send_button()
	_update_placeholder()
	_update_footer()


## True from the moment a message is sent until the run ends. The agent only sets its own
## `running` once run() starts, so the send/stop button follows this flag instead.
var _busy := false


func _update_send_button() -> void:
	var running: bool = _busy or (agent != null and agent.running)
	var typed := _prompt.text.strip_edges() != ""
	var send := _send_btn as SendButton
	# While a run is going, typed text turns Stop into "queue"; an empty box keeps Stop.
	send.running = running and not typed
	send.ready_to_send = typed or not _images.is_empty()
	send.tooltip_text = ("Queue (Enter): sent when the current task finishes" if typed else "Stop") if running else "Send (Enter)"
	send.queue_redraw()


func _update_placeholder() -> void:
	var has_history: bool = agent != null and not agent.history.is_empty()
	_prompt.placeholder_text = "Reply or ask a follow-up…" if has_history else "What are we building today?"


var _mic_btn: Button = null
var _prompt_rail: Control = null
var _smooth_scroll: Node = null

## Presses Win+H for the user: a hidden PowerShell call to user32 keybd_event. Kept as a
## script file so no command-line quoting is involved.
const VOICE_TYPING_PS1 := """Add-Type -Namespace Dradron -Name Keys -MemberDefinition '[DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, System.UIntPtr extra);'
[Dradron.Keys]::keybd_event(0x5B, 0, 0, [UIntPtr]::Zero)
[Dradron.Keys]::keybd_event(0x48, 0, 0, [UIntPtr]::Zero)
[Dradron.Keys]::keybd_event(0x48, 0, 2, [UIntPtr]::Zero)
[Dradron.Keys]::keybd_event(0x5B, 0, 2, [UIntPtr]::Zero)
"""


## Puts the cursor in the input box and opens Windows voice typing there.
func _start_voice_typing() -> void:
	_prompt.grab_focus()
	_prompt.set_caret_column(_prompt.get_line(_prompt.get_caret_line()).length())
	var path := OS.get_cache_dir().path_join("dradron/voice_typing.ps1")
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if FileAccess.get_file_as_string(path) != VOICE_TYPING_PS1:
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f == null:
			return
		f.store_string(VOICE_TYPING_PS1)
		f.close()
	OS.create_process("powershell.exe", PackedStringArray(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-File", path.replace("/", "\\")]), false)


# ---------------------------------------------------------------- voice input

var _bar: HBoxContainer
var _voice: Node = null
var _voice_row: HBoxContainer
var _voice_wave: VoiceWave
var _voice_time: Label
var _voice_base := ""
var _voice_started := 0
var _voice_send_after := false


## The row shown instead of the toolbar while recording: waveform, timer, stop, send.
func _build_voice_row(col: VBoxContainer) -> void:
	_voice = VoiceInput.new()
	add_child(_voice)
	_voice.transcript.connect(_on_voice_text)
	_voice.level.connect(_on_voice_level)
	_voice.finished.connect(_on_voice_finished)
	_voice_row = HBoxContainer.new()
	_voice_row.visible = false
	_voice_row.add_theme_constant_override("separation", int(8 * _scale))
	col.add_child(_voice_row)
	_voice_wave = VoiceWave.new()
	_voice_wave.s = _scale
	_voice_wave.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_voice_wave.custom_minimum_size.y = 24 * _scale
	_voice_row.add_child(_voice_wave)
	_voice_time = Label.new()
	_voice_time.text = "0:00"
	_voice_time.add_theme_font_size_override("font_size", int(12 * _scale))
	_voice_time.add_theme_color_override("font_color", Color(1, 1, 1, 0.7))
	_voice_row.add_child(_voice_time)
	var stop := IconButton.new("stop")
	stop.custom_minimum_size = Vector2(28, 28) * _scale
	stop.tooltip_text = "Stop recording (the text stays in the box)"
	stop.pressed.connect(func() -> void: _voice.stop())
	_voice_row.add_child(stop)
	var send := SendButton.new()
	send.custom_minimum_size = Vector2(28, 28) * _scale
	send.ready_to_send = true
	send.focus_mode = Control.FOCUS_NONE
	send.tooltip_text = "Stop recording and send"
	send.pressed.connect(_on_voice_send_pressed)
	_voice_row.add_child(send)


func _on_voice_send_pressed() -> void:
	_voice_send_after = true
	_voice.stop()


func _on_mic_pressed() -> void:
	if _voice.active:
		_voice.stop()
		return
	var err: String = _voice.start(plugin.get("mcp_http"))
	if err == "no-browser":
		if OS.get_name() == "Windows":
			_start_voice_typing()  # no Edge or Chrome: Windows voice typing
		else:
			_messages.add_notice("Voice input needs Microsoft Edge or Google Chrome.", true)
		return
	if err != "":
		_messages.add_notice(err, true)
		_scroll_to_end()
		return
	_voice_base = _prompt.text.strip_edges()
	_voice_started = Time.get_ticks_msec()
	_voice_send_after = false
	_voice_wave.reset()
	_voice_time.text = "0:00"
	_bar.visible = false
	_voice_row.visible = true


func _on_voice_text(final_text: String, interim: String) -> void:
	var parts := PackedStringArray()
	for p in [_voice_base, final_text, interim]:
		if str(p).strip_edges() != "":
			parts.append(str(p).strip_edges())
	_prompt.text = " ".join(parts)
	_prompt.set_caret_line(_prompt.get_line_count() - 1)
	_prompt.set_caret_column(_prompt.get_line(_prompt.get_line_count() - 1).length())
	_update_send_button()


func _on_voice_level(v: float) -> void:
	_voice_wave.push(v)
	var secs := (Time.get_ticks_msec() - _voice_started) / 1000
	_voice_time.text = "%d:%02d" % [secs / 60, secs % 60]


func _on_voice_finished(final_text: String, error: String) -> void:
	_voice_row.visible = false
	_bar.visible = true
	_on_voice_text(final_text, "")
	if error != "":
		_messages.add_notice(error, true)
		_scroll_to_end()
	elif _voice_send_after and _prompt.text.strip_edges() != "":
		_send()
	_voice_send_after = false
	_prompt.grab_focus()


## Default input height (unscaled px); the user can drag the grip to change it.
const PROMPT_HEIGHT := 56.0


func _set_prompt_height(h: float) -> void:
	var max_h := maxf(80.0 * _scale, size.y * 0.6)
	_prompt.custom_minimum_size.y = clampf(h, 40.0 * _scale, max_h)


func _reset_prompt_height() -> void:
	_set_prompt_height(PROMPT_HEIGHT * _scale)


func _on_send_pressed() -> void:
	if (_busy or agent.running) and _prompt.text.strip_edges() == "":
		_on_stop()
	else:
		_send()


## Connection dot and usage; the status line itself only shows while running (the model
## picker already names the model).
func _update_footer() -> void:
	if _footer == null:
		return
	var p := Settings.provider()
	var model := str(Settings.get_value(p + "/model"))
	var shown := _active_model if _active_model != "" else _model_version(p, model)
	var bridge_status: String = plugin.bridge.get_status() if plugin.bridge != null else "off"
	var mcp_ok := bridge_status.begins_with("listening") or bridge_status.begins_with("client")
	_conn_dot.add_theme_color_override("font_color", Color(0.4, 0.85, 0.5) if mcp_ok else Color(0.6, 0.6, 0.6))
	var http: Node = plugin.get("mcp_http")
	_conn_dot.tooltip_text = "MCP bridge: %s\nMCP HTTP: %s" % [bridge_status, http.get_url() if http != null and http.is_listening() else "off"]
	_update_usage()
	if agent != null and agent.running:
		return
	_footer.text = ""
	_status_meta.text = ""
	_status_row.visible = false


## "claude-opus-5-5" -> "Claude Opus 5.5"; other ids are returned unchanged.
static func pretty_model(model_id: String) -> String:
	var re := RegEx.create_from_string("^claude-([a-z]+)-(\\d+)(?:-(\\d+))?$")
	var m := re.search(model_id)
	if m == null:
		return model_id
	var v := m.get_string(2) + ("." + m.get_string(3) if m.get_string(3) != "" else "")
	return "Claude %s %s" % [m.get_string(1).capitalize(), v]


## Plan usage ring (Claude subscription mode): the larger of the five-hour and weekly windows.
func _update_usage() -> void:
	var windows: Dictionary = agent.subscription_usage.get("unifiedWindows", {}) if agent != null else {}
	var show := Settings.provider() == "claude_code" and not windows.is_empty()
	_usage_ring.visible = show
	_usage_label.visible = show
	if not show:
		return
	var five := float(windows.get("five_hour", {}).get("utilization", 0.0))
	var week := float(windows.get("seven_day", {}).get("utilization", 0.0))
	var worst := maxf(five, week)
	_usage_ring.value = worst
	_usage_label.text = "%.1f%%" % (worst * 100.0)
	var tip := "Claude plan usage\n5-hour window: %d%% used\nWeekly window: %d%% used" % [roundi(five * 100.0), roundi(week * 100.0)]
	_usage_ring.tooltip_text = tip
	_usage_label.tooltip_text = tip


# ---------------------------------------------------------------- running indicator

func _start_activity() -> void:
	_whimsy = WHIMSY[randi() % WHIMSY.size()]
	_think_started = 0
	_messages.set_working(true, _whimsy)
	_run_started = Time.get_ticks_msec()
	_run_tokens = 0
	_run_tokens_estimated = true
	_phase = "thinking"
	_spinner.visible = true
	_tip.text = TIPS[randi() % TIPS.size()]
	_tip.visible = true
	set_process(true)


func _stop_activity() -> void:
	_messages.set_working(false)
	set_process(false)
	_spinner.visible = false
	_tip.visible = false
	_update_footer()


func _set_phase(phase: String) -> void:
	_phase = phase


func _on_output_tokens(total: int, estimated: bool) -> void:
	_run_tokens = total
	_run_tokens_estimated = estimated


## Puts the cursor in the prompt (when the chat opens in the main-screen tab).
func focus_prompt() -> void:
	if is_instance_valid(_prompt) and is_visible_in_tree():
		_prompt.grab_focus()


func _force_stop_if_still_running(serial: int) -> void:
	if agent != null and agent.running and serial == _run_serial:
		agent.force_end("cancelled")


## A run that is marked running but waits for nothing has stopped on a script error: end it
## so the chat does not show "working" forever, and offer Continue.
var _dead_since := 0
const DEAD_RUN_MS := 8000


func _check_dead_run() -> void:
	if agent.awaiting or Time.get_ticks_msec() - _run_started < DEAD_RUN_MS:
		_dead_since = 0
		return
	if _dead_since == 0:
		_dead_since = Time.get_ticks_msec()
	elif Time.get_ticks_msec() - _dead_since > DEAD_RUN_MS:
		_dead_since = 0
		agent.force_end("error")
		_messages.add_action_notice("The run stopped because of an error (see the Output panel for details).", "Continue", _continue_run, true)
		_scroll_to_end()


func _process(_delta: float) -> void:
	if agent == null or not agent.running:
		return
	_check_dead_run()
	if not agent.running:
		return
	var elapsed := (Time.get_ticks_msec() - _run_started) / 1000
	_spinner.text = SPINNER[(Time.get_ticks_msec() / 90) % SPINNER.size()]
	var meta := "%d:%02d" % [elapsed / 60, elapsed % 60]
	if _run_tokens > 0:
		meta += "  ↓ %s%s tokens" % ["~" if _run_tokens_estimated else "", _format_count(_run_tokens)]
	# One activity indicator: the working row in the transcript (the status line stays hidden).
	var label := _whimsy if _phase == "thinking" else _phase_label(_phase)
	_footer.text = label
	_status_meta.text = meta
	_messages.set_working_text(label, meta)


## Short status phrase that fits a narrow dock; the detail goes in the tooltip.
static func _phase_label(phase: String) -> String:
	if phase.begins_with("running") or phase.begins_with("preparing"):
		return "Running tools…"
	if phase.begins_with("waiting"):
		return "Waiting for approval…"
	return phase.capitalize() + "…"


static func _format_count(n: int) -> String:
	return "%.1fk" % (n / 1000.0) if n >= 1000 else str(n)


# ---------------------------------------------------------------- + menu

func _on_plus_item(id: int) -> void:
	var pm := _plus_btn.get_popup()
	if id == PLUS_FIX_ERRORS:
		pm.hide()
		_on_fix_errors()
		return
	if id == PLUS_ATTACH_IMAGE:
		pm.hide()
		_file_dialog.popup_file_dialog()
		return
	if id == PLUS_ATTACH_SCREENSHOT:
		pm.hide()
		_attach_editor_screenshot()
		return
	var idx := pm.get_item_index(id)
	var on := not pm.is_item_checked(idx)
	pm.set_item_checked(idx, on)
	_chips[CHIPS[id][0]] = on
	_refresh_attach_row()


## Shows the attached context as small removable tags above the input.
func _refresh_attach_row() -> void:
	for c in _attach_row.get_children():
		c.queue_free()
	var any := false
	for i in CHIPS.size():
		if not _chips.get(CHIPS[i][0], false):
			continue
		any = true
		var tag := Button.new()
		tag.text = str(CHIPS[i][1]) + "  ✕"
		tag.tooltip_text = "Attached to your next message. Click to remove."
		tag.add_theme_font_size_override("font_size", int(11 * _scale))
		var idx := i
		tag.pressed.connect(func() -> void: _on_plus_item(idx))
		_attach_row.add_child(tag)
	for i in _images.size():
		any = true
		_attach_row.add_child(_image_thumb(_images[i], i))
	_attach_row.visible = any


func _clear_attachments() -> void:
	_images.clear()
	var pm := _plus_btn.get_popup()
	for i in CHIPS.size():
		_chips[CHIPS[i][0]] = false
		pm.set_item_checked(pm.get_item_index(i), false)
	_refresh_attach_row()


# ---------------------------------------------------------------- images

## Adds an image to the next message: scaled so its longest side is at most MAX_IMAGE_SIDE,
## sent as PNG (or JPEG if the PNG would be very large).
func _add_image(img: Image, label: String) -> bool:
	if img == null or img.is_empty():
		_messages.add_notice("Could not read that image.", true)
		return false
	if _images.size() >= MAX_IMAGES:
		_messages.add_notice("You can attach up to %d images per message." % MAX_IMAGES, true)
		return false
	img = img.duplicate()
	if img.is_compressed():
		img.decompress()
	if img.get_format() != Image.FORMAT_RGBA8 and img.get_format() != Image.FORMAT_RGB8:
		img.convert(Image.FORMAT_RGBA8)
	var longest := maxi(img.get_width(), img.get_height())
	if longest > MAX_IMAGE_SIDE:
		var s := float(MAX_IMAGE_SIDE) / float(longest)
		img.resize(maxi(1, roundi(img.get_width() * s)), maxi(1, roundi(img.get_height() * s)), Image.INTERPOLATE_LANCZOS)
	var bytes := img.save_png_to_buffer()
	var media_type := "image/png"
	if bytes.size() > 3_500_000:
		bytes = img.save_jpg_to_buffer(0.85)
		media_type = "image/jpeg"
	_images.append({"data": Marshalls.raw_to_base64(bytes), "media_type": media_type, "texture": ImageTexture.create_from_image(img), "label": label})
	_refresh_attach_row()
	_update_send_button()
	return true


func _add_image_file(path: String) -> bool:
	if not path.get_extension().to_lower() in IMAGE_EXTENSIONS:
		return false
	var img := Image.load_from_file(path if not path.begins_with("res://") else ProjectSettings.globalize_path(path))
	return _add_image(img, path.get_file())


func _on_image_files_selected(paths: PackedStringArray) -> void:
	for p in paths:
		_add_image_file(p)
	_prompt.grab_focus()


## Ctrl+V with an image on the clipboard (e.g. after Win+Shift+S). Returns true if handled.
func _paste_image() -> bool:
	var has_image: bool = DisplayServer.has_method("clipboard_has_image") and DisplayServer.call("clipboard_has_image")
	if has_image:
		var img: Image = DisplayServer.call("clipboard_get_image")
		if img != null and not img.is_empty():
			return _add_image(img, "pasted image")
	# Godot cannot decode every clipboard image format Windows apps use (or does not report
	# them at all), so ask Windows for the image directly.
	if OS.get_name() == "Windows" and (has_image or DisplayServer.clipboard_get().strip_edges() == ""):
		_paste_image_windows()
		return true
	return false


## Reads the clipboard image through PowerShell (.NET), saves it as a temporary PNG and attaches
## it. Runs without blocking the editor.
func _paste_image_windows() -> void:
	var tmp := OS.get_cache_dir().path_join("dradron/clipboard_paste.png")
	DirAccess.make_dir_recursive_absolute(tmp.get_base_dir())
	if FileAccess.file_exists(tmp):
		DirAccess.remove_absolute(tmp)
	var script := "Add-Type -AssemblyName System.Windows.Forms,System.Drawing; $i=[System.Windows.Forms.Clipboard]::GetImage(); if ($i) { $i.Save('%s', [System.Drawing.Imaging.ImageFormat]::Png) }" % tmp.replace("'", "''")
	var p := OS.execute_with_pipe("powershell.exe", PackedStringArray(["-NoProfile", "-NonInteractive", "-STA", "-Command", script]))
	if p.is_empty():
		return
	var deadline := Time.get_ticks_msec() + 15000
	while OS.is_process_running(int(p.pid)) and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	if not FileAccess.file_exists(tmp):
		return  # the clipboard held text after all; nothing to attach
	var img := Image.load_from_file(tmp)
	DirAccess.remove_absolute(tmp)
	_add_image(img, "pasted image")


func _attach_editor_screenshot() -> void:
	var tool: RefCounted = plugin.registry.get_tool("capture_viewport")
	var r: Dictionary = await tool.handler.call({"target": "auto", "max_size": MAX_IMAGE_SIDE})
	if not r.get("ok", false) or r.get("images", []).is_empty():
		_messages.add_notice("Could not capture a screenshot: " + str(r.get("error", "")), true)
		return
	var img := Image.new()
	img.load_png_from_buffer(Marshalls.base64_to_raw(str(r.images[0].data)))
	_add_image(img, "%s screenshot" % str(r.result.target))


## Drag and drop from the FileSystem dock onto the chat.
func _can_drop_images(_at: Vector2, data: Variant) -> bool:
	if typeof(data) != TYPE_DICTIONARY or str(data.get("type", "")) != "files":
		return false
	for f in data.get("files", []):
		if str(f).get_extension().to_lower() in IMAGE_EXTENSIONS:
			return true
	return false


func _drop_images(_at: Vector2, data: Variant) -> void:
	for f in data.get("files", []):
		_add_image_file(str(f))


## Files dropped from the OS (File Explorer) while the mouse is over the chat.
func _on_os_files_dropped(files: PackedStringArray) -> void:
	if not is_visible_in_tree() or not get_global_rect().has_point(get_global_mouse_position()):
		return
	for f in files:
		_add_image_file(f)


## An attached image: a rounded thumbnail with a small round remove badge on its corner.
func _image_thumb(entry: Dictionary, index: int) -> Control:
	var thumb_size := Vector2(56, 42) * _scale
	var badge := 18.0 * _scale
	var holder := Control.new()
	holder.custom_minimum_size = thumb_size + Vector2(badge * 0.4, badge * 0.4)
	var frame := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0.25)
	sb.border_color = Color(1, 1, 1, 0.16)
	sb.set_border_width_all(maxi(1, int(_scale)))
	sb.set_corner_radius_all(int(6 * _scale))
	frame.add_theme_stylebox_override("panel", sb)
	frame.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW  # rounded corners for the picture too
	frame.position = Vector2(0, badge * 0.4)
	frame.size = thumb_size
	frame.tooltip_text = "%s (click to enlarge)" % entry.label
	ImagePreview.make_clickable(frame, str(entry.label))
	holder.add_child(frame)
	var thumb := TextureRect.new()
	thumb.texture = entry.texture
	thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	thumb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	frame.add_child(thumb)
	var remove := RemoveBadge.new()
	remove.s = _scale
	remove.size = Vector2(badge, badge)
	remove.position = Vector2(thumb_size.x - badge * 0.6, 0)
	remove.tooltip_text = "Remove " + str(entry.label)
	remove.pressed.connect(_remove_image.bind(index))
	holder.add_child(remove)
	return holder


func _remove_image(index: int) -> void:
	if index < _images.size():
		_images.remove_at(index)
	_refresh_attach_row()
	_update_send_button()


static func _texture_from_base64(data: String) -> Texture2D:
	if data == "":
		return null
	var bytes := Marshalls.base64_to_raw(data)
	var img := Image.new()
	if img.load_png_from_buffer(bytes) != OK and img.load_jpg_from_buffer(bytes) != OK and img.load_webp_from_buffer(bytes) != OK:
		return null
	return ImageTexture.create_from_image(img)


## Settings button: a gear drawn by hand (Godot has no stock gear icon on every version).
## Shared drawing for the top bar icons.
class TopIcons:
	## Draws the top bar icons (new chat "+", history clock, settings gear) with one stroke style,
	## size and colour so they match exactly whatever the editor theme's icons look like.
	static func draw(ci: CanvasItem, kind: String, area: Vector2, hot: bool) -> void:
		var d := minf(area.x, area.y)
		var scale := d / 24.0  # buttons are 24 px at editor scale 1
		if hot:
			if Engine.get_version_info().hex >= 0x040400:
				ci.call("draw_circle", area * 0.5, d * 0.5, Color(1, 1, 1, 0.1), true, -1.0, true)
			else:
				ci.draw_circle(area * 0.5, d * 0.5, Color(1, 1, 1, 0.1))
		var ink := Color(1, 1, 1, 0.95 if hot else 0.78)
		var icon: String = {"plus": "add", "history": "history", "gear": "settings"}.get(kind, kind)
		Icons.draw(ci, icon, area * 0.5, int(roundf(20.0 * scale)), ink)


	static func flat_styles(b: BaseButton) -> void:
		for state in ["normal", "hover", "pressed", "disabled", "focus", "hover_pressed"]:
			b.add_theme_stylebox_override(state, StyleBoxEmpty.new())
		b.focus_mode = Control.FOCUS_NONE
		b.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		b.mouse_entered.connect(b.queue_redraw)
		b.mouse_exited.connect(b.queue_redraw)


## Hand-drawn top bar button ("plus", "history" or "gear"). `active` keeps the hover circle
## while the panel it opened is showing.
class IconButton:
	extends Button
	var kind := "gear"
	var active := false

	func _init(p_kind: String = "gear") -> void:
		kind = p_kind
		flat = true
		text = ""
		TopIcons.flat_styles(self)

	func _draw() -> void:
		TopIcons.draw(self, kind, size, (is_hovered() or active) and not disabled)


## "+" menu button drawn by hand so the plus is exactly centred (a font glyph sits off-centre).
## Its items live in a PopupMenu (never shown) so the dock can use the familiar PopupMenu API;
## they are displayed in the same arrow popover as the model picker.
class PlusButton:
	extends Button

	var _menu := PopupMenu.new()
	var _popover: ModelPicker.Popover = null

	func _init() -> void:
		flat = true
		text = ""
		focus_mode = Control.FOCUS_NONE
		for state in ["normal", "hover", "pressed", "disabled", "focus", "hover_pressed"]:
			add_theme_stylebox_override(state, StyleBoxEmpty.new())
		mouse_entered.connect(queue_redraw)
		mouse_exited.connect(queue_redraw)
		pressed.connect(_toggle)

	func get_popup() -> PopupMenu:
		return _menu

	func _exit_tree() -> void:
		_close()

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE and is_instance_valid(_menu):
			_menu.free()

	func _toggle() -> void:
		if _popover != null:
			_close()
			return
		var items: Array = []
		for i in _menu.item_count:
			items.append({
				"text": _menu.get_item_text(i),
				"separator": _menu.is_item_separator(i),
				"disabled": _menu.is_item_disabled(i) or _menu.is_item_separator(i),
				"checked": _menu.is_item_checkable(i) and _menu.is_item_checked(i),
				"tooltip": _menu.get_item_tooltip(i),
				"icon": str(_menu.get_item_metadata(i)) if _menu.get_item_metadata(i) != null else "",
			})
		var s := EditorInterface.get_editor_scale()
		_popover = ModelPicker.Popover.new()
		_popover.setup(self, items, -1, s)
		_popover.chosen.connect(_on_chosen)
		_popover.dismissed.connect(_close)
		EditorInterface.get_base_control().add_child(_popover)
		_popover.place()
		queue_redraw()

	func _on_chosen(index: int) -> void:
		var checkable := _menu.is_item_checkable(index)
		if not checkable:
			_close()
		_menu.id_pressed.emit(_menu.get_item_id(index))
		if checkable and _popover != null:
			_popover.set_marked(index, _menu.is_item_checked(index))

	func _close() -> void:
		if _popover != null and is_instance_valid(_popover):
			_popover.queue_free()
		_popover = null
		queue_redraw()

	func _draw() -> void:
		var d := minf(size.x, size.y)
		var c := size * 0.5
		if is_hovered() or _popover != null:
			draw_circle(c, d * 0.5, Color(1, 1, 1, 0.1))
		var ink := Color(1, 1, 1, 0.95 if is_hovered() else 0.75)
		Icons.draw(self, "add", c, int(roundf(d * 0.75)), ink)


## Round send button drawn by hand so it stays a perfect circle at any editor scale:
## an up arrow to send (accent-filled when there is text), a square to stop while running.
## Microphone level while recording: a row of short rounded dashes that grow with the voice,
## newest on the right.
class VoiceWave:
	extends Control
	const DASHES := 64
	var levels: Array[float] = []
	var s := 1.0

	func reset() -> void:
		levels.clear()
		queue_redraw()

	func push(v: float) -> void:
		levels.append(clampf(v * 9.0, 0.0, 1.0))
		while levels.size() > DASHES:
			levels.pop_front()
		queue_redraw()

	func _draw() -> void:
		var step := size.x / DASHES
		var w := maxf(1.0, step * 0.55)
		var mid := size.y * 0.5
		for i in DASHES:
			var li := i - (DASHES - levels.size())
			var v: float = levels[li] if li >= 0 else 0.0
			var h := maxf(2.0 * s, v * size.y * 0.9)
			var x := roundf(i * step)
			draw_rect(Rect2(x, roundf(mid - h * 0.5), w, roundf(h)), Color(1, 1, 1, 0.55 if v > 0.02 else 0.3))


## Small round "x" on the corner of an attachment.
class RemoveBadge:
	extends Button
	var s := 1.0

	func _init() -> void:
		flat = true
		focus_mode = Control.FOCUS_NONE
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		for state in ["normal", "hover", "pressed", "disabled", "focus", "hover_pressed"]:
			add_theme_stylebox_override(state, StyleBoxEmpty.new())
		mouse_entered.connect(queue_redraw)
		mouse_exited.connect(queue_redraw)

	func _draw() -> void:
		var c := size * 0.5
		var r := minf(size.x, size.y) * 0.5
		var hover := is_hovered()
		draw_circle(c, r, Color(0.13, 0.135, 0.15))
		draw_circle(c, r - maxf(1.0, s), Color(0.3, 0.31, 0.34) if hover else Color(0.22, 0.23, 0.25))
		var a := r * 0.36
		var ink := Color(1, 1, 1, 0.95 if hover else 0.8)
		var w := maxf(1.2, 1.4 * s)
		draw_line(c + Vector2(-a, -a), c + Vector2(a, a), ink, w, true)
		draw_line(c + Vector2(a, -a), c + Vector2(-a, a), ink, w, true)


class SendButton:
	extends Button
	var accent := Color(0.45, 0.65, 1.0)
	var running := false
	var ready_to_send := false

	func _init() -> void:
		flat = true
		for state in ["normal", "hover", "pressed", "disabled", "focus", "hover_pressed"]:
			add_theme_stylebox_override(state, StyleBoxEmpty.new())
		mouse_entered.connect(queue_redraw)
		mouse_exited.connect(queue_redraw)

	## A plain grey disc with a thin arrow (no rim); brighter when there is something to send,
	## a rounded stop square while running.
	func _draw() -> void:
		var d := minf(size.x, size.y)
		var c := size * 0.5
		var r := d * 0.5 - 1.0
		var hover := is_hovered()
		var active := running or ready_to_send
		var fill := Color(1, 1, 1, (0.30 if hover else 0.24) if active else (0.14 if hover else 0.1))
		var ink := Color(1, 1, 1, 0.95 if active else 0.42)
		# One filled disc. A smoothing rim drawn over a translucent fill shows up as a light
		# border, so smoothing comes from draw_circle's own antialiasing (Godot 4.4+).
		if Engine.get_version_info().hex >= 0x040400:
			call("draw_circle", c, r, fill, true, -1.0, true)
		else:
			draw_circle(c, r, fill)
		Icons.draw(self, "stop" if running else "arrow_forward", c, int(roundf(d * 0.68)), ink)


## Grip at the top of the input box (six dots); drag up or down to resize the input.
class ResizeHandle:
	extends Control
	signal dragged(dy: float)
	signal reset()
	var s := 1.0
	var _dragging := false
	var _hover := false

	func setup(scale: float) -> void:
		s = scale
		custom_minimum_size = Vector2(0, 8) * scale
		mouse_default_cursor_shape = Control.CURSOR_VSIZE
		tooltip_text = "Drag to resize the input. Double-click to reset."
		mouse_entered.connect(func() -> void: _hover = true; queue_redraw())
		mouse_exited.connect(func() -> void: _hover = false; queue_redraw())

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
			if event.double_click:
				reset.emit()
			elif event.pressed:
				_dragging = true
			elif _dragging:
				_dragging = false
			queue_redraw()
			accept_event()
		elif event is InputEventMouseMotion and _dragging:
			dragged.emit(event.relative.y)
			accept_event()

	func _draw() -> void:
		var ink := Color(1, 1, 1, 0.6 if (_hover or _dragging) else 0.28)
		var gap := roundf(3.0 * s)
		var dot := maxf(1.0, roundf(1.5 * s))
		var c := (size * 0.5).floor()
		for row in 2:
			for column in 3:
				var p := c + Vector2((column - 1) * gap, (row - 0.5) * gap) - Vector2(dot, dot) * 0.5
				draw_rect(Rect2(p.round(), Vector2(dot, dot)), ink)


## Small circular progress indicator for plan usage.
class UsageRing:
	extends Control
	var ring_color := Color(0.45, 0.65, 1.0)
	var value := 0.0:
		set(v):
			value = clampf(v, 0.0, 1.0)
			queue_redraw()

	func _draw() -> void:
		var r := minf(size.x, size.y) * 0.5 - 1.5
		var c := size * 0.5
		draw_arc(c, r, 0.0, TAU, 32, Color(1, 1, 1, 0.18), 2.0, true)
		if value > 0.0:
			var col := ring_color if value < 0.8 else Color(1.0, 0.55, 0.3)
			draw_arc(c, r, -PI / 2.0, -PI / 2.0 + TAU * value, 32, col, 2.0, true)


# ---------------------------------------------------------------- models

func _refresh_models(extra: Array = []) -> void:
	_model_select.clear()
	var p := Settings.provider()
	var current := str(Settings.get_value(p + "/model"))
	var models: Array = Settings.MODEL_PRESETS.get(p, []).duplicate()
	for m in extra:
		if not m in models:
			models.append(m)
	if current != "" and not current in models:
		models.insert(0, current)
	for m in models:
		_model_select.add_item(_model_label(p, m))
		_model_select.set_item_metadata(_model_select.item_count - 1, m)
	if models.is_empty():
		_model_select.add_item("(no model set)")
		_model_select.set_item_disabled(0, true)
	if p in ["openai", "ollama"] or (p == "anthropic" and extra.is_empty()):
		_model_select.add_separator()
		_model_select.add_item(FETCH_MODELS_ITEM)
	var idx := models.find(current)
	_model_select.select(idx if idx >= 0 else 0)
	_model_select.tooltip_text = ("Model: %s (%s), Claude subscription" % [_model_version(p, current), current]) if p == "claude_code" else "Model: " + current
	_update_footer()


## "Claude Opus 5.5" for Claude models (Claude Code names are resolved to their version first).
func _model_label(p: String, m: String) -> String:
	var id := _model_version(p, m)
	return pretty_model(id).trim_prefix("Claude ") if id.begins_with("claude-") else m


func _model_version(p: String, m: String) -> String:
	return Settings.model_version(m) if p == "claude_code" and Settings.model_version(m) != "" else m


func _on_model_used(model: String) -> void:
	_active_model = model
	_save_chat_soon()
	if _bubble != null:
		_bubble.set_model(pretty_model(model))
	_update_footer()


func _on_model_selected(index: int) -> void:
	var text := _model_select.get_item_text(index)
	var value: Variant = _model_select.get_item_metadata(index)
	var p := Settings.provider()
	if text == FETCH_MODELS_ITEM:
		_refresh_models()
		var provider: RefCounted = AgentLoop.make_provider(p)
		_messages.add_notice("Fetching models from %s…" % p)
		var r: Dictionary = await provider.fetch_models(get_tree())
		if r.ok:
			_refresh_models(r.models)
			_messages.add_notice("Found %d models." % r.models.size())
		else:
			_messages.add_notice("Could not fetch models: " + r.error, true)
		return
	Settings.set_value(p + "/model", str(value) if value != null else text)
	_active_model = ""
	_refresh_models()


func _on_settings_saved() -> void:
	_active_model = ""  # the label must not show the previous provider's model
	if Settings.provider() != "claude_code" and not agent.running:
		agent.claude_code.stop()  # switched away from the Claude subscription
	_refresh_models()
	_auto_approve.set_pressed_no_signal(bool(Settings.get_value("auto_approve")))
	_apply_text_size()


## Chat text size from settings: the transcript and the input box.
func _apply_text_size() -> void:
	var px := int(Settings.get_value("ui/font_size"))
	_messages.set_text_size(px)
	_prompt.add_theme_font_size_override("font_size", int(px * _scale))


## Quick toggle for the "Auto-approve" setting. Turning it on also approves whatever is waiting.
func _on_auto_approve_toggled(on: bool) -> void:
	Settings.set_value("auto_approve", on)
	if not on:
		return
	for card in _cards.values():
		if is_instance_valid(card) and card.is_awaiting() and card.source != "mcp":
			card.resolve("approve")


# ---------------------------------------------------------------- sending

func _on_input_gui(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_V \
			and (event.ctrl_pressed or event.meta_pressed) and _paste_image():
		_prompt.accept_event()
		return
	if event is InputEventKey and event.pressed and not event.echo \
			and (event.keycode == KEY_ENTER or event.keycode == KEY_KP_ENTER) and not event.shift_pressed:
		_prompt.accept_event()
		_send()
		return
	# Up / Down on the first / last line step through the messages sent in this chat.
	if event is InputEventKey and event.pressed and not (event.shift_pressed or event.ctrl_pressed or event.alt_pressed or event.meta_pressed):
		if event.keycode == KEY_UP and _prompt.get_caret_line() == 0 and _recall(-1):
			_prompt.accept_event()
		elif event.keycode == KEY_DOWN and _prompt.get_caret_line() == _prompt.get_line_count() - 1 and _recall(1):
			_prompt.accept_event()


# ---------------------------------------------------------------- earlier prompts (Up / Down)

## Position while stepping through earlier prompts (-1 = not stepping) and the text that was
## in the box before the first Up, restored after stepping past the newest prompt.
var _recall_index := -1
var _recall_draft := ""
var _recall_setting := false


## The user's own messages in this chat, oldest first (attached context left out).
func sent_prompts() -> PackedStringArray:
	var out := PackedStringArray()
	if agent == null:
		return out
	for m in agent.history:
		if m.get("role") != "user":
			continue
		var texts := PackedStringArray()
		for b in m.get("content", []):
			if typeof(b) == TYPE_DICTIONARY and b.get("type") == "text" and not b.has("_context"):
				texts.append(str(b.get("text", "")))
		var t := "\n\n".join(texts).strip_edges()
		if t != "" and (out.is_empty() or out[-1] != t):
			out.append(t)
	return out


## Steps to an older (-1) or newer (+1) prompt. Returns false when there is nothing to do,
## so the key keeps its normal meaning.
func _recall(step: int) -> bool:
	var prompts := sent_prompts()
	if prompts.is_empty():
		return false
	var idx := _recall_index
	if idx == -1:
		if step > 0:
			return false
		_recall_draft = _prompt.text
		idx = prompts.size() - 1
	else:
		idx += step
		if idx < 0:
			return true  # already at the oldest one
	var text := _recall_draft if idx >= prompts.size() else prompts[idx]
	_recall_index = -1 if idx >= prompts.size() else idx
	_recall_setting = true
	_prompt.text = text
	_recall_setting = false
	_prompt.set_caret_line(_prompt.get_line_count() - 1 if step > 0 else 0)
	_prompt.set_caret_column(_prompt.get_line(_prompt.get_caret_line()).length())
	_update_send_button()
	return true


## Typing in the box ends stepping, so Up / Down move the cursor again.
func _on_prompt_edited() -> void:
	if not _recall_setting:
		_recall_index = -1


func _send(text: String = "", force_context: Array = [], queued: Dictionary = {}) -> void:
	if _busy or agent.running:
		if queued.is_empty():
			_enqueue(text if text != "" else _prompt.text.strip_edges())
		else:
			_queue.push_front(queued)
			_refresh_queue()
		return
	if _addon_updated:
		_messages.add_action_notice("Restart the editor first: Dradron was updated.", "Restart editor", func() -> void: EditorInterface.restart_editor(true), true)
		_scroll_to_end()
		return
	var wanted: Array = force_context.duplicate()
	var images: Array
	if not queued.is_empty():
		text = str(queued.text)
		wanted.append_array(queued.chips)
		images = queued.images
	else:
		if text == "":
			text = _prompt.text.strip_edges()
		for key in _chips:
			if _chips[key] and not key in wanted:
				wanted.append(key)
		images = _images.duplicate()
	if text == "" and wanted.is_empty() and images.is_empty():
		return
	if queued.is_empty():
		_prompt.text = ""
		_clear_attachments()
	var ctx := await _gather_context(wanted)
	var textures: Array = images.map(func(i: Dictionary) -> Texture2D: return i.texture)
	if _render_to >= 0:
		_show_latest()  # the user had scrolled back far enough that the latest turns were dropped
	var bubble := _messages.add_user(text if text != "" else ("" if not images.is_empty() else "(see attached context)"), ctx.labels, textures)
	bubble.set_meta("history_index", agent.history.size())  # where agent.run() puts this message
	_stick_to_bottom = true
	var content: Array = []
	for img in images:
		content.append({"type": "image", "media_type": img.media_type, "data": img.data})
	if ctx.text != "":
		content.append({"type": "text", "text": ctx.text, "_context": ctx.labels})
	var fallback := "Please look at the attached image." if not images.is_empty() else "Please look at the attached context."
	content.append({"type": "text", "text": text if text != "" else fallback})
	if _chat_title == "" and text == "" and not images.is_empty():
		_chat_title = "Image"
	if _chat_title == "":
		_chat_title = (text if text != "" else "Context: " + ", ".join(ctx.labels)).left(70)
	_set_running(true)
	agent.run(content)
	_update_placeholder()


## Counts runs, so a delayed action (the forced Stop) only affects the run it was meant for.
var _run_serial := 0


func _set_running(on: bool) -> void:
	if on and not _busy:
		_run_serial += 1
	_busy = on
	_update_keep_awake.call_deferred()  # after agent.running has changed too
	_model_select.disabled = on
	_new_btn.disabled = on
	_history_btn.disabled = on
	var pm := _plus_btn.get_popup()
	pm.set_item_disabled(pm.get_item_index(PLUS_FIX_ERRORS), on)
	_update_send_button()
	_update_placeholder()
	if on:
		_start_activity()
	else:
		_stop_activity()


func _on_stop() -> void:
	agent.cancel()
	# Stop always ends the run: if this run has not ended a few seconds later, it is ended by
	# force (only this run: a queued message may start a new one meanwhile).
	get_tree().create_timer(3.0).timeout.connect(_force_stop_if_still_running.bind(_run_serial))
	ToolGroup.stop_running()  # a command a tool is waiting on (export, shell) ends now too
	for card in _cards.values():
		if is_instance_valid(card) and card.is_awaiting() and card.source != "mcp":
			card.resolve("reject")


func _on_fix_errors() -> void:
	var tool: RefCounted = plugin.registry.get_tool("get_output_log")
	var r: Dictionary = await tool.handler.call({"errors_only": true})
	var lines: Array = []
	if r.ok:
		lines.append_array(r.result.get("debugger_errors", []))
		lines.append_array(r.result.get("output_errors", []))
	if lines.is_empty():
		_messages.add_notice("No errors found in the Output panel or the Debugger. Run the scene first if you expect runtime errors.")
		return
	var listing := "\n".join(PackedStringArray(lines.slice(maxi(0, lines.size() - 40))))
	_send("Fix these errors from the Godot editor. Find the cause, change the code or scene, validate the scripts, and re-run to confirm they are gone:\n\n```\n%s\n```" % listing)


func _gather_context(keys: Array) -> Dictionary:
	var parts := PackedStringArray()
	var labels: Array = []
	for key in keys:
		match key:
			"scene":
				var r: Dictionary = await _call_read("get_open_scene", {})
				parts.append("<scene_tree>\n%s\n</scene_tree>" % JSON.stringify(r.get("result"), " "))
				labels.append("scene tree")
			"selection":
				var sel: Dictionary = await _call_read("get_selection", {})
				var nodes: Array = sel.get("result", {}).get("selected", []) if sel.ok else []
				var details: Array = []
				for n in nodes.slice(0, 5):
					var props: Dictionary = await _call_read("get_node_properties", {"path": n.path, "changed_only": true})
					details.append(props.get("result"))
				parts.append("<selected_nodes>\n%s\n</selected_nodes>" % JSON.stringify(details, " "))
				labels.append("%d selected node(s)" % nodes.size())
			"script":
				var script: Script = EditorInterface.get_script_editor().get_current_script()
				if script != null:
					var src := script.source_code
					parts.append("<open_script path=\"%s\">\n%s\n</open_script>" % [script.resource_path, src.left(CONTEXT_LIMIT)])
					labels.append(script.resource_path.get_file())
				else:
					labels.append("no open script")
			"errors":
				var err_log: Dictionary = await _call_read("get_output_log", {"errors_only": true})
				parts.append("<recent_errors>\n%s\n</recent_errors>" % JSON.stringify(err_log.get("result"), " "))
				labels.append("recent errors")
	var text := "\n\n".join(parts)
	if text.length() > CONTEXT_LIMIT * 2:
		text = text.left(CONTEXT_LIMIT * 2) + "\n[context truncated]"
	if text != "":
		text = "Context attached by the user from the editor:\n\n" + text
	return {"text": text, "labels": labels}


func _call_read(tool_name: String, args: Dictionary) -> Dictionary:
	var tool: RefCounted = plugin.registry.get_tool(tool_name)
	if tool == null:
		return {"ok": false, "result": null, "error": "missing tool"}
	return await tool.handler.call(args)


# ---------------------------------------------------------------- agent events

func _on_turn_started() -> void:
	_set_phase("thinking")
	# Reuse an empty reply instead of stacking blank ones.
	if _live_text != "" and not _live_text.ends_with("\n"):
		_live_text += "\n\n"  # Claude Code: the next step of the same reply
	if _bubble != null and _bubble.text == "":
		return
	_bubble = _messages.add_assistant()
	if _active_model != "":
		_bubble.set_model(pretty_model(_active_model))
	_scroll_to_end()


## When the model starts thinking (Anthropic / Claude Code thinking blocks).
var _think_started := 0
## Playful word shown while thinking, picked per run (like the Claude Code panel).
var _whimsy := "Thinking…"
const WHIMSY := ["Thinking…", "Pondering…", "Tinkering…", "Cerebrating…", "Musing…", "Crafting…", "Puzzling…", "Brewing…", "Noodling…", "Scheming…"]


func _on_thinking() -> void:
	_set_phase("thinking")
	if _think_started == 0:
		_think_started = Time.get_ticks_msec()


## Adds "Thought for Ns" once the model stops thinking and starts answering or acting.
func _close_thought() -> void:
	if _think_started == 0:
		return
	var secs := (Time.get_ticks_msec() - _think_started) / 1000.0
	_think_started = 0
	if secs >= 1.0:
		_messages.add_thought(secs)


func _on_text_delta(t: String) -> void:
	_close_thought()
	_set_phase("writing")
	if _bubble == null:
		_bubble = _messages.add_assistant()
	_bubble.append(t)
	_live_text += t
	if Time.get_ticks_msec() - _last_save_ms >= LIVE_SAVE_MS:
		_save_chat_soon()
	_scroll_to_end()


## The streamed text is now part of the history (or the run started a new message).
func _on_history_changed() -> void:
	_live_text = ""
	_save_chat_soon()


func _card(id: String, tool_name: String, source: String = "chat", view: MessageView = null) -> MessageView.ToolCard:
	if _cards.has(id) and is_instance_valid(_cards[id]):
		return _cards[id]
	var card := (view if view != null else _messages).add_tool_card(id, tool_name, source)
	_cards[id] = card
	_scroll_to_end()
	return card


func _on_tool_streaming(id: String, tool_name: String) -> void:
	_set_phase("preparing " + tool_name)
	_bubble = null
	_card(id, tool_name)


func _on_tool_ready(call: Dictionary) -> void:
	_close_thought()
	var card := _card(str(call.id), str(call.name))
	card.set_arguments(call.get("input", {}))
	if card.get_status() == "pending":
		card.set_status("running")


func _on_tool_result(id: String, result: Dictionary) -> void:
	_set_phase("thinking")
	if _cards.has(id) and is_instance_valid(_cards[id]):
		_cards[id].set_result(result)
	_scroll_to_end()


func _on_notice(text: String, is_error: bool) -> void:
	_messages.add_notice(text, is_error)
	_scroll_to_end()


## Picks an interrupted task back up (after a crash, the step limit or an error).
func _continue_run() -> void:
	_send("Continue where you left off.")


## Set when Dradron's own files changed on disk (e.g. a new zip was imported). Godot
## hot-reloads the scripts into the running plugin, and work that was in progress can then
## crash the editor, so new messages wait for an editor restart.
var _addon_updated := false


## refresh_filesystem found more new assets than the running editor imports safely: offer to
## restart the editor, which imports them while it starts (the chat continues afterwards).
var _import_restart_offered := -100000


func offer_import_restart(count: String) -> void:
	if Time.get_ticks_msec() - _import_restart_offered < 60000:
		return  # already offered a moment ago
	_import_restart_offered = Time.get_ticks_msec()
	_messages.add_action_notice("%s new assets need importing. Godot imports this many most reliably while it starts: restart the editor to import them. The chat picks up where it left off." % count, "Restart editor", _restart_for_import)
	_scroll_to_end()


func _restart_for_import() -> void:
	_exit_kind = "restart"
	_save_chat()
	EditorInterface.restart_editor(true)


func on_addon_updated() -> void:
	if _addon_updated:
		return
	_addon_updated = true
	_messages.add_action_notice("Dradron was updated. Restart the editor to load the new version; running the old and new code together can crash Godot. Next time use Settings → Install update…, which needs no restart.", "Restart editor", func() -> void: EditorInterface.restart_editor(true), true)
	_scroll_to_end()


func _on_finished(reason: String) -> void:
	if _bubble != null:
		_bubble.finish()
	_bubble = null
	# How the run ended and how long it took, kept on the last message so it survives reloads.
	var run := {"reason": reason, "seconds": (Time.get_ticks_msec() - _run_started) / 1000.0, "tokens": _run_tokens}
	if agent != null and not agent.history.is_empty():
		agent.history[-1]["_run"] = run
	if reason == "done":
		_auto_resumes = 0
	_show_run_summary(run)
	if reason == "limit":
		_messages.add_action_notice("Reached the step limit for one message.", "Continue", _continue_run)
	elif reason == "error":
		_messages.add_action_notice("The request failed.", "Retry", _continue_run)
	_set_running(false)
	if reason == "usage_limit":
		_start_limit_wait(agent.usage_limit)
	else:
		_limit_hits = 0
		if _queue.is_empty():
			_unattended = false
	_update_keep_awake()
	_save_chat()
	_refresh_models()
	# A long live session keeps at most MAX_TURNS drawn; older turns reload on scroll-up.
	if _stick_to_bottom and _render_to < 0:
		_trim_top()
	_after_run_queue(reason)


# ---------------------------------------------------------------- queued messages

func _enqueue(text: String) -> void:
	var chips: Array = []
	for key in _chips:
		if _chips[key]:
			chips.append(key)
	if text == "" and chips.is_empty() and _images.is_empty():
		return
	# The pictures and context attached right now belong to this message.
	_queue.append({"text": text, "images": _images.duplicate(), "chips": chips})
	_prompt.text = ""
	_clear_attachments()
	_update_send_button()
	_refresh_queue()


## A finished run sends the next queued message. Stop puts the queue back in the input box
## (text, pictures and context) so nothing is lost; after an error or the step limit it waits
## (Retry / Continue).
func _after_run_queue(reason: String) -> void:
	if not _send_now.is_empty():
		# "Send now" stopped the run for this message; the rest of the queue keeps waiting.
		var urgent := _send_now
		_send_now = {}
		_send.call_deferred("", [], urgent)
		return
	if _queue.is_empty():
		return
	if reason == "cancelled":
		var parts := PackedStringArray()
		for item in _queue:
			if str(item.text) != "":
				parts.append(str(item.text))
			for img in item.images:
				if _images.size() < MAX_IMAGES:
					_images.append(img)
			for key in item.chips:
				_chips[key] = true
				for ci in CHIPS.size():
					if str(CHIPS[ci][0]) == str(key):
						_plus_btn.get_popup().set_item_checked(_plus_btn.get_popup().get_item_index(ci), true)
		if _prompt.text.strip_edges() != "":
			parts.append(_prompt.text.strip_edges())
		_prompt.text = "\n\n".join(parts)
		_queue.clear()
		_refresh_queue()
		_refresh_attach_row()
		_update_send_button()
		return
	if reason in ["done", "refusal"]:
		var next: Dictionary = _queue.pop_front()
		_refresh_queue()
		_send.call_deferred("", [], next)


## Redraws the queued messages. `changed`: the queue itself changed, so the chat is saved
## (queued messages survive a restart); not when a chat is merely opened.
func _refresh_queue(changed: bool = true) -> void:
	if _queue_box == null:
		return
	if changed:
		_save_chat_soon()
	for c in _queue_box.get_children():
		_queue_box.remove_child(c)
		c.queue_free()
	_queue_box.visible = not _queue.is_empty()
	for i in _queue.size():
		var item: Dictionary = _queue[i]
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", int(6 * _scale))
		var tag := Label.new()
		tag.text = "Queued"
		tag.add_theme_font_size_override("font_size", int(12 * _scale))
		tag.add_theme_color_override("font_color", Color(0.85, 0.6, 0.45))
		row.add_child(tag)
		# The message's own pictures, small; click one to see it large.
		for img in item.images:
			var thumb := TextureRect.new()
			thumb.texture = img.texture
			thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
			thumb.custom_minimum_size = Vector2(30, 20) * _scale
			thumb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			ImagePreview.make_clickable(thumb, str(img.label))
			row.add_child(thumb)
		var text := Label.new()
		var shown := str(item.text).replace("\n", " ")
		var extras: Array = item.chips.map(func(k: Variant) -> String: return _chip_label(str(k)))
		if not extras.is_empty():
			shown += ("  " if shown != "" else "") + "+ " + ", ".join(extras)
		text.text = shown if shown != "" else "(picture)"
		text.clip_text = true
		text.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		text.add_theme_font_size_override("font_size", int(12 * _scale))
		text.add_theme_color_override("font_color", Color(1, 1, 1, 0.75))
		text.tooltip_text = shown
		row.add_child(text)
		var now := Button.new()
		now.flat = true
		now.text = "Send now"
		now.tooltip_text = "Stop the current task and send this message right away"
		now.focus_mode = Control.FOCUS_NONE
		now.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		now.add_theme_font_size_override("font_size", int(12 * _scale))
		now.add_theme_color_override("font_color", Color(0.55, 0.75, 1.0))
		now.pressed.connect(_send_queued_now.bind(i))
		row.add_child(now)
		var remove := Button.new()
		remove.flat = true
		remove.text = "×"
		remove.tooltip_text = "Remove from the queue"
		remove.focus_mode = Control.FOCUS_NONE
		remove.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		remove.pressed.connect(_unqueue.bind(i))
		row.add_child(remove)
		_queue_box.add_child(row)


## The name a context chip shows ("Scene tree", "Selected nodes"...).
func _chip_label(key: String) -> String:
	for c in CHIPS:
		if str(c[0]) == key:
			return str(c[1])
	return key


## Urgent follow-up: stops the run (work done so far is kept) and sends this message next.
func _send_queued_now(index: int) -> void:
	if index >= _queue.size():
		return
	var item: Dictionary = _queue[index]
	_queue.remove_at(index)
	_refresh_queue()
	if _busy or agent.running:
		_send_now = item
		_on_stop()
	else:
		_send("", [], item)


func _unqueue(index: int) -> void:
	if index < _queue.size():
		_queue.remove_at(index)
	_refresh_queue()


func _show_run_summary(run: Dictionary, view: MessageView = null) -> void:
	var took := format_duration(float(run.get("seconds", 0.0)))
	var reason := str(run.get("reason", "done"))
	var text: String = {
		"done": "Done in %s",
		"cancelled": "Stopped after %s",
		"error": "Failed after %s",
		"limit": "Paused at the step limit after %s",
		"usage_limit": "Paused at a usage limit after %s",
		"refusal": "Declined after %s",
	}.get(reason, "Finished in %s") % took
	var tokens := int(run.get("tokens", 0))
	if tokens > 0:
		text += "  ·  %s tokens" % _format_count(tokens)
	(view if view != null else _messages).add_run_summary(text, reason == "done")


## 8 -> "8s", 83 -> "1m 23s", 3720 -> "1h 2m".
static func format_duration(seconds: float) -> String:
	var s := int(round(seconds))
	if s < 60:
		return "%ds" % s
	if s < 3600:
		return "%dm %02ds" % [s / 60, s % 60]
	return "%dh %dm" % [s / 3600, (s % 3600) / 60]


## Approval requests come from the executor for both chat and MCP calls.
func _on_approval_requested(info: Dictionary) -> String:
	var card := _card(str(info.id), str(info.name), str(info.source))
	card.set_arguments(info.get("arguments", {}))
	_stick_to_bottom = true
	_scroll_to_end()
	_set_phase("waiting for your approval")
	var decision: String = await card.ask_approval()
	return decision


func _on_executor_started(info: Dictionary) -> void:
	if info.source != "mcp":
		_set_phase("running " + str(info.name))
		_bubble = null
	if info.source in ["mcp", "claude_code"]:
		var card := _card(str(info.id), str(info.name), str(info.source))
		card.set_arguments(info.get("arguments", {}))
		card.set_status("running")
	elif _cards.has(info.id) and is_instance_valid(_cards[info.id]):
		_cards[info.id].set_status("running")


func _on_executor_finished(info: Dictionary, result: Dictionary) -> void:
	if info.source == "claude_code":
		_set_phase("thinking")
	if info.source in ["mcp", "claude_code"] and _cards.has(info.id) and is_instance_valid(_cards[info.id]):
		_cards[info.id].set_result(result)


# ---------------------------------------------------------------- scrolling

func _on_scroll_value_changed(_v: float) -> void:
	var bar := _scroll.get_v_scroll_bar()
	_stick_to_bottom = bar.value + bar.page >= bar.max_value - 24 * _scale
	_check_window()


## Loads more turns when the view nears either end of what is drawn. Also connected to the
## transcript moving, which catches scrolls set from code (smooth scrolling, the prompt rail)
## that the scrollbar's value signal can miss.
func _check_window() -> void:
	if _window_busy or Time.get_ticks_msec() < _lazy_armed_at:
		return
	var bar := _scroll.get_v_scroll_bar()
	if _render_from > 0 and bar.value < LOAD_MORE_AT * _scale:
		_load_earlier.call_deferred()
	elif _render_to >= 0 and bar.value + bar.page > bar.max_value - LOAD_MORE_AT * _scale:
		_load_later.call_deferred()


# ---------------------------------------------------------------- lazy loading
# Only a window of turns is drawn (a turn = a user message and everything up to the next one).
# A reopened chat shows its last LAZY_TURNS turns; scrolling near the top draws earlier turns
# above, near the bottom draws later ones below. At most MAX_TURNS stay drawn: the far end of
# the window is dropped and drawn again when the user scrolls back. Long chats then open and
# scroll like short ones (a 200-turn chat took about 3 s to draw whole and scrolled at
# ~15 fps; windowed it opens in about 0.25 s and scrolls at full frame rate).

const LAZY_TURNS := 12
## Turns added per step while scrolling. Moving drawn items into the chat makes Godot measure
## their text again, so small steps keep each one short.
const SCROLL_TURNS := 6
const MAX_TURNS := 36
## Milliseconds of drawing per frame for a batch loaded while scrolling.
const RENDER_BUDGET_MS := 8
## Distance from either end (unscaled px) at which more turns load.
const LOAD_MORE_AT := 160.0
## Index in agent.history of the first message drawn (0 = from the start).
var _render_from := 0
## Index in agent.history after the last message drawn, or -1 when drawing reaches the end of
## the chat (the live end, where new messages appear).
var _render_to := -1
var _window_busy := false
## A reopened chat first lays out at the top before it scrolls to the end; loading waits until then.
var _lazy_armed_at := 0
var _earlier_note: Control = null
## Bumped whenever the transcript is redrawn from scratch; a batch drawn for an older
## transcript (the user sent a message or switched chats meanwhile) is thrown away.
var _window_gen := 0


## Indices of the messages that start a turn (a user message with text), oldest first.
static func turn_starts(history: Array) -> Array[int]:
	var out: Array[int] = []
	for i in history.size():
		var m: Dictionary = history[i]
		if m.get("role") == "user" and (m.get("content", []) as Array).any(func(b: Variant) -> bool: return typeof(b) == TYPE_DICTIONARY and b.get("type") == "text" and not b.has("_context")):
			out.append(i)
	return out


## Where to start drawing so `turns` more turns appear above message `before`.
static func earlier_start(history: Array, before: int, turns: int) -> int:
	var starts := turn_starts(history).filter(func(i: int) -> bool: return i < before)
	return 0 if starts.size() <= turns else int(starts[starts.size() - turns])


## Where to stop drawing so `turns` more turns appear from message `from` on (-1 = the end).
static func later_end(history: Array, from: int, turns: int) -> int:
	var starts := turn_starts(history).filter(func(i: int) -> bool: return i >= from)
	return -1 if starts.size() <= turns else int(starts[turns])


## The drawn user bubbles: where each drawn turn begins (each knows its history index).
func _turn_heads() -> Array:
	return _messages.get_children().filter(func(c: Node) -> bool: return c.has_meta("history_index"))


## Draws the last LAZY_TURNS turns (opening a chat, or jumping back to the live end).
func _show_latest() -> void:
	_window_gen += 1
	_messages.clear_messages()
	_cards.clear()
	_bubble = null
	_earlier_note = null
	_render_to = -1
	_render_from = earlier_start(agent.history, agent.history.size(), LAZY_TURNS)
	_render_history(agent.history, _render_from)
	_update_earlier_note()


func _update_earlier_note() -> void:
	if _render_from > 0 and _earlier_note == null:
		_earlier_note = _messages.add_notice("Earlier messages load as you scroll up.")
		_messages.move_child(_earlier_note, 0)
	elif _render_from == 0 and _earlier_note != null:
		_messages.remove_child(_earlier_note)
		_earlier_note.queue_free()
		_earlier_note = null


## Draws history[from, to) (to = -1: to the end) in a separate, hidden view and returns its
## items, so they can be put next to what is already drawn without redrawing it (tool cards
## group with their neighbours as they are added, so a batch is drawn in order, by itself).
## The work is spread over frames, RENDER_BUDGET_MS at a time, so scrolling never stalls.
func _render_detached(from: int, to: int) -> Array:
	# Staged off-screen at the transcript's width, so text is wrapped and measured here, a bit
	# each frame, and not all at once when the batch is moved in.
	var stage := Control.new()
	stage.top_level = true
	stage.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage.position = Vector2(-100000, 0)
	add_child(stage)
	var temp := MessageView.new()
	stage.add_child(temp)
	temp.set_text_size(int(Settings.get_value("ui/font_size")))
	temp.size = Vector2(_messages.size.x, 0)
	var frame_start := Time.get_ticks_msec()
	for idx in range(from, agent.history.size() if to < 0 else to):
		_render_message(agent.history, idx, temp)
		if Time.get_ticks_msec() - frame_start > RENDER_BUDGET_MS:
			await get_tree().process_frame
			frame_start = Time.get_ticks_msec()
	await get_tree().process_frame  # the last items lay out too
	var nodes := temp.get_children()
	for n in nodes:
		temp.remove_child(n)
	stage.queue_free()
	return nodes


## Scrolled near the top: draws the previous LAZY_TURNS turns above, keeping the view still.
func _load_earlier() -> void:
	if _window_busy or _busy or agent.running or _render_from <= 0:
		return
	_window_busy = true
	_smooth_scroll.stop()
	var new_from := earlier_start(agent.history, _render_from, SCROLL_TURNS)
	var gen := _window_gen
	var batch: Array = await _render_detached(new_from, _render_from)
	if gen != _window_gen or _busy or agent.running:
		_discard(batch)
		return
	var bar := _scroll.get_v_scroll_bar()
	var heads := _turn_heads()
	var anchor: Control = heads[0] if not heads.is_empty() else null
	var anchor_y := anchor.position.y if anchor != null else 0.0
	var value_before := bar.value
	var at := 1 if _earlier_note != null else 0
	for n in batch:
		_messages.add_child(n)
		_messages.move_child(n, at)
		at += 1
	_render_from = new_from
	_update_earlier_note()
	_trim_bottom()
	await get_tree().process_frame
	await get_tree().process_frame
	if anchor != null and is_instance_valid(anchor):
		bar.value = value_before + (anchor.position.y - anchor_y)
	_window_busy = false
	_check_window.call_deferred()  # still at the edge (a scroll may have landed while busy)


## Scrolled near the bottom of a window that stops before the end: draws the next turns.
func _load_later() -> void:
	if _window_busy or _busy or agent.running or _render_to < 0:
		return
	_window_busy = true
	_smooth_scroll.stop()
	var new_to := later_end(agent.history, _render_to, SCROLL_TURNS)
	var gen := _window_gen
	var batch: Array = await _render_detached(_render_to, new_to)
	if gen != _window_gen or _busy or agent.running:
		_discard(batch)
		return
	for n in batch:
		_messages.add_child(n)
	_render_to = new_to
	await _trim_top()
	_window_busy = false
	_check_window.call_deferred()


func _discard(batch: Array) -> void:
	for n in batch:
		(n as Node).queue_free()
	_window_busy = false


## Drops the last turns beyond MAX_TURNS (they are drawn again when scrolled back to).
func _trim_bottom() -> void:
	var heads := _turn_heads()
	while heads.size() > MAX_TURNS:
		var head: Control = heads.pop_back()
		var idx := head.get_index()
		for i in range(_messages.get_child_count() - 1, idx - 1, -1):
			var c := _messages.get_child(i)
			_messages.remove_child(c)
			c.queue_free()
		_render_to = int(head.get_meta("history_index"))


## Drops the first turns beyond MAX_TURNS, keeping the view on the same messages.
func _trim_top() -> void:
	var heads := _turn_heads()
	if heads.size() <= MAX_TURNS:
		return
	var keep: Control = heads[heads.size() - MAX_TURNS]
	var bar := _scroll.get_v_scroll_bar()
	# Items added below do not move the ones above, so `keep` is already where it was drawn.
	var keep_y := keep.position.y
	var value_before := bar.value
	for c in _messages.get_children():
		if c == keep:
			break
		if c == _earlier_note:
			continue
		_messages.remove_child(c)
		c.queue_free()
	_render_from = int(keep.get_meta("history_index"))
	_update_earlier_note()
	await get_tree().process_frame
	await get_tree().process_frame
	if is_instance_valid(keep):
		bar.value = value_before - (keep_y - keep.position.y)


func _on_scroll_range_changed() -> void:
	if _stick_to_bottom:
		var bar := _scroll.get_v_scroll_bar()
		bar.value = bar.max_value


func _scroll_to_end() -> void:
	if not _stick_to_bottom:
		return
	await get_tree().process_frame
	var bar := _scroll.get_v_scroll_bar()
	bar.value = bar.max_value


# ---------------------------------------------------------------- chat history

func _on_new_chat_pressed() -> void:
	_save_chat()
	_new_chat()


func _new_chat() -> void:
	agent.reset([])
	plugin.executor.reset_session_approvals()
	_messages.clear_messages()
	_cards.clear()
	_bubble = null
	_live_text = ""
	_auto_resumes = 0
	_clear_limit_wait()
	_limit_hits = 0
	_unattended = false
	_update_keep_awake()
	_queue.clear()
	_send_now = {}
	_render_from = 0
	_render_to = -1
	_earlier_note = null
	_window_gen += 1
	_refresh_queue(false)
	_chat_id = Time.get_datetime_string_from_system(false, false).replace(":", "-").replace("T", "_") + "_%d" % (randi() % 1000)
	_chat_title = ""
	_update_placeholder()
	var p := Settings.provider()
	if p == "claude_code":
		_check_claude_sign_in()
	elif p == "anthropic" and str(Settings.get_value("anthropic/api_key")) == "":
		_messages.add_notice("Welcome to Dradron. Add your API key in Settings (gear button) to start, or switch to a local Ollama model.")


## Saves soon (once per frame at most), so a crash mid-task loses at most the current step.
func _save_chat_soon() -> void:
	if _save_pending:
		return
	_save_pending = true
	_flush_save.call_deferred()


func _flush_save() -> void:
	# While the agent works, save at most every SAVE_INTERVAL_MS (a long chat with screenshots
	# is megabytes of JSON); the run's end always saves.
	var wait := SAVE_INTERVAL_MS - (Time.get_ticks_msec() - _last_save_ms)
	if wait > 0 and agent != null and agent.running:
		# A timer callback rather than await: dropped safely if the dock is freed meanwhile.
		get_tree().create_timer(wait / 1000.0).timeout.connect(_save_now)
		return
	_save_now()


func _save_now() -> void:
	_save_pending = false
	_save_chat()


func _save_chat() -> void:
	if agent == null or agent.history.is_empty() or _chat_id == "":
		return
	_last_save_ms = Time.get_ticks_msec()
	DirAccess.make_dir_recursive_absolute(CHAT_DIR)
	var p := Settings.provider()
	var data := {
		"id": _chat_id,
		"title": _chat_title if _chat_title != "" else "Untitled chat",
		"updated": Time.get_datetime_string_from_system(false, true),
		"provider": p,
		"model": Settings.get_value(p + "/model"),
		"history": agent.history,
		"claude_code_session": agent.claude_code.session_id,
		"in_progress": agent.running,
	}
	# Everything needed to pick a task up exactly where a crash left it.
	if agent.running:
		data["exit"] = _exit_kind
		data["auto_resumes"] = _auto_resumes
		if _live_text != "":
			data["live_text"] = _live_text
		var proc: Dictionary = agent.claude_code.process_info()
		if not proc.is_empty():
			data["claude_code_process"] = proc
	if not _queue.is_empty():
		data["queue"] = saved_queue(_queue)
	if not _limit_wait.is_empty():
		data["limit_wait"] = {"until": _limit_wait.until, "kind": _limit_wait.kind, "known": _limit_wait.known}
		data["limit_hits"] = _limit_hits
	if _prompt != null and _prompt.text.strip_edges() != "":
		data["draft"] = _prompt.text
	var f := FileAccess.open(CHAT_DIR.path_join(_chat_id + ".json"), FileAccess.WRITE)
	if f != null:
		# Unsorted keys keep "title" near the start, so the history list can read it cheaply.
		f.store_string(JSON.stringify(data, "", false))


# ---------------------------------------------------------------- history panel

func _toggle_history() -> void:
	if _history_panel != null:
		_close_history()
		return
	_save_chat()
	_history_panel = HistoryPanel.new()
	_history_panel.setup(_history_btn, chat_entries(CHAT_DIR, _chat_id, MAX_HISTORY_MENU), _scale)
	_history_panel.chosen.connect(_on_history_chosen)
	_history_panel.delete_requested.connect(_on_history_delete)
	_history_panel.dismissed.connect(_close_history)
	EditorInterface.get_base_control().add_child(_history_panel)
	_history_panel.place()
	_history_btn.active = true
	_history_btn.queue_redraw()


func _close_history() -> void:
	if _history_panel != null and is_instance_valid(_history_panel):
		_history_panel.queue_free()
	_history_panel = null
	if _history_btn != null:
		_history_btn.active = false
		_history_btn.queue_redraw()


func _on_history_chosen(path: String) -> void:
	_close_history()
	if path.get_file() == _chat_id + ".json":
		return
	_save_chat()
	if not _load_chat_file(path):
		_messages.add_notice("That chat file could not be read.", true)


func _on_history_delete(path: String) -> void:
	if not path.begins_with(CHAT_DIR) or not path.ends_with(".json"):
		return
	DirAccess.remove_absolute(path)
	if path.get_file() == _chat_id + ".json":
		_new_chat()


## Saved chats, newest first: [{path, title, time, current}].
static func chat_entries(dir: String, current_id: String, limit: int) -> Array:
	var entries: Array = []
	var da := DirAccess.open(dir)
	if da == null:
		return entries
	for f in da.get_files():
		if f.ends_with(".json"):
			var path := dir.path_join(f)
			entries.append({"path": path, "time": FileAccess.get_modified_time(path), "current": f == current_id + ".json"})
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.time > b.time)
	entries = entries.slice(0, limit)
	for e: Dictionary in entries:
		e["title"] = chat_title_of(e.path)
	return entries


## A chat's title without parsing the whole file (chats can hold large images). Newer files
## keep "title" near the start; older ones were saved with sorted keys, so it is near the end.
static func chat_title_of(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return "Untitled chat"
	var n := f.get_length()
	var head := f.get_buffer(mini(n, 4096)).get_string_from_utf8()
	var title := _find_title(head)
	if title == "" and n > 4096:
		f.seek(n - 4096)
		title = _find_title(f.get_buffer(4096).get_string_from_utf8())
	if title == "":
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		if typeof(data) == TYPE_DICTIONARY:
			title = str(data.get("title", ""))
	return title if title != "" else "Untitled chat"


static func _find_title(text: String) -> String:
	var re := RegEx.create_from_string("\"title\":(\"(?:[^\"\\\\]|\\\\.)*\")")
	var m := re.search(text)
	if m == null:
		return ""
	var v: Variant = JSON.parse_string(m.get_string(1))
	return str(v) if typeof(v) == TYPE_STRING else ""


## Reopens the most recent chat when the editor starts, so nothing is lost if Godot closed
## (or crashed) in the middle of a task.
func _restore_last_chat() -> void:
	var newest := ""
	var newest_time := 0
	var da := DirAccess.open(CHAT_DIR)
	if da != null:
		for f in da.get_files():
			if f.ends_with(".json"):
				var t := FileAccess.get_modified_time(CHAT_DIR.path_join(f))
				if t > newest_time:
					newest_time = t
					newest = CHAT_DIR.path_join(f)
	if newest == "" or not _load_chat_file(newest, true):
		_new_chat()


## Opens a saved chat. `on_start`: the editor is starting, so a task the last session was in
## the middle of is picked up again (from the history panel, only a Continue button is shown).
func _load_chat_file(path: String, on_start: bool = false) -> bool:
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(data) != TYPE_DICTIONARY or typeof(data.get("history")) != TYPE_ARRAY:
		return false
	_new_chat()
	_messages.clear_messages()
	_chat_id = str(data.get("id", _chat_id))
	_chat_title = str(data.get("title", ""))
	var history: Array = data.history
	var interrupted := bool(data.get("in_progress", false))
	if interrupted:
		keep_live_text(history, str(data.get("live_text", "")), str(data.get("provider", "")), str(data.get("model", "")))
		if on_start and ClaudeCodeSession.end_orphan(data.get("claude_code_process", {})):
			print("Dradron: ended the Claude Code process the closed editor left running.")
	var repaired := repair_history(history)
	agent.reset(history, str(data.get("claude_code_session", "")))
	_lazy_armed_at = Time.get_ticks_msec() + 600
	_show_latest()
	_queue.assign(restored_queue(data.get("queue", [])))
	_refresh_queue(false)
	if on_start and str(data.get("draft", "")) != "" and _prompt.text == "":
		_prompt.text = str(data.draft)
	var wait: Variant = data.get("limit_wait")
	if typeof(wait) == TYPE_DICTIONARY and not interrupted:
		# Still waiting for a usage limit to reset (Godot was closed or the chat switched).
		_limit_hits = int(data.get("limit_hits", 1))
		if bool(Settings.get_value("agent/continue_after_limit")):
			_arm_limit_wait(int(wait.get("until", 0)), str(wait.get("kind", "")), bool(wait.get("known", true)))
		else:
			_messages.add_action_notice("This task stopped at a usage limit.", "Continue", _continue_run, true)
	elif interrupted or repaired:
		_auto_resumes = int(data.get("auto_resumes", 0))
		_offer_resume(str(data.get("exit", "")), on_start and interrupted)
	_update_placeholder()
	return true


## Text the model had written when Godot closed becomes its reply, so the chat shows it and
## the model sees it when it continues. Only after a user message (a reply cut short there).
static func keep_live_text(history: Array, text: String, provider: String, model: String) -> void:
	if text.strip_edges() == "" or history.is_empty() or history[-1].get("role") != "user":
		return
	var msg := {"role": "assistant", "content": [{"type": "text", "text": text.strip_edges()}]}
	if provider == "claude_code":
		msg["provider"] = provider
	if model != "":
		msg["model"] = model
	history.append(msg)


## Queued messages as saved with the chat (pictures without their textures).
static func saved_queue(queue: Array) -> Array:
	var out: Array = []
	for item: Dictionary in queue:
		var images: Array = []
		for img: Dictionary in item.get("images", []):
			images.append({"data": img.data, "media_type": img.media_type, "label": img.get("label", "")})
		out.append({"text": str(item.get("text", "")), "images": images, "chips": item.get("chips", [])})
	return out


static func restored_queue(saved: Variant) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if typeof(saved) != TYPE_ARRAY:
		return out
	for item in saved:
		if typeof(item) != TYPE_DICTIONARY:
			continue
		var images: Array = []
		for img in item.get("images", []):
			var picture := Image.new()
			var bytes := Marshalls.base64_to_raw(str(img.get("data", "")))
			var err := picture.load_jpg_from_buffer(bytes) if str(img.get("media_type")) == "image/jpeg" else picture.load_png_from_buffer(bytes)
			if err == OK:
				images.append({"data": str(img.data), "media_type": str(img.media_type), "texture": ImageTexture.create_from_image(picture), "label": str(img.get("label", ""))})
		var chips: Array = item.get("chips", []) if typeof(item.get("chips")) == TYPE_ARRAY else []
		out.append({"text": str(item.get("text", "")), "images": images, "chips": chips})
	return out


## Offers to pick up a task Godot closed in the middle of. After a crash or a restart Dradron
## did itself, it continues on its own after a short countdown (with a button to cancel).
func _offer_resume(exit_kind: String, auto_allowed: bool) -> void:
	var what := "Godot closed unexpectedly while Dradron was working on this."
	if exit_kind == "closed":
		what = "Godot was closed while Dradron was working on this."
	elif exit_kind == "restart":
		what = "The editor restarted while Dradron was working on this."
	var auto := auto_allowed and exit_kind != "closed" and _auto_resumes < MAX_AUTO_RESUMES
	if not auto:
		if auto_allowed and exit_kind != "closed":
			what += " It closed again after continuing, so check what the last step did before continuing."
		_messages.add_action_notice(what, "Continue", _resume_run.bind(exit_kind), true)
		return
	var state := {"chat": _chat_id, "left": AUTO_RESUME_SECONDS, "cancelled": false, "exit": exit_kind, "text": what, "row": null}
	var cancel := func() -> void:
		state.cancelled = true
		_messages.set_notice_text(state.row, what, true)
		_messages.add_action_notice("Not continued.", "Continue", _resume_run.bind(exit_kind))
		_scroll_to_end()
	state.row = _messages.add_action_notice("%s Continuing in %d s." % [what, AUTO_RESUME_SECONDS], "Don't continue", cancel, true)
	get_tree().create_timer(1.0).timeout.connect(_auto_resume_tick.bind(state))
	_scroll_to_end()


func _auto_resume_tick(state: Dictionary) -> void:
	if state.cancelled or state.chat != _chat_id or not is_instance_valid(state.row):
		return
	if agent.running:  # the user sent something themselves
		_messages.set_notice_text(state.row, state.text, true)
		_messages.remove_notice_button(state.row)
		return
	state.left -= 1
	# The project is still being scanned or imported right after startup: wait for it.
	var scanning := EditorInterface.get_resource_filesystem().is_scanning()
	if state.left > 0 or scanning:
		_messages.set_notice_text(state.row, "%s Continuing in %d s." % [state.text, maxi(1, state.left)] if not scanning else "%s Continuing once the project has loaded." % state.text, true)
		get_tree().create_timer(1.0).timeout.connect(_auto_resume_tick.bind(state))
		return
	_messages.set_notice_text(state.row, state.text + " Continuing.", true)
	_messages.remove_notice_button(state.row)
	_auto_resumes += 1
	_resume_run(state.exit)


## Continues after Godot closed mid-task, telling the model what happened.
func _resume_run(exit_kind: String) -> void:
	if agent.running:
		return
	match exit_kind:
		"restart":
			_send("The editor restarted while you were working on this, and the project has been reloaded. Continue where you left off.")
		"closed":
			_send("Godot was closed while you were working on this and has been opened again. Check what your last step did, then continue where you left off.")
		_:
			_send("Godot crashed while you were working on this, and the editor has been restarted. Files saved to disk are as they were; anything not saved is gone. Check what your last step did, then continue where you left off.")


# ---------------------------------------------------------------- usage limits

## A task stopped at the model's usage or rate limit (a Claude plan window, an API rate limit,
## a cloud quota) waits for the limit to reset and then continues by itself:
## {chat, until (Unix time), kind, known (false: no reset time was given, so it is a retry)}.
## Saved with the chat, so the wait survives switching chats or restarting Godot.
var _limit_wait := {}
var _limit_row: Control = null
var _limit_serial := 0
## Limits hit in a row with no other run ending in between; past MAX_LIMIT_WAITS the task waits
## for Continue instead (e.g. a weekly limit that keeps answering "not yet").
var _limit_hits := 0
const MAX_LIMIT_WAITS := 12
## Continue this long after the reported reset (clocks and limit windows are not exact).
const LIMIT_MARGIN_S := 60
## With no reset time given, try again after this long, doubling up to LIMIT_POLL_MAX_S.
const LIMIT_POLL_S := 15 * 60
const LIMIT_POLL_MAX_S := 60 * 60
## The run was started by Dradron itself (after a limit), with nobody at the computer: it is
## kept awake until the task and its queued messages are done.
var _unattended := false
var _kept_awake := false
var _screen_was_kept_on := false


func _start_limit_wait(limit: Dictionary) -> void:
	_clear_limit_wait()
	_limit_hits += 1
	if not bool(Settings.get_value("agent/continue_after_limit")):
		_messages.add_action_notice("The usage limit was reached. Continue when it has reset.", "Continue", _continue_run, true)
		return
	if _limit_hits > MAX_LIMIT_WAITS:
		_messages.add_action_notice("The usage limit was still reached after %d tries, so Dradron stopped waiting." % MAX_LIMIT_WAITS, "Continue", _continue_run, true)
		_limit_hits = 0
		_unattended = false
		return
	var now := int(Time.get_unix_time_from_system())
	var at := int(limit.get("resets_at", 0))
	if at > now:
		_arm_limit_wait(at + LIMIT_MARGIN_S, str(limit.get("kind", "")), true)
	else:
		# No reset time (or one already past): try again later, waiting longer each time.
		var wait := mini(LIMIT_POLL_S * int(pow(2, mini(_limit_hits - 1, 4))), LIMIT_POLL_MAX_S)
		_arm_limit_wait(now + wait, str(limit.get("kind", "")), false)


func _arm_limit_wait(until: int, kind: String, known: bool) -> void:
	_clear_limit_wait()
	_limit_wait = {"chat": _chat_id, "until": until, "kind": kind, "known": known}
	_limit_serial += 1
	_limit_row = _messages.add_choice_notice(_limit_text(), [["Continue now", _limit_continue_now], ["Don't wait", _limit_cancel]], true)
	_update_keep_awake()
	_scroll_to_end()
	get_tree().create_timer(1.0).timeout.connect(_limit_tick.bind(_limit_serial))


## Ends the wait without continuing (the notice stays, without its buttons).
func _clear_limit_wait() -> void:
	_limit_serial += 1
	if _limit_row != null and is_instance_valid(_limit_row):
		_messages.remove_notice_button(_limit_row)
	_limit_row = null
	_limit_wait = {}


func _limit_tick(serial: int) -> void:
	if serial != _limit_serial or _limit_wait.is_empty():
		return
	if agent.running or _limit_wait.chat != _chat_id:
		# A message was sent meanwhile (someone is at the computer), or another chat is open.
		_clear_limit_wait()
		_update_keep_awake()
		return
	var left := int(_limit_wait.until) - int(Time.get_unix_time_from_system())
	var scanning := EditorInterface.get_resource_filesystem().is_scanning()
	if left > 0 or scanning:
		_messages.set_notice_text(_limit_row, _limit_text(), true)
		get_tree().create_timer(1.0).timeout.connect(_limit_tick.bind(serial))
		return
	_limit_continue()


func _limit_continue_now() -> void:
	_limit_row = null  # its buttons are gone already
	_limit_continue()


func _limit_cancel() -> void:
	_limit_row = null
	_limit_wait = {}
	_limit_serial += 1
	_limit_hits = 0
	_unattended = false
	_update_keep_awake()
	_messages.add_action_notice("Not waiting for the limit.", "Continue", _continue_run)
	_save_chat()


func _limit_continue() -> void:
	var row := _limit_row
	_clear_limit_wait()
	if row != null and is_instance_valid(row):
		_messages.set_notice_text(row, "The usage limit has reset: continuing the task.", true)
	if agent.running:
		return
	_unattended = true
	_send("The usage limit has reset. Continue where you left off.")
	_update_keep_awake()


## The countdown line, e.g. "Usage limit reached (5-hour window). Continuing by itself at
## 3:05 PM, in 1 h 12 min. The computer stays awake until then."
func _limit_text() -> String:
	if _limit_wait.is_empty():
		return ""
	var now := int(Time.get_unix_time_from_system())
	var until := int(_limit_wait.until)
	var kind := str(_limit_wait.kind).replace("_", " ").replace("five hour", "5-hour").replace("seven day", "weekly")
	var what := "Usage limit reached" + (" (%s limit)" % kind if kind != "" else "") + "."
	var when := "%s, in %s" % [clock_time(until, now), wait_text(until - now)] if until > now else "now"
	if bool(_limit_wait.known):
		return "%s Continuing by itself when it resets at %s. The computer stays awake until then." % [what, when]
	return "%s The reset time was not given, so Dradron tries again at %s. The computer stays awake until then." % [what, when]


## "3:05 PM", or "Mon 3:05 PM" when it is not within the next 20 hours (local time).
static func clock_time(unix: int, now: int) -> String:
	var bias := int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	var d := Time.get_datetime_dict_from_unix_time(unix + bias)
	var hour := int(d.hour) % 12
	var text := "%d:%02d %s" % [12 if hour == 0 else hour, int(d.minute), "PM" if int(d.hour) >= 12 else "AM"]
	if unix - now > 20 * 3600:
		text = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][int(d.weekday)] + " " + text
	return text


## 75 -> "2 min", 4500 -> "1 h 15 min", 200000 -> "2 d 7 h".
static func wait_text(seconds: int) -> String:
	if seconds < 60:
		return "less than a minute"
	var m := (seconds + 59) / 60
	if m < 60:
		return "%d min" % m
	var h := m / 60
	if h < 24:
		return "%d h %d min" % [h, m % 60] if m % 60 > 0 else "%d h" % h
	return "%d d %d h" % [h / 24, h % 24] if h % 24 > 0 else "%d d" % (h / 24)


## Keeps the computer from sleeping while a limit wait is pending or an unattended run is
## going: a sleeping computer would neither notice the reset nor finish the task.
func _update_keep_awake() -> void:
	_set_keep_awake(not _limit_wait.is_empty() or (_unattended and agent != null and agent.running))


func _set_keep_awake(on: bool) -> void:
	if on == _kept_awake:
		return
	if on:
		_screen_was_kept_on = DisplayServer.screen_is_kept_on()
		DisplayServer.screen_set_keep_on(true)
	else:
		DisplayServer.screen_set_keep_on(_screen_was_kept_on)
	_kept_awake = on


## A chat saved mid-task can end with tool calls that never got results; the API rejects
## that, so answer them as interrupted. Returns true if anything was added.
static func repair_history(history: Array) -> bool:
	if history.is_empty():
		return false
	var last: Dictionary = history[-1]
	if last.get("role") != "assistant":
		return false
	var results: Array = []
	for b in last.get("content", []):
		if b.get("type") == "tool_use":
			results.append({"type": "tool_result", "tool_use_id": str(b.id), "content": "Interrupted: Godot closed before this tool call finished. Check its effect before retrying.", "is_error": true})
	if results.is_empty():
		return false
	history.append({"role": "user", "content": results})
	return true


## Draws history[from, to) (to = -1: to the end) into the transcript.
func _render_history(history: Array, from: int = 0, to: int = -1) -> void:
	for idx in range(from, history.size() if to < 0 else to):
		_render_message(history, idx, _messages)


## Draws one saved message into view `v`. Each user bubble keeps its history index.
func _render_message(history: Array, idx: int, v: MessageView) -> void:
	var m: Dictionary = history[idx]
	var content: Array = m.get("content", [])
	if m.get("role") == "user":
		var labels: Array = []
		var texts := PackedStringArray()
		var textures: Array = []
		for b in content:
			match b.get("type", ""):
				"image":
					var tex := _texture_from_base64(str(b.get("data", "")))
					if tex != null:
						textures.append(tex)
				"text":
					if b.has("_context"):
						labels.append_array(b._context)
					else:
						texts.append(str(b.text))
				"tool_result":
					var id := str(b.tool_use_id)
					if _cards.has(id):
						var res := {"ok": not b.get("is_error", false), "result": b.get("content", ""), "error": b.get("content", "")}
						if b.has("images"):
							res["images"] = b.images
						_cards[id].set_result(res)
		if not texts.is_empty() or not textures.is_empty():
			v.add_user("\n\n".join(texts), labels, textures).set_meta("history_index", idx)
	else:
		var bubble: MessageView.AssistantBubble = null
		for b in content:
			match b.get("type", ""):
				"text":
					if bubble == null:
						bubble = v.add_assistant()
						bubble.set_model(pretty_model(str(m.get("model", ""))))
					bubble.append(str(b.text))
				"tool_use":
					var card := _card(str(b.id), str(b.name), "chat", v)
					card.set_arguments(b.get("input", {}))
		if bubble != null:
			bubble.finish()
	if typeof(m.get("_run")) == TYPE_DICTIONARY:
		_show_run_summary(m._run, v)


# ---------------------------------------------------------------- Claude subscription mode

## Shows a hint in the chat when Claude Code is missing or not signed in.
func _check_claude_sign_in() -> void:
	var st: Dictionary = await ClaudeCodeSession.auth_status(get_tree(), str(Settings.get_value("claude_code/path")))
	if not is_instance_valid(_messages):
		return
	if not st.installed:
		_messages.add_notice("Claude subscription mode needs Claude Code. Install it (npm install -g @anthropic-ai/claude-code), then open Settings and click \"Sign in with Claude\".", true)
	elif not st.logged_in:
		_messages.add_notice("Sign in to use your Claude plan: open Settings (gear button) and click \"Sign in with Claude\".", true)
	# Signed in: nothing to say (the chat starts empty).
