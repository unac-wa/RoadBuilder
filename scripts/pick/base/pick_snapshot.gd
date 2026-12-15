class_name PickSnapshot
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=pick_snapshot|deps=pick_target.gd|callers=road_pick_snapshot.gd,eyedropper_tool.gd|risk=2
#@ai:tags=pick,snapshot,deep.copy
# @AI:INVARIANT payload is deep-copied at capture time: it never shares refs with the source
# @AI:INVARIANT a snapshot stays valid after its source object is deleted

# @AI:VAR stable target id that produced this snapshot, see PickTarget.type_id
var type_id := "unknown"

# @AI:VAR label shown in the status pill, Chinese by design
var label := ""

# @AI:VAR source object id, -1 = nothing captured
var source_id := -1


# @AI:FN <=eyedropper_tool.gd ; true when a real source produced this snapshot
func is_valid() -> bool:
	return source_id >= 0


# @AI:FN <=eyedropper_tool.snapshot_label ; one-line user facing summary
func status_text() -> String:
	return label


# @AI:FN =>road_pick_snapshot.gd:to_dict ; flat record for logs or future storage
func to_dict() -> Dictionary:
	return {
		"type": type_id,
		"label": label,
		"source": source_id,
	}
