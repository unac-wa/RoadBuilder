class_name RoadAreaBuilder
extends Node3D

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_area_collision|deps=road_graph.gd,road_edge.gd,road_mesh_builder.gd,curve_sample.gd,road_geometry.gd|callers=main.gd|risk=4
#@ai:tags=area,collision,static.body,prism,footprint,rebuild,throttle,sweep
# @AI:INVARIANT one Area3D + one StaticBody3D per edge; both share ONE ConcavePolygonShape3D
# @AI:INVARIANT footprint = sampled centreline +/- edge.width*0.5, extruded to ROAD_AREA_HEIGHT
# @AI:INVARIANT every collision vertex is world space: this node never moves from the origin
# @AI:SYNC road_mesh_builder.gd:get_edge_curve ; footprint must match the visible asphalt ribbon
# @AI:CONSTRAINT no MeshInstance3D here and no global physics/area setting touched

# @AI:VAR grow height: flat footprint lifted into a prism so areas keep a real volume
const ROAD_AREA_HEIGHT := 0.6
# @AI:VAR minimum drawn span; shorter edges have no usable footprint
const MIN_SPAN := 0.5
# @AI:VAR clip resample step: long straight spans split so no collider face spans the edge
const MAX_SAMPLE_STEP := 4.0
# @AI:VAR rebuild throttle: one drag emits graph.changed dozens of times
const REBUILD_MIN_INTERVAL_MSEC := 80
# @AI:VAR endpoint tangent tolerance: mirrors road_mesh_base.END_DIR_TOLERANCE
const END_DIR_TOLERANCE := 0.05
# @AI:VAR degenerate direction guard: mirrors RoadGeometry.MIN_LENGTH
const MIN_DIR_LENGTH := 0.0001


# @AI:VAR source graph + mesh builder; both null until setup()
var graph: RoadGraph
var builder: RoadMeshBuilder

# @AI:VAR live nodes per edge id; the two maps are always added/dropped together
var _areas: Dictionary[int, Area3D] = {}
var _bodies: Dictionary[int, StaticBody3D] = {}

# @AI:VAR throttle state: dirty flag set by signals, flushed in _process
var _dirty := false
var _last_rebuild_msec := 0

# @AI:VAR incremental scope: edges the last finished mesh jobs touched, union until the flush
var _pending_edges: Dictionary[int, bool] = {}
# @AI:VAR full flag: startup and structural jobs still need every edge
var _needs_full := true
var _no_collision := false


func set_no_collision(on: bool) -> void:
	if _no_collision == on:
		return
	_no_collision = on
	_pending_edges.clear()
	_needs_full = true
	_dirty = not on
	if on:
		_clear_all()
	else:
		_last_rebuild_msec = 0


# @AI:FN scene node of main.tscn ; self-wires to %RoadGraph + %RoadMeshBuilder
# @AI:WHY scene order: RoadMeshBuilder sits before this node under Builder, so its setup already ran
func _ready() -> void:
	if get_owner() == null:
		return
	var source := get_node_or_null("%RoadGraph") as RoadGraph
	var mesh := get_node_or_null("%RoadMeshBuilder") as RoadMeshBuilder
	if source == null or mesh == null:
		return
	setup(source, mesh)


# @AI:FN <=_ready ; wire the settled mesh pass then wait for it
# @AI:WHY not graph.changed: a rebuild inside the staged job would read a half merged curve cache,
# @AI:WHY the mesh signal already fires once per job with every sample settled
func setup(p_graph: RoadGraph, p_builder: RoadMeshBuilder) -> void:
	graph = p_graph
	builder = p_builder
	if builder != null and not builder.mesh_rebuilt.is_connected(_mark_dirty):
		builder.mesh_rebuilt.connect(_mark_dirty)
	_last_rebuild_msec = 0
	_mark_dirty()


