class_name JunctionDesign
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_design_model|deps=road_edge.gd|callers=road_graph.gd,paint/mesh_node_paint.gd,mesh_snapshot.gd|risk=3
#@ai:tags=junction.design,guide.line,channelization,wait.area,clamp,copy
# @AI:INVARIANT every stored value is clamped on write: the mesh never re-validates a range
# @AI:INVARIANT no pedestrian refuge island: this model owns guide lines, channelization and wait areas only

# @AI:VAR wait area kind: NONE draws nothing, STRAIGHT spans every approach lane, LEFT the left 1~2 lanes
enum WaitKind {
	NONE,
	STRAIGHT,
	LEFT,
}

# @AI:VAR legal ranges: the HUD fields and the mesh both read these bounds
const CHANNEL_LANE_MIN := 3.0
const CHANNEL_LANE_MAX := 6.0
const TAPER_MIN := 5.0
const TAPER_MAX := 40.0
const ISLAND_WIDTH_MIN := 0.5
const ISLAND_WIDTH_MAX := 2.0
const WAIT_LENGTH_MIN := 3.0
const WAIT_LENGTH_MAX := 15.0
const WAIT_OFFSET_MIN := 0.0
const WAIT_OFFSET_MAX := 6.0

# @AI:VAR per arm right-turn channelization, keyed by edge id
# @AI:SCHEMA channelization: eid:int -> Vector4(enabled, lane_width, taper_length, island_width)
var channelization: Dictionary[int, Vector4] = {}

# @AI:VAR per arm wait area, keyed by edge id
# @AI:SCHEMA wait_areas: eid:int -> Vector3(kind, length, offset)
var wait_areas: Dictionary[int, Vector3] = {}

# @AI:VAR 节点内进口车道 -> 出口车道的对接表, 供车流模拟读取, 车道导向不再绘制路面标线
# @AI:SCHEMA 每行 (in_edge, in_lane, out_edge, out_lane) ; 单个进口车道可连多条出口车道, 允许重复 in 端点
var guide_overrides: Array[Vector4i] = []


# @AI:FN <=RoadGraph.set_junction_design ; deep copy keeps the stored row isolated from the caller
func copy() -> JunctionDesign:
	var result := JunctionDesign.new()
	result.channelization = channelization.duplicate()
	result.wait_areas = wait_areas.duplicate()
	result.guide_overrides = guide_overrides.duplicate()
	return result


# @AI:FN <=set_channelization, HUD field clamp ; 0 disables, otherwise 3~6 m
# @AI:WHY zero survives: a disabled arm must not silently become a 3 m lane
static func clamp_lane_width(value: float) -> float:
	if not is_finite(value) or value <= 0.0:
		return 0.0
	return clampf(value, CHANNEL_LANE_MIN, CHANNEL_LANE_MAX)


# @AI:FN <=set_channelization ; straight taper length 5~40 m
static func clamp_taper(value: float) -> float:
	if not is_finite(value):
		return TAPER_MIN
	return clampf(value, TAPER_MIN, TAPER_MAX)


# @AI:FN <=set_channelization ; 0 disables, otherwise 0.5~2 m
static func clamp_island_width(value: float) -> float:
	if not is_finite(value) or value <= 0.0:
		return 0.0
	return clampf(value, ISLAND_WIDTH_MIN, ISLAND_WIDTH_MAX)


# @AI:FN <=set_wait_area ; wait depth 3~15 m
static func clamp_wait_length(value: float) -> float:
	if not is_finite(value):
		return WAIT_LENGTH_MIN
	return clampf(value, WAIT_LENGTH_MIN, WAIT_LENGTH_MAX)


# @AI:FN <=set_wait_area ; retreat from the stop line 0~6 m
static func clamp_wait_offset(value: float) -> float:
	if not is_finite(value):
		return WAIT_OFFSET_MIN
	return clampf(value, WAIT_OFFSET_MIN, WAIT_OFFSET_MAX)


# @AI:FN <=set_wait_area, from_row ; legal WaitKind only
static func clamp_wait_kind(value: int) -> int:
	return clampi(value, WaitKind.NONE, WaitKind.LEFT)


# @AI:FN <=HUD junction panel ; clamped right-turn channelization of one arm
func set_channelization(edge_id: int, enabled: bool, lane_width: float, taper_length: float, island_width: float) -> void:
	channelization[edge_id] = Vector4(
		1.0 if enabled else 0.0,
		clamp_lane_width(lane_width),
		clamp_taper(taper_length),
		clamp_island_width(island_width))


# @AI:FN <=HUD junction panel ; clamped wait area of one arm
func set_wait_area(edge_id: int, kind: int, length: float, offset: float) -> void:
	wait_areas[edge_id] = Vector3(
		float(clamp_wait_kind(kind)),
		clamp_wait_length(length),
		clamp_wait_offset(offset))


# @AI:FN <=RoadGraph.toggle_junction_guide_override, selection_presenter.gd:_has_guide_link ; true when this exact pair is stored
func has_guide_override(in_edge: int, in_lane: int, out_edge: int, out_lane: int) -> bool:
	var row := Vector4i(in_edge, in_lane, out_edge, out_lane)
	for existing in guide_overrides:
		if existing == row:
			return true
	return false


# @AI:FN <=RoadGraph.toggle_junction_guide_override, road_state.gd:_read_design ; one more target of the same entry lane
# @AI:WHY 多连接: 同一进口车道可以写多行, 由调用方先查 has 再决定追加
func add_guide_override(in_edge: int, in_lane: int, out_edge: int, out_lane: int) -> void:
	guide_overrides.append(Vector4i(in_edge, in_lane, out_edge, out_lane))


# @AI:FN <=RoadGraph.toggle_junction_guide_override ; drops every exact row, true when at least one was removed
# @AI:INVARIANT 方向敏感: in->out 与 out->in 是两条不同对接, 调用方已归一
func remove_guide_override(in_edge: int, in_lane: int, out_edge: int, out_lane: int) -> bool:
	var row := Vector4i(in_edge, in_lane, out_edge, out_lane)
	var kept: Array[Vector4i] = []
	for existing in guide_overrides:
		if existing != row:
			kept.append(existing)
	if kept.size() == guide_overrides.size():
		return false
	guide_overrides = kept
	return true


# @AI:FN <=mesh guide matching ; -1 filled row when no manual override owns this entry lane
func find_guide_override(in_edge: int, in_lane: int) -> Vector4i:
	for row in guide_overrides:
		if row.x == in_edge and row.y == in_lane:
			return row
	return Vector4i(-1, -1, -1, -1)
