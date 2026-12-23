extends RefCounted

const Layout = preload("res://scripts/building/building_layout.gd")
const EPSILON := Layout.TOLERANCE
const SAMPLE_STEP := 2.5
const MAX_SAMPLES := 200
const DOOR_APPROACH := 1.5
const PROFILES := {
	"garden": {"unit_width": 14.0, "depth": 12.0, "min_floors": 6, "max_floors": 15, "gap": 6.0, "axis_width": 16.0},
	"tower": {"unit_width": 18.0, "depth": 15.0, "min_floors": 18, "max_floors": 26, "gap": 13.0, "axis_width": 20.0},
	"chinese": {"unit_width": 13.5, "depth": 11.2, "min_floors": 4, "max_floors": 9, "gap": 6.0, "axis_width": 18.0},
}


class Walk:
	var junctions: PackedVector2Array
	var neighbors: Array[Walk] = []
	var doors: PackedVector2Array
	var visited := false

	func _init(first: Vector2, last: Vector2) -> void:
		junctions = PackedVector2Array([first, last])


var _origin: Vector2
var _site: Layout.Shape
var _blockers: Array[Layout.Shape] = []
var _retained: Array[Dictionary] = []
var _profile: String
var _unit_width: float
var _depth: float
var _setback: float
var _radius: float
var _gap: float
var _floor_height: float
var _max_floors: int
var _roof_extra: float
var _sun_coeff: float
var _base_budget: float
var _floor_budget: float
var _walk_limits: Rect2
var _build_limits: Rect2
var _axis_x: float
var _axis_width: float
var _stagger_side: float
var _height_variant: int
var _vertical_walks: Array[Walk] = []
var _horizontal_walks: Array[Walk] = []


static func generate(boundary: PackedVector2Array, settings: Dictionary, obstacles: Array) -> Dictionary:
	var buildings: Array[Dictionary] = []
	var networks: Array[Array] = []
	var result := {"error": Layout.validate_boundary(boundary), "buildings": buildings, "networks": networks}
	if not result.error.is_empty():
		return result
	var planner: RefCounted = new()
	result.error = planner._configure(boundary, settings, obstacles)
	if result.error.is_empty():
		planner._plan(buildings, networks)
	return result


func _configure(boundary: PackedVector2Array, settings: Dictionary, obstacles: Array) -> String:
	_profile = str(settings.get("profile", "garden"))
	if not PROFILES.has(_profile):
		return "小区布局类型无效。"
	var spec: Dictionary = PROFILES[_profile]
	_unit_width = spec.unit_width
	_depth = spec.depth
	_setback = float(settings.get("setback", 5.0))
	_radius = float(settings.get("path_width", 2.0)) * 0.5
	var spacing := float(settings.get("spacing", spec.gap))
	_floor_height = float(settings.get("floor_height", 3.0))
	_roof_extra = float(settings.get("roof_extra", 0.0))
	_sun_coeff = float(settings.get("sun_coeff", 1.2))
	var max_height := float(settings.get("max_height", 80.0))
	var density := float(settings.get("max_density", 28.0))
	var far := float(settings.get("target_far", 1.9))
	var used_base := float(settings.get("used_base", 0.0))
	var used_floor := float(settings.get("used_floor", 0.0))
	for value: float in [_setback, _radius, spacing, _floor_height, _roof_extra, _sun_coeff, max_height, density, far, used_base, used_floor]:
		if not is_finite(value) or value < 0.0:
			return "小区规划参数须为有限的非负值。"
	if _radius <= EPSILON or _floor_height < 1.0:
		return "步道须有有效宽度，层高须至少为 1 米。"
	_gap = maxf(spacing, spec.gap)
	_max_floors = floori(clampf((max_height - _roof_extra) / _floor_height, 0.0, spec.max_floors))
	_origin = boundary[0]
	_site = Layout.Shape.new(Layout._transform_polygon(boundary, _origin, Vector2.RIGHT, true))
	for row: Dictionary in settings.get("retained", []):
		var local := Layout.Shape.new(Layout._transform_polygon(row.footprint, _origin, Vector2.RIGHT, true))
		_retained.append({"shape": local, "height": row.height})
	var area := absf(Layout.Geometry.polygon_signed_area(_site.polygon))
	_base_budget = area * minf(density, 100.0) / 100.0 - used_base
	_floor_budget = area * far - used_floor
	for polygon: PackedVector2Array in obstacles:
		if polygon.size() < 3:
			continue
		var blocker := Layout.Shape.new(Layout._transform_polygon(polygon, _origin, Vector2.RIGHT, true))
		if _site.bounds.grow(_setback).intersects(blocker.bounds, true):
			_blockers.append(blocker)
	var rng := RandomNumberGenerator.new()
	rng.seed = int(settings.get("seed", 0))
	_stagger_side = -1.0 if rng.randi_range(0, 1) == 0 else 1.0
	_height_variant = posmod(rng.seed, 3)
	return ""


