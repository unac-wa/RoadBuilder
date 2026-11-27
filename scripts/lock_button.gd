class_name LockButton
extends Button

#@ai:role=lock_icon_button|deps=none|callers=hud.gd|risk=1
#@ai:tags=lock,toggle,icon,draw,width.lock
# @AI:WHY no icon asset: the padlock is drawn with primitives so it always matches the theme
# @AI:INVARIANT pressed = closed accent shackle, released = open muted shackle

# @AI:VAR colours injected by the HUD so the icon follows the palette
var color := Color(0.56, 0.56, 0.58)
var accent := Color(0.945, 0.49, 0.125)

# @AI:VAR padlock geometry
const BODY_SIZE := Vector2(13.0, 9.0)
const SHACKLE_RADIUS := 4.5
const SHACKLE_WIDTH := 1.8
const BODY_WIDTH := 1.8



# @AI:FN engine enter tree ; toggle setup + repaint wiring
func _ready() -> void:
	custom_minimum_size = Vector2(30.0, 30.0)
	toggle_mode = true
	focus_mode = Control.FOCUS_NONE
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	theme_type_variation = &"GhostButton"
	toggled.connect(_on_toggled)
	resized.connect(queue_redraw)


# @AI:FN <=toggled ; redraw open vs closed shackle
func _on_toggled(_pressed: bool) -> void:
	queue_redraw()


# @AI:FN engine draw ; hollow body below a shackle arc
func _draw() -> void:
	var tint := accent if button_pressed else color
	var center := size * 0.5
	var body := Rect2(center + Vector2(-BODY_SIZE.x * 0.5, 0.5), BODY_SIZE)
	var shackle_center := Vector2(center.x, body.position.y)
	if button_pressed:
		draw_arc(shackle_center, SHACKLE_RADIUS, PI, TAU, 16, tint, SHACKLE_WIDTH, true)
	else:
		draw_arc(shackle_center, SHACKLE_RADIUS, PI, PI * 1.55, 12, tint, SHACKLE_WIDTH, true)
	draw_rect(body, tint, false, BODY_WIDTH)
	# @AI:WHY keyhole: a plain rectangle is hard to read as a padlock at 30px
	draw_rect(Rect2(center + Vector2(-1.0, 3.0), Vector2(2.0, 3.5)), tint, true)