# @AI:FN <=setup, road_mesh_builder.gd:_finish_rebuild ; signal body stays empty: rebuild is throttled
# @AI:WHY record the scope here: the builder still holds the job edges when the signal fires
func _mark_dirty() -> void:
	if _no_collision:
		return
	if builder != null:
		if builder.is_last_job_full():
			_needs_full = true
		else:
			for eid in builder.last_job_edges():
				_pending_edges[eid] = true
			for eid in builder.last_deleted_edges():
				_pending_edges[eid] = true
	_dirty = true


# @AI:FN <=_mark_dirty ; rebuild at most once per REBUILD_MIN_INTERVAL_MSEC
func _process(_delta: float) -> void:
	if not _dirty:
		return
	if Time.get_ticks_msec() - _last_rebuild_msec < REBUILD_MIN_INTERVAL_MSEC:
		return
	rebuild_areas()


# @AI:BLOCK tags=rebuild,cleanup,node.lifecycle
# @AI:FN <=setup, _process ; scoped pass: build only the edges the last job rebuilt
# @AI:INVARIANT nodes are reused per eid so names and physics state survive a drag
# @AI:WHY scoped: a marking row edit used to rebuild every collision prism in the network
func rebuild_areas() -> void:
	if _no_collision:
		return
	_dirty = false
	_last_rebuild_msec = Time.get_ticks_msec()
	if graph == null or builder == null:
		_clear_all()
		_pending_edges.clear()
		_needs_full = true
		return
	if _needs_full:
		_needs_full = false
		_pending_edges.clear()
		_rebuild_all()
		return
	if _pending_edges.is_empty():
		return
	var scope := _pending_edges
	_pending_edges = {}
	for eid in scope:
		if not graph.edges.has(eid):
			_drop_edge(eid)
			continue
		var shape := _build_edge_shape(eid)
		if shape == null:
			_drop_edge(eid)
			continue
		_apply_edge_nodes(eid, shape)


# @AI:FN <=rebuild_areas full branch ; every edge, then drop the ids that disappeared
func _rebuild_all() -> void:
	var seen: Dictionary[int, bool] = {}
	for eid in graph.edges:
		var shape := _build_edge_shape(eid)
		if shape == null:
			continue
		seen[eid] = true
		_apply_edge_nodes(eid, shape)
	# @AI:WHY iterate the registry: a removed edge id is no longer in graph.edges
	for eid in _areas.keys():
		if not seen.has(eid):
			_drop_edge(eid)


# @AI:FN <=rebuild_areas ; one area + one body, both hold the same shape instance
func _apply_edge_nodes(eid: int, shape: ConcavePolygonShape3D) -> void:
	var area: Area3D = _areas.get(eid)
	if not is_instance_valid(area):
		area = _make_area(eid)
		_areas[eid] = area
	_set_collision(area, shape)
	var body: StaticBody3D = _bodies.get(eid)
	if not is_instance_valid(body):
		body = _make_body(eid)
		_bodies[eid] = body
	_set_collision(body, shape)


# @AI:FN <=_apply_edge_nodes ; detection-only area: never pickable by the mouse ray
func _make_area(eid: int) -> Area3D:
	var area := Area3D.new()
	area.name = "RoadArea%d" % eid
	area.monitoring = true
	area.input_ray_pickable = false
	area.add_child(_make_collision())
	add_child(area)
	return area


# @AI:FN <=_apply_edge_nodes ; default collision layer/mask kept untouched
func _make_body(eid: int) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = "RoadBody%d" % eid
	body.add_child(_make_collision())
	add_child(body)
	return body


# @AI:FN <=_make_area, _make_body ; default name matches _set_collision lookup key
func _make_collision() -> CollisionShape3D:
	var collision := CollisionShape3D.new()
	collision.name = "Shape"
	return collision


# @AI:FN <=_apply_edge_nodes ; shape assignment only: the holder keeps its transform
func _set_collision(host: Node3D, shape: ConcavePolygonShape3D) -> void:
	var collision := host.get_node_or_null("Shape") as CollisionShape3D
	if collision == null:
		return
	collision.shape = shape


