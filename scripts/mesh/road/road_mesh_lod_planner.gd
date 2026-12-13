class_name RoadMeshLodPlanner
extends RoadMeshSectorUpload

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_lod_planner|extends=road_mesh_sector_upload.gd|deps=road_mesh_sector_upload.gd,sector_lod.gd,sector_grid.gd|next=road_mesh_task_merge.gd|risk=5
#@ai:tags=lod,visibility,plan,frustum.cull,compose.queue,overlay,chunk.tier
# @AI:INVARIANT a cell outside the padded camera frustum is dropped only after FRUSTUM_CULL_PLANS plans
# @AI:BLOCK tags=lod,visibility,plan
# @AI:FN <=_process, DETAIL ; throttled visible chunk plan, never a geometry pass
# @AI:WHY camera step, view turn + 100ms gate: the plan walks every non-empty cell and must not run per frame
# @AI:WHY track the view direction: a pure rotation keeps the camera in place yet changes the frustum
func _tick_lod() -> void:
	var now := Time.get_ticks_msec()
	var cam := _camera_position()
	var forward := _camera_forward()
	if not _lod_force:
		if now - _lod_last_ms < LOD_REFRESH_MS and cam.distance_to(_lod_cam) < LOD_MOVE_STEP and forward.dot(_lod_dir) > LOD_TURN_DOT:
			return
	_lod_force = false
	_lod_last_ms = now
	_lod_cam = cam
	_lod_dir = forward
	_rebuild_visible_plan(cam)


# @AI:FN <=_tick_lod ; viewport camera only: the builder owns no camera reference
func _camera_position() -> Vector3:
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		return cam.global_position
	if _lod_cam.is_finite():
		return _lod_cam
	return Vector3.ZERO


# @AI:FN <=_tick_lod ; camera look direction, the last one when no camera exists yet
func _camera_forward() -> Vector3:
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		return -cam.global_transform.basis.z
	if _lod_dir != Vector3.ZERO:
		return _lod_dir
	return Vector3.FORWARD


# @AI:FN <=_tick_lod ; tier per base cell, then one tier per drawn chunk area
# @AI:INVARIANT a coarse chunk is planned only when every covered cell shares its tier
# @AI:WHY merge neighbours: 9 layers times 128m chunks would triple the draw call count
func _rebuild_visible_plan(cam: Vector3) -> void:
	_cell_tier.clear()
	var cull := _update_frustum()
	for base_key in _grid.cells():
		var box := _grid.cell_aabb(base_key)
		var distance := _horizontal_distance(cam, box)
		if distance > LOD_VIEW_RADIUS:
			_cull_misses.erase(base_key)
			continue
		if cull and not _cell_survives_cull(base_key, box):
			continue
		_cell_tier[base_key] = _lod.tier_for_cell(base_key, distance)
	var plan: Dictionary[Vector3i, int] = {}
	for base_key in _cell_tier:
		var tier: int = _cell_tier[base_key]
		var chunk_size := _chunk_size_for(base_key, tier)
		if tier == 0 or chunk_size <= int(SectorGrid.BASE_CELL):
			for key in MeshChunkMath.chunk_keys_of_cell(base_key, float(chunk_size)):
				_plan_add(plan, chunk_size, key, _tier_mask(tier))
			continue
		var key := MeshChunkMath.chunk_key_of(base_key, chunk_size)
		if _chunk_conflict(chunk_size, key, tier):
			for fallback in MeshChunkMath.chunk_keys_of_cell(base_key, SectorGrid.BASE_CELL):
				_plan_add(plan, int(SectorGrid.BASE_CELL), fallback, _tier_mask(tier))
			continue
		_plan_add(plan, chunk_size, key, _tier_mask(tier))
	# @AI:WHY invalidated plan: a full job cleared the chunk table and must re-apply it once
	var changed := _dirty_all_cells or plan.size() != _visible_chunks.size()
	if not changed:
		for chunk in plan:
			var cell: Vector3i = chunk
			if _visible_chunks.get(cell, -1) != plan[cell]:
				changed = true
				break
	if not changed:
		return
	_visible_chunks = plan
	_apply_visibility(cam)


# @AI:FN <=_rebuild_visible_plan ; LOD0 follows the leaf size, coarser tiers merge cells
func _chunk_size_for(base_key: Vector2i, tier: int) -> int:
	if tier == 0:
		return int(_grid.leaf_size(base_key))
	return int(_lod.cell_size_for_tier(tier))


# @AI:FN <=_rebuild_visible_plan ; a merged chunk must not swallow a finer tier cell
func _chunk_conflict(chunk_size: int, key: Vector2i, tier: int) -> bool:
	for base_key in _base_cells_for(float(chunk_size), key):
		if _cell_tier.has(base_key) and _cell_tier[base_key] != tier:
			return true
	return false


# @AI:FN <=_rebuild_visible_plan ; one chunk entry, masks union over the shared area
func _plan_add(plan: Dictionary[Vector3i, int], chunk_size: int, key: Vector2i, mask: int) -> void:
	var chunk := Vector3i(chunk_size, key.x, key.y)
	plan[chunk] = plan.get(chunk, 0) | mask


