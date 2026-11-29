class_name SurfaceBuilder
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_accumulator|deps=none|callers=road_mesh_builder.gd,mesh_layer.gd,sector_layer.gd|risk=3
#@ai:tags=mesh,surface.builder,vertex,triangle
# @AI:INVARIANT winding normalized so geo normal opposes requested normal; prevents backface artifacts
# @AI:INVARIANT unindexed triangles: no ARRAY_INDEX, vertex order IS the triangle order
# @AI:INVARIANT planar uv = (world-XZ - uv_origin) / uv_scale; wall and paint uv stay local
# @AI:INVARIANT paint quads carry band-local uv instead: x = 0..1 across the band, y = metres along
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
# @AI:VAR geometry bounds, accumulated on append; drives the sector part index
var _bounds := AABB()
var _has_bounds := false


# @AI:BLOCK tags=mesh.accumulate,winding,uv
# @AI:FN <=road_mesh_builder.rebuild (SurfaceBuilder.new(scale))
func _init(scale: float = ASPHALT_UV_SCALE) -> void:
	uv_scale = scale


# @AI:FN <=road_mesh_builder._store_part, _index_part, _upload_chunk_cell, sector_layer.upload_cell ; empty parts never enter the cache
func is_empty() -> bool:
	return _verts.is_empty()


# @AI:FN planar uv: XZ projection keeps texture continuous across swept quads
func _uv(p: Vector3) -> Vector2:
	return (Vector2(p.x, p.z) - uv_origin) / uv_scale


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
# @AI:INVARIANT p0/p1 are ground points; vertical span is 0..top; normal is caller-computed
# @AI:WHY wall uv is edge-length based, not world XZ: compose must never rebase it
func add_wall(p0: Vector3, p1: Vector3, top: float, normal: Vector3) -> void:
	var t0 := Vector3(p0.x, top, p0.z)
	var t1 := Vector3(p1.x, top, p1.z)
	var u_len := p0.distance_to(p1) / uv_scale
	var v_len := maxf(top, MIN_WALL_HEIGHT) / uv_scale
	_append_tri(p0, p1, t1, normal, Vector2(0.0, 0.0), Vector2(u_len, 0.0), Vector2(u_len, v_len), false)
	_append_tri(p0, t1, t0, normal, Vector2(0.0, 0.0), Vector2(u_len, v_len), Vector2(0.0, v_len), false)


# @AI:HAZARD single choke point for all triangles; do not append elsewhere
# @AI:WHY resize then index write: three appends per buffer re-check capacity every call
# @AI:VAR world_uv=false keeps band-local and wall uvs out of the chunk rebase
func _append_tri(a: Vector3, b: Vector3, c: Vector3, normal: Vector3, ua: Vector2, ub: Vector2, uc: Vector2, world_uv := true) -> void:
	# @AI:WHY double-sided material flips backface normals
	var geo := (b - a).cross(c - a)
	if geo.dot(normal) > 0.0:
		var temp := b
		b = c
		c = temp
		var temp_uv := ub
		ub = uc
		uc = temp_uv
	var base := _verts.size()
	var next := base + 3
	_verts.resize(next)
	_verts[base] = a
	_verts[base + 1] = b
	_verts[base + 2] = c
	_normals.resize(next)
	_normals[base] = normal
	_normals[base + 1] = normal
	_normals[base + 2] = normal
	_uvs.resize(next)
	_uvs[base] = ua
	_uvs[base + 1] = ub
	_uvs[base + 2] = uc
	_uv_planar.resize(next)
	var flag := 1 if world_uv else 0
	_uv_planar[base] = flag
	_uv_planar[base + 1] = flag
	_uv_planar[base + 2] = flag
	var tri_box := AABB(a, Vector3.ZERO)
	tri_box = tri_box.expand(b)
	tri_box = tri_box.expand(c)
	if _has_bounds:
		_bounds = _bounds.merge(tri_box)
	else:
		_bounds = tri_box
		_has_bounds = true


# @AI:FN <=road_mesh_builder._compose_cell ; concatenate another append-only surface
# @AI:WHY no index buffer: every vertex already indexes itself, so an index array only cost a full copy
# @AI:VAR uv_shift: metres-of-origin / uv_scale; planar uvs drop it, local uvs stay untouched
func append_from(other: SurfaceBuilder, uv_shift := Vector2.ZERO) -> void:
	if other == null or other._verts.is_empty():
		return
	_verts.append_array(other._verts)
	_normals.append_array(other._normals)
	if uv_shift.is_zero_approx():
		_uvs.append_array(other._uvs)
	else:
		var shifted := other._uvs.duplicate()
		for i in shifted.size():
			if other._uv_planar[i] != 0:
				shifted[i] -= uv_shift
		_uvs.append_array(shifted)
	_uv_planar.append_array(other._uv_planar)
	if other._has_bounds:
		if _has_bounds:
			_bounds = _bounds.merge(other._bounds)
		else:
			_bounds = other._bounds
			_has_bounds = true


# @AI:FN <=road_mesh_builder._index_part ; flat world box of every vertex appended so far
func bounds() -> AABB:
	return _bounds


# @AI:FN <=MeshLayer.upload, sector_layer.upload_cell ; empty buffers still return a mesh so callers can clear layers
func build(material: Material) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	if _verts.is_empty():
		return mesh
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _verts
	arrays[Mesh.ARRAY_NORMAL] = _normals
	arrays[Mesh.ARRAY_TEX_UV] = _uvs
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	if material != null:
		mesh.surface_set_material(0, material)
	return mesh
