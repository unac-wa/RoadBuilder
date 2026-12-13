class_name RoadMeshSectorUpload
extends RoadMeshNodeInfo

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_sector_upload|extends=road_mesh_node_info.gd|deps=road_mesh_node_info.gd,sector_grid.gd,sector_layer.gd,mesh_chunk_math.gd,surface_builder.gd|next=road_mesh_lod_planner.gd|risk=5
#@ai:tags=sector,chunk,index,upload,compose,part.cache,dirty.set,dirty.layer
# @AI:INVARIANT one part is drawn by one chunk: the chunk holding its owner slot, never its 2..4 cells
# @AI:FN <=_prepare_scope
func _mark_dirty(layers: PackedStringArray) -> void:
	for layer in layers:
		_dirty_layers[layer] = true


# @AI:BLOCK tags=sector,chunk,index,lod,upload,prop.bridge
# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; one name for the shared 128m cell grid
# @AI:WHY query per cell: props bucket on the same grid, two independent cull paths would disagree
func is_cell_visible(cell: Vector2i) -> bool:
	return _cell_tier.has(cell)


# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; false until the first plan exists
# @AI:WHY guard: without a plan every cell would read as hidden and every tree would vanish
func has_visible_plan() -> bool:
	return not _cell_tier.is_empty()


# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; plan keys as a list, caller must not mutate
# @AI:WHY list: the prop builder walks visible cells once per refresh instead of probing per cache entry
func visible_cells() -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	for cell: Vector2i in _cell_tier:
		cells.append(cell)
	return cells


# @AI:FN <=_merge_task, _unindex_part, _prune_dead_parts
# @AI:INVARIANT the parts dictionary is shared with _edge_parts/_node_parts/_crosswalk_parts: no copy lives here
# @AI:CONSTRAINT every *_parts write point must call _index_part right after the store: an unindexed
# part never reaches _compose_cell, which is why the zebra layer drew nothing until it was indexed
# @AI:WHY two records: _part_cells keeps every crossed cell for pick and for the split heuristic,
# _part_slot alone decides which chunk composes the part
func _index_part(kind: int, owner: int, parts: Dictionary) -> void:
	var handle := MeshChunkMath.part_handle(kind, owner)
	_unindex_part(handle)
	if parts.is_empty():
		return
	var box := AABB()
	var has_box := false
	for layer in parts:
		var part: SurfaceBuilder = parts[layer]
		if part == null or part.is_empty():
			continue
		if has_box:
			box = box.merge(part.bounds())
		else:
			box = part.bounds()
			has_box = true
	var cells: Array[Vector2i] = []
	if has_box:
		cells = _grid.covers(box)
	if cells.is_empty():
		return
	for base_key in cells:
		_grid.add_cell(base_key)
		if kind == PART_EDGE:
			_grid.count_edge(base_key, 1)
		var bucket: Dictionary = _cell_index.get(base_key, {})
		bucket[handle] = parts
		_cell_index[base_key] = bucket
	_part_cells[handle] = cells
	_part_aabb[handle] = box
	_part_slot[handle] = _owner_slot(box)
	_mark_chunks_dirty(box)


# @AI:FN <=_index_part ; the one slot a part owns, the chunk holding it is the only one drawing it
# @AI:WHY box centre: a part crossing a cell line still lands on exactly one slot, so the 2..4 cells
# it is indexed in cannot each paste it again
func _owner_slot(box: AABB) -> Vector2i:
	var centre := box.get_center()
	return Vector2i(floori(centre.x / OWNER_SLOT), floori(centre.z / OWNER_SLOT))


# @AI:FN <=_index_part, _prune_dead_parts ; delete must drop every cell entry of the owner
func _unindex_part(handle: int) -> void:
	if not _part_cells.has(handle):
		return
	var cells: Array = _part_cells[handle]
	var kind := handle >> PART_KIND_SHIFT
	for base_key in cells:
		var bucket: Dictionary = _cell_index.get(base_key, {})
		bucket.erase(handle)
		if kind == PART_EDGE:
			_grid.count_edge(base_key, -1)
		if bucket.is_empty():
			_cell_index.erase(base_key)
			_grid.remove_cell(base_key)
	if _part_aabb.has(handle):
		_mark_chunks_dirty(_part_aabb[handle])
	_part_cells.erase(handle)
	_part_aabb.erase(handle)
	_part_slot.erase(handle)


# @AI:FN <=_index_part, _unindex_part ; the part box touches every size, the plan keeps one
func _mark_chunks_dirty(box: AABB) -> void:
	if not box.position.is_finite() or not box.end.is_finite():
		return
	for size in SECTOR_SIZES:
		var chunk_size := float(size)
		for key in MeshChunkMath.chunk_keys_in_rect(box.position.x, box.position.z, box.end.x, box.end.z, chunk_size):
			_dirty_chunks[Vector3i(size, key.x, key.y)] = true


# @AI:FN <=setup, _begin_rebuild all branch ; full job drops the index, the build repopulates it
func _clear_sector_index() -> void:
	for layer in LAYER_ORDER:
		var sector: SectorLayer = _sector_layers.get(layer)
		if sector != null:
			sector.clear_cache()
	for id: int in _overlay_layers:
		_overlay_layers[id].clear_cache()
	_cell_index.clear()
	_part_cells.clear()
	_part_aabb.clear()
	_part_slot.clear()
	_grid.clear()
	_lod.clear()
	_dirty_chunks.clear()
	_compose_queue.clear()
	_compose_cursor = 0
	_compose_layer = 0
	_queued_scratch.clear()
	_overlay_queue.clear()
	_overlay_queued.clear()
	_overlay_dirty.clear()
	_visible_chunks.clear()
	_cell_tier.clear()
	_cull_misses.clear()
	_dirty_all_cells = true


