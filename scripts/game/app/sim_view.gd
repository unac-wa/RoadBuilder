class_name SimView
extends Node3D

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim_view|deps=sim_world.gd,lane_graph.gd,road_geometry.gd,curve_sample.gd|callers=main.gd|risk=2
#@ai:tags=sim,view,vehicle,multimesh,box,placeholder,transform,lateral,heading,lane.change,turn,junction.gap,lod,cache
# @AI:IMPL placeholder vehicles: one MultiMesh of unit boxes, per car scale carries the random size
# @AI:INVARIANT read only: the view never writes a store column
# @AI:INVARIANT lane centre uses the same lateral walk as the paint layer, so cars sit on the asphalt
# @AI:INVARIANT the box long axis is X, so the basis puts X on the travel tangent, never -Z
# @AI:INVARIANT the junction arc is driven by s, never by a wall clock, so speed stays continuous
# @AI:INVARIANT smoothness lives here: LOD only skips view updates, it never feeds back into the sim
# @AI:CONSTRAINT no physics body, no per car Node: one draw call for the whole fleet

# @AI:VAR instance ceiling, kept above SimWorld.max_vehicles so the loop never overflows
const MAX_INSTANCES := 1024

# @AI:VAR placeholder box size range in metres: length, height, width
const WIDTH_MIN := 1.7
const WIDTH_SPAN := 0.35
const HEIGHT_MIN := 1.45
const HEIGHT_SPAN := 0.35
const LENGTH_MIN := 4.2
const LENGTH_SPAN := 1.3

# @AI:VAR curve sampling step used to recover the tangent, in metres
const HEADING_STEP := 0.5

# @AI:VAR minimum station span, guards the division when two samples coincide
const MIN_SPAN := 0.0001

# @AI:VAR lane change: lateral offset eased over this many seconds with a smoothstep S curve
# @AI:VAR yaw: nose lean while the lateral blend runs, as tan of the heading offset, ~8.5 deg
const LANE_CHANGE_TIME := 1.6
const LANE_CHANGE_YAW_MAX := 0.15

# @AI:VAR junction turn: a cubic Bezier over the interior, control handle as a fraction of the gap
# @AI:WHY proportional: the same 35% the junction wire uses, so the car turns along that wire
const JunctionPath = preload("res://scripts/core/road/junction_lane_path.gd")
const HOP_HANDLE_RATIO := JunctionPath.HANDLE_RATIO

# @AI:VAR entry blend: a lane change across the junction face is eased when the offset is this small
# @AI:WHY a ceiling: a lane on the other side of the median must still snap, blending it would slide the car
# @AI:WHY a wider ceiling on a transition: the road keeps its heading there, so a two lane entry still reads
const ENTRY_BLEND_MAX := 3.8
const TRANSITION_BLEND_MAX := 7.5
const TRANSITION_ARMS := 3

# @AI:VAR a gap shorter than this is a shared face, no arc is drawn
const GAP_EPS := 0.05

# @AI:VAR distance LOD: band radius in metres and how many frames a band may sleep
# @AI:WHY bands: a car 300 m away moves a fraction of a pixel per frame, a full resample is invisible work
# @AI:WHY the sim is untouched: only the drawn pose is refreshed at a lower rate, s keeps its own step
const LOD_NEAR := 90.0
const LOD_MID := 260.0
const LOD_MID_STRIDE := 2
const LOD_FAR_STRIDE := 3

var sim: SimWorld = null

# @AI:VAR one MultiMesh holds every car; instance_count is fixed, visibility is not
var _multimesh: MultiMesh = null
var _used := 0

# @AI:VAR per car id -> cached visual state, index aligned with the store rows
var _views: Array[CarView] = []

# @AI:VAR lane id -> geometry that does not depend on s, resolved once per lane
var _geoms: Dictionary[int, LaneGeom] = {}

# @AI:VAR edge id -> sampled curve, so the Callable runs once per edge instead of once per car per frame
var _curves: Dictionary[int, CurveSample] = {}

# @AI:VAR lane table the caches were built for, a rebuilt table drops every cached geometry
var _lane_table_id := 0

# @AI:VAR lane table version the caches were built for: an incremental patch keeps the object
var _lane_version := -1

