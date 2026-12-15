class_name MeshSeamRegistry
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_seam_registry|deps=|callers=junction/junction_panel.gd:arm_trim|risk=3
#@ai:tags=seam,trim,backoff,clamp,required,record,report,junction
# @AI:INVARIANT every entry point is static and owns no Node and no graph: pure float math
# @AI:INVARIANT record runs on the main thread only: _collect_node_info is stepped from _process
# @AI:WHY a registry instead of a per node field: the trim floor is a global rule and must be auditable
# @AI:SCHEMA entry = {edge:int, node:int, required:float, applied:float, available:float, reason:String}

# @AI:VAR trim redundancy, metres: keeps the cut just outside the miter ring so no sliver flickers
const TRIM_SAFETY := 0.25
# @AI:VAR trim ceiling as a share of the edge length: the two ends must never eat the whole edge
const TRIM_MAX_RATIO := 0.45
# @AI:VAR paint floor, metres: below this leftover length a marking has nowhere visible to land
const MIN_VISIBLE_PAINT := 1.0

# @AI:VAR seam audit trail; only clamped or paint starved ends are appended
static var _entries: Array[Dictionary] = []


# @AI:FN <=junction/junction_panel.gd:arm_trim ; canonical backoff of one arm end
# @AI:WHY half_width first: the face already covers its own lanes before any apex is cleared
# @AI:WHY corner_radius last: the fillet arc bulges beyond the apex by one radius
# required = half_width + max_corner_projection + corner_radius + TRIM_SAFETY
static func required_trim(half_width: float, max_corner_projection: float, corner_radius: float) -> float:
	return half_width + max_corner_projection + corner_radius + TRIM_SAFETY


# @AI:FN <=junction/junction_panel.gd:arm_trim ; required capped by TRIM_MAX_RATIO * edge_length
# @AI:BOUNDARY a limit below required wins: an overrun seam is worse than a short cut
static func clamp_trim(required: float, edge_length: float) -> float:
	var limit := edge_length * TRIM_MAX_RATIO
	if limit < required:
		return maxf(limit, 0.0)
	return required


# @AI:FN <=junction/junction_panel.gd:arm_trim ; append one audit entry when the cut fell short
# @AI:WHY both tests: a short cut leaks under the hull, a paint starved seam drops its markings
static func record(edge_id: int, node_id: int, required: float, applied: float, available: float) -> void:
	var reason := ""
	if applied < required - 1e-4:
		reason = "clamped"
	elif available < MIN_VISIBLE_PAINT:
		reason = "no_paint_room"
	if reason == "":
		return
	_entries.append({
		"edge": edge_id,
		"node": node_id,
		"required": required,
		"applied": applied,
		"available": available,
		"reason": reason,
	})


# @AI:FN <=debug log, tests ; copy of the audit trail, safe for the caller to keep
static func report() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	result.assign(_entries.duplicate(true))
	return result


# @AI:FN <=_begin_rebuild, tests ; drop the trail before a rebuild pass
static func clear() -> void:
	_entries.clear()