# @AI:FN <=_apply_visibility ; layer bit mask of one tier
func _tier_mask(tier: int) -> int:
	var mask := 0
	for layer in _lod.layers_for_tier(tier):
		mask |= MeshChunkMath.layer_bit(layer)
	return mask


# @AI:FN <=_rebuild_visible_plan ; visibility toggles only, missing meshes go to the queue
# @AI:WHY pooled instances: a tier switch reuses the node, only mesh and visible change
# @AI:WHY cached show: a chunk that left the frustum and came back must not compose again
func _apply_visibility(cam: Vector3) -> void:
	_compose_cam = cam
	_keep_pending_compose()
	for layer in LAYER_ORDER:
		var sector: SectorLayer = _sector_layers.get(layer)
		if sector == null:
			continue
		var bit := MeshChunkMath.layer_bit(layer)
		# @AI:WHY one scratch probe: a fresh dictionary per layer allocated 9 times per plan refresh
		_wanted_scratch.clear()
		for chunk in _visible_chunks:
			var cell: Vector3i = chunk
			if (_visible_chunks[cell] & bit) == 0:
				continue
			_wanted_scratch[cell] = true
			var key := Vector2i(cell.y, cell.z)
			# @AI:WHY invalidated index: a full job rebuilt every part, so a kept chunk mesh is stale
			if _dirty_all_cells or not sector.has_cell(float(cell.x), key):
				_enqueue_compose(cell)
			else:
				sector.show_cell(float(cell.x), key)
		# @AI:WHY deferred: the old chunk keeps drawing until the compose drain lands its replacement
		sector.hide_others(_wanted_scratch)
	_queue_overlay_visibility()
	_sort_compose_queue()
	if _compose_queue.is_empty():
		_flush_deferred_hides()


# @AI:FN <=_apply_visibility ; the unfinished tail survives a plan refresh, stale ids are dropped
# @AI:WHY no reset: a refresh every 100ms would restart the queue and starve the far chunks
func _keep_pending_compose() -> void:
	var pending: Array[Vector3i] = []
	for index in range(_compose_cursor, _compose_queue.size()):
		var waiting: Vector3i = _compose_queue[index]
		if _visible_chunks.has(waiting):
			pending.append(waiting)
	_compose_queue = pending
	_compose_cursor = 0
	_compose_layer = 0
	_queued_scratch.clear()
	for chunk in _compose_queue:
		_queued_scratch[chunk] = true


# @AI:FN <=_apply_visibility ; a chunk joins the queue once, the drain clears it
func _enqueue_compose(chunk: Vector3i) -> void:
	if _queued_scratch.has(chunk):
		return
	_queued_scratch[chunk] = true
	_compose_queue.append(chunk)


# @AI:FN <=_apply_visibility ; near chunks compose first, a far hole stays unnoticed
func _sort_compose_queue() -> void:
	if _compose_queue.size() > 1:
		_compose_queue.sort_custom(_chunk_nearer)


# @AI:FN <=_sort_compose_queue ; flat squared distance from the chunk centre to the camera
func _chunk_nearer(a: Vector3i, b: Vector3i) -> bool:
	return _chunk_distance(a) < _chunk_distance(b)


# @AI:FN <=_chunk_nearer ; squared XZ distance, no sqrt per comparison
func _chunk_distance(chunk: Vector3i) -> float:
	var edge := float(chunk.x)
	var dx := (float(chunk.y) + 0.5) * edge - _compose_cam.x
	var dz := (float(chunk.z) + 0.5) * edge - _compose_cam.z
	return dx * dx + dz * dz


# @AI:FN <=_apply_visibility, _drain_compose ; swap in every deferred chunk only once nothing waits
func _flush_deferred_hides() -> void:
	for layer in LAYER_ORDER:
		var sector: SectorLayer = _sector_layers.get(layer)
		if sector != null:
			sector.flush_deferred()
	for id: int in _overlay_layers:
		_overlay_layers[id].flush_deferred()


# @AI:FN <=_process ; compose visible chunks that carry no mesh yet, one budget slice
# @AI:WHY layer cursor: one chunk spans up to 9 layers, draining a whole chunk cost 1~2ms per frame
func _drain_compose() -> void:
	if _compose_cursor >= _compose_queue.size():
		_compose_queue.clear()
		_compose_cursor = 0
		_compose_layer = 0
		# @AI:WHY here: every wanted chunk is drawn, the replaced chunks can hide without a hole
		_flush_deferred_hides()
		return
	var deadline := Time.get_ticks_usec() + COMPOSE_BUDGET_USEC
	while _compose_cursor < _compose_queue.size():
		var chunk: Vector3i = _compose_queue[_compose_cursor]
		var mask: int = _visible_chunks.get(chunk, 0)
		if mask == 0:
			_compose_cursor += 1
			_compose_layer = 0
			continue
		while _compose_layer < LAYER_ORDER.size():
			var index := _compose_layer
			_compose_layer += 1
			if (mask & (1 << index)) == 0:
				continue
			_upload_chunk_cell(LAYER_ORDER[index], float(chunk.x), Vector2i(chunk.y, chunk.z))
			if Time.get_ticks_usec() >= deadline:
				return
		_compose_cursor += 1
		_compose_layer = 0
	_compose_queue.clear()
	_compose_cursor = 0
	_flush_deferred_hides()