# @AI:VAR frame counter, drives the LOD rotation
var _frame := 0

# @AI:VAR live car count, row count and last written instance count of the previous sync
var _last_live := -1
var _last_rows := -1
var _last_used := -2


# @AI:INNER per car view state, keyed by store row id
class CarView extends RefCounted:
	var geom: LaneGeom = null
	var lane := -1
	var size := Vector3.ONE
	var lat := 0.0
	var lat_from := 0.0
	var lat_to := 0.0
	var lat_t := 1.0
	# @AI:VAR segment hint for the arclength lookup, a lane change resets it
	var seg := -1
	# @AI:VAR instance slot of the last write, a mismatch means every later car shifted
	var slot := -1
	var last_s := -1.0e9
	var origin := Vector3.ZERO
	var primed := false
	# @AI:VAR seconds owed to this car, keeps a skipped frame from slowing the lateral blend
	var accum := 0.0


# @AI:INNER lane geometry: everything that changes only when the lane changes
class LaneGeom extends RefCounted:
	var edge := -1
	var curve: CurveSample = null
	var entry := 0.0
	var run := 0.0
	var centre := 0.0
	var gap := 0.0
	var is_forward := false
	var hop := false
	var wait_path: JunctionPath.Wait
	var hop_p0 := Vector3.ZERO
	var hop_p3 := Vector3.ZERO
	var hop_c1 := Vector3.ZERO
	var hop_c2 := Vector3.ZERO
	var hop_d0 := Vector3.ZERO
	var hop_d3 := Vector3.ZERO
	# @AI:VAR lateral cursors of the two hop ends, the entry one re-anchors a blended entry
	var hop_from := 0.0
	var hop_to := 0.0


# @AI:FN scene node of main.tscn ; self-wires to %SimWorld, scene order keeps it after SimWorld._ready
func _ready() -> void:
	if get_owner() == null:
		return
	var world := get_node_or_null("%SimWorld") as SimWorld
	if world == null:
		return
	setup(world)


# @AI:FN <=_ready ; build the MultiMesh, sync fills it per frame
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
	_lane_table_id = 0
	_lane_version = -1
	_geoms.clear()
	_curves.clear()


# @AI:FN <=setup ; unit cube plus a flat grey material, scale comes from the instance basis
func _make_box() -> BoxMesh:
	var box := BoxMesh.new()
	box.size = Vector3.ONE
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.78, 0.79, 0.82)
	box.material = material
	return box


# @AI:BLOCK tags=sync,lod,slot ; one pass per frame, writes only the instances that actually changed
# @AI:FN <=main._process ; rewrite the visible instances from the store, dt drives the blends
# @AI:WHY shift gate: a released car moves every later car one slot up, so a structure change forces a full pass
# @AI:WHY unchanged gate: a stalled car keeps an identical pose, its instance write is pure waste
func sync(dt: float = 0.0) -> void:
	if sim == null or sim.lanes == null or _multimesh == null:
		return
	var step := dt if dt > 0.0 else get_process_delta_time()
	_sync_table()
	_frame += 1
	var vehicles := sim.vehicles
	var rows := vehicles.lane.size()
	if _views.size() != rows:
		_views.resize(rows)
	var live := vehicles.count()
	if live != _last_live or rows != _last_rows:
		_prune(vehicles, rows)
		_last_live = live
		_last_rows = rows
	var cam := _camera_position()
	var lod := cam.is_finite()
	var lanes := sim.lanes
	var total := lanes.total_lanes
	var lengths := lanes.length
	var used := 0
	var shifted := live != _last_used
	for id in rows:
		var lane := vehicles.lane[id]
		# @AI:WHY cleared row: a car on a deleted edge is released at the next step, skip it until then
		if lane < 0 or lane >= total or lengths[lane] <= 0.0:
			continue
		if used >= MAX_INSTANCES:
			break
		var view: CarView = _views[id]
		if view == null:
			view = _new_view(id, lane)
			_views[id] = view
		var s := vehicles.s[id]
		view.accum += step
		if view.slot != used:
			view.slot = used
			shifted = true
		if not shifted:
			# @AI:WHY exact compare: a parked car has a bit identical s, so the pose cannot have moved
			if view.primed and view.last_s == s and view.lat_t >= 1.0:
				view.accum = 0.0
				used += 1
				continue
			if lod and view.primed:
				var stride := _stride_for(view.origin, cam)
				if stride > 1 and (_frame + id) % stride != 0:
					used += 1
					continue
		_multimesh.set_instance_transform(used, _pose(view, id, lane, s, view.accum))
		view.accum = 0.0
		view.last_s = s
		view.primed = true
		used += 1
	_multimesh.visible_instance_count = used
	_used = used
	_last_used = live


