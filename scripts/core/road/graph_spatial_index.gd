class_name GraphSpatialIndex
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=graph_spatial_index|deps=road_graph.gd|callers=road_graph.gd|risk=4
#@ai:tags=spatial,node,group,incremental,query,body.reach
# @AI:INVARIANT writes queue local ids; queries never rebuild the whole graph.
# @AI:INVARIANT insertion ranks preserve dictionary iteration ties after bucket deduplication.

class Buckets:
	const CELL_SIZE := 24.0
	const MAX_CELLS := 4096

	var cells: Dictionary[Vector2i, Dictionary] = {}
	var coverage: Dictionary[int, Rect2i] = {}
	var overflow: Dictionary[int, Rect2i] = {}
	var ranks: Dictionary[int, int] = {}
	var next_rank := 0


	func register(id: int) -> void:
		if not ranks.has(id):
			ranks[id] = next_rank
			next_rank += 1


	func remove(id: int, forget := false) -> void:
		if coverage.has(id):
			var rect: Rect2i = coverage[id]
			for x in range(rect.position.x, rect.end.x):
				for z in range(rect.position.y, rect.end.y):
					var key := Vector2i(x, z)
					cells[key].erase(id)
					if cells[key].is_empty():
						cells.erase(key)
			coverage.erase(id)
		overflow.erase(id)
		if forget:
			ranks.erase(id)


	func insert(id: int, point: Vector3, radius: float) -> void:
		register(id)
		remove(id)
		var rect := cell_rect(point, point, radius)
		if rect.get_area() > MAX_CELLS:
			overflow[id] = rect
			return
		coverage[id] = rect
		for x in range(rect.position.x, rect.end.x):
			for z in range(rect.position.y, rect.end.y):
				var key := Vector2i(x, z)
				if not cells.has(key):
					cells[key] = {}
				cells[key][id] = true


	func query(a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
		var rect := cell_rect(a, b, margin)
		if rect.size.x <= 0 or rect.size.y <= 0:
			return PackedInt32Array()
		if rect.get_area() == 1:
			return _query_cell(rect.position)
		var found: Dictionary[int, bool] = {}
		if rect.get_area() > MAX_CELLS:
			for key in cells:
				if rect.has_point(key):
					for id in cells[key]:
						found[id] = true
		else:
			for x in range(rect.position.x, rect.end.x):
				for z in range(rect.position.y, rect.end.y):
					var key := Vector2i(x, z)
					if not cells.has(key):
						continue
					for id in cells[key]:
						found[id] = true
		for id in overflow:
			if rect.intersects(overflow[id]):
				found[id] = true
		var ordered: Array = found.keys()
		if ordered.size() > 1:
			ordered.sort_custom(_rank_less)
		return PackedInt32Array(ordered)


	# @AI:FN <=query ; one-cell fast path: bucket ids need no dedup, overflow ids live in no bucket
	func _query_cell(key: Vector2i) -> PackedInt32Array:
		var ordered: Array = cells[key].keys() if cells.has(key) else []
		if not overflow.is_empty():
			var cell := Rect2i(key, Vector2i.ONE)
			for id in overflow:
				if cell.intersects(overflow[id]):
					ordered.append(id)
		if ordered.size() > 1:
			ordered.sort_custom(_rank_less)
		return PackedInt32Array(ordered)


	# @AI:FN <=query, _query_cell ; ascending insertion rank, mirrors dictionary iteration ties
	func _rank_less(a_id: int, b_id: int) -> bool:
		return ranks[a_id] < ranks[b_id]


	func cell_rect(a: Vector3, b: Vector3, margin: float) -> Rect2i:
		var low := Vector2i(floori((minf(a.x, b.x) - margin) / CELL_SIZE), floori((minf(a.z, b.z) - margin) / CELL_SIZE))
		var high := Vector2i(floori((maxf(a.x, b.x) + margin) / CELL_SIZE), floori((maxf(a.z, b.z) + margin) / CELL_SIZE))
		return Rect2i(low, high - low + Vector2i.ONE)


var _nodes := Buckets.new()
var _groups := Buckets.new()
var _dirty_nodes: Dictionary[int, bool] = {}
var _dirty_groups: Dictionary[int, bool] = {}


func clear() -> void:
	_nodes = Buckets.new()
	_groups = Buckets.new()
	_dirty_nodes.clear()
	_dirty_groups.clear()


func touch_node(graph: RoadGraph, nid: int) -> void:
	if graph.nodes.has(nid):
		_nodes.register(nid)
	_dirty_nodes[nid] = true
	var jid := graph.junction_of(nid)
	if jid >= 0:
		touch_group(jid)


func touch_group(jid: int) -> void:
	_groups.register(jid)
	_dirty_groups[jid] = true


func touch_edge(graph: RoadGraph, edge: RoadEdge) -> void:
	touch_node(graph, edge.a)
	touch_node(graph, edge.b)


# @AI:FN <=RoadGraph.rebuild ; explicit bulk restore only, never called by query.
func rebuild(graph: RoadGraph) -> void:
	clear()
	for nid in graph.nodes:
		touch_node(graph, nid)
	for jid in graph.junctions:
		touch_group(jid)


func query_nodes(graph: RoadGraph, a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
	_sync(graph)
	return _nodes.query(a, b, margin)


func query_groups(graph: RoadGraph, a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
	_sync(graph)
	return _groups.query(a, b, margin)


# @AI:WHY half widths live in coverage; changing capture_margin only expands the query.
func _sync(graph: RoadGraph) -> void:
	for nid in _dirty_nodes:
		if not graph.nodes.has(nid):
			_nodes.remove(nid, true)
			continue
		var half := 0.0
		if graph.degree(nid) >= 3:
			for eid in graph.incident_edges(nid):
				half = maxf(half, graph.edges[eid].width * 0.5)
		_nodes.insert(nid, graph.nodes[nid], half)
	_dirty_nodes.clear()
	for jid in _dirty_groups:
		var group := graph.junction_group(jid)
		if group == null:
			_groups.remove(jid, true)
			continue
		var half := 0.0
		for nid in group.members:
			for eid in graph.incident_edges(nid):
				half = maxf(half, graph.edges[eid].width * 0.5)
		_groups.insert(jid, group.center, half)
	_dirty_groups.clear()
