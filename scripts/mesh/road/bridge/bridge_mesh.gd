extends RefCounted

const Footprint := preload("res://scripts/mesh/road/bridge/bridge_footprint.gd")
const CONCRETE_COLOR := Color(0.51, 0.51, 0.48)
const COLUMN_RADIUS := 0.58
const FOOTING_HEIGHT := 0.22
const RING_SIDES := 12

static var _concrete: StandardMaterial3D


static func build(edge_id: int, rows: Array[Array], width: Vector2, curve: CurveSample, stations: PackedFloat32Array, depth: float, footing_radius: float, material: Material) -> Node3D:
	var container := Node3D.new()
	container.name = "Bridge_%d" % edge_id
	if rows.is_empty() and stations.is_empty():
		return container
	var surface := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	for section: Array[Footprint.Ring] in rows:
		_append_deck(surface, section, width, depth)
	for station in stations:
		var ring := Footprint.Ring.new(curve, station)
		var underside := MeshContext.ROAD_Y + ring.center.y - depth
		var foundation := Vector3(ring.center.x, -0.05, ring.center.z)
		_append_column(surface, foundation, FOOTING_HEIGHT, footing_radius, true)
		# Overlap the deck slightly so the complete head of a vertical pier
		# reaches the sloped underside.
		var reach := COLUMN_RADIUS
		var ahead := RoadGeometry.point_at_station(curve, station + reach)
		var behind := RoadGeometry.point_at_station(curve, station - reach)
		var allowance := maxf(absf(ahead.y - ring.center.y), absf(behind.y - ring.center.y))
		var foot_top := foundation + Vector3.UP * FOOTING_HEIGHT
		var column_height := underside + allowance + 0.02 - foot_top.y
		if column_height > RoadGeometry.EPS:
			_append_column(surface, foot_top, column_height, COLUMN_RADIUS, true)
	var instance := MeshInstance3D.new()
	instance.name = "Concrete"
	instance.mesh = surface.build(_material() if material == null else material)
	container.add_child(instance)
	return container


static func _material() -> StandardMaterial3D:
	if _concrete == null:
		_concrete = StandardMaterial3D.new()
		_concrete.albedo_color = CONCRETE_COLOR
		_concrete.roughness = 0.92
	return _concrete


static func _append_deck(surface: SurfaceBuilder, rows: Array[Footprint.Ring], width: Vector2, depth: float) -> void:
	var top := Vector3.UP * (MeshContext.ROAD_Y - 0.006)
	var bottom := Vector3.UP * (MeshContext.ROAD_Y - depth)
	for index in rows.size() - 1:
		var a := rows[index]
		var b := rows[index + 1]
		var lo_a := a.center + a.lateral * width.x
		var hi_a := a.center + a.lateral * width.y
		var lo_b := b.center + b.lateral * width.x
		var hi_b := b.center + b.lateral * width.y
		var side := (a.lateral + b.lateral).normalized()
		var normal := (hi_a - lo_a).cross(lo_b - lo_a).normalized()
		if normal.y < 0.0:
			normal = -normal
		surface.add_quad(lo_a + top, lo_b + top, hi_b + top, hi_a + top, normal)
		surface.add_quad(lo_a + bottom, lo_b + bottom, hi_b + bottom, hi_a + bottom, -normal)
		surface.add_wall(lo_a + bottom, lo_b + bottom, depth - 0.006, -side)
		surface.add_wall(hi_a + bottom, hi_b + bottom, depth - 0.006, side)
	_append_cap(surface, rows[0], width, bottom, depth - 0.006, -1.0)
	_append_cap(surface, rows[-1], width, bottom, depth - 0.006, 1.0)


static func _append_cap(surface: SurfaceBuilder, ring: Footprint.Ring, width: Vector2, bottom: Vector3, height: float, direction: float) -> void:
	var lo := ring.center + ring.lateral * width.x + bottom
	var hi := ring.center + ring.lateral * width.y + bottom
	surface.add_wall(lo, hi, height, RoadGeometry.travel_from_lateral(ring.lateral) * direction)


static func _append_column(surface: SurfaceBuilder, position: Vector3, height: float, radius: float, cap: bool) -> void:
	for index in RING_SIDES:
		var from := TAU * float(index) / float(RING_SIDES)
		var to := TAU * float(index + 1) / float(RING_SIDES)
		var a := position + Vector3(cos(from), 0.0, sin(from)) * radius
		var b := position + Vector3(cos(to), 0.0, sin(to)) * radius
		var normal := RoadGeometry.flat_normalized((a + b) * 0.5 - position)
		surface.add_wall(a, b, height, normal)
		if cap:
			var top := Vector3.UP * height
			surface.add_tri(position + top, a + top, b + top, Vector3.UP)
