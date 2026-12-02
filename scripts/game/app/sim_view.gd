class_name SimView
extends Node3D

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_view|deps=sim_world.gd,lane_graph.gd,road_geometry.gd,curve_sample.gd|callers=main.gd|risk=2
#@ai:tags=sim,view,vehicle,multimesh,box,placeholder,transform,lateral
# @AI:IMPL placeholder vehicles: one MultiMesh of unit boxes, per car scale carries the random size
# @AI:INVARIANT read only: the view never writes a store column
# @AI:INVARIANT lane centre uses the same lateral walk as the paint layer, so cars sit on the asphalt
# @AI:CONSTRAINT no physics body, no per car Node: one draw call for the whole fleet

# @AI:VAR instance ceiling, kept above SimWorld.max_vehicles so the loop never overflows
const MAX_INSTANCES := 512

# @AI:VAR placeholder box size range in metres: width, height, length
const WIDTH_MIN := 1.7
const WIDTH_SPAN := 0.35
const HEIGHT_MIN := 1.45
const HEIGHT_SPAN := 0.35
const LENGTH_MIN := 4.2
const LENGTH_SPAN := 1.3

# @AI:VAR curve sampling step used to recover the heading, in metres
const HEADING_STEP := 0.5

var sim: SimWorld = null

# @AI:VAR one MultiMesh holds every car; instance_count is fixed, visibility is not
var _multimesh: MultiMesh = null
var _used := 0


# @AI:FN <=main._ready ; build the MultiMesh, sync fills it per frame
func setup(p_sim: SimWorld) -> void:
	sim = p_sim
	_multimesh = MultiMesh.new()
	_multimesh.transform_format = MultiMesh.TRANSFORM_3D
	_multimesh.instance_count = MAX_INSTANCES
	_multimesh.visible_instance_count = 0
	_multimesh.mesh = _make_box()
	# @AI:WHY MultiMeshInstance3D: a plain MeshInstance3D has no multimesh slot
	var node := MultiMeshInstance3D.new()
	node.name = "Vehicles"
	node.multimesh = _multimesh
	add_child(node)


# @AI:FN <=setup ; unit cube plus a flat grey material, scale comes from the instance basis
func _make_box() -> BoxMesh:
	var box := BoxMesh.new()
	box.size = Vector3.ONE
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.78, 0.79, 0.82)
	box.material = material
	return box


# @AI:FN <=main._process ; rewrite every visible instance from the store, id order is ignored
func sync() -> void:
	if sim == null or sim.lanes == null or _multimesh == null:
		return
	var lanes := sim.lanes
	var vehicles := sim.vehicles
	var rows := vehicles.lane.size()
	var used := 0
	for id in rows:
		var lane := vehicles.lane[id]
		if lane < 0:
			continue
		if used >= MAX_INSTANCES:
			break
		_multimesh.set_instance_transform(used, _transform_for(id, lane, vehicles.s[id]))
		used += 1
	_multimesh.visible_instance_count = used
	_used = used


# @AI:FN <=tests, HUD ; visible car count of the last sync
func visible_count() -> int:
	return _used


# @AI:FN <=sync ; world transform of one car: centre on its lane, nose along the travel direction
func _transform_for(id: int, lane: int, s: float) -> Transform3D:
	var lanes := sim.lanes
	var curve: CurveSample = sim.curves.call(lanes.edge_id_of[lane])
	var size := _size_for(id)
	if curve == null or curve.total <= 0.0:
		return Transform3D(Basis().scaled(size), Vector3(0.0, size.y * 0.5, 0.0))

	# @AI:VAR station: forward lanes run with the curve, backward lanes run against it
	var station := s
	if lanes.forward[lane] == 0:
		station = curve.total - s
	station = clampf(station, 0.0, curve.total)

	var head := RoadGeometry.point_at_station(curve, station)
	var road_dir := _road_direction(curve, station, head)
	var lat := RoadGeometry.lateral(road_dir)
	# @AI:WHY minus lateral: the paint cursor grows toward the left of travel, traffic keeps right
	var origin := head - lat * lanes.center[lane]
	origin.y += size.y * 0.5
	var heading := road_dir if lanes.forward[lane] == 1 else -road_dir
	return Transform3D(Basis.looking_at(heading, Vector3.UP).scaled(size), origin)


# @AI:FN <=_transform_for ; a to b direction at station, sampled forward and falling back to backward
func _road_direction(curve: CurveSample, station: float, head: Vector3) -> Vector3:
	var ahead := RoadGeometry.point_at_station(curve, minf(station + HEADING_STEP, curve.total))
	var dir := ahead - head
	if dir.length_squared() < 0.0001:
		var back := RoadGeometry.point_at_station(curve, maxf(station - HEADING_STEP, 0.0))
		dir = head - back
	if dir.length_squared() < 0.0001:
		return Vector3.FORWARD
	return dir.normalized()


# @AI:FN <=_transform_for ; stable per car size, x is the nose axis because looking_at keeps -Z forward
func _size_for(id: int) -> Vector3:
	return Vector3(
		LENGTH_MIN + LENGTH_SPAN * SimWorld._unit(id, 37),
		HEIGHT_MIN + HEIGHT_SPAN * SimWorld._unit(id, 23),
		WIDTH_MIN + WIDTH_SPAN * SimWorld._unit(id, 11)
	)
