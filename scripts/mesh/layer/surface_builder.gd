class_name SurfaceBuilder
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_accumulator|deps=point_util.gd|callers=road_mesh_builder.gd,mesh_layer.gd,sector_layer.gd|risk=3
#@ai:tags=mesh,surface.builder,vertex,triangle,bounds.minmax,buffer.reuse
# @AI:INVARIANT winding normalized so geo normal opposes requested normal; prevents backface artifacts
# @AI:INVARIANT unindexed triangles: no ARRAY_INDEX, vertex order IS the triangle order
# @AI:INVARIANT planar uv = (world-XZ - uv_origin) / uv_scale; wall and paint uv stay local
# @AI:INVARIANT paint quads carry band-local uv instead: x = 0..1 across the band, y = metres along
# @AI:INVARIANT _bounds accumulates the same expand/merge arithmetic as AABB, only allocation-free
# @AI:HAZARD buffers are append-only: to change geometry, discard instance and rebuild layer

# @AI:VAR per-layer texel density: asphalt coarse, sidewalk medium, markings fine
const ASPHALT_UV_SCALE := 4.0
const SIDEWALK_UV_SCALE := 2.0
const MARKING_UV_SCALE := 1.0
const MIN_WALL_HEIGHT := 0.001

var uv_scale := ASPHALT_UV_SCALE
# @AI:VAR uv base point, XZ metres: one chunk origin keeps float32 uv precise at 16km
var uv_origin := Vector2.ZERO

var _verts := PackedVector3Array()
var _normals := PackedVector3Array()
var _uvs := PackedVector2Array()
# @AI:VAR per-vertex uv kind: 1 = planar world projection (rebased on compose), 0 = local
var _uv_planar := PackedByteArray()
# @AI:VAR planar uv vertex count: lets append_from skip the per vertex shift for walls
var _planar_count := 0
# @AI:VAR geometry bounds, accumulated on append; drives the sector part index
var _bounds := AABB()
var _has_bounds := false
# @AI:VAR reused surface array: resizing it per upload allocated one array per chunk per frame
var _arrays: Array = []


# @AI:BLOCK tags=mesh.accumulate,winding,uv
# @AI:FN <=road_mesh_builder.rebuild (SurfaceBuilder.new(scale))
func _init(scale: float = ASPHALT_UV_SCALE) -> void:
	uv_scale = scale
	_arrays.resize(Mesh.ARRAY_MAX)


# @AI:FN <=road_mesh_builder._store_part, _index_part, _upload_chunk_cell, sector_layer.upload_cell ; empty parts never enter the cache
func is_empty() -> bool:
	return _verts.is_empty()


# @AI:FN planar uv: XZ projection keeps texture continuous across swept quads
func _uv(p: Vector3) -> Vector2:
	return (PointUtil.point_to_xz(p) - uv_origin) / uv_scale


# @AI:FN <=hull/fillet flat polygons
func add_tri(a: Vector3, b: Vector3, c: Vector3, normal: Vector3) -> void:
	_append_tri(a, b, c, normal, _uv(a), _uv(b), _uv(c))


# @AI:FN <=all swept quads (asphalt/sidewalk/markings/tints/selection)
# @AI:WHY shared corners are projected once: two triangles reuse the same uv
func add_quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, normal: Vector3) -> void:
	var ua := _uv(a)
	var ub := _uv(b)
	var uc := _uv(c)
	_append_tri(a, b, c, normal, ua, ub, uc)
	_append_tri(a, c, d, normal, ua, uc, _uv(d))


# @AI:FN <=_marking_quad, _add_stop_band, crosswalk stripes ; explicit band-local uv for paint bevels
func add_band_quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, normal: Vector3, ua: Vector2, ub: Vector2, uc: Vector2, ud: Vector2) -> void:
	_append_tri(a, b, c, normal, ua, ub, uc, false)
	_append_tri(a, c, d, normal, ua, uc, ud, false)


# @AI:FN <=curb faces + corner outer walls
# @AI:INVARIANT p0/p1 carry their own elevation; the wall spans p.y..p.y+top
# @AI:WHY wall uv is edge-length based, not world XZ: compose must never rebase it
func add_wall(p0: Vector3, p1: Vector3, top: float, normal: Vector3) -> void:
	var t0 := Vector3(p0.x, p0.y + top, p0.z)
	var t1 := Vector3(p1.x, p1.y + top, p1.z)
	var u_len := p0.distance_to(p1) / uv_scale
	var v_len := maxf(top, MIN_WALL_HEIGHT) / uv_scale
	_append_tri(p0, p1, t1, normal, Vector2(0.0, 0.0), Vector2(u_len, 0.0), Vector2(u_len, v_len), false)
	_append_tri(p0, t1, t0, normal, Vector2(0.0, 0.0), Vector2(u_len, v_len), Vector2(0.0, v_len), false)