func _plan(buildings: Array[Dictionary], networks: Array[Array]) -> void:
	var spec: Dictionary = PROFILES[_profile]
	if _max_floors < int(spec.min_floors) or _base_budget < _unit_width * _depth or _floor_budget < _unit_width * _depth * int(spec.min_floors):
		return
	var margin := _setback + _radius + 0.05
	_walk_limits = _site.bounds.grow(-margin)
	if _walk_limits.size.x <= 0.0 or _walk_limits.size.y <= 0.0:
		return
	_build_limits = _walk_limits.grow(-(_radius + 0.5))
	if _build_limits.size.x < _unit_width:
		return
	_axis_x = _walk_limits.get_center().x
	var axis_width := maxf(float(spec.axis_width), _radius * 2.0 + 2.0)
	if _build_limits.size.x >= 2.0 * _unit_width + axis_width:
		_axis_width = axis_width

	for x: float in [_walk_limits.position.x, _walk_limits.end.x]:
		_add_walk_runs(Vector2(x, _walk_limits.position.y), Vector2(x, _walk_limits.end.y), _vertical_walks)
	if _axis_width > 0.0:
		_add_walk_runs(Vector2(_axis_x, _walk_limits.position.y), Vector2(_axis_x, _walk_limits.end.y), _vertical_walks)
	_add_crosswalk(_walk_limits.position.y)

	var rows: Array[Array] = []
	var front := _walk_limits.end.y - _radius - DOOR_APPROACH
	var attempts := 0
	var retry_step := maxf(SAMPLE_STEP, _walk_limits.size.y / MAX_SAMPLES)
	var previous_floors: int = spec.min_floors
	while front - _depth >= _build_limits.position.y and attempts < MAX_SAMPLES:
		attempts += 1
		var floors := _fit_row_height(rows.size(), front, previous_floors)
		var walks: Array[Walk] = []
		var walk_y := front + _radius + DOOR_APPROACH
		_add_walk_runs(Vector2(_walk_limits.position.x, walk_y), Vector2(_walk_limits.end.x, walk_y), walks)
		var groups := _row_candidates(walks, front, floors, rows.size())
		if groups.is_empty():
			front -= retry_step
			continue
		rows.append(groups)
		previous_floors = floors
		_horizontal_walks.append_array(walks)
		front -= _depth + _row_gap(floors)

	if rows.is_empty():
		return
	_add_crosswalk(_walk_limits.end.y)
	var candidates := _select(rows)
	_join_walks()
	_build_networks(candidates, buildings, networks)
	for walk in _horizontal_walks:
		walk.neighbors.clear()
	for walk in _vertical_walks:
		walk.neighbors.clear()


func _row_floors(row: int) -> int:
	match _profile:
		"tower":
			match row:
				0:
					return 18
				1:
					return mini(_max_floors, 20)
				_:
					return mini(_max_floors, 24 + _height_variant + row - 2)
		"chinese":
			var adjustment := _height_variant % 2 - 1 if row >= 3 else 0
			return mini(_max_floors, 5 + row + adjustment)
		_:
			return mini(_max_floors, 6 + 3 * row)


func _fit_row_height(row: int, front: float, previous_floors: int) -> int:
	var floors := _row_floors(row)
	var remaining := front - 2.0 * _depth - _build_limits.position.y
	# A modest height reduction can make room for another complete row.
	for alternative in range(floors - 1, maxi(previous_floors, floors - 2) - 1, -1):
		if _row_gap(floors) > remaining and _row_gap(alternative) <= remaining:
			return alternative
	return floors


func _row_gap(floors: int) -> float:
	var shadow := (floors * _floor_height + _roof_extra) * _sun_coeff
	return maxf(maxf(_gap, shadow), 2.0 * _radius + DOOR_APPROACH + 0.5)


