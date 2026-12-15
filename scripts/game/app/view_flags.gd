class_name ViewFlags
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=view_flag_record|deps=none|callers=session_snapshot.gd|risk=1
#@ai:tags=save,flags,junction
# @AI:INVARIANT the main scene owns auto_junction; this record only carries the value across a save
# @AI:WHY no crosswalk/lights gate: both are per junction switches, RoadState owns them now

# @AI:VAR display gates saved with the session: junction auto-split only
var auto_junction := true


# @AI:FN <=SessionSnapshot.capture ; the scene-owned split flag
static func capture(auto_junction_on: bool) -> ViewFlags:
	var flags := ViewFlags.new()
	flags.auto_junction = auto_junction_on
	return flags


# @AI:FN <=SessionSnapshot.to_dict ; one boolean, no nesting
func to_dict() -> Dictionary:
	return {
		"auto_junction": auto_junction,
	}


# @AI:FN <=SessionSnapshot.from_dict ; a missing key keeps the default gate
static func from_dict(data: Dictionary) -> ViewFlags:
	var flags := ViewFlags.new()
	flags.auto_junction = bool(data.get("auto_junction", true))
	return flags
