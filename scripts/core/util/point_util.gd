class_name PointUtil
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=point_util|deps=math_util.gd|callers=curve_util.gd,mesh_util.gd,road_geometry.gd,road_topology.gd,surface_builder.gd,road_mesh_base.gd,junction_hull.gd,main.gd|risk=1
#@ai:tags=point,aabb,center,cluster,project,simplify
# @AI:INVARIANT every entry point is static: the class is never instantiated
# @AI:INVARIANT 3D <-> 2D conversion always drops/restores y (xz plane)
# @AI:INVARIANT SPARE marks an entry point no project file calls yet

# @AI:BLOCK tags=point,aabb,center


## axis aligned bounds of a 2D point cloud; empty input -> Rect2(INF, ZERO)
static func compute_aabb_2d(points: PackedVector2Array) -> Rect2:
	if points.is_empty():
		return Rect2(Vector2.INF, Vector2.ZERO)
	var min_x := +INF
	var max_x := -INF
	var min_y := +INF
	var max_y := -INF
	for p: Vector2 in points:
		if p.x < min_x: min_x = p.x
		if p.x > max_x: max_x = p.x
		if p.y < min_y: min_y = p.y
		if p.y > max_y: max_y = p.y
	return Rect2(min_x, min_y, max_x - min_x, max_y - min_y)


# @AI:SPARE
## geometric center: arithmetic mean of the cloud
static func geom_center_2d(points: PackedVector2Array) -> Vector2:
	var point_count := points.size()
	assert(point_count > 0, "point cloud is empty")
	var accum := Vector2.ZERO
	for point: Vector2 in points:
		accum += point
	return accum / point_count


# @AI:SPARE
## robust center: per-axis median, immune to outlier/duplicate samples
static func median_center_2d(points: PackedVector2Array) -> Vector2:
	if points.is_empty():
		return Vector2.ZERO
	var xs := PackedFloat32Array()
	var ys := PackedFloat32Array()
	xs.resize(points.size())
	ys.resize(points.size())
	for i: int in points.size():
		xs[i] = points[i].x
		ys[i] = points[i].y
	xs.sort()
	ys.sort()
	var mid := points.size() >> 1
	return Vector2(xs[mid], ys[mid])


# @AI:BLOCK tags=point,cluster,hash
# @AI:SPARE
## grid-hash + BFS grouping: samples closer than threshold end up in one group
static func group_by_distance(points: PackedVector2Array, threshold: float) -> Array[PackedVector2Array]:
	assert(threshold > 0.0, "threshold must be positive")
	var groups := [] as Array[PackedVector2Array]
	var grids := {} as Dictionary[Vector2i, PackedVector2Array]
	var visited := {} as Dictionary[Vector2i, bool]
	for point: Vector2 in points:
		var key := Vector2i(floori(point.x / threshold), floori(point.y / threshold))
		var bucket: PackedVector2Array = grids.get(key, PackedVector2Array())
		bucket.append(point)
		grids[key] = bucket
	for key: Vector2i in grids.keys():
		if visited.has(key):
			continue
		var group := PackedVector2Array()
		var stack := [key] as Array[Vector2i]
		visited[key] = true
		while not stack.is_empty():
			var cur_key: Vector2i = stack.pop_back()
			group.append_array(grids[cur_key])
			for offset: Vector2i in MathUtil.ADJOINING_OFFSET2D:
				var neighbor_key := cur_key + offset
				if not grids.has(neighbor_key) or visited.has(neighbor_key):
					continue
				stack.append(neighbor_key)
				visited[neighbor_key] = true
		if not group.is_empty():
			groups.append(group)
	return groups


# @AI:BLOCK tags=point,project
## Vector3 xz projection of a whole cloud
static func to_xz(points: PackedVector3Array) -> PackedVector2Array:
	var point_count := points.size()
	var result := PackedVector2Array()
	result.resize(point_count)
	for i: int in range(point_count):
		result[i] = Vector2(points[i].x, points[i].z)
	return result


## single Vector3 xz projection
static func point_to_xz(point: Vector3) -> Vector2:
	return Vector2(point.x, point.z)


# @AI:SPARE
## 2D -> 3D at a fixed height
static func to_3d(points: PackedVector2Array, height := 0.0) -> PackedVector3Array:
	var point_count := points.size()
	var result := PackedVector3Array()
	result.resize(point_count)
	for i: int in range(point_count):
		result[i] = Vector3(points[i].x, height, points[i].y)
	return result


# @AI:BLOCK tags=point,simplify,rdp
# @AI:SPARE
## Ramer-Douglas-Peucker on an iterative stack; endpoints are always kept
## @AI:WHY stack instead of recursion: long polylines would overflow the call stack
static func simplify_polyline_2d(points: PackedVector2Array, tol: float) -> PackedVector2Array:
	var point_count := points.size()
	if point_count <= 3 or tol <= 0.0:
		return points.duplicate()
	var keep := PackedByteArray()
	keep.resize(point_count)
	keep[0] = 1
	keep[point_count - 1] = 1
	var stack := [[0, point_count - 1]] as Array[Array]
	while not stack.is_empty():
		var seg: Array = stack.pop_back()
		var s: int = seg[0]
		var e: int = seg[1]
		var a := points[s]
		var b := points[e]
		var seg_len := a.distance_to(b)
		var max_d := 0.0
		var max_i := -1
		for k: int in range(s + 1, e):
			var d := 0.0
			if seg_len <= 1e-6:
				d = points[k].distance_to(a)
			else:
				var t := (points[k] - a).dot(b - a) / (seg_len * seg_len)
				d = points[k].distance_to(a.lerp(b, clampf(t, 0.0, 1.0)))
			if d > max_d:
				max_d = d
				max_i = k
		if max_i >= 0 and max_d > tol:
			keep[max_i] = 1
			stack.push_back([s, max_i])
			stack.push_back([max_i, e])
	var result := PackedVector2Array()
	for i: int in point_count:
		if keep[i]:
			result.append(points[i])
	return result