func _row_candidates(walks: Array[Walk], front: float, floors: int, row: int) -> Array[Array]:
	var groups: Array[Array] = []
	var unit_budget := minf(_base_budget, _floor_budget / floors) / (_unit_width * _depth)
	var max_units := floori(minf(unit_budget, 2.0 if _profile == "tower" else 3.0))
	var attempts := 0
	var retry_step := maxf(SAMPLE_STEP, _build_limits.size.x / MAX_SAMPLES)
	if _axis_width == 0.0:
		var cursor := _build_limits.position.x
		while cursor + _unit_width <= _build_limits.end.x and max_units > 0 and attempts < MAX_SAMPLES:
			attempts += 1
			var chosen := false
			for units in range(max_units, 0, -1):
				var candidate := _candidate(walks, cursor, cursor + _unit_width * units, front, floors, units)
				if not candidate.is_empty():
					groups.append([candidate])
					cursor += _unit_width * units + _gap
					chosen = true
					break
			if not chosen:
				cursor += retry_step
		return groups

	var wing_width := _build_limits.size.x * 0.5
	var offset := _axis_width * 0.5
	var stagger := minf(_unit_width * 0.45, maxf(0.0, wing_width - offset - _unit_width))
	while offset + _unit_width <= wing_width and max_units > 0 and attempts < MAX_SAMPLES:
		attempts += 1
		var preferred: Array[Dictionary] = []
		var selected: Array[Dictionary] = []
		for units in range(max_units, 0, -1):
			var span := _unit_width * units
			if offset + span > wing_width:
				continue
			var pair: Array[Dictionary] = []
			for side: float in [-1.0, 1.0]:
				var shift := 0.0
				if _profile == "garden" and row % 2 != 0 and side == _stagger_side:
					shift = stagger
				var near := _axis_x + side * (offset + shift)
				var far_end := near + side * span
				var candidate := _candidate(walks, minf(near, far_end), maxf(near, far_end), front, floors, units)
				if not candidate.is_empty():
					pair.append(candidate)
			if not pair.is_empty() and preferred.is_empty():
				preferred = pair
			if pair.size() == 2 or (_profile != "chinese" and not pair.is_empty()):
				selected = pair
				break
		if selected.is_empty():
			selected = preferred
		if selected.is_empty():
			offset += retry_step
			continue
		if _profile == "chinese":
			groups.append(selected)
		else:
			for candidate in selected:
				groups.append([candidate])
		offset += int(selected[0].units) * _unit_width + _gap
	return groups


func _candidate(walks: Array[Walk], left: float, right: float, front: float, floors: int, units: int) -> Dictionary:
	if left < _build_limits.position.x or right > _build_limits.end.x:
		return {}
	var entrance := Vector2((left + right) * 0.5, front)
	var anchor := entrance + Vector2(0.0, _radius + DOOR_APPROACH)
	for walk in walks:
		if anchor.x < walk.junctions[0].x or anchor.x > walk.junctions[1].x:
			continue
		# Snap the attachment to the actual centerline before sharing it with the branch.
		anchor.y = walk.junctions[0].y
		var footprint := PackedVector2Array([
			Vector2(right, front), Vector2(left, front),
			Vector2(left, front - _depth), Vector2(right, front - _depth),
		])
		var shape := Layout.Shape.new(footprint)
		if not _clear(shape) or not _spaced_from_retained(shape, floors):
			return {}
		var branch := Rect2(Vector2(entrance.x - _radius, front), Vector2(2.0 * _radius, anchor.y - front))
		if not _clear(Layout.Shape.new(Layout._rectangle(branch))):
			return {}
		return {"footprint": footprint, "entrance": entrance, "anchor": anchor, "floors": floors, "units": units, "walk": walk}
	return {}


func _spaced_from_retained(shape: Layout.Shape, floors: int) -> bool:
	for existing in _retained:
		var other: Layout.Shape = existing.shape
		if not Layout._avoids(shape, [other], _gap):
			return false
		var a := shape.bounds
		var b := other.bounds
		if a.end.x <= b.position.x or a.position.x >= b.end.x:
			continue
		if a.position.y >= b.end.y:
			if a.position.y - b.end.y + EPSILON < _row_gap(floors):
				return false
		elif b.position.y - a.end.y + EPSILON < existing.height * _sun_coeff:
			return false
	return true


