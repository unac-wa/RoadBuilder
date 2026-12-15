class_name NetworkFixture
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=test.network_fixture|deps=road_edge.gd,lane_group.gd|callers=test_sim_skeleton.gd,test_snapshot_version.gd|risk=1
#@ai:tags=test,fixture,network,cross,t.junction,roundabout,arm.angle
# @AI:INVARIANT output matches RoadState.from_dict input: nodes [[nid, Vector3]], edges [[eid, edge_dict]]
# @AI:INVARIANT edge dicts come from RoadEdge.to_dict, so key names never drift
# @AI:INVARIANT angles_of returns OUTWARD arm angles in DEGREES, ascending
# @AI:CONSTRAINT pure data only: no scene node, no RoadGraph mutation

# @AI:VAR arm reach and ring radius in metres
const ARM_LENGTH := 40.0
const RING_RADIUS := 20.0


# @AI:FN =>tests ; cross: centre node 1 + four arms at +-40 m
static func cross() -> Dictionary:
	var nodes: Array = [
		[1, Vector3.ZERO],
		[2, Vector3(ARM_LENGTH, 0.0, 0.0)],
		[3, Vector3(0.0, 0.0, ARM_LENGTH)],
		[4, Vector3(-ARM_LENGTH, 0.0, 0.0)],
		[5, Vector3(0.0, 0.0, -ARM_LENGTH)],
	]
	var edges: Array = [
		[1, _edge(1, 2)],
		[2, _edge(1, 3)],
		[3, _edge(1, 4)],
		[4, _edge(1, 5)],
	]
	return _fixture(nodes, edges)


# @AI:FN =>tests ; T junction: centre node 1 with east, west and north arms
static func t_junction() -> Dictionary:
	var nodes: Array = [
		[1, Vector3.ZERO],
		[2, Vector3(ARM_LENGTH, 0.0, 0.0)],
		[3, Vector3(-ARM_LENGTH, 0.0, 0.0)],
		[4, Vector3(0.0, 0.0, ARM_LENGTH)],
	]
	var edges: Array = [
		[1, _edge(1, 2)],
		[2, _edge(1, 3)],
		[3, _edge(1, 4)],
	]
	return _fixture(nodes, edges)


# @AI:FN =>tests ; roundabout: four ring nodes in a closed loop plus one exit edge
static func roundabout() -> Dictionary:
	var nodes: Array = [
		[1, Vector3(RING_RADIUS, 0.0, 0.0)],
		[2, Vector3(0.0, 0.0, RING_RADIUS)],
		[3, Vector3(-RING_RADIUS, 0.0, 0.0)],
		[4, Vector3(0.0, 0.0, -RING_RADIUS)],
		[5, Vector3(RING_RADIUS * 3.0, 0.0, 0.0)],
	]
	var edges: Array = [
		[1, _edge(1, 2)],
		[2, _edge(2, 3)],
		[3, _edge(3, 4)],
		[4, _edge(4, 1)],
		[5, _edge(1, 5)],
	]
	return _fixture(nodes, edges)


# @AI:FN =>SignalPlan.make_default, SignalConflict ; outward arm angles, degrees, ascending
# @AI:INVARIANT arm index used by SignalPlan is the index into this sorted array
static func angles_of(fixture: Dictionary, center_nid: int) -> PackedFloat32Array:
	var angles := PackedFloat32Array()
	var center := _node_pos(fixture, center_nid)
	var raw_edges: Variant = fixture.get("edges", [])
	for row in raw_edges:
		if not row is Array or row.size() != 2 or not row[1] is Dictionary:
			continue
		var edge: Dictionary = row[1]
		var other := _arm_end(edge, center_nid)
		if other < 0:
			continue
		var dir := _node_pos(fixture, other) - center
		angles.append(rad_to_deg(atan2(dir.z, dir.x)))
	angles.sort()
	return angles


# @AI:FN <=cross, t_junction, roundabout ; fresh dictionary per call, no shared arrays
static func _fixture(nodes: Array, edges: Array) -> Dictionary:
	return {
		"nodes": nodes,
		"edges": edges,
		"custom": [],
		"transitions": [],
		"transition_colors": [],
		"transition_patterns": [],
		"counters": PackedInt32Array([1, 1, 1]),
		"last_curve": -1,
	}


# @AI:FN <=cross, t_junction, roundabout ; key names come from RoadEdge.to_dict
static func _edge(a: int, b: int) -> Dictionary:
	var edge := RoadEdge.new(a, b)
	edge.lane_group = LaneGroup.make_default()
	return edge.to_dict()


# @AI:FN <=angles_of ; the far end of an edge incident to nid, -1 when untouched
static func _arm_end(edge: Dictionary, nid: int) -> int:
	var a := int(edge.get("a", 0))
	var b := int(edge.get("b", 0))
	if a == nid:
		return b
	if b == nid:
		return a
	return -1


# @AI:FN <=angles_of ; node position, ZERO when the id is missing
static func _node_pos(fixture: Dictionary, nid: int) -> Vector3:
	var raw_nodes: Variant = fixture.get("nodes", [])
	for row in raw_nodes:
		if not row is Array or row.size() != 2:
			continue
		if int(row[0]) != nid:
			continue
		var raw: Variant = row[1]
		if raw is Vector3:
			return raw
	return Vector3.ZERO