# @AI:FN <=_compose_cell, _chunk_conflict ; base cells under one chunk key
func _base_cells_for(chunk_size: float, key: Vector2i) -> Array[Vector2i]:
	var x0 := float(key.x) * chunk_size
	var z0 := float(key.y) * chunk_size
	var last := chunk_size - 0.001
	return _grid.covers(AABB(Vector3(x0, 0.0, z0), Vector3(last, 0.0, last)))


# @AI:FN <=_upload_base_layers, _step_rebuild UPLOAD_MARKINGS phase ; dirty chunks of one layer, resumable
# @AI:WHY chunk cursor: one layer owns hundreds of chunks after a full rebuild
# @AI:INVARIANT the dirty flag clears only when the last chunk of the layer is uploaded
func _upload_layer(layer: String) -> bool:
	if not _dirty_layers.has(layer):
		return true
	if _upload_layer_name != layer:
		_upload_layer_name = layer
		_upload_chunk_keys = _collect_dirty_chunks(layer)
		_upload_cursor = 0
	var started := Time.get_ticks_usec()
	while _upload_cursor < _upload_chunk_keys.size():
		var chunk: Vector3i = _upload_chunk_keys[_upload_cursor]
		_upload_cursor += 1
		if _chunk_visible(layer, chunk):
			_upload_chunk_cell(layer, float(chunk.x), Vector2i(chunk.y, chunk.z))
		if Time.get_ticks_usec() >= _budget_deadline:
			_upload_usec += Time.get_ticks_usec() - started
			return false
	_upload_usec += Time.get_ticks_usec() - started
	_upload_layer_name = ""
	_upload_chunk_keys.clear()
	_upload_cursor = 0
	_dirty_layers.erase(layer)
	return true


# @AI:FN <=UPLOAD_BASE ; resumable two-layer pass
func _upload_base_layers() -> bool:
	while _upload_base_cursor < UPLOAD_BASE_LAYERS.size():
		if not _upload_layer(UPLOAD_BASE_LAYERS[_upload_base_cursor]):
			return false
		_upload_base_cursor += 1
	return true


# @AI:FN <=_upload_layer ; dirty chunks this layer must repaint, visible ones only
# @AI:WHY hidden chunks are evicted: a retained mesh would keep stale geometry until it shows again
func _collect_dirty_chunks(layer: String) -> Array[Vector3i]:
	var keys: Array[Vector3i] = []
	var bit := MeshChunkMath.layer_bit(layer)
	if _dirty_all_cells:
		# @AI:WHY full job: _clear_sector_index emptied the plan, so this pass yields no key here;
		# the repaint of a full job rides the compose queue that _apply_visibility fills in DETAIL
		for chunk in _visible_chunks:
			var cell: Vector3i = chunk
			if (_visible_chunks[cell] & bit) != 0:
				keys.append(cell)
		return keys
	var sector: SectorLayer = _sector_layers.get(layer)
	for chunk in _dirty_chunks:
		var cell: Vector3i = chunk
		if not _visible_chunks.has(cell) or (_visible_chunks[cell] & bit) == 0:
			if sector != null:
				sector.clear_cell(float(cell.x), Vector2i(cell.y, cell.z))
			continue
		keys.append(cell)
	return keys


# @AI:FN <=_upload_layer ; layer bit test for one chunk
func _chunk_visible(layer: String, chunk: Vector3i) -> bool:
	var mask: int = _visible_chunks.get(chunk, 0)
	return (mask & MeshChunkMath.layer_bit(layer)) != 0


# @AI:FN <=_compose_chunk, _upload_layer ; compose one cached chunk and swap its mesh
func _upload_chunk_cell(layer: String, chunk_size: float, key: Vector2i) -> void:
	var sector: SectorLayer = _sector_layers.get(layer)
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


# @AI:FN <=_upload_chunk_cell ; the parts this chunk owns, seen dedup over the crossed base cells
# @AI:WHY owner filter: a part is indexed in every cell it crosses AND a subdivided cell hands its
# whole bucket to each leaf chunk, so membership alone pasted one part into 2..16 chunk meshes
# @AI:INVARIANT one part reaches one chunk mesh only, the chunk holding its _part_slot
# @AI:INVARIANT uv grid: parts are built with uv_origin 0, so every chunk shares one world uv grid
# @AI:CONSTRAINT SurfaceBuilder.append_from copies buffers, no triangle is recomputed
func _compose_cell(layer: String, chunk_size: float, key: Vector2i) -> SurfaceBuilder:
	var result := SurfaceBuilder.new(_layer_uv_scale(layer))
	var origin := Vector2(key.x, key.y) * chunk_size
	result.uv_origin = origin
	var cells := _base_cells_for(chunk_size, key)
	if cells.size() == 1:
		# @AI:WHY single base cell: handles are unique inside one bucket, so seen dedup is dead weight
		var only_bucket: Dictionary = _cell_index.get(cells[0], {})
		for handle in only_bucket:
			var id2: int = handle
			if not _chunk_owns(_part_slot[id2], chunk_size, key):
				continue
			var only_parts: Dictionary = only_bucket[id2]
			result.append_from(only_parts.get(layer))
		return result
	var seen: Dictionary[int, bool] = {}
	for base_key in cells:
		var bucket: Dictionary = _cell_index.get(base_key, {})
		for handle in bucket:
			var id: int = handle
			if seen.has(id):
				continue
			seen[id] = true
			if not _chunk_owns(_part_slot[id], chunk_size, key):
				continue
			var parts: Dictionary = bucket[id]
			result.append_from(parts.get(layer))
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
