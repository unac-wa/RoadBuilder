class_name HudUiFactory
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_widget_factory|extends=RefCounted|deps=none|callers=hud_base.gd,hud_marking_panel.gd,hud_junction_panel.gd,hud_editor.gd,hud_lane_panel.gd,hud_prop_panel.gd,hud.gd|next=hud_base.gd|risk=1
#@ai:tags=hud,widget,factory,label,accent,tool.button,tool.strip,free.children,keys.match
# @AI:WHY static only: pure construction helpers carry no HUD state, palette + metrics arrive as parameters
# @AI:INVARIANT palette and metric constants stay in hud_base.gd; never duplicate them here
# @AI:CONSTRAINT every function here must stay stateless and must not touch a RoadHUDBase instance


# @AI:BLOCK tags=label,accent,tool.button,tool.strip,row.pool
# @AI:FN <=hud_base.gd + every panel ; labels never eat mouse so clicks pass to 3D viewport
static func label(text: String, size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


# @AI:FN <=hud_base.gd:_section_header, _card_header ; 3px accent bar marking a card or section title
static func accent_bar(height: float, color: Color) -> ColorRect:
	var bar := ColorRect.new()
	bar.color = color
	bar.custom_minimum_size = Vector2(3.0, height)
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return bar


# @AI:FN <=hud.gd:_build_toolbar ; full-width tool strip, two rows total instead of one row per group
static func tool_strip(parent: VBoxContainer, separation: int) -> HBoxContainer:
	var strip := HBoxContainer.new()
	strip.add_theme_constant_override("separation", separation)
	parent.add_child(strip)
	return strip


# @AI:FN <=hud.gd:_build_toolbar ; factory for the tool buttons; toggle+grow so they split width evenly
# @AI:WHY shortcut lives in the tooltip: the 448px toolbar cannot fit two-line labels
static func tool_button(parent: Container, text: String, group: ButtonGroup, tip: String, height: float) -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = tip
	button.toggle_mode = true
	button.button_group = group
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.custom_minimum_size = Vector2(0.0, height)
	parent.add_child(button)
	return button


# @AI:FN <=hud_junction_panel.gd, hud_lane_panel.gd ; drop every child so the pool can rebuild it
static func free_children(box: Node) -> void:
	for child in box.get_children():
		box.remove_child(child)
		child.queue_free()


# @AI:FN <=hud_junction_panel.gd:set_junction_markings, set_crosswalk_rows ; row identity is the key order
static func keys_match(keys: PackedStringArray, previous: PackedStringArray) -> bool:
	if keys.size() != previous.size():
		return false
	for i in keys.size():
		if keys[i] != previous[i]:
			return false
	return true
