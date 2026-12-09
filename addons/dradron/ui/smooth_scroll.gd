@tool
extends Node
## Smooth scrolling for the chat: the mouse wheel, touchpad and programmatic jumps ease
## towards their target instead of snapping. Dragging stays direct (callers set
## scroll_vertical themselves), and when nothing is animating the target follows the real
## position, so auto-scrolling to new messages keeps working.

var scroll: ScrollContainer
var s := 1.0
var _target := 0.0
var _animating := false

## Pixels per wheel notch (unscaled).
const WHEEL_STEP := 90.0
## How quickly the view catches up (higher = snappier).
const SPEED := 14.0


func setup(p_scroll: ScrollContainer, scale: float) -> void:
	scroll = p_scroll
	s = scale
	scroll.gui_input.connect(_on_input)
	set_process(false)


func _max_scroll() -> float:
	return maxf(0.0, scroll.get_v_scroll_bar().max_value - scroll.size.y)


func _on_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		var notches: float = event.factor if event.factor > 0.0 else 1.0
		scroll_by((-1.0 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0) * WHEEL_STEP * s * notches)
		scroll.accept_event()
	elif event is InputEventPanGesture:
		scroll_by(event.delta.y * 30.0 * s)
		scroll.accept_event()


## Eases the view by `delta` pixels (adds to a scroll that is already moving).
func scroll_by(delta: float) -> void:
	var base := _target if _animating else float(scroll.scroll_vertical)
	scroll_to(base + delta)


## Eases the view to `y` pixels from the top.
func scroll_to(y: float) -> void:
	_target = clampf(y, 0.0, _max_scroll())
	_animating = true
	set_process(true)


## Stops easing (e.g. when the user starts dragging).
func stop() -> void:
	_animating = false
	set_process(false)


func _process(delta: float) -> void:
	if not _animating:
		set_process(false)
		return
	var cur := float(scroll.scroll_vertical)
	var diff := _target - cur
	if absf(diff) <= 1.0:
		scroll.scroll_vertical = int(roundf(_target))
		stop()
		return
	var step := diff * (1.0 - exp(-delta * SPEED))
	# Always move at least a pixel so the last bit doesn't crawl.
	if absf(step) < 1.0:
		step = signf(diff)
	scroll.scroll_vertical = int(roundf(cur + step))
