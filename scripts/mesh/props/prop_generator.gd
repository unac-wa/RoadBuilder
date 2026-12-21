class_name PropGenerator
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=prop_generator_base|deps=prop_context.gd,sidewalk_prop.gd|callers=tree_prop_generator.gd,sidewalk_prop_builder.gd|risk=2
#@ai:tags=prop,generator,base,scatter
# @AI:INVARIANT generate() never mutates the context or the settings record
# @AI:CONSTRAINT subclasses override kind(), generate() and the render hooks: mesh, material, lod, offset
# @AI:CONSTRAINT a null mesh_for/material_for means this family draws nothing here


# @AI:FN <=sidewalk_prop_builder._collect_props ; prop family this generator owns
func kind() -> int:
	return SidewalkProp.Kind.TREE


# @AI:FN =>tree_prop_generator.generate ; empty base implementation
func generate(_context: PropContext) -> Array[SidewalkProp]:
	var empty: Array[SidewalkProp] = []
	return empty


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; shared mesh per species and lod, null = nothing drawn
func mesh_for(_species: int, _lod: int) -> ArrayMesh:
	return null


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; one material shared by every instance, null = keep mesh materials
func material_for(_species: int, _lod := 0) -> Material:
	return null


# @AI:FN <=sidewalk_prop_builder._upload_cell ; true when this family has distinct meshes per lod
func supports_lod(_species: int) -> bool:
	return false


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; world space offset that puts the foot on the origin
func mesh_offset(_species: int, _lod: int) -> Vector3:
	return Vector3.ZERO


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; per instance uniform scale, 1.0 keeps the mesh size
func instance_scale(_species: int, _lod: int, _origin: Vector3) -> float:
	return 1.0


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; per instance albedo tint, white keeps the mesh colour
func instance_tint(_species: int, _origin: Vector3) -> Color:
	return Color.WHITE
