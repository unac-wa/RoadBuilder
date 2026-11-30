class_name PropGenerator
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=prop_generator_base|deps=prop_context.gd,sidewalk_prop.gd|callers=tree_prop_generator.gd,sidewalk_prop_builder.gd|risk=2
#@ai:tags=prop,generator,base,scatter
# @AI:INVARIANT generate() never mutates the context or the settings record
# @AI:CONSTRAINT subclasses override kind(), generate() and the two render hooks
# @AI:CONSTRAINT a null mesh_for/material_for means this family draws nothing here


# @AI:FN <=sidewalk_prop_builder._collect_props ; prop family this generator owns
func kind() -> int:
	return SidewalkProp.Kind.TREE


# @AI:FN =>tree_prop_generator.generate ; empty base implementation
func generate(_context: PropContext) -> Array[SidewalkProp]:
	var empty: Array[SidewalkProp] = []
	return empty


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; shared mesh per species, null = nothing drawn
func mesh_for(_species: int) -> ArrayMesh:
	return null


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; one material shared by every instance
func material_for() -> Material:
	return null
