class_name MeshSectorPublisher
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_sector_publisher|deps=cache/mesh_part_cache.gd,cache/mesh_sector_index.gd,sector_grid.gd,sector_layer.gd,surface_builder.gd,geometry/mesh_chunk_math.gd|callers=context/mesh_job.gd,job/mesh_pipeline.gd,job/mesh_dispatch.gd,upload/mesh_lod_planner.gd,road_mesh_builder.gd|risk=5
#@ai:tags=sector,chunk,index,upload,compose,part.cache,dirty.set,dirty.layer,owner.slot,dirty.chunk,part.update,layer.mask
# @AI:INVARIANT one part is drawn by one chunk: the chunk holding its owner slot, never its 2..4 cells
# @AI:INVARIANT no chain type here: parts, sector index and sector layers are injected by the facade
# @AI:INVARIANT the visible plan travels as a read only parameter: the planner owns that table
# @AI:INVARIANT every chunk invalidation carries a layer mask: a layer uploads a chunk only when its bit is set
# @AI:INVARIANT every part write keeps the cache store paired with index_part: the index owns the coverage

# @AI:VAR chunk plane: every size is a power of two multiple of OWNER_SLOT
# @AI:SYNC context/mesh_job.gd:SECTOR_SIZES ; value list defined there only
const SECTOR_SIZES: Array[int] = [32, 64, 128, 256, 512]
# @AI:SYNC context/mesh_job.gd:OWNER_SLOT ; value defined there only
const OWNER_SLOT := 32

# @AI:VAR resumable base pass: asphalt and sidewalk upload before the marking rows
# @AI:SYNC context/mesh_job.gd:UPLOAD_BASE_LAYERS ; value defined there only
const UPLOAD_BASE_LAYERS: PackedStringArray = ["asphalt", "sidewalk"]
# @AI:SYNC context/mesh_job.gd:LAYER_ASPHALT ; value defined there only
const LAYER_ASPHALT := "asphalt"
# @AI:SYNC context/mesh_job.gd:LAYER_SIDEWALK ; value defined there only
const LAYER_SIDEWALK := "sidewalk"

# @AI:VAR part handle kind: an edge part is the only kind that counts against the grid cell
# @AI:SYNC context/mesh_job.gd:PART_EDGE ; value defined there only
const PART_EDGE := 0
# @AI:SYNC geometry/mesh_chunk_math.gd:PART_KIND_SHIFT ; value defined there only
const PART_KIND_SHIFT := MeshChunkMath.PART_KIND_SHIFT
# @AI:SYNC geometry/mesh_chunk_math.gd:LAYER_ORDER ; bit index of a layer inside the mask
const LAYER_ORDER: PackedStringArray = MeshChunkMath.LAYER_ORDER
# @AI:SYNC context/mesh_job.gd:PERF_SPIKE ; enable both to keep the chunk probes
const PERF_SPIKE := false


# @AI:VAR injected: shared part table, sector index and the nine pooled chunk layers
var parts: MeshPartCache = null
var sector_index: MeshSectorIndex = null
# @AI:SCHEMA sector_layers: layer:String -> SectorLayer ; assigned by road_mesh_builder.setup
var sector_layers: Dictionary[String, SectorLayer] = {}

# @AI:VAR upload gating: layers touched by this job, erased one by one as they upload
var dirty_layers: Dictionary[String, bool] = {}
# @AI:VAR chunk invalidation: chunk key -> bit mask of the layers that must be recomposed
# @AI:SCHEMA dirty_chunk_layers: Vector3i(size, key.x, key.y) -> mask over MeshChunkMath.LAYER_ORDER
# @AI:WHY mask: a paint job keeps the asphalt mesh of every chunk it touches
var dirty_chunk_layers: Dictionary[Vector3i, int] = {}
var upload_usec := 0
# @AI:VAR slice deadline of the running rebuild: written by the pipeline each step
var budget_deadline := 0

# @AI:VAR resumable chunk upload: one layer may own hundreds of chunks across frames
var _upload_layer_name := ""
var _upload_chunk_keys: Array[Vector3i] = []
var _upload_cursor := 0
var _upload_base_cursor := 0


# @AI:FN <=road_mesh_builder.setup ; one time wiring, no chain reference is kept
func setup(part_cache: MeshPartCache, index: MeshSectorIndex) -> void:
	parts = part_cache
	sector_index = index