# @AI:FN <=_drop_edge ; deferred free is enough: erased from both maps immediately
func _drop_edge(eid: int) -> void:
	var area: Area3D = _areas.get(eid)
	if is_instance_valid(area):
		area.queue_free()
	_areas.erase(eid)
	var body: StaticBody3D = _bodies.get(eid)
	if is_instance_valid(body):
		body.queue_free()
	_bodies.erase(eid)


# @AI:FN <=rebuild_areas when graph/builder missing ; drop every registered edge
func _clear_all() -> void:
	for eid in _areas.keys():
		_drop_edge(eid)


# @AI:BLOCK tags=footprint,prism,faces,sweep
# @AI:FN <=rebuild_areas ; swept prism shape for one edge, null when degenerate
# @AI:INVARIANT footprint lateral uses the same rule as road_mesh_edge_paint._build_edge_surface
func _build_edge_shape(eid: int) -> ConcavePolygonShape3D:
	var curve := builder.get_edge_curve(eid)
	if curve == null or curve.points.size() < 2:
		return null
	var edge: RoadEdge = graph.edges.get(eid)
	if edge == null:
		return null
	var half := edge.width * 0.5
	var from_s := curve.trim_a
	var to_s := curve.total - curve.trim_b
	if to_s - from_s < MIN_SPAN:
		return null
	var clipped := RoadGeometry.clip_curve(curve, from_s, to_s)
	if clipped.size() < 2:
		return null
	var points := _resample(clipped)
	if points.size() < 2:
		return null
	var laterals := _point_laterals(points, curve, from_s, to_s)
	var plan_a := builder.get_ramp_plan(graph.junction_rep(edge.a))
	var plan_b := builder.get_ramp_plan(graph.junction_rep(edge.b))
	if plan_a != null:
		laterals[0] = RoadMeshGeometry.face_lateral(curve, from_s)
	if plan_b != null:
		laterals[-1] = RoadMeshGeometry.face_lateral(curve, to_s)
	var stations := _point_stations(points, from_s, to_s)
	var left := PackedVector3Array()
	var right := PackedVector3Array()
	left.resize(points.size())
	right.resize(points.size())
	for i in points.size():
		var p := RoadGeometry.at_height(points[i], 0.0)
		var lat := laterals[i]
		var off := curve.offset_at(stations[i])
		left[i] = p + lat * (off - half)
		right[i] = p + lat * (off + half)
	var faces := _prism_faces(left, right)
	# 三臂各自止于端面。补片由双断面侧主路携带，每处只生成一份碰撞体。
	for plan in [plan_a, plan_b]:
		if plan != null and plan.double_edge == eid:
			_append_ramp_faces(faces, plan.surface)
	if faces.is_empty() or faces.size() % 3 != 0:
		return null
	var shape := ConcavePolygonShape3D.new()
	# @AI:WHY both sides collide: the prism is closed, but a body entering from above must not be
	# @AI:WHY ignored when a quad winding happens to face down
	shape.backface_collision = true
	shape.set_faces(faces)
	return shape


func _append_ramp_faces(faces: PackedVector3Array, surface: RampSurface) -> void:
	var up := Vector3.UP * ROAD_AREA_HEIGHT
	var triangles := surface.asphalt_triangles
	for i in range(0, triangles.size(), 3):
		faces.append(triangles[i])
		faces.append(triangles[i + 1])
		faces.append(triangles[i + 2])
		faces.append(triangles[i + 2] + up)
		faces.append(triangles[i + 1] + up)
		faces.append(triangles[i] + up)
	var at := faces.size()
	faces.resize(at + surface.boundary.size() * 6)
	for i in surface.boundary.size():
		var a := surface.boundary[i - 1]
		var b := surface.boundary[i]
		at = _write_quad(faces, at, a, a + up, b + up, b)


# @AI:FN <=_build_edge_shape ; linear subdivision, keeps every collider face short
func _resample(points: PackedVector3Array) -> PackedVector3Array:
	var result: PackedVector3Array = []
	result.append(points[0])
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var steps := int(ceilf(a.distance_to(b) / MAX_SAMPLE_STEP))
		if steps < 1:
			steps = 1
		for k in range(1, steps + 1):
			result.append(a.lerp(b, float(k) / float(steps)))
	return result


