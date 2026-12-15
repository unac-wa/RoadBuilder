class_name RoadSpatialIndex
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=xz_spatial_hash|deps=none|callers=road_mesh_builder.gd|risk=2
#@ai:tags=spatial.hash,index,pick,query
# @AI:INVARIANT cells are floor(xz / CELL_SIZE); y ignored, the network stays planar
# @AI:INVARIANT broad phase only: callers re-test every candidate against the exact polyline
# @AI:INVARIANT _edge_cells mirrors every bucket hit of one edge: remove() never scans the grid

const CELL_SIZE := 24.0

# @AI:VAR sanity cap: a non-finite or runaway segment must never rasterise millions of cells
const MAX_CELL_SPAN := 512

# @AI:VAR cell -> edge id set; the Dictionary value is used as a hash set
var _cells: Dictionary[Vector2i, Dictionary] = {}
# @AI:VAR edge id -> cell set, the reverse map that makes one edge removable in O(cells)
var _edge_cells: Dictionary[int, Dictionary] = {}


# @AI:FN <=context/mesh_context.gd:ensure_spatial ; drop every bucket
func clear() -> void:
	_cells.clear()
	_edge_cells.clear()


# @AI:FN <=context/mesh_context.gd:ensure_spatial ; rasterise one edge polyline, radius = face margin
# @AI:WHY per-edge dedup: 1m samples inside a 24m cell rewrite the same bucket dozens of times
# @AI:WHY reinsert first: an edited edge must not keep the cells of its previous polyline
func insert(edge_id: int, points: PackedVector3Array, radius: float) -> void:
	remove(edge_id)
	var seen: Dictionary[Vector2i, bool] = {}
	for i in range(points.size() - 1):
		var rect := _cell_rect(points[i], points[i + 1], radius)
		if rect.size.x <= 0:
			continue
		for cx in range(rect.position.x, rect.end.x):
			for cz in range(rect.position.y, rect.end.y):
				var key := Vector2i(cx, cz)
				if seen.has(key):
					continue
				seen[key] = true
				if _cells.has(key):
					_cells[key][edge_id] = true
				else:
					_cells[key] = {edge_id: true}
	_edge_cells[edge_id] = seen


# @AI:FN <=insert, context/mesh_context.gd:ensure_spatial ; drop one edge from every bucket it touched
func remove(edge_id: int) -> void:
	var cells: Dictionary = _edge_cells.get(edge_id, {})
	if cells.is_empty():
		return
	for key: Vector2i in cells:
		var bucket: Dictionary = _cells.get(key, {})
		bucket.erase(edge_id)
		if bucket.is_empty():
			_cells.erase(key)
	_edge_cells.erase(edge_id)


# @AI:FN <=RoadMeshBuilder.query_edges_near_segment, pick_edge_at ; candidate edge ids
# @AI:WHY point queries pass a == b: one cell scan, same code path as segments
func query_segment(a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
	var result: PackedInt32Array = []
	var rect := _cell_rect(a, b, margin)
	if rect.size.x <= 0:
		return result
	var found: Dictionary = {}
	for cx in range(rect.position.x, rect.end.x):
		for cz in range(rect.position.y, rect.end.y):
			var bucket: Dictionary = _cells.get(Vector2i(cx, cz), {})
			for eid in bucket:
				found[eid] = true
	for eid in found:
		result.append(eid)
	return result


# @AI:FN <=insert, query_segment ; covered cell rect, empty (size 0) on a rejected input
func _cell_rect(a: Vector3, b: Vector3, margin: float) -> Rect2i:
	if not _finite_flat(a) or not _finite_flat(b):
		return Rect2i()
	var lo := _cell_of(Vector2(minf(a.x, b.x) - margin, minf(a.z, b.z) - margin))
	var hi := _cell_of(Vector2(maxf(a.x, b.x) + margin, maxf(a.z, b.z) + margin))
	if absi(hi.x - lo.x) > MAX_CELL_SPAN or absi(hi.y - lo.y) > MAX_CELL_SPAN:
		return Rect2i()
	return Rect2i(lo, hi - lo + Vector2i.ONE)


# @AI:FN <=insert, query_segment ; grid cell holding a flat point
func _cell_of(p: Vector2) -> Vector2i:
	return Vector2i(floori(p.x / CELL_SIZE), floori(p.y / CELL_SIZE))


# @AI:FN <=insert, query_segment ; rejects NaN/INF inputs before they poison the cell range
func _finite_flat(p: Vector3) -> bool:
	return is_finite(p.x) and is_finite(p.z)