func _select(rows: Array[Array]) -> Array[Dictionary]:
	var selected: Array[Dictionary] = []
	var longest := 0
	for row in rows:
		longest = maxi(longest, row.size())
	# Give each row its first group before filling the rows out toward their edges.
	for slot in longest:
		for row in rows:
			if slot >= row.size():
				continue
			var group: Array = row[slot]
			var base := 0.0
			for candidate: Dictionary in group:
				base += _unit_width * _depth * int(candidate.units)
			var floor_area := base * int(group[0].floors)
			if base > _base_budget or floor_area > _floor_budget:
				continue
			_base_budget -= base
			_floor_budget -= floor_area
			selected.append_array(group)
	if selected.is_empty():
		for row in rows:
			for group: Array in row:
				var candidate: Dictionary = group[0]
				var base := _unit_width * _depth * int(candidate.units)
				if base <= _base_budget and base * int(candidate.floors) <= _floor_budget:
					return [candidate]
	return selected


func _clear(shape: Layout.Shape) -> bool:
	return Layout._within(shape, _site, _setback) and Layout._avoids(shape, _blockers, _setback)


func _add_crosswalk(y: float) -> void:
	for walk in _horizontal_walks:
		if absf(walk.junctions[0].y - y) < 2.0 * _radius:
			return
	_add_walk_runs(Vector2(_walk_limits.position.x, y), Vector2(_walk_limits.end.x, y), _horizontal_walks)


func _add_walk_runs(start: Vector2, end: Vector2, walks: Array[Walk]) -> void:
	var count := clampi(ceili(start.distance_to(end) / SAMPLE_STEP), 1, MAX_SAMPLES)
	var run_start := start
	var previous := start
	for i in range(1, count + 1):
		var point := end if i == count else start.lerp(end, float(i) / count)
		var bounds := Layout._segment_bounds(previous, point).grow(_radius)
		if not _clear(Layout.Shape.new(Layout._rectangle(bounds))):
			if run_start != previous:
				walks.append(Walk.new(run_start, previous))
			run_start = point
		previous = point
	if run_start != end:
		walks.append(Walk.new(run_start, end))


func _join_walks() -> void:
	for horizontal in _horizontal_walks:
		var h0 := horizontal.junctions[0]
		var h1 := horizontal.junctions[1]
		for vertical in _vertical_walks:
			var v0 := vertical.junctions[0]
			var v1 := vertical.junctions[1]
			if v0.x < h0.x or v0.x > h1.x or h0.y < v0.y or h0.y > v1.y:
				continue
			var crossing := Vector2(v0.x, h0.y)
			horizontal.junctions.append(crossing)
			vertical.junctions.append(crossing)
			horizontal.neighbors.append(vertical)
			vertical.neighbors.append(horizontal)


func _build_networks(candidates: Array[Dictionary], buildings: Array[Dictionary], networks: Array[Array]) -> void:
	var occupants := {}
	for candidate in candidates:
		var walk: Walk = candidate.walk
		walk.junctions.append(candidate.anchor)
		walk.doors.append(candidate.entrance)
		occupants[candidate.entrance] = candidate
	for candidate in candidates:
		var start: Walk = candidate.walk
		if start.visited:
			continue
		var network: Array[PackedVector2Array] = []
		var pending: Array[Walk] = [start]
		start.visited = true
		var cursor := 0
		while cursor < pending.size():
			var walk := pending[cursor]
			cursor += 1
			var tangent := walk.junctions[0].direction_to(walk.junctions[1])
			var line := Layout._ordered_vertices(walk.junctions, tangent)
			network.append(Layout._transform_polygon(line, _origin, Vector2.RIGHT))
			for door in walk.doors:
				var building: Dictionary = occupants[door]
				network.append(Layout._transform_polygon(PackedVector2Array([door, building.anchor]), _origin, Vector2.RIGHT))
				buildings.append({
					"footprint": Layout._transform_polygon(building.footprint, _origin, Vector2.RIGHT),
					"entrance": door + _origin,
					"floors": building.floors,
					"units": building.units,
					"network": networks.size(),
				})
			for neighbor in walk.neighbors:
				if not neighbor.visited:
					neighbor.visited = true
					pending.append(neighbor)
		networks.append(network)
