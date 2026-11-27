class_name ViewFlags
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=view_flag_record|deps=road_mesh_builder.gd|callers=session_snapshot.gd|risk=1
#@ai:tags=save,flags,junction,crosswalk,traffic.light
# @AI:INVARIANT the main scene owns auto_junction; this record only carries the value across a save

# @AI:VAR display gates saved with the session: junction auto-split + builder paint toggles
var auto_junction := true
var crosswalks := true
var traffic_lights := true



# @AI:FN <=SessionSnapshot.capture ; live builder gates plus the scene-owned split flag
static func capture(auto_junction_on: bool, builder: RoadMeshBuilder) -> ViewFlags:
	var flags := ViewFlags.new()
	flags.auto_junction = auto_junction_on
	if builder != null:
		flags.crosswalks = builder.show_crosswalks
		flags.traffic_lights = builder.show_traffic_lights
	return flags


# @AI:FN <=SessionSnapshot.apply_to ; builder side only, the scene restores its own flag
func apply_to(builder: RoadMeshBuilder) -> void:
	if builder == null:
		return
	builder.set_show_crosswalks(crosswalks)
	builder.set_show_traffic_lights(traffic_lights)


# @AI:FN <=SessionSnapshot.to_dict ; three booleans, no nesting
func to_dict() -> Dictionary:
	return {
		"auto_junction": auto_junction,
		"crosswalks": crosswalks,
		"traffic_lights": traffic_lights,
	}


# @AI:FN <=SessionSnapshot.from_dict ; unknown keys keep the default gate
static func from_dict(data: Dictionary) -> ViewFlags:
	var flags := ViewFlags.new()
	flags.auto_junction = bool(data.get("auto_junction", true))
	flags.crosswalks = bool(data.get("crosswalks", true))
	flags.traffic_lights = bool(data.get("traffic_lights", true))
	return flags