# @AI:FN <=job/mesh_pipeline.gd:_begin_rebuild, _finish_rebuild ; job scope drops the cursors
# @AI:WHY reset: a leftover chunk list would upload keys of the previous job
func reset_cursors() -> void:
	_upload_layer_name = ""
	_upload_chunk_keys.clear()
	_upload_cursor = 0
	_upload_base_cursor = 0


# @AI:FN <=job/mesh_pipeline.gd:_prepare_scope, _begin_rebuild ; gate every layer of one bit mask
# @AI:INVARIANT the gate alone uploads nothing: a layer still needs its bit in dirty_chunk_layers
func mark_dirty_mask(mask: int) -> void:
	_mark_layers(mask)


# @AI:FN <=mark_dirty_mask, _mark_chunks_dirty ; string gate rows of one bit mask
func _mark_layers(mask: int) -> void:
	for index in LAYER_ORDER.size():
		if (mask & (1 << index)) != 0:
			dirty_layers[LAYER_ORDER[index]] = true


# @AI:FN <=job/mesh_pipeline.gd:_finish_rebuild ; a finished job drops its whole invalidation set
# @AI:WHY kept by the caller: a part dropped at finish still needs one more upload pass
func reset_dirty() -> void:
	dirty_layers.clear()
	dirty_chunk_layers.clear()


# @AI:BLOCK tags=sector,chunk,index,lod,upload,prop.bridge
# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; one name for the shared 128m cell grid
# @AI:WHY query per cell: props bucket on the same grid, two independent cull paths would disagree
func is_cell_visible(cell: Vector2i) -> bool:
	return sector_index.cell_tier.has(cell)


# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; false until the first plan exists
# @AI:WHY guard: without a plan every cell would read as hidden and every tree would vanish
func has_visible_plan() -> bool:
	return not sector_index.cell_tier.is_empty()


# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; plan keys as a list, caller must not mutate
# @AI:WHY list: the prop builder walks visible cells once per refresh instead of probing per cache entry
func visible_cells() -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	for cell: Vector2i in sector_index.cell_tier:
		cells.append(cell)
	return cells


# @AI:BLOCK tags=part.index,part.update,coverage,layer.mask
# @AI:SCHEMA PartUpdate: handle:int ; old_cells:Array[Vector2i] ; new_cells:Array[Vector2i] ; layers:int
# @AI:WHY record: every part write returns the cells and the layers it invalidated, so the caller
# never has to guess which chunk meshes went stale
class PartUpdate:
	var handle := -1
	var old_cells: Array[Vector2i] = []
	var new_cells: Array[Vector2i] = []
	var layers := 0


# @AI:FN <=job/mesh_dispatch.gd:_merge_edge_result, _merge_node_result, _merge_paint_parts
# @AI:VAR changed_layers: bit mask of the layers this write touched, 0 = old row union new row
# @AI:INVARIANT the parts dictionary is shared with parts.edge_parts/parts.node_parts/parts.crosswalk_parts: no copy lives here
# @AI:CONSTRAINT every *_parts write point must call index_part right after the store: an unindexed
# part never reaches _compose_cell, which is why the zebra layer drew nothing until it was indexed
# @AI:WHY two records: sector_index.part_cells keeps every crossed cell for pick and for the split heuristic,
# sector_index.part_slot alone decides which chunk composes the part
func index_part(kind: int, owner: int, layer_parts: Dictionary, changed_layers := 0) -> PartUpdate:
	var handle := MeshChunkMath.part_handle(kind, owner)
	var update := _drop_part(handle, changed_layers)
	var layers := update.layers | _part_layer_mask(layer_parts)
	if changed_layers != 0:
		layers &= changed_layers
	update.layers = layers
	update.new_cells = _index_cells(kind, handle, layer_parts)
	_mark_chunks_dirty(_parts_box(layer_parts, layers), layers)
	return update


# @AI:FN <=index_part ; cell buckets, owner slot and layer mask of one part, an empty row only clears
func _index_cells(kind: int, handle: int, layer_parts: Dictionary) -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	if layer_parts.is_empty():
		return cells
	var box := _parts_box(layer_parts, 0)
	if box.size == Vector3.ZERO:
		return cells
	cells = sector_index.grid.covers(box)
	if cells.is_empty():
		return cells
	for base_key in cells:
		sector_index.grid.add_cell(base_key)
		if kind == PART_EDGE:
			sector_index.grid.count_edge(base_key, 1)
		var bucket: Dictionary = sector_index.cell_index.get(base_key, {})
		bucket[handle] = layer_parts
		sector_index.cell_index[base_key] = bucket
	sector_index.part_cells[handle] = cells
	sector_index.part_aabb[handle] = box
	sector_index.part_slot[handle] = _owner_slot(box)
	sector_index.part_layers[handle] = _part_layer_mask(layer_parts)
	return cells


