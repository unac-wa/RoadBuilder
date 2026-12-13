class_name MeshChunkMath
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_chunk_math|deps=sector_grid.gd|callers=road_mesh_builder.gd|risk=2
#@ai:tags=mesh,chunk,sector,mask,part.handle,batch,hermite,lod
# @AI:INVARIANT a chunk key is floor(world / chunk_size) on x and z
# @AI:INVARIANT a layer bit is its index inside LAYER_ORDER
# @AI:SYNC sector_lod.gd:LAYER_FULL ; layer names must match LAYER_ORDER below
const LAYER_ORDER: PackedStringArray = ["asphalt", "sidewalk", "white", "yellow", "orange", "bus", "bike", "median_green", "median_rail"]
const PART_KIND_SHIFT := 24


# @AI:FN <=upload/mesh_sector_publisher.gd:_mark_chunks_dirty, upload/mesh_lod_planner.gd:_rebuild_visible_plan ; chunk keys covering a world XZ rect
static func chunk_keys_in_rect(min_x: float, min_z: float, max_x: float, max_z: float, chunk_size: float) -> Array[Vector2i]:
	var keys: Array[Vector2i] = []
	var x0 := floori(min_x / chunk_size)
	var x1 := floori(max_x / chunk_size)
	var z0 := floori(min_z / chunk_size)
	var z1 := floori(max_z / chunk_size)
	for x in range(x0, x1 + 1):
		for z in range(z0, z1 + 1):
			keys.append(Vector2i(x, z))
	return keys


# @AI:FN <=road_mesh_builder.gd:_rebuild_visible_plan ; chunk keys one base cell covers at chunk_size
static func chunk_keys_of_cell(base_key: Vector2i, chunk_size: float) -> Array[Vector2i]:
	var x0 := float(base_key.x) * SectorGrid.BASE_CELL
	var z0 := float(base_key.y) * SectorGrid.BASE_CELL
	var last := SectorGrid.BASE_CELL - 0.001
	return chunk_keys_in_rect(x0, z0, x0 + last, z0 + last, chunk_size)


# @AI:FN <=upload/mesh_sector_publisher.gd:index_part, unindex_part, road_mesh_rebuild_pipeline.gd ; owner id packed with its kind, one int key
static func part_handle(kind: int, owner: int) -> int:
	return (kind << PART_KIND_SHIFT) | owner


# @AI:FN <=upload/mesh_lod_planner.gd:_apply_visibility, upload/mesh_sector_publisher.gd:_chunk_visible ; bit of one layer in the chunk mask
static func layer_bit(layer: String) -> int:
	var index := LAYER_ORDER.find(layer)
	if index < 0:
		return 0
	return 1 << index


# @AI:FN <=road_mesh_builder.gd:_rebuild_visible_plan ; chunk key holding one base cell at chunk_size
static func chunk_key_of(base_key: Vector2i, chunk_size: int) -> Vector2i:
	var edge := float(chunk_size)
	var x := float(base_key.x) * SectorGrid.BASE_CELL
	var z := float(base_key.y) * SectorGrid.BASE_CELL
	return Vector2i(floori(x / edge), floori(z / edge))


# @AI:FN <=road_mesh_builder.gd:_dispatch_mesh ; id list cut into fixed batches
static func split_ids(ids: PackedInt32Array, size: int) -> Array[PackedInt32Array]:
	var batches: Array[PackedInt32Array] = []
	var step := maxi(size, 1)
	var index := 0
	while index < ids.size():
		var last := mini(index + step, ids.size())
		batches.append(ids.slice(index, last))
		index = last
	return batches


# @AI:FN <=road_mesh_builder.gd:_apply_elevation ; cubic Hermite on one scalar
static func hermite_scalar(p0: float, p1: float, m0: float, m1: float, t: float) -> float:
	var t2 := t * t
	var t3 := t2 * t
	return (
		p0 * (2.0 * t3 - 3.0 * t2 + 1.0)
		+ m0 * (t3 - 2.0 * t2 + t)
		+ p1 * (-2.0 * t3 + 3.0 * t2)
		+ m1 * (t3 - t2)
	)
