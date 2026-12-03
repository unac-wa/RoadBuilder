class_name SimView
extends Node3D

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_view|deps=sim_world.gd,lane_graph.gd,road_geometry.gd,curve_sample.gd|callers=main.gd|risk=2
#@ai:tags=sim,view,vehicle,multimesh,box,placeholder,transform,lateral,heading,lane.change,turn,junction.gap
# @AI:IMPL placeholder vehicles: one MultiMesh of unit boxes, per car scale carries the random size
# @AI:INVARIANT read only: the view never writes a store column
# @AI:INVARIANT lane centre uses the same lateral walk as the paint layer, so cars sit on the asphalt
# @AI:INVARIANT the box long axis is X, so the basis puts X on the travel tangent, never -Z
# @AI:INVARIANT the junction arc is driven by s, never by a wall clock, so speed stays continuous
# @AI:CONSTRAINT no physics body, no per car Node: one draw call for the whole fleet

# @AI:VAR instance ceiling, kept above SimWorld.max_vehicles so the loop never overflows
const MAX_INSTANCES := 512

# @AI:VAR placeholder box size range in metres: length, height, width
const WIDTH_MIN := 1.7
const WIDTH_SPAN := 0.35
const HEIGHT_MIN := 1.45
const HEIGHT_SPAN := 0.35
const LENGTH_MIN := 4.2
const LENGTH_SPAN := 1.3

# @AI:VAR curve sampling step used to recover the tangent, in metres
const HEADING_STEP := 0.5

# @AI:VAR lane change: lateral offset eased over this many seconds with a smoothstep S curve
# @AI:VAR yaw: nose lean while the lateral blend runs, as tan of the heading offset, ~8.5 deg
const LANE_CHANGE_TIME := 1.6
const LANE_CHANGE_YAW_MAX := 0.15

# @AI:VAR junction turn: a cubic Bezier over the interior, control handle as a fraction of the gap
# @AI:WHY proportional: the same 35% the junction guide wire uses, so the car turns along that wire
const HOP_HANDLE_RATIO := 0.35

# @AI:VAR a gap shorter than this is a shared face, no arc is drawn
const GAP_EPS := 0.05

var sim: SimWorld = null

# @AI:VAR one MultiMesh holds every car; instance_count is fixed, visibility is not
var _multimesh: MultiMesh = null
var _used := 0

# @AI:VAR per car visual state: lane change blend, junction hop, cached world pose
var _views: Dictionary[int, CarView] = {}


# @AI:INNER per car view state, keyed by store row id
class CarView extends RefCounted:
	var edge := -1
	var lane := -1
	var lat := 0.0
	var lat_from := 0.0
	var lat_to := 0.0
	var lat_t := 1.0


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


# @AI:FN <=main._process ; rewrite every visible instance from the store, dt drives the blends
func sync(dt: float = 0.0) -> void:
	if sim == null or sim.lanes == null or _multimesh == null:
		return
	var step := dt if dt > 0.0 else get_process_delta_time()
	var vehicles := sim.vehicles
	var rows := vehicles.lane.size()
	var used := 0
	for id in rows:
		var lane := vehicles.lane[id]
		if lane < 0:
			continue
		if used >= MAX_INSTANCES:
			break
		_multimesh.set_instance_transform(used, _transform_for(id, lane, vehicles.s[id], step))
		used += 1
	_multimesh.visible_instance_count = used
	_used = used
	_prune(vehicles)


# @AI:FN <=tests, HUD ; visible car count of the last sync
func visible_count() -> int:
	return _used