# @AI:FN <=tests, HUD ; visible car count of the last sync
func visible_count() -> int:
	return _used


# @AI:FN <=sync ; cached row for a car that just appeared on this lane
func _new_view(id: int, lane: int) -> CarView:
	var view := CarView.new()
	view.size = _size_for(id)
	view.geom = _geom_for(lane)
	view.lane = lane
	view.lat = view.geom.centre
	view.lat_from = view.lat
	view.lat_to = view.lat
	return view


# @AI:FN <=sync, caches ; drop the per lane cache when the lane table object or its version moved
# @AI:WHY partial drop: an incremental rebuild patches a few edges, a full clear would resnap the fleet
func _sync_table() -> void:
	var table_id := int(sim.lanes.get_instance_id())
	var version: int = sim.lanes.version
	if table_id == _lane_table_id and version == _lane_version:
		return
	var full := table_id != _lane_table_id or sim.lanes.dirty_edges.is_empty()
	_lane_table_id = table_id
	_lane_version = version
	if full:
		_geoms.clear()
		_curves.clear()
		for id in _views.size():
			_views[id] = null
		return
	var lanes := sim.lanes
	var dirty := {}
	for edge_id in lanes.dirty_edges:
		dirty[edge_id] = true
		_curves.erase(edge_id)
	for lane: int in _geoms.keys():
		# @AI:WHY invalid first: a deleted edge clears its rows, so its lane keeps no usable geometry
		if not lanes.is_valid(lane):
			_geoms.erase(lane)
			continue
		if dirty.has(lanes.edge_id_of[lane]):
			_geoms.erase(lane)
			continue
		var next: int = lanes.next_of(lane)
		if next >= 0 and dirty.has(lanes.edge_id_of[next]):
			_geoms.erase(lane)
	for id in _views.size():
		var view: CarView = _views[id]
		if view == null or view.lane < 0:
			continue
		if _geoms.get(view.lane, null) != view.geom:
			_views[id] = null


# @AI:FN <=sync ; drop view rows whose car has been released, only when the population moved
# @AI:WHY gated: a full scan every frame costs O(n) for a set that changes a few times per second
func _prune(vehicles: VehicleStore, rows: int) -> void:
	for id in _views.size():
		if id >= rows or vehicles.lane[id] < 0:
			_views[id] = null


# @AI:BLOCK tags=cache,lane.geometry ; per lane constants: curve, trims, centre, junction handle
# @AI:FN <=sync, _transform_for ; geometry of one lane, built on first use and kept until a rebuild
# @AI:WHY no per car Callable: resolving the edge curve for every car every frame was the hottest view cost
func _geom_for(lane: int) -> LaneGeom:
	var geom: LaneGeom = _geoms.get(lane, null)
	if geom != null:
		return geom
	var lanes := sim.lanes
	geom = LaneGeom.new()
	geom.edge = lanes.edge_id_of[lane]
	geom.curve = _curve_for_edge(geom.edge)
	geom.entry = lanes.trim_entry_of(lane)
	geom.run = lanes.run_of(lane)
	geom.centre = lanes.center[lane]
	geom.gap = lanes.gap_of(lane)
	geom.is_forward = lanes.forward[lane] == 1
	var next: int = lanes.next_of(lane)
	# @AI:WHY precomputed handles: the guide wire of a turn is fixed geometry, rebuilt per car it was 6 samples
	if geom.gap > GAP_EPS and next >= 0:
		geom.wait_path = lanes.wait_paths.get(lane)
		# @AI:WHY cached faces: LaneGraph already sampled both ends, a resample here was duplicate work
		var from := lanes.face_pose_of(lane, true)
		var to := lanes.face_pose_of(next, false)
		geom.hop_p0 = from.origin
		geom.hop_p3 = to.origin
		geom.hop_d0 = from.basis.x.normalized()
		geom.hop_d3 = to.basis.x.normalized()
		var handle := geom.gap * HOP_HANDLE_RATIO
		geom.hop_c1 = from.origin + geom.hop_d0 * handle
		geom.hop_c2 = to.origin - geom.hop_d3 * handle
		geom.hop_from = geom.centre
		geom.hop_to = lanes.center[next]
		geom.hop = true
	_geoms[lane] = geom
	return geom


