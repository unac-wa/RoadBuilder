class_name JunctionSwitchStore
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_switch_store|deps=none|callers=road_graph.gd|risk=1
#@ai:tags=junction.switch,crosswalk,traffic.light,instance,flag
# @AI:SCHEMA crosswalks: key:int -> bool; key = -(jid+1) for a grouped junction, node id for a plain node
# @AI:SCHEMA lights: key:int -> bool
# @AI:INVARIANT a missing key means "auto": degree > 2 -> on, otherwise off
# @AI:INVARIANT the store never emits: road_graph owns changed and the dirty set

# @AI:VAR per instance crosswalk switch: sparse, a row exists only while the user differs from auto
var crosswalks: Dictionary[int, bool] = {}
# @AI:VAR per instance traffic light switch: same sparse rule as crosswalks
var lights: Dictionary[int, bool] = {}


# @AI:FN <=road_graph.gd:get_junction_crosswalk ; auto_value when the key holds no row
func crosswalk_of(key: int, auto_value: bool) -> bool:
	return bool(crosswalks.get(key, auto_value))


# @AI:FN <=road_graph.gd:get_junction_lights ; auto_value when the key holds no row
func light_of(key: int, auto_value: bool) -> bool:
	return bool(lights.get(key, auto_value))


# @AI:FN <=road_graph.gd:set_junction_crosswalk ; false when the stored value did not change
func set_crosswalk(key: int, on: bool, auto_value: bool) -> bool:
	return _write(crosswalks, key, on, auto_value)


# @AI:FN <=road_graph.gd:set_junction_lights ; false when the stored value did not change
func set_light(key: int, on: bool, auto_value: bool) -> bool:
	return _write(lights, key, on, auto_value)


# @AI:FN <=road_graph.gd:clear ; drops every row, the ids are owned elsewhere
func clear_all() -> void:
	crosswalks.clear()
	lights.clear()


# @AI:FN <=set_crosswalk, set_light ; equal to auto erases the row, so an auto instance stays unstored
func _write(target: Dictionary[int, bool], key: int, on: bool, auto_value: bool) -> bool:
	if bool(target.get(key, auto_value)) == on:
		return false
	if on == auto_value:
		target.erase(key)
	else:
		target[key] = on
	return true