# @AI:BLOCK tags=overlay,chunk,sector,upload
# @AI:FN <=_process ; overlay chunk meshes follow the plan inside the compose budget
# @AI:WHY budget: a camera step can flip hundreds of overlay cells at once
func _drain_overlay() -> void:
	if _overlay_queue.is_empty():
		return
	var deadline := Time.get_ticks_usec() + COMPOSE_BUDGET_USEC
	while not _overlay_queue.is_empty():
		var cell: Vector2i = _overlay_queue.pop_back()
		_overlay_queued.erase(cell)
		_sync_overlay_cell(cell)
		if Time.get_ticks_usec() >= deadline:
			return


# @AI:FN <=_drain_overlay ; one base cell, every overlay id: upload when wanted, hide otherwise
# @AI:INVARIANT has_cell guard: an unchanged visible cell keeps its mesh across plan refreshes
# @AI:WHY dirty swap: a repainted cell keeps its old mesh until this upload, so no sticker blinks
# @AI:WHY hide not clear: the cached surface survives, a returning cell shows without a re-upload
func _sync_overlay_cell(cell: Vector2i) -> void:
	var wanted := _overlay_cell_visible(cell)
	var dirty := _overlay_dirty.has(cell)
	_overlay_dirty.erase(cell)
	for id: int in _overlay_layers:
		var sector: SectorLayer = _overlay_layers[id]
		var buckets: Dictionary = _overlay_cells.get(id, {})
		var surface: SurfaceBuilder = buckets.get(cell)
		var composed := surface != null and not surface.is_empty()
		if wanted and composed:
			if dirty or not sector.has_cell(SectorGrid.BASE_CELL, cell):
				sector.upload_cell(SectorGrid.BASE_CELL, cell, surface)
			else:
				sector.show_cell(SectorGrid.BASE_CELL, cell)
			continue
		# @AI:WHY dirty clears: a hidden cell that lost its content must not keep the old mesh
		if composed and not dirty:
			sector.hide_cell(SectorGrid.BASE_CELL, cell)
		else:
			sector.clear_cell(SectorGrid.BASE_CELL, cell)


# @AI:FN <=_sync_overlay_cell ; overlays draw on the near and mid tiers only
# @AI:WHY no far tier: a 128m decal chunk at 1km is a sub-pixel smear that only costs a draw call
func _overlay_cell_visible(cell: Vector2i) -> bool:
	var tier := int(_cell_tier.get(cell, -1))
	return tier == 0 or tier == 1


# @AI:FN <=_rebuild_visible_plan ; flat distance from the camera to a cell box, y ignored
func _horizontal_distance(point: Vector3, box: AABB) -> float:
	var dx := maxf(maxf(box.position.x - point.x, 0.0), point.x - box.end.x)
	var dz := maxf(maxf(box.position.z - point.z, 0.0), point.z - box.end.z)
	return sqrt(dx * dx + dz * dz)


# @AI:FN <=_rebuild_visible_plan ; world planes of the active camera, empty array means cull off
# @AI:WHY engine planes: Godot derives them from projection * inverse view, no manual math to drift
# @AI:WHY flip: Godot returns outward normals, the box test below expects the inside as positive
func _update_frustum() -> bool:
	_frustum_planes.clear()
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return false
	var planes := cam.get_frustum()
	if planes.is_empty():
		return false
	var probe := cam.global_position - cam.global_transform.basis.z * 2.0
	for index in planes.size():
		var plane: Plane = planes[index]
		if plane.distance_to(probe) < 0.0:
			plane = Plane(-plane.normal, -plane.d)
		_frustum_planes.append(plane)
	return true


# @AI:FN <=_rebuild_visible_plan ; padded box test plus a hidden streak so a turn cannot thrash
# @AI:WHY streak: leaving the plan costs a deferred hide plus a draw call, a short turn must not spend it
func _cell_survives_cull(base_key: Vector2i, box: AABB) -> bool:
	if _box_overlaps_frustum(box.grow(FRUSTUM_PAD)):
		_cull_misses.erase(base_key)
		return true
	var misses := int(_cull_misses.get(base_key, 0)) + 1
	_cull_misses[base_key] = misses
	return misses < FRUSTUM_CULL_PLANS


# @AI:FN <=_cell_survives_cull ; positive vertex test: six dot products per cell, no corner loop
func _box_overlaps_frustum(box: AABB) -> bool:
	for plane in _frustum_planes:
		var normal := plane.normal
		var support := Vector3(
			box.end.x if normal.x >= 0.0 else box.position.x,
			box.end.y if normal.y >= 0.0 else box.position.y,
			box.end.z if normal.z >= 0.0 else box.position.z)
		if plane.distance_to(support) < 0.0:
			return false
	return true