# Use the same cached hop as the vehicle renderer, including hand-edited waits.
func junction_trace(lane: int, target: int = -1) -> PackedVector3Array:
	var points := PackedVector3Array()
	if sim == null or sim.lanes == null or not sim.lanes.is_valid(lane):
		return points
	_sync_table()
	var geom := _geom_for(lane)
	if not geom.hop:
		return points
	if geom.wait_path != null:
		return geom.wait_path.points
	var ramp := sim.lanes.ramp_path(lane, target if target >= 0 else sim.lanes.next_of(lane))
	if ramp != null:
		return ramp.points
	const STEPS := 24
	for i in STEPS + 1:
		points.append(_bezier(geom.hop_p0, geom.hop_c1, geom.hop_c2, geom.hop_p3, float(i) / STEPS))
	return points


# @AI:FN <=_geom_for ; sampled curve of an edge, the provider Callable runs once per edge
func _curve_for_edge(edge_id: int) -> CurveSample:
	if _curves.has(edge_id):
		return _curves[edge_id]
	var curve: CurveSample = sim.curves.call(edge_id)
	_curves[edge_id] = curve
	return curve


# @AI:FN <=tests, sync ; world transform of one car: lane run, junction arc, nose on the travel tangent
# @AI:WHY s already covers the junction gap: no hop clock, so the turn never rushes the car
func _transform_for(id: int, lane: int, s: float, dt: float) -> Transform3D:
	_sync_table()
	if _views.size() <= id:
		_views.resize(id + 1)
	var view: CarView = _views[id]
	if view == null:
		view = _new_view(id, lane)
		_views[id] = view
	return _pose(view, id, lane, s, dt)


