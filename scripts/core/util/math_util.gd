class_name MathUtil
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=math_util|deps=none|callers=point_util.gd,curve_util.gd,curve_sample.gd,context/mesh_context.gd,paint/mesh_marks.gd,paint/mesh_node_paint.gd|risk=1
#@ai:tags=math,neighbor,smoothstep,negate,constant
# @AI:INVARIANT every entry point is static: the class is never instantiated
# @AI:INVARIANT negate_values mutates the argument; negated_values returns a copy

# @AI:VAR constant: reciprocal of ln(2); int(log(n) * INVERSE_LN2 + 0.5) == round(log2(n))
const INVERSE_LN2 := 1.4426950408889634

# @AI:VAR 2D 8-neighborhood offsets: 4 faces then 4 corners
const ADJOINING_OFFSET2D: Array[Vector2i] = [
	Vector2i(-1, 0), Vector2i(+1, 0),
	Vector2i(0, -1), Vector2i(0, +1),
	Vector2i(-1, -1), Vector2i(-1, +1),
	Vector2i(+1, -1), Vector2i(+1, +1),
]

# @AI:SPARE
# @AI:VAR 3D 26-neighborhood offsets: 6 faces, 12 edges, 8 corners
const ADJOINING_OFFSET3D: Array[Vector3i] = [
	Vector3i(-1, 0, 0), Vector3i(+1, 0, 0),
	Vector3i(0, -1, 0), Vector3i(0, +1, 0),
	Vector3i(0, 0, -1), Vector3i(0, 0, +1),
	Vector3i(-1, -1, 0), Vector3i(-1, +1, 0),
	Vector3i(+1, -1, 0), Vector3i(+1, +1, 0),
	Vector3i(-1, 0, -1), Vector3i(-1, 0, +1),
	Vector3i(+1, 0, -1), Vector3i(+1, 0, +1),
	Vector3i(0, -1, -1), Vector3i(0, -1, +1),
	Vector3i(0, +1, -1), Vector3i(0, +1, +1),
	Vector3i(-1, -1, -1), Vector3i(-1, -1, +1),
	Vector3i(-1, +1, -1), Vector3i(-1, +1, +1),
	Vector3i(+1, -1, -1), Vector3i(+1, -1, +1),
	Vector3i(+1, +1, -1), Vector3i(+1, +1, +1),
]


## cubic smoothstep ease(t) = t^2 * (3 - 2t), t in [0, 1]
static func smoothstep01(t: float) -> float:
	return smoothstep(0.0, 1.0, t)


# @AI:SPARE
## HAZARD mutates iterable in place
static func negate_values(iterable: Array) -> Array:
	var size := iterable.size()
	for i: int in range(size):
		iterable[i] = -iterable[i]
	return iterable


# @AI:SPARE
## copy version of negate_values
static func negated_values(iterable: Array) -> Array:
	var size := iterable.size()
	var result := [] as Array
	result.resize(size)
	for i: int in range(size):
		result[i] = -iterable[i]
	return result