# @AI:FN <=index_part, _drop_part ; flat world box of the row layers a bit mask selects
# @AI:WHY mask: a paint-only write must not dirty the chunks of the untouched asphalt box
func _parts_box(layer_parts: Dictionary, mask: int) -> AABB:
	var box := AABB()
	var has_box := false
	for layer in layer_parts:
		if mask != 0 and (mask & MeshChunkMath.layer_bit(layer)) == 0:
			continue
		var part: SurfaceBuilder = layer_parts[layer]
		if part == null or part.is_empty():
			continue
		if has_box:
			box = box.merge(part.bounds())
		else:
			box = part.bounds()
			has_box = true
	return box


# @AI:FN <=index_part, _index_cells, _drop_part ; bit mask of the layers a row holds
func _part_layer_mask(layer_parts: Dictionary) -> int:
	var mask := 0
	for layer in layer_parts:
		mask |= MeshChunkMath.layer_bit(layer)
	return mask


# @AI:FN <=index_part ; the one slot a part owns, the chunk holding it is the only one drawing it
# @AI:WHY box centre: a part crossing a cell line still lands on exactly one slot, so the 2..4 cells
# it is indexed in cannot each paste it again
func _owner_slot(box: AABB) -> Vector2i:
	var centre := box.get_center()
	return Vector2i(floori(centre.x / OWNER_SLOT), floori(centre.z / OWNER_SLOT))


# @AI:FN <=job/mesh_dispatch.gd:_merge_paint_parts, job/mesh_pipeline.gd:_drop_edge_cache, _drop_node_cache
# @AI:VAR changed_layers: 0 = every layer the cached row owned, a mask limits the invalidation
func unindex_part(handle: int, changed_layers := 0) -> PartUpdate:
	return _drop_part(handle, changed_layers)


# @AI:FN <=index_part, unindex_part ; delete must drop every cell entry of the owner
# @AI:WHY mask: the old coverage is invalidated per layer, the untouched layers of that chunk survive
func _drop_part(handle: int, changed_layers := 0) -> PartUpdate:
	var update := PartUpdate.new()
	update.handle = handle
	if not sector_index.part_cells.has(handle):
		return update
	var old_mask := int(sector_index.part_layers.get(handle, 0))
	update.layers = old_mask if changed_layers == 0 else (changed_layers & old_mask)
	for cell: Vector2i in sector_index.part_cells[handle]:
		update.old_cells.append(cell)
	var kind := handle >> PART_KIND_SHIFT
	for base_key in sector_index.part_cells[handle]:
		var bucket: Dictionary = sector_index.cell_index.get(base_key, {})
		bucket.erase(handle)
		if kind == PART_EDGE:
			sector_index.grid.count_edge(base_key, -1)
		if bucket.is_empty():
			sector_index.cell_index.erase(base_key)
			sector_index.grid.remove_cell(base_key)
	if sector_index.part_aabb.has(handle):
		_mark_chunks_dirty(sector_index.part_aabb[handle], update.layers)
	sector_index.part_cells.erase(handle)
	sector_index.part_aabb.erase(handle)
	sector_index.part_slot.erase(handle)
	sector_index.part_layers.erase(handle)
	return update


# @AI:FN <=index_part, _drop_part ; the part box touches every size, the plan keeps one
# @AI:WHY mask union: two writers of the same chunk accumulate the layers that went stale
# @AI:WHY empty box: a mask that selects no geometry of this part must not dirty the origin chunk
func _mark_chunks_dirty(box: AABB, mask: int) -> void:
	if mask == 0 or box.size == Vector3.ZERO:
		return
	if not box.position.is_finite() or not box.end.is_finite():
		return
	_mark_layers(mask)
	for size in SECTOR_SIZES:
		var chunk_size := float(size)
		for key in MeshChunkMath.chunk_keys_in_rect(box.position.x, box.position.z, box.end.x, box.end.z, chunk_size):
			var chunk := Vector3i(size, key.x, key.y)
			dirty_chunk_layers[chunk] = int(dirty_chunk_layers.get(chunk, 0)) | mask


