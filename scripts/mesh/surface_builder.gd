class_name SurfaceBuilder
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_accumulator|deps=none|callers=road_mesh_builder.gd|risk=3
#@ai:tags=mesh,surface.builder,vertex,triangle
# @AI:INVARIANT winding normalized so geo normal opposes requested normal; prevents backface artifacts
# @AI:INVARIANT uv = world-XZ / uv_scale (top) or edge-length/height (walls); stable under rebuild
# @AI:INVARIANT tangent buffer is 4 floats per vertex: xyz plus binormal sign
# @AI:HAZARD buffers are append-only: to change geometry, discard instance and rebuild layer

# @AI:VAR per-layer texel density: asphalt coarse, sidewalk medium, markings fine
const ASPHALT_UV_SCALE := 4.0
const SIDEWALK_UV_SCALE := 2.0
const MARKING_UV_SCALE := 1.0
const MIN_WALL_HEIGHT := 0.001

var uv_scale := ASPHALT_UV_SCALE

var _verts := PackedVector3Array()
var _normals := PackedVector3Array()
var _uvs := PackedVector2Array()
var _tangents := PackedFloat32Array()
var _indices := PackedInt32Array()


# @AI:BLOCK tags=mesh.accumulate,winding,uv
# @AI:FN <=road_mesh_builder.rebuild (SurfaceBuilder.new(scale))
func _init(scale: float = ASPHALT_UV_SCALE) -> void:
	uv_scale = scale


# @AI:FN @SPARE exported probe; current callers check the built mesh instead
func is_empty() -> bool:
	return _verts.is_empty()


# @AI:FN planar uv: XZ projection keeps texture continuous across swept quads
func _uv(p: Vector3) -> Vector2:
	return Vector2(p.x, p.z) / uv_scale


# @AI:FN <=hull/fillet flat polygons
func add_tri(a: Vector3, b: Vector3, c: Vector3, normal: Vector3) -> void:
	_append_tri(a, b, c, normal, _uv(a), _uv(b), _uv(c))


# @AI:FN <=all swept quads (asphalt/sidewalk/markings/tints/selection)
func add_quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, normal: Vector3) -> void:
	_append_tri(a, b, c, normal, _uv(a), _uv(b), _uv(c))
	_append_tri(a, c, d, normal, _uv(a), _uv(c), _uv(d))


# @AI:FN <=curb faces + corner outer walls
# @AI:INVARIANT p0/p1 are ground points; vertical span is 0..top; normal is caller-computed
func add_wall(p0: Vector3, p1: Vector3, top: float, normal: Vector3) -> void:
	var t0 := Vector3(p0.x, top, p0.z)
	var t1 := Vector3(p1.x, top, p1.z)
	var u_len := p0.distance_to(p1) / uv_scale
	var v_len := maxf(top, MIN_WALL_HEIGHT) / uv_scale
	_append_tri(p0, p1, t1, normal, Vector2(0.0, 0.0), Vector2(u_len, 0.0), Vector2(u_len, v_len))
	_append_tri(p0, t1, t0, normal, Vector2(0.0, 0.0), Vector2(u_len, v_len), Vector2(0.0, v_len))


# @AI:HAZARD single choke point for all triangles; do not append elsewhere
# @AI:WHY resize + index writes: three appends per buffer re-check capacity every call
func _append_tri(a: Vector3, b: Vector3, c: Vector3, normal: Vector3, ua: Vector2, ub: Vector2, uc: Vector2) -> void:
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
	# @AI:WHY tangents required by asphalt normal map; w = binormal sign for Godot
	var tangent := _tangent_from(a, b, c, ua, ub, uc, normal)
	_tangents.resize(next * 4)
	for offset in 3:
		var slot := (base + offset) * 4
		_tangents[slot] = tangent.x
		_tangents[slot + 1] = tangent.y
		_tangents[slot + 2] = tangent.z
		_tangents[slot + 3] = tangent.w
	_indices.resize(next)
	_indices[base] = base
	_indices[base + 1] = base + 1
	_indices[base + 2] = base + 2


# @AI:FN <=_append_tri ; flat uv frame per triangle, degenerate uv falls back to +X
static func _tangent_from(a: Vector3, b: Vector3, c: Vector3, ua: Vector2, ub: Vector2, uc: Vector2, normal: Vector3) -> Vector4:
	var edge1 := b - a
	var edge2 := c - a
	var du1 := ub.x - ua.x
	var dv1 := ub.y - ua.y
	var du2 := uc.x - ua.x
	var dv2 := uc.y - ua.y
	var det := du1 * dv2 - du2 * dv1
	if absf(det) < 1e-8:
		return Vector4(1.0, 0.0, 0.0, 1.0)
	var tangent := (edge1 * dv2 - edge2 * dv1).normalized()
	var binormal := (edge2 * du1 - edge1 * du2).normalized()
	var sign := 1.0
	if tangent.cross(binormal).dot(normal) < 0.0:
		sign = -1.0
	return Vector4(tangent.x, tangent.y, tangent.z, sign)


# @AI:FN <=road_mesh_builder._compose_layer ; concatenate another append-only surface
# @AI:INVARIANT indices stay sequential: every appended vertex indexes itself
func append_from(other: SurfaceBuilder) -> void:
	if other == null or other._verts.is_empty():
		return
	_verts.append_array(other._verts)
	_normals.append_array(other._normals)
	_uvs.append_array(other._uvs)
	_tangents.append_array(other._tangents)
	var base := _indices.size()
	var next := base + other._verts.size()
	for index in range(base, next):
		_indices.append(index)


# @AI:FN <=MeshLayer.upload ; empty buffers still return a mesh so callers can clear layers
func build(material: Material) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	if _verts.is_empty():
		return mesh
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _verts
	arrays[Mesh.ARRAY_NORMAL] = _normals
	arrays[Mesh.ARRAY_TEX_UV] = _uvs
	arrays[Mesh.ARRAY_TANGENT] = _tangents
	arrays[Mesh.ARRAY_INDEX] = _indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	if material != null:
		mesh.surface_set_material(0, material)
	return mesh
