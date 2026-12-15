class_name MeshSectorIndex
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_sector_index|deps=sector_grid.gd,sector_lod.gd|callers=context/mesh_job.gd,upload/mesh_sector_publisher.gd,upload/mesh_lod_planner.gd,job/mesh_pipeline.gd,job/mesh_dispatch.gd|risk=4
#@ai:tags=sector,chunk,index,lod,part.owner,owner.slot,chunk.tier
# @AI:INVARIANT pure data: no chain file, no RoadMeshBuilder reference, no SectorLayer ownership
# @AI:CONSTRAINT sector_layers stay in upload/mesh_sector_publisher.gd: uploading is not part data
# @AI:CONSTRAINT cell_tier stays here: the plan writes it, the publisher and the prop builder read it

# @AI:VAR sector plan: content-driven grid and its per-cell LOD tier table
var grid := SectorGrid.new()
var lod := SectorLod.new()


# @AI:VAR sector part index: one record per owner, values are the cached part dictionaries
# @AI:SCHEMA cell_index: base:Vector2i -> (handle:int -> (layer:String -> SurfaceBuilder))
# @AI:SCHEMA part_cells: handle:int -> Array[Vector2i] ; part_aabb: handle:int -> AABB
var cell_index: Dictionary[Vector2i, Dictionary] = {}
var part_cells: Dictionary[int, Array] = {}
var part_aabb: Dictionary[int, AABB] = {}


# @AI:VAR drawing ownership: the 32m slot of each part, the only chunk that may compose it
# @AI:SCHEMA part_slot: handle:int -> Vector2i ; kept apart from part_cells, pick reads those
var part_slot: Dictionary[int, Vector2i] = {}


# @AI:VAR layer bit mask of every indexed part: handle:int -> mask over MeshChunkMath.LAYER_ORDER
# @AI:WHY mask: a drop or an update invalidates exactly the layers it owned, not the whole chunk
# @AI:SYNC upload/mesh_sector_publisher.gd:_drop_part, _index_cells ; written there only
var part_layers: Dictionary[int, int] = {}


# @AI:VAR tier of every base cell: the plan writes it, visibility and the overlay pass read it
var cell_tier: Dictionary[Vector2i, int] = {}
