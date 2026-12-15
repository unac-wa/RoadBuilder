class_name PropBucket
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=prop_bucket|deps=sidewalk_prop.gd|callers=sidewalk_prop_builder.gd|risk=2
#@ai:tags=prop,bucket,cell,species,batch,packed.column
# @AI:INVARIANT one bucket per (cell, kind, species, lod): one MultiMesh instance per bucket
# @AI:INVARIANT cell is the 128m ground cell of the prop origin, never a node coordinate
# @AI:INVARIANT data is one flat run of 12 floats per instance, index aligned with tints
# @AI:INVARIANT the instance scale is baked into the basis at add(): origin stays the ground anchor
# @AI:SCHEMA data: 3 matrix rows of 4 floats = row0 + origin.x, row1 + origin.y, row2 + origin.z
# @AI:WHY packed: one PackedFloat32Array uploads through MultiMesh.buffer, an Array[Transform3D]
# needs one script call per instance

const FLOATS_PER_TRANSFORM := 12

# @AI:VAR bucket key: family first, species second, lod last
var cell := Vector2i.ZERO
var kind := SidewalkProp.Kind.TREE
var species := 0
var lod := 0

# @AI:VAR placements in world space, 12 floats each
var data := PackedFloat32Array()
# @AI:VAR per instance albedo tint, white means keep the mesh colour
var tints := PackedColorArray()


# @AI:FN <=sidewalk_prop_builder._bucket_for, _upload_bucket ; instances stored in this bucket
func instance_count() -> int:
	return data.size() / FLOATS_PER_TRANSFORM


# @AI:FN <=sidewalk_prop_builder._collect_props ; append one placement, scale baked in, tint kept apart
# @AI:INVARIANT MultiMesh.buffer reads each 4 float run as a matrix ROW: a column run renders the transpose,
# @AI:INVARIANT which yaws every tree the wrong way and throws the origin shift of the builder off the trunk
func add(place: Transform3D, scale: float, tint: Color) -> void:
	var basis := place.basis
	if not is_equal_approx(scale, 1.0) and is_finite(scale) and scale > 0.0:
		basis = basis.scaled(Vector3.ONE * scale)
	var origin := place.origin
	var base := data.size()
	data.resize(base + FLOATS_PER_TRANSFORM)
	data[base] = basis[0][0]
	data[base + 1] = basis[1][0]
	data[base + 2] = basis[2][0]
	data[base + 3] = origin.x
	data[base + 4] = basis[0][1]
	data[base + 5] = basis[1][1]
	data[base + 6] = basis[2][1]
	data[base + 7] = origin.y
	data[base + 8] = basis[0][2]
	data[base + 9] = basis[1][2]
	data[base + 10] = basis[2][2]
	data[base + 11] = origin.z
	tints.append(tint)


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; one placement back as a Transform3D
# @AI:INVARIANT rebuilds the basis from the stored rows: column i reads one component of every row
func transform_at(index: int) -> Transform3D:
	var base := index * FLOATS_PER_TRANSFORM
	if base < 0 or base + FLOATS_PER_TRANSFORM > data.size():
		return Transform3D.IDENTITY
	var basis := Basis(
		Vector3(data[base], data[base + 4], data[base + 8]),
		Vector3(data[base + 1], data[base + 5], data[base + 9]),
		Vector3(data[base + 2], data[base + 6], data[base + 10]))
	return Transform3D(basis, Vector3(data[base + 3], data[base + 7], data[base + 11]))
