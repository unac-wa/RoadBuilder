class_name RoadSpatialIndex
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=xz_spatial_hash|deps=none|callers=road_mesh_builder.gd|risk=2
#@ai:tags=spatial.hash,index,pick,query
# @AI:INVARIANT cells are floor(xz / CELL_SIZE); y ignored, the network stays planar
# @AI:INVARIANT broad phase only: callers re-test every candidate against the exact polyline

const CELL_SIZE := 24.0

# @AI:VAR sanity cap: a non-finite or runaway segment must never rasterise millions of cells
const MAX_CELL_SPAN := 512

# @AI:VAR cell -> edge id set; the Dictionary value is used as a hash set
var _cells: Dictionary[Vector2i, Dictionary] = {}


# @AI:FN <=RoadMeshBuilder._ensure_spatial ; drop every bucket
func clear() -> void:
	_cells.clear()


# @AI:FN <=RoadMeshBuilder._ensure_spatial ; rasterise one edge polyline, radius = face margin
func insert(edge_id: int, points: PackedVector3Array, radius: float) -> void:
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		if not _finite_flat(a) or not _finite_flat(b):
			continue
		var lo := _cell_of(Vector2(minf(a.x, b.x) - radius, minf(a.z, b.z) - radius))
		var hi := _cell_of(Vector2(maxf(a.x, b.x) + radius, maxf(a.z, b.z) + radius))
		if absi(hi.x - lo.x) > MAX_CELL_SPAN or absi(hi.y - lo.y) > MAX_CELL_SPAN:
			continue
		for cx in range(lo.x, hi.x + 1):
			for cz in range(lo.y, hi.y + 1):
				var key := Vector2i(cx, cz)
				var bucket: Dictionary = _cells.get(key, {})
				bucket[edge_id] = true
				_cells[key] = bucket


# @AI:FN <=RoadMeshBuilder.query_edges_near_segment, pick_edge_at ; candidate edge ids
# @AI:WHY point queries pass a == b: one cell scan, same code path as segments
func query_segment(a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
	var result: PackedInt32Array = []
	if not _finite_flat(a) or not _finite_flat(b):
		return result
	var lo := _cell_of(Vector2(minf(a.x, b.x) - margin, minf(a.z, b.z) - margin))
	var hi := _cell_of(Vector2(maxf(a.x, b.x) + margin, maxf(a.z, b.z) + margin))
	if absi(hi.x - lo.x) > MAX_CELL_SPAN or absi(hi.y - lo.y) > MAX_CELL_SPAN:
		return result
	var found: Dictionary = {}
	for cx in range(lo.x, hi.x + 1):
		for cz in range(lo.y, hi.y + 1):
			var bucket: Dictionary = _cells.get(Vector2i(cx, cz), {})
			for eid in bucket:
				found[eid] = true
	for eid in found:
		result.append(eid)
	return result


# @AI:FN <=insert, query_segment ; grid cell holding a flat point
func _cell_of(p: Vector2) -> Vector2i:
	return Vector2i(floori(p.x / CELL_SIZE), floori(p.y / CELL_SIZE))


# @AI:FN <=insert, query_segment ; rejects NaN/INF inputs before they poison the cell range
func _finite_flat(p: Vector3) -> bool:
	return is_finite(p.x) and is_finite(p.z)