# @AI:FN <=sync ; world transform of one car: lane run, junction arc, nose on the travel tangent
# @AI:WHY s already covers the junction gap: no hop clock, so the turn never rushes the car
func _transform_for(id: int, lane: int, s: float, dt: float) -> Transform3D:
	var lanes := sim.lanes
	var edge_id: int = lanes.edge_id_of[lane]
	var curve: CurveSample = sim.curves.call(edge_id)
	var size := _size_for(id)
	if curve == null or curve.total <= 0.0:
		return Transform3D(Basis().scaled(size), Vector3(0.0, size.y * 0.5, 0.0))

	# @AI:VAR station: forward lanes run b->a, and s starts on the trimmed entry face
	var is_forward := lanes.forward[lane] == 1
	var entry := lanes.trim_entry_of(lane)
	var run: float = lanes.run_of(lane)
	var centre: float = lanes.center[lane]

	var view: CarView = _views.get(id)
	if view == null:
		view = CarView.new()
		view.lat = centre
		view.lane = lane
		view.edge = edge_id
		_views[id] = view

	var edge_changed := view.edge != edge_id
	if edge_changed:
		# @AI:WHY snap the lateral offset: the new lane may sit on the other side of the centre line
		view.lat = centre
		view.lat_from = centre
		view.lat_to = centre
		view.lat_t = 1.0
		view.lane = lane
		view.edge = edge_id
	elif view.lane != lane:
		# @AI:BLOCK tags=lane.change,blend ; same edge, so the move is pure lateral
		view.lat_from = view.lat
		view.lat_to = centre
		view.lat_t = 0.0
		view.lane = lane

	# @AI:VAR lat_rate: metres per second of lateral travel, drives the nose yaw of the blend
	var lat_prev := view.lat
	if view.lat_t < 1.0:
		view.lat_t = minf(1.0, view.lat_t + dt / LANE_CHANGE_TIME)
		view.lat = lerpf(view.lat_from, view.lat_to, smoothstep(0.0, 1.0, view.lat_t))
	else:
		view.lat = centre
	var lat_rate := (view.lat - lat_prev) / dt if dt > 0.0 else 0.0

	var gap: float = lanes.gap_of(lane)
	var pos: Vector3
	var heading: Vector3
	if gap > GAP_EPS and s > run:
		# @AI:BLOCK tags=turn,junction,bezier ; guide wire curve, driven by the real s metres
		var next: int = lanes.next_of(lane)
		var from := lanes.face_pose(lane, true, curve)
		var to := lanes.face_pose(next, false, sim.curves.call(lanes.edge_id_of[next]))
		var d0 := from.basis.x.normalized()
		var d3 := to.basis.x.normalized()
		var handle := gap * HOP_HANDLE_RATIO
		var ctrl_a := from.origin + d0 * handle
		var ctrl_b := to.origin - d3 * handle
		var u := clampf((s - run) / gap, 0.0, 1.0)
		pos = _bezier(from.origin, ctrl_a, ctrl_b, to.origin, u)
		heading = _bezier_dir(from.origin, ctrl_a, ctrl_b, to.origin, u, d0, d3)
	else:
		var station := curve.total - entry - minf(s, run) if is_forward else entry + minf(s, run)
		station = clampf(station, 0.0, curve.total)
		var head := RoadGeometry.point_at_station(curve, station)
		var road_dir := _road_direction(curve, station, head)
		heading = -road_dir if is_forward else road_dir
		var lateral := RoadGeometry.lateral(road_dir)
		pos = head + lateral * view.lat
		# @AI:BLOCK tags=lane.change,yaw ; lean the nose toward the target lane while blending
		# @AI:WHY world velocity: heading * v + lateral * lat_rate, so the yaw is independent of the
		# @AI:WHY forward flag that already flipped the travel direction
		if absf(lat_rate) > 0.0001:
			var travel := maxf(absf(sim.vehicles.speed[id]), 1.0)
			var tilt := clampf(lat_rate / travel, -LANE_CHANGE_YAW_MAX, LANE_CHANGE_YAW_MAX)
			heading = (heading + lateral * tilt).normalized()

	pos.y += size.y * 0.5
	return Transform3D(_travel_basis(heading, size), pos)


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


# @AI:FN <=_transform_for ; basis whose X is the nose axis, Y stays up, Z closes the frame
# @AI:WHY not looking_at: that aims -Z at the target, which would lay the long axis across the road
# @AI:WHY explicit columns: Basis.scaled multiplies in world space and shears a diagonal car,
# @AI:WHY which turned the length axis into the side axis on every non axis aligned road
static func _travel_basis(heading: Vector3, size: Vector3) -> Basis:
	var x := heading.normalized()
	if x.length_squared() < 0.0001:
		x = Vector3.FORWARD
	var z := x.cross(Vector3.UP)
	if z.length_squared() < 0.0001:
		x = Vector3.FORWARD
		z = x.cross(Vector3.UP)
	var basis := Basis()
	basis.x = x * size.x
	basis.y = Vector3.UP * size.y
	basis.z = z.normalized() * size.z
	return basis


# @AI:FN <=_transform_for ; cubic Bezier through the junction, the guide wire curve
static func _bezier(p0: Vector3, c1: Vector3, c2: Vector3, p3: Vector3, t: float) -> Vector3:
	var u := 1.0 - t
	return p0 * (u * u * u) + c1 * (3.0 * u * u * t) + c2 * (3.0 * u * t * t) + p3 * (t * t * t)


# @AI:FN <=_transform_for ; curve tangent is the nose, so the car actually follows the arc
static func _bezier_dir(p0: Vector3, c1: Vector3, c2: Vector3, p3: Vector3, t: float, from: Vector3, to: Vector3) -> Vector3:
	var u := 1.0 - t
	var dir := (c1 - p0) * (3.0 * u * u) + (c2 - c1) * (6.0 * u * t) + (p3 - c2) * (3.0 * t * t)
	if dir.length_squared() < 0.000001:
		return _slerp_dir(from, to, t)
	return dir.normalized()


# @AI:FN <=_transform_for ; shortest arc between two travel directions, eased by t
# @AI:WHY arc instead of a linear blend: lerping two perpendicular tangents shortens the nose
static func _slerp_dir(from: Vector3, to: Vector3, t: float) -> Vector3:
	var angle := from.angle_to(to)
	if angle < 0.0001 or angle > PI - 0.0001:
		return to
	return (from * sin((1.0 - t) * angle) + to * sin(t * angle)) / sin(angle)


# @AI:FN <=sync ; drop view rows whose car has been released
func _prune(vehicles: VehicleStore) -> void:
	var rows := vehicles.lane.size()
	var stale: Array[int] = []
	for id in _views:
		if id >= rows or vehicles.lane[id] < 0:
			stale.append(id)
	for id in stale:
		_views.erase(id)


# @AI:FN <=_transform_for ; stable per car size, x is the nose axis
func _size_for(id: int) -> Vector3:
	return Vector3(
		LENGTH_MIN + LENGTH_SPAN * SimWorld._unit(id, 37),
		HEIGHT_MIN + HEIGHT_SPAN * SimWorld._unit(id, 23),
		WIDTH_MIN + WIDTH_SPAN * SimWorld._unit(id, 11)
	)