# @AI:HAZARD single choke point for all triangles; do not append elsewhere
# @AI:WHY resize then index write: three appends per buffer re-check capacity every call
# @AI:WHY flip by write order: swapping three locals per backface cost more than two conditional picks
# @AI:VAR world_uv=false keeps band-local and wall uvs out of the chunk rebase
func _append_tri(a: Vector3, b: Vector3, c: Vector3, normal: Vector3, ua: Vector2, ub: Vector2, uc: Vector2, world_uv := true) -> void:
	# @AI:WHY double-sided material flips backface normals
	var flip := (b - a).cross(c - a).dot(normal) > 0.0
	var base := _verts.size()
	var next := base + 3
	_verts.resize(next)
	_verts[base] = a
	_verts[base + 1] = c if flip else b
	_verts[base + 2] = b if flip else c
	_normals.resize(next)
	_normals[base] = normal
	_normals[base + 1] = normal
	_normals[base + 2] = normal
	_uvs.resize(next)
	_uvs[base] = ua
	_uvs[base + 1] = uc if flip else ub
	_uvs[base + 2] = ub if flip else uc
	_uv_planar.resize(next)
	var flag := 1 if world_uv else 0
	_uv_planar[base] = flag
	_uv_planar[base + 1] = flag
	_uv_planar[base + 2] = flag
	if world_uv:
		_planar_count += 3
	# @AI:WHY inline min/max: AABB(a, ZERO) plus two expand plus one merge built four boxes per triangle
	# @AI:INVARIANT arithmetic mirrors expand_to/merge_with exactly: same float ops, no AABB allocation
	var lo := a.min(b)
	var tri_end := lo + (a.max(b) - lo)
	lo = lo.min(c)
	tri_end = tri_end.max(c)
	var tri_size := tri_end - lo
	if _has_bounds:
		var cur_end := _bounds.position + _bounds.size
		_bounds.position = _bounds.position.min(lo)
		_bounds.size = cur_end.max(lo + tri_size) - _bounds.position
	else:
		_bounds.position = lo
		_bounds.size = tri_size
		_has_bounds = true


# @AI:FN <=road_mesh_builder._compose_cell ; concatenate another append-only surface
# @AI:WHY no index buffer: every vertex already indexes itself, so an index array only cost a full copy
# @AI:VAR uv_shift: metres-of-origin / uv_scale; planar uvs drop it, local uvs stay untouched
func append_from(other: SurfaceBuilder, uv_shift := Vector2.ZERO) -> void:
	if other == null or other._verts.is_empty():
		return
	_verts.append_array(other._verts)
	_normals.append_array(other._normals)
	# @AI:WHY append then fix the tail in place: duplicating the whole uv buffer copied it twice
	# @AI:WHY pure-wall parts skip the tail walk: no planar vertex means no uv to rebase
	if not uv_shift.is_zero_approx() and other._planar_count > 0:
		var start := _uvs.size()
		_uvs.append_array(other._uvs)
		var flags := other._uv_planar
		var i := start
		var stop := start + flags.size()
		while i < stop:
			if flags[i - start] != 0:
				_uvs[i] = _uvs[i] - uv_shift
			i += 1
	else:
		_uvs.append_array(other._uvs)
	_uv_planar.append_array(other._uv_planar)
	# @AI:INVARIANT the planar counter follows the uv flags appended above
	_planar_count += other._planar_count
	if other._has_bounds:
		if _has_bounds:
			_bounds = _bounds.merge(other._bounds)
		else:
			_bounds = other._bounds
			_has_bounds = true


# @AI:FN <=road_mesh_builder._index_part ; flat world box of every vertex appended so far
func bounds() -> AABB:
	return _bounds


# @AI:FN <=road_mesh_builder._upload_chunk_cell, sector_layer.upload_cell ; empty buffers still return a mesh so callers can clear layers
func build(material: Material) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	build_into(mesh, material)
	return mesh


# @AI:FN <=build, MeshLayer.upload ; refill one existing mesh in place
# @AI:WHY clear then add: a fresh ArrayMesh per rebuild re-creates the Mesh RID and its surface
# @AI:CONSTRAINT empty buffers must still clear: callers rely on it to blank the layer
# @AI:SYNC mesh_layer.gd:upload
func build_into(mesh: ArrayMesh, material: Material) -> void:
	mesh.clear_surfaces()
	if _verts.is_empty():
		return
	# @AI:WHY reuse _arrays: a fresh array plus resize per upload churned one allocation per chunk
	_arrays[Mesh.ARRAY_VERTEX] = _verts
	_arrays[Mesh.ARRAY_NORMAL] = _normals
	_arrays[Mesh.ARRAY_TEX_UV] = _uvs
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _arrays)
	if material != null:
		mesh.surface_set_material(0, material)