# @AI:FN <=road_mesh_builder.setup, job/mesh_pipeline.gd:_begin_rebuild all branch
# @AI:WHY full job drops the index, the build repopulates it
func clear() -> void:
	for layer in sector_layers:
		var sector: SectorLayer = sector_layers[layer]
		if sector != null:
			sector.clear_cache()
	sector_index.cell_index.clear()
	sector_index.part_cells.clear()
	sector_index.part_aabb.clear()
	sector_index.part_slot.clear()
	sector_index.part_layers.clear()
	sector_index.grid.clear()
	sector_index.lod.clear()
	dirty_chunk_layers.clear()


# @AI:BLOCK tags=compose,chunk,upload
# @AI:FN <=_compose_cell, road_mesh_builder.upload/mesh_lod_planner._chunk_conflict ; base cells under one chunk key
func base_cells_for(chunk_size: float, key: Vector2i) -> Array[Vector2i]:
	var x0 := float(key.x) * chunk_size
	var z0 := float(key.y) * chunk_size
	var last := chunk_size - 0.001
	return sector_index.grid.covers(AABB(Vector3(x0, 0.0, z0), Vector3(last, 0.0, last)))


# @AI:FN <=job/mesh_pipeline.gd:_step_rebuild UPLOAD_MARKINGS, upload_base_layers ; dirty chunks of one layer, resumable
# @AI:WHY chunk cursor: one layer owns hundreds of chunks after a full rebuild
# @AI:INVARIANT the dirty flag clears only when the last chunk of the layer is uploaded
func upload_layer(layer: String, plan: Dictionary[Vector3i, int], all_dirty: bool) -> bool:
	if not dirty_layers.has(layer):
		return true
	if _upload_layer_name != layer:
		_upload_layer_name = layer
		_upload_chunk_keys = _collect_dirty_chunks(layer, plan, all_dirty)
		_upload_cursor = 0
	var started := Time.get_ticks_usec()
	while _upload_cursor < _upload_chunk_keys.size():
		var chunk: Vector3i = _upload_chunk_keys[_upload_cursor]
		_upload_cursor += 1
		if _chunk_visible(plan, layer, chunk):
			upload_chunk_cell(layer, float(chunk.x), Vector2i(chunk.y, chunk.z))
		if Time.get_ticks_usec() >= budget_deadline:
			upload_usec += Time.get_ticks_usec() - started
			return false
	upload_usec += Time.get_ticks_usec() - started
	_upload_layer_name = ""
	_upload_chunk_keys.clear()
	_upload_cursor = 0
	dirty_layers.erase(layer)
	return true


# @AI:FN <=job/mesh_pipeline.gd:_step_rebuild UPLOAD_BASE ; resumable two-layer pass
func upload_base_layers(plan: Dictionary[Vector3i, int], all_dirty: bool) -> bool:
	while _upload_base_cursor < UPLOAD_BASE_LAYERS.size():
		if not upload_layer(UPLOAD_BASE_LAYERS[_upload_base_cursor], plan, all_dirty):
			return false
		_upload_base_cursor += 1
	return true


# @AI:FN <=upload_layer ; dirty chunks this layer must repaint, visible ones only
# @AI:WHY hidden chunks are evicted: a retained mesh would keep stale geometry until it shows again
# @AI:WHY layer bit: a chunk that only lost another layer keeps this layer's mesh untouched
func _collect_dirty_chunks(layer: String, plan: Dictionary[Vector3i, int], all_dirty: bool) -> Array[Vector3i]:
	var keys: Array[Vector3i] = []
	var bit := MeshChunkMath.layer_bit(layer)
	if all_dirty:
		# @AI:WHY full job: clear emptied the plan, so this pass yields no key here;
		# the repaint of a full job rides the compose queue that the planner fills in DETAIL
		for chunk in plan:
			var cell: Vector3i = chunk
			if (plan[cell] & bit) != 0:
				keys.append(cell)
		return keys
	var sector: SectorLayer = sector_layers.get(layer)
	for chunk in dirty_chunk_layers:
		var cell: Vector3i = chunk
		if (int(dirty_chunk_layers[cell]) & bit) == 0:
			continue
		if not plan.has(cell) or (plan[cell] & bit) == 0:
			if sector != null:
				sector.clear_cell(float(cell.x), Vector2i(cell.y, cell.z))
			continue
		keys.append(cell)
	return keys


# @AI:FN <=upload_layer ; layer bit test for one chunk
func _chunk_visible(plan: Dictionary[Vector3i, int], layer: String, chunk: Vector3i) -> bool:
	var mask: int = plan.get(chunk, 0)
	return (mask & MeshChunkMath.layer_bit(layer)) != 0


