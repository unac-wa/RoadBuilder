class_name SidewalkProp
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sidewalk_prop_record|deps=none|callers=prop_generator.gd,tree_prop_generator.gd,sidewalk_prop_builder.gd|risk=2
#@ai:tags=prop,tree,instance,transform
# @AI:INVARIANT transform maps the prop's local origin (base at y=0) into world space
# @AI:INVARIANT one instance per placed object: generated every rebuild, never cached

# @AI:VAR prop families: more kinds arrive as new generators
enum Kind {
	TREE,
}

# @AI:VAR kind id, species of PropSideSettings.Species, world placement
var kind: int = Kind.TREE
var species := 0
var transform := Transform3D.IDENTITY
