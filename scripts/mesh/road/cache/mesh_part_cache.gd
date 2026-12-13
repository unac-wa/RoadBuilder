class_name MeshPartCache
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_part_cache|deps=none|callers=road_mesh_state.gd,road_mesh_rebuild_pipeline.gd,road_mesh_task_merge.gd,road_mesh_builder.gd|risk=4
#@ai:tags=mesh,part.cache,surface.builder,rebuild,dirty.part
# @AI:INVARIANT pure data: no chain file, no RoadMeshBuilder reference, no function body
# @AI:INVARIANT a part dictionary is shared with the sector cell index: mutate it in place, never copy

# @AI:VAR true once the part cache mirrors the whole graph: incremental jobs are then safe
var ready := false

# @AI:VAR part cache: unchanged geometry survives every upload, only dirty parts are rebuilt
# @AI:SCHEMA edge_parts: eid:int -> (layer:String -> SurfaceBuilder)
var edge_parts: Dictionary[int, Dictionary] = {}
# @AI:SCHEMA node_parts: nid:int -> (layer:String -> SurfaceBuilder)
var node_parts: Dictionary[int, Dictionary] = {}
# @AI:SCHEMA crosswalk_parts: nid:int -> (layer:String -> SurfaceBuilder)
var crosswalk_parts: Dictionary[int, Dictionary] = {}