# @AI:FN <=_build_edge_shape ; per-point lateral: central difference inside, frame at ends
# @AI:WHY local copy of road_mesh_base._build_laterals: private helper must not be called
func _point_laterals(points: PackedVector3Array, curve: CurveSample, from_s: float, to_s: float) -> PackedVector3Array:
	var laterals := PackedVector3Array()
	var last := points.size() - 1
	laterals.resize(points.size())
	for i in points.size():
		var dir: Vector3
		if i == 0:
			dir = curve.start_dir if from_s <= END_DIR_TOLERANCE else points[1] - points[0]
		elif i == last:
			dir = curve.end_dir if to_s >= curve.total - END_DIR_TOLERANCE else points[i] - points[i - 1]
		else:
			dir = points[i + 1] - points[i - 1]
		if dir.length() < MIN_DIR_LENGTH:
			dir = Vector3.FORWARD
		laterals[i] = RoadGeometry.lateral(dir.normalized())
	return laterals


# @AI:FN <=_build_edge_shape ; arclength per point; last entry pinned to to_s
func _point_stations(points: PackedVector3Array, from_s: float, to_s: float) -> PackedFloat32Array:
	var stations: PackedFloat32Array = []
	stations.resize(points.size())
	stations[0] = from_s
	for i in range(1, points.size()):
		stations[i] = stations[i - 1] + points[i - 1].distance_to(points[i])
	stations[points.size() - 1] = to_s
	return stations


# @AI:FN <=_build_edge_shape ; closed prism: top, bottom, two walls, two end caps
# @AI:INVARIANT 6 vertices per quad => faces.size() always a multiple of 3
# @AI:WHY one resize: four fresh PackedVector3Array per segment dominated the build cost
func _prism_faces(left: PackedVector3Array, right: PackedVector3Array) -> PackedVector3Array:
	var faces := PackedVector3Array()
	var last := left.size() - 1
	faces.resize(last * 24 + 12)
	var up := ROAD_AREA_HEIGHT
	var at := 0
	for i in last:
		var j := i + 1
		var li := RoadGeometry.at_height(left[i], up)
		var ri := RoadGeometry.at_height(right[i], up)
		var lj := RoadGeometry.at_height(left[j], up)
		var rj := RoadGeometry.at_height(right[j], up)
		var li0 := RoadGeometry.at_height(left[i], 0.0)
		var ri0 := RoadGeometry.at_height(right[i], 0.0)
		var lj0 := RoadGeometry.at_height(left[j], 0.0)
		var rj0 := RoadGeometry.at_height(right[j], 0.0)
		at = _write_quad(faces, at, li, ri, rj, lj)
		at = _write_quad(faces, at, lj0, rj0, ri0, li0)
		at = _write_quad(faces, at, li, lj, lj0, li0)
		at = _write_quad(faces, at, ri, rj, rj0, ri0)
	var l0 := RoadGeometry.at_height(left[0], up)
	var r0 := RoadGeometry.at_height(right[0], up)
	var l0_0 := RoadGeometry.at_height(left[0], 0.0)
	var r0_0 := RoadGeometry.at_height(right[0], 0.0)
	var le := RoadGeometry.at_height(left[last], up)
	var re := RoadGeometry.at_height(right[last], up)
	var le_0 := RoadGeometry.at_height(left[last], 0.0)
	var re_0 := RoadGeometry.at_height(right[last], 0.0)
	at = _write_quad(faces, at, l0, l0_0, r0_0, r0)
	_write_quad(faces, at, le_0, le, re, re_0)
	return faces


# @AI:FN <=_prism_faces ; two counter-clockwise triangles at a fixed slot, no allocation
func _write_quad(faces: PackedVector3Array, at: int, a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> int:
	faces[at] = a
	faces[at + 1] = b
	faces[at + 2] = c
	faces[at + 3] = a
	faces[at + 4] = c
	faces[at + 5] = d
	return at + 6
