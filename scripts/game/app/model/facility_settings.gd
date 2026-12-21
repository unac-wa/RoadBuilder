class_name FacilitySettings
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=facility_settings_model|deps=none|callers=hud/bus/prop_bus.gd,hud/inspector/props_panel.gd|risk=1
#@ai:tags=facility,settings,roadside,lamp,tree,guardrail,bus.stop,sign
# @AI:INVARIANT kind ids stay stable: LAMP, TREE, GUARDRAIL, BUS_STOP, SIGN; no signal light entry
# @AI:INVARIANT one draft record per roadside facility type, the panel owns the live copy
# @AI:WHY standalone record: future road-side builders receive one typed payload instead of six loose floats

# @AI:VAR facility kinds: index == HUD tile order, signal light is intentionally absent
enum Kind {
	LAMP,
	TREE,
	GUARDRAIL,
	BUS_STOP,
	SIGN,
}

# @AI:VAR placement side and spacing alignment
enum Side {
	LEFT,
	BOTH,
	RIGHT,
}

enum Align {
	ALIGNED,
	STAGGERED,
}

# @AI:VAR draft fields: defaults mirror the sample panel
var kind: int = Kind.LAMP
var side: int = Side.BOTH
var pole_height_m := 9.0
var spacing_m := 10.0
var align: int = Align.ALIGNED
var avoid_junction := true


# @AI:FN <=props_panel.gd:_publish_facility ; independent copy, buses never share the draft
func copy() -> FacilitySettings:
	var result := FacilitySettings.new()
	result.kind = kind
	result.side = side
	result.pole_height_m = pole_height_m
	result.spacing_m = spacing_m
	result.align = align
	result.avoid_junction = avoid_junction
	return result
