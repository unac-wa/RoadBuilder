class_name RoadPickSnapshot
extends PickSnapshot

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_pick_snapshot|deps=pick_snapshot.gd,road_edge.gd,road_pick_target.gd|callers=road_pick_target.gd,eyedropper_tool.gd,main.gd|risk=3
#@ai:tags=pick,road,snapshot,deep.copy,lane.group,marking,node
# @AI:INVARIANT edge is a RoadEdge.copy(): lanes, speed limits and marking maps are isolated
# @AI:INVARIANT node positions are world space with y forced 0, matching the graph
# @AI:INVARIANT template() returns a NEW copy per call: no road ever shares lanes

# @AI:VAR stable type id, RoadPickTarget mirrors it so the two files stay acyclic
const TYPE_ID := "road"

# @AI:VAR full road parameter set, deep-copied at capture time
var edge: RoadEdge = null

# @AI:VAR source endpoint coordinates, y = 0
var node_a := Vector3.ZERO
var node_b := Vector3.ZERO


# @AI:FN <=road_pick_target.gd:capture ; takes copies, never keeps the source refs
static func from_edge(edge_id: int, source: RoadEdge, pos_a: Vector3, pos_b: Vector3) -> RoadPickSnapshot:
	var result := RoadPickSnapshot.new()
	result.type_id = TYPE_ID
	result.source_id = edge_id
	result.label = ("人行道 #%d" if source.is_sidewalk() else "道路 #%d") % edge_id
	result.edge = source.copy()
	result.node_a = Vector3(pos_a.x, 0.0, pos_a.z)
	result.node_b = Vector3(pos_b.x, 0.0, pos_b.z)
	return result


# @AI:FN =>main_base.gd:_add_edge ; fresh deep copy so every new road stays isolated
func template() -> RoadEdge:
	return edge.copy() if edge != null else null


# @AI:FN <=eyedropper_tool.snapshot_label ; core counts of the absorbed road
func status_text() -> String:
	if edge == null:
		return "未吸取"
	if edge.is_sidewalk():
		return "已吸取人行道 #%d · 宽 %.1f m · 长 %.1f m" % [source_id, edge.width, node_a.distance_to(node_b)]
	return "已吸取道路 #%d · 宽 %.1f m · %d 车道 · 长 %.1f m" % [
		source_id, edge.width, edge.lane_group.lane_count(), node_a.distance_to(node_b)]


# @AI:FN <=logs, future storage ; edge record flattened by RoadEdge.to_dict
func to_dict() -> Dictionary:
	var result := super.to_dict()
	result["a"] = node_a
	result["b"] = node_b
	result["edge"] = edge.to_dict() if edge != null else {}
	return result
