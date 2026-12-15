class_name SectorGrid
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_sector_grid|deps=none|callers=road_mesh_builder.gd|risk=3
#@ai:tags=sector,grid,cell,subdivision,chunk,aabb,lod,density
# @AI:INVARIANT base cell = 128m square, key = (floor(x/128), floor(z/128)); no clamp
# @AI:INVARIANT level L splits one base cell into 4^L leaves of 128 / 2^L metres
# @AI:INVARIANT only non-empty base cells are stored; emptiness is owned by the caller index
# @AI:CONSTRAINT subdivision never runs inline: plan() applies at most max_ops levels per job

# @AI:VAR grid geometry: base cell edge, deepest subdivision, and the count hysteresis band
const BASE_CELL := 128.0
const MAX_LEVEL := 2
const SPLIT_EDGE_COUNT := 64
const MERGE_EDGE_COUNT := 16
const MAX_OPS_PER_JOB := 2

# @AI:VAR content registry: base key -> subdivision level, base key -> edge parts inside
var _level: Dictionary[Vector2i, int] = {}
var _edges: Dictionary[Vector2i, int] = {}


# @AI:FN <=upload/mesh_sector_publisher.gd:clear ; forget every cell and level
func clear() -> void:
	_level.clear()
	_edges.clear()


# @AI:FN <=upload/mesh_sector_publisher.gd:index_part ; idempotent: an existing cell keeps its level
func add_cell(base_key: Vector2i) -> void:
	if not _level.has(base_key):
		_level[base_key] = 0
		_edges[base_key] = 0


# @AI:FN <=upload/mesh_sector_publisher.gd:unindex_part ; drop an empty cell, its level dies with it
func remove_cell(base_key: Vector2i) -> void:
	_level.erase(base_key)
	_edges.erase(base_key)


# @AI:FN @SPARE no caller; SectorLayer.has_cell is the one the builder probes
func has_cell(base_key: Vector2i) -> bool:
	return _level.has(base_key)


# @AI:FN <=road_mesh_builder._rebuild_visible_plan ; non-empty cells, insertion order
func cells() -> Array[Vector2i]:
	var keys: Array[Vector2i] = []
	for key in _level:
		var base_key: Vector2i = key
		keys.append(base_key)
	return keys


# @AI:FN @SPARE no caller; kept as the metric hook for the sector HUD
func cell_count() -> int:
	return _level.size()


# @AI:FN <=upload/mesh_sector_publisher.gd:index_part, unindex_part ; edge parts overlapping one cell
# @AI:INVARIANT never negative: a stale decrement must not fake an empty cell
func count_edge(base_key: Vector2i, amount := 1) -> void:
	var current := int(_edges.get(base_key, 0))
	_edges[base_key] = maxi(current + amount, 0)


# @AI:FN @SPARE no caller; clear() already drops the counts on an all=true job
func reset_counts() -> void:
	for key in _edges:
		_edges[key] = 0


# @AI:FN <=plan, leaf_size ; current subdivision level of one base cell
func level_of(base_key: Vector2i) -> int:
	return int(_level.get(base_key, 0))


# @AI:FN <=road_mesh_builder._chunk_size_for ; leaf edge length after subdivision, metres
func leaf_size(base_key: Vector2i) -> float:
	return BASE_CELL / float(1 << level_of(base_key))


# @AI:FN <=cell_aabb ; base cell footprint in world XZ
func cell_rect(base_key: Vector2i) -> Rect2:
	return Rect2(Vector2(base_key.x * BASE_CELL, base_key.y * BASE_CELL), Vector2(BASE_CELL, BASE_CELL))


# @AI:FN <=road_mesh_builder._rebuild_visible_plan ; whole base cell, flat box on y=0
func cell_aabb(base_key: Vector2i) -> AABB:
	var rect := cell_rect(base_key)
	return AABB(Vector3(rect.position.x, 0.0, rect.position.y), Vector3(BASE_CELL, 0.0, BASE_CELL))


# @AI:FN <=upload/mesh_sector_publisher.gd:index_part, base_cells_for ; cells under a box
# @AI:INVARIANT a 100m part straddling a boundary returns 2..4 keys, one per base cell
func covers(box: AABB) -> Array[Vector2i]:
	var keys: Array[Vector2i] = []
	if not box.position.is_finite() or not box.end.is_finite():
		return keys
	var x0 := floori(box.position.x / BASE_CELL)
	var x1 := floori(box.end.x / BASE_CELL)
	var z0 := floori(box.position.z / BASE_CELL)
	var z1 := floori(box.end.z / BASE_CELL)
	for x in range(x0, x1 + 1):
		for z in range(z0, z1 + 1):
			keys.append(Vector2i(x, z))
	return keys


# @AI:FN <=road_mesh_builder._finish_rebuild ; at most max_ops split / merge ops per job
# @AI:WHY hysteresis band: split above 64 parts, merge below 16, never between the two
# @AI:INVARIANT sorted keys: the picked cells must not change between identical jobs
func plan(max_ops: int = MAX_OPS_PER_JOB) -> Array[Dictionary]:
	var ops: Array[Dictionary] = []
	if max_ops <= 0:
		return ops
	var keys := cells()
	keys.sort_custom(_key_less)
	for key in keys:
		var base_key: Vector2i = key
		var level := level_of(base_key)
		var edges := int(_edges.get(base_key, 0))
		if level < MAX_LEVEL and edges > SPLIT_EDGE_COUNT:
			_level[base_key] = level + 1
			ops.append({"base": base_key, "level": level + 1})
		elif level > 0 and edges < MERGE_EDGE_COUNT:
			_level[base_key] = level - 1
			ops.append({"base": base_key, "level": level - 1})
		if ops.size() >= max_ops:
			break
	return ops


# @AI:FN <=plan sort_custom ; x-major then z, independent of dictionary order
func _key_less(a: Vector2i, b: Vector2i) -> bool:
	if a.x == b.x:
		return a.y < b.y
	return a.x < b.x
