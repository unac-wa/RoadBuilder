class_name PropBucket
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=prop_bucket|deps=sidewalk_prop.gd|callers=sidewalk_prop_builder.gd|risk=1
#@ai:tags=prop,bucket,cell,species,batch
# @AI:INVARIANT one bucket per (cell, kind, species, lod): one MultiMesh instance per bucket
# @AI:INVARIANT cell is the 128m ground cell of the prop origin, never a node coordinate

# @AI:VAR bucket key halves: family first, species second, lod last
var cell := Vector2i.ZERO
var kind := SidewalkProp.Kind.TREE
var species := 0
var lod := 0

# @AI:VAR placements in world space
var transforms: Array[Transform3D] = []