# @AI:BLOCK tags=pose,blend,hop ; one car pose, xs only what depends on s
# @AI:FN <=sync, _transform_for ; refresh the lane change blend, then place the box on the lane
func _pose(view: CarView, id: int, lane: int, s: float, dt: float) -> Transform3D:
	var geom := view.geom
	if geom == null or view.lane != lane:
		var fresh := _geom_for(lane)
		if geom == null or fresh.edge != geom.edge:
			# @AI:WHY anchored on the hop end: the sim may land the car one lane beside the drawn hop
			var anchor := geom.hop_to if geom != null and geom.hop else fresh.centre
			if geom != null and sim.lanes.ramps.has(sim.lanes.exit_node[view.lane]):
				anchor = fresh.centre
			var limit := ENTRY_BLEND_MAX
			if geom != null and sim.lanes.arm_count(sim.lanes.exit_node[view.lane]) < TRANSITION_ARMS:
				limit = TRANSITION_BLEND_MAX
			if geom == null or absf(fresh.centre - anchor) > limit:
				# @AI:WHY snap the lateral offset: the new lane may sit on the other side of the centre line
				view.lat = fresh.centre
				view.lat_from = fresh.centre
				view.lat_to = fresh.centre
				view.lat_t = 1.0
			else:
				# @AI:BLOCK tags=entry,blend ; the entry pick only stepped one lane, so ease it like a change
				view.lat = anchor
				view.lat_from = anchor
				view.lat_to = fresh.centre
				view.lat_t = 0.0
		else:
			# @AI:BLOCK tags=lane.change,blend ; same edge, so the move is pure lateral
			view.lat_from = view.lat
			view.lat_to = fresh.centre
			view.lat_t = 0.0
		view.geom = fresh
		view.lane = lane
		view.seg = -1
		geom = fresh

	var curve := geom.curve
	if curve == null or curve.total <= 0.0:
		return Transform3D(Basis().scaled(view.size), Vector3(0.0, view.size.y * 0.5, 0.0))

	# @AI:VAR lat_rate: metres per second of lateral travel, drives the nose yaw of the blend
	var lat_prev := view.lat
	if view.lat_t < 1.0:
		view.lat_t = minf(1.0, view.lat_t + dt / LANE_CHANGE_TIME)
		view.lat = lerpf(view.lat_from, view.lat_to, smoothstep(0.0, 1.0, view.lat_t))
	else:
		view.lat = geom.centre
	var lat_rate := (view.lat - lat_prev) / dt if dt > 0.0 else 0.0

	var pos: Vector3
	var heading: Vector3
	if geom.wait_path != null and s >= geom.run:
		var pose := geom.wait_path.pose_at(s - geom.run)
		pos = pose.origin
		heading = pose.basis.x
	elif geom.hop and s > geom.run:
		# @AI:BLOCK tags=turn,junction,bezier ; guide wire curve, driven by the real s metres
		var u := clampf((s - geom.run) / geom.gap, 0.0, 1.0)
		var selected := sim.vehicles.ramp_next[id] if id < sim.vehicles.ramp_next.size() else -1
		var path := sim.lanes.ramp_path(lane, selected if selected >= 0 else sim.lanes.next_of(lane))
		if path != null:
			var pose := path.pose_at(u)
			pos = pose.origin
			heading = pose.basis.x
		else:
			pos = _bezier(geom.hop_p0, geom.hop_c1, geom.hop_c2, geom.hop_p3, u)
			heading = _bezier_dir(geom.hop_p0, geom.hop_c1, geom.hop_c2, geom.hop_p3, u, geom.hop_d0, geom.hop_d3)
	else:
		# @AI:VAR station: forward lanes run b->a, and s starts on the trimmed entry face
		var station := s
		if geom.is_forward:
			station = curve.total - geom.entry - minf(s, geom.run)
		else:
			station = geom.entry + minf(s, geom.run)
		station = clampf(station, 0.0, curve.total)
		# @AI:WHY one segment lookup: position and tangent come from the same sampled span
		var head := Vector3.ZERO
		var road_dir := Vector3.FORWARD
		var points := curve.points
		var cum := curve.cum
		if points.size() >= 2 and cum.size() == points.size():
			var i := _seg_at(cum, station, view.seg)
			view.seg = i
			var p0 := points[i]
			var p1 := points[i + 1]
			var span := cum[i + 1] - cum[i]
			if span > MIN_SPAN:
				head = p0.lerp(p1, clampf((station - cum[i]) / span, 0.0, 1.0))
			else:
				head = p0
			var span_dir := p1 - p0
			if span_dir.length_squared() > MIN_SPAN:
				road_dir = span_dir.normalized()
			else:
				road_dir = _road_direction(curve, station, head)
		else:
			head = RoadGeometry.point_at_station(curve, station)
			road_dir = _road_direction(curve, station, head)
		heading = -road_dir if geom.is_forward else road_dir
		var offset := curve.offset_at(station) if curve.offset_a != 0.0 or curve.offset_b != 0.0 else 0.0
		pos = head + RoadGeometry.lateral(road_dir) * (view.lat + offset)
		# @AI:BLOCK tags=lane.change,yaw ; lean the nose toward the target lane while blending
		# @AI:WHY world velocity: heading * v + lateral * lat_rate, so the yaw is independent of the
		# @AI:WHY forward flag that already flipped the travel direction
		if absf(lat_rate) > 0.0001:
			var lateral := Vector3(-road_dir.z, 0.0, road_dir.x)
			var travel := maxf(absf(sim.vehicles.speed[id]), 1.0)
			var tilt := clampf(lat_rate / travel, -LANE_CHANGE_YAW_MAX, LANE_CHANGE_YAW_MAX)
			heading = (heading + lateral * tilt).normalized()

	pos.y += view.size.y * 0.5
	view.origin = pos
	return Transform3D(_travel_basis(heading, view.size), pos)


