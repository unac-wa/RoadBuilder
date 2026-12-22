class_name JunctionGroup
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_group_model|deps=none|callers=road_graph.gd,road_state.gd|risk=3
#@ai:tags=junction.group,member,rep,center,panel,legacy,merged,row,save,deep.copy,ramp
# @AI:INVARIANT members are distinct node ids; no road joins two members of one group
# @AI:INVARIANT panel_members subset of members: they alone build the hull, the rest render themselves
# @AI:INVARIANT rep is always a member; RoadGraph.prune_junction repairs a stale rep
# @AI:INVARIANT center is planar(y=0): RoadGraph.refresh_junction recomputes it on member moves
# @AI:INVARIANT ramp groups stay unwelded with two members and an empty panel_members

# @AI:VAR survival floor: a group below it dissolves back into plain nodes
const MIN_MEMBERS := 3
# @AI:VAR merged groups keep two members: the merge tool fuses two independent nodes
const MERGED_MIN_MEMBERS := 2
# @AI:VAR ramp groups keep two members: old split node on centreline + branch node on boundary
const RAMP_MIN_MEMBERS := 2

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

# @AI:VAR true when the merge tool touched the group: it survives with two members
var merged := false

# @AI:VAR members that form the mesh hull; empty = merge only, every member renders itself
var panel_members := PackedInt32Array()

# @AI:VAR true when this group is an edge-triggered ramp port: mesh owns the transition, no hull panel
var ramp := false

# 每个连接独立保存目标值。长度为零时根据车流方向与可用空间自动布置。
const DEFAULT_PARALLEL_PERCENT := 42.0
const MAX_RUN_M := 120.0
const MAX_GORE_M := 60.0
const MAX_PARALLEL_PERCENT := 80.0
var ramp_run_m := 0.0
var ramp_gore_m := 0.0
var ramp_parallel_percent := DEFAULT_PARALLEL_PERCENT
# 老存档按原断面和并行比例恢复，玩家首次选择接法后才采用新的布局。
enum RampMode { LEGACY, DIRECT, SPEED }
var ramp_mode := RampMode.LEGACY
var ramp_speed_lane: bool:
	get:
		return ramp_mode == RampMode.SPEED
	set(value):
		ramp_mode = RampMode.SPEED if value else RampMode.DIRECT


func set_ramp_setting(field: StringName, value: float) -> bool:
	if not ramp or not is_finite(value):
		return false
	var previous := [ramp_run_m, ramp_gore_m, ramp_parallel_percent, ramp_mode]
	match field:
		&"speed_lane":
			ramp_speed_lane = value >= 0.5
		&"mode":
			ramp_mode = clampi(int(value), RampMode.LEGACY, RampMode.SPEED) as RampMode
		&"run_m":
			ramp_run_m = clampf(value, 0.0, MAX_RUN_M)
		&"gore_m":
			ramp_gore_m = clampf(value, 0.0, MAX_GORE_M)
		&"parallel_percent":
			ramp_parallel_percent = clampf(value, 0.0, MAX_PARALLEL_PERCENT)
		&"reset":
			ramp_run_m = 0.0
			ramp_gore_m = 0.0
			ramp_parallel_percent = DEFAULT_PARALLEL_PERCENT
		_:
			return false
	return previous != [ramp_run_m, ramp_gore_m, ramp_parallel_percent, ramp_mode]


# @AI:FN <=prune_junction, mesh panel gate ; merged and ramp groups survive with two members
func survival_floor() -> int:
	if ramp:
		return RAMP_MIN_MEMBERS
	return MERGED_MIN_MEMBERS if merged else MIN_MEMBERS


# @AI:FN <=road_mesh_builder._info_group_node, RoadGraph.refresh_junction ; true when the group draws a hull
# @AI:WHY three arms minimum: a two member merge must stay a pure logical junction
func has_panel() -> bool:
	return panel_members.size() >= MIN_MEMBERS


# @AI:FN <=refresh_junction, mesh panel ; members whose positions define the hull centre
func anchor_members() -> PackedInt32Array:
	return panel_members if has_panel() else members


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
	var panel_index := panel_members.find(nid)
	if panel_index >= 0:
		panel_members.remove_at(panel_index)
	return true


# @AI:FN <=RoadState.capture, apply_to ; packed arrays are value types, duplicate is a deep copy
func copy() -> JunctionGroup:
	var result := JunctionGroup.new()
	result.id = id
	result.rep = rep
	result.members = members.duplicate()
	result.panel_members = panel_members.duplicate()
	result.center = center
	result.kind = kind
	result.legacy = legacy
	result.merged = merged
	result.ramp = ramp
	result.ramp_run_m = ramp_run_m
	result.ramp_gore_m = ramp_gore_m
	result.ramp_parallel_percent = ramp_parallel_percent
	result.ramp_mode = ramp_mode
	return result


# @AI:FN <=RoadState._junction_rows ; plain Array survives ConfigFile, packed arrays may not
# @AI:SCHEMA junction.row: [id:int, rep:int, kind:int, members:Array[int], legacy:bool, merged:bool, panel:Array[int], ramp:bool, run_m?, gore_m?, parallel_percent?, mode?]
func to_row() -> Array:
	var row := [id, rep, kind, Array(members), legacy, merged, Array(panel_members), ramp]
	if ramp:
		row.append_array([ramp_run_m, ramp_gore_m, ramp_parallel_percent, ramp_mode])
	return row


# @AI:FN <=RoadState._junction_from ; null for a malformed row or a too small group
# @AI:WHY optional merged/panel: an old five field row is a full hull group, its floor stays at MIN_MEMBERS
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
	if row.size() > 5:
		result.merged = bool(row[5])
	# @AI:WHY optional ramp at index 7: old rows default false, ramp row must read it before the floor check
	if row.size() > 7:
		result.ramp = bool(row[7])
	if result.ramp:
		var fields := [&"run_m", &"gore_m", &"parallel_percent", &"mode"]
		for i in fields.size():
			if row.size() > 8 + i and typeof(row[8 + i]) in [TYPE_INT, TYPE_FLOAT]:
				result.set_ramp_setting(fields[i], float(row[8 + i]))
	var raw_panel: Variant = row[6] if row.size() > 6 else Array(result.members)
	if raw_panel is Array or raw_panel is PackedInt32Array:
		for value in raw_panel:
			if result.members.has(int(value)):
				result.panel_members.append(int(value))
	if result.members.size() < result.survival_floor():
		return null
	# @AI:WHY rep inside the hull: the mesh panel is keyed by rep, a plain rep would lose its arms
	if result.has_panel() and not result.panel_members.has(result.rep):
		result.rep = result.panel_members[0]
	return result
