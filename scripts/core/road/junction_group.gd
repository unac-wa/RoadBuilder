class_name JunctionGroup
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=junction_group_model|deps=none|callers=road_graph.gd,road_state.gd|risk=3
#@ai:tags=junction.group,member,rep,center,legacy,row,save,deep.copy
# @AI:INVARIANT members are distinct node ids; each one owns exactly one arm edge
# @AI:INVARIANT rep is always a member; RoadGraph.prune_junction repairs a stale rep
# @AI:INVARIANT center is planar(y=0): RoadGraph.refresh_junction recomputes it on member moves

# @AI:VAR survival floor: a group below it dissolves back into plain nodes
const MIN_MEMBERS := 3

# @AI:VAR arm shape: INTERSECTION splits both ways, MERGE joins arms, DIVERGE forks them
enum Kind {
	INTERSECTION,
	MERGE,
	DIVERGE,
}

var id := -1
var rep := -1
var members := PackedInt32Array()
var center := Vector3.ZERO
var kind := Kind.INTERSECTION
# @AI:VAR true when migrate_legacy_junctions split an old save node into this group
var legacy := false


# @AI:FN <=RoadGraph.junction_degree, mesh arm count ; member count of this group
func member_count() -> int:
	return members.size()


# @AI:FN <=RoadGraph.create_junction, add_junction_member ; true when nid already belongs here
func has_member(nid: int) -> bool:
	return members.has(nid)


# @AI:FN <=RoadGraph.create_junction, migrate_legacy_junctions ; false for a duplicate id
func add_member(nid: int) -> bool:
	if nid < 0 or members.has(nid):
		return false
	members.append(nid)
	return true


# @AI:FN <=RoadGraph.remove_junction_member ; false when nid is not a member
func remove_member(nid: int) -> bool:
	var index := members.find(nid)
	if index < 0:
		return false
	members.remove_at(index)
	return true


# @AI:FN <=RoadState.capture, apply_to ; packed arrays are value types, duplicate is a deep copy
func copy() -> JunctionGroup:
	var result := JunctionGroup.new()
	result.id = id
	result.rep = rep
	result.members = members.duplicate()
	result.center = center
	result.kind = kind
	result.legacy = legacy
	return result


# @AI:FN <=RoadState._junction_rows ; plain Array survives ConfigFile, packed arrays may not
# @AI:SCHEMA junction.row: [id:int, rep:int, kind:int, members:Array[int], legacy:bool]
func to_row() -> Array:
	return [id, rep, kind, Array(members), legacy]


# @AI:FN <=RoadState._junction_from ; null for a malformed row or a too small group
static func from_row(row: Variant) -> JunctionGroup:
	if not row is Array or row.size() < 5:
		return null
	var raw_members: Variant = row[3]
	if not (raw_members is Array or raw_members is PackedInt32Array):
		return null
	var result := JunctionGroup.new()
	result.id = int(row[0])
	result.rep = int(row[1])
	result.kind = clampi(int(row[2]), Kind.INTERSECTION, Kind.DIVERGE)
	result.legacy = bool(row[4])
	for value in raw_members:
		result.add_member(int(value))
	if result.members.size() < MIN_MEMBERS:
		return null
	return result