# @AI:BLOCK tags=station,segment ; arclength lookup that walks from the last segment of this car
# @AI:FN <=_pose ; segment index whose span holds the station, hint keeps the walk to one or two steps
static func _seg_at(cum: PackedFloat32Array, station: float, hint: int) -> int:
	var last := cum.size() - 2
	if last <= 0:
		return 0
	if hint < 0 or hint > last:
		return _seg_binary(cum, station, last)
	var i := hint
	while i > 0 and cum[i] > station:
		i -= 1
	while i < last and cum[i + 1] <= station:
		i += 1
	return i


# @AI:FN <=_seg_at ; first lookup of a car, no usable hint yet
static func _seg_binary(cum: PackedFloat32Array, station: float, last: int) -> int:
	var lo := 0
	var hi := last
	while lo < hi:
		var mid := (lo + hi) >> 1
		if cum[mid + 1] <= station:
			lo = mid + 1
		else:
			hi = mid
	return lo


# @AI:FN <=_pose ; a to b direction at station, sampled forward and falling back to backward
# @AI:WHY fallback only: the sampled span already carries the tangent, this runs on degenerate curves
func _road_direction(curve: CurveSample, station: float, head: Vector3) -> Vector3:
	var ahead := RoadGeometry.point_at_station(curve, minf(station + HEADING_STEP, curve.total))
	var dir := ahead - head
	if dir.length_squared() < MIN_SPAN:
		var back := RoadGeometry.point_at_station(curve, maxf(station - HEADING_STEP, 0.0))
		dir = head - back
	if dir.length_squared() < MIN_SPAN:
		return Vector3.FORWARD
	return dir.normalized()


# @AI:BLOCK tags=lod,camera ; distance bands
# @AI:FN <=sync ; world position of the active camera, INF when there is none (no LOD, draw everything)
func _camera_position() -> Vector3:
	var viewport := get_viewport()
	if viewport == null:
		return Vector3.INF
	var camera := viewport.get_camera_3d()
	if camera == null:
		return Vector3.INF
	return camera.global_position


# @AI:FN <=sync ; frames a car may sleep at this distance, 1 means draw it every frame
static func _stride_for(origin: Vector3, cam: Vector3) -> int:
	var distance_squared := origin.distance_squared_to(cam)
	if distance_squared <= LOD_NEAR * LOD_NEAR:
		return 1
	if distance_squared <= LOD_MID * LOD_MID:
		return LOD_MID_STRIDE
	return LOD_FAR_STRIDE


# @AI:FN <=_pose ; basis whose X is the nose axis, Y stays up, Z closes the frame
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


# @AI:FN <=_pose ; cubic Bezier through the junction, the guide wire curve
static func _bezier(p0: Vector3, c1: Vector3, c2: Vector3, p3: Vector3, t: float) -> Vector3:
	var u := 1.0 - t
	return p0 * (u * u * u) + c1 * (3.0 * u * u * t) + c2 * (3.0 * u * t * t) + p3 * (t * t * t)


# @AI:FN <=_pose ; curve tangent is the nose, so the car actually follows the arc
static func _bezier_dir(p0: Vector3, c1: Vector3, c2: Vector3, p3: Vector3, t: float, from: Vector3, to: Vector3) -> Vector3:
	var u := 1.0 - t
	var dir := (c1 - p0) * (3.0 * u * u) + (c2 - c1) * (6.0 * u * t) + (p3 - c2) * (3.0 * t * t)
	if dir.length_squared() < 0.000001:
		return _slerp_dir(from, to, t)
	return dir.normalized()


# @AI:FN <=_bezier_dir ; shortest arc between two travel directions, eased by t
# @AI:WHY arc instead of a linear blend: lerping two perpendicular tangents shortens the nose
static func _slerp_dir(from: Vector3, to: Vector3, t: float) -> Vector3:
	var angle := from.angle_to(to)
	if angle < 0.0001 or angle > PI - 0.0001:
		return to
	return (from * sin((1.0 - t) * angle) + to * sin(t * angle)) / sin(angle)


# @AI:FN <=_new_view ; stable per car size, x is the nose axis
func _size_for(id: int) -> Vector3:
	return Vector3(
		LENGTH_MIN + LENGTH_SPAN * SimWorld._unit(id, 37),
		HEIGHT_MIN + HEIGHT_SPAN * SimWorld._unit(id, 23),
		WIDTH_MIN + WIDTH_SPAN * SimWorld._unit(id, 11)
	)