# @AI:FN <=upload/mesh_lod_planner.gd:drain_compose, upload_layer ; compose one cached chunk and swap its mesh
func upload_chunk_cell(layer: String, chunk_size: float, key: Vector2i) -> void:
	var sector: SectorLayer = sector_layers.get(layer)
	if sector == null:
		return
	var probe := Time.get_ticks_usec() if PERF_SPIKE else 0
	var surface := _compose_cell(layer, chunk_size, key)
	if PERF_SPIKE:
		var composed := Time.get_ticks_usec()
		if composed - probe >= 1000:
			print("PERF CHUNK compose layer=%s size=%.0f key=%s verts=%d cost=%.2fms" % [layer, chunk_size, str(key), surface._verts.size(), (composed - probe) / 1000.0])
	if surface.is_empty():
		sector.mark_empty(chunk_size, key)
	else:
		sector.upload_cell(chunk_size, key, surface)
	if PERF_SPIKE:
		var done := Time.get_ticks_usec()
		if done - probe >= 1000:
			print("PERF CHUNK upload layer=%s size=%.0f cost=%.2fms" % [layer, chunk_size, (done - probe) / 1000.0])


# @AI:FN <=upload_chunk_cell ; the parts this chunk owns, seen dedup over the crossed base cells
# @AI:WHY owner filter: a part is indexed in every cell it crosses AND a subdivided cell hands its
# whole bucket to each leaf chunk, so membership alone pasted one part into 2..16 chunk meshes
# @AI:INVARIANT one part reaches one chunk mesh only, the chunk holding its sector_index.part_slot
# @AI:INVARIANT uv grid: parts are built with uv_origin 0, so every chunk shares one world uv grid
# @AI:CONSTRAINT SurfaceBuilder.append_from copies buffers, no triangle is recomputed
func _compose_cell(layer: String, chunk_size: float, key: Vector2i) -> SurfaceBuilder:
	var result := SurfaceBuilder.new(_layer_uv_scale(layer))
	var origin := Vector2(key.x, key.y) * chunk_size
	result.uv_origin = origin
	var cells := base_cells_for(chunk_size, key)
	if cells.size() == 1:
		# @AI:WHY single base cell: handles are unique inside one bucket, so seen dedup is dead weight
		var only_bucket: Dictionary = sector_index.cell_index.get(cells[0], {})
		for handle in only_bucket:
			var id2: int = handle
			if not _chunk_owns(sector_index.part_slot[id2], chunk_size, key):
				continue
			var only_parts: Dictionary = only_bucket[id2]
			result.append_from(only_parts.get(layer))
		return result
	var seen: Dictionary[int, bool] = {}
	for base_key in cells:
		var bucket: Dictionary = sector_index.cell_index.get(base_key, {})
		for handle in bucket:
			var id: int = handle
			if seen.has(id):
				continue
			seen[id] = true
			if not _chunk_owns(sector_index.part_slot[id], chunk_size, key):
				continue
			var layer_parts: Dictionary = bucket[id]
			result.append_from(layer_parts.get(layer))
	return result


# @AI:FN <=_compose_cell ; does this chunk hold one owner slot whole
# @AI:INVARIANT dyadic nesting: every chunk size is a power of two multiple of OWNER_SLOT, so one
# slot sits inside exactly one chunk per size and inside that chunk's parent at every coarser size
# @AI:INVARIANT a visible cell is tiled by its own chunks, so its owner chunk always reaches the plan
func _chunk_owns(slot: Vector2i, chunk_size: float, key: Vector2i) -> bool:
	var origin := Vector2(key.x, key.y) * chunk_size
	var x := float(slot.x) * OWNER_SLOT
	var z := float(slot.y) * OWNER_SLOT
	return (
		x >= origin.x and x + OWNER_SLOT <= origin.x + chunk_size
		and z >= origin.y and z + OWNER_SLOT <= origin.y + chunk_size
	)


# @AI:FN <=_compose_cell ; uv density must match what the cached part was built with
func _layer_uv_scale(layer: String) -> float:
	if layer == LAYER_ASPHALT:
		return SurfaceBuilder.ASPHALT_UV_SCALE
	if layer == LAYER_SIDEWALK:
		return SurfaceBuilder.SIDEWALK_UV_SCALE
	return SurfaceBuilder.MARKING_UV_SCALE
