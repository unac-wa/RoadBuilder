class_name SidewalkPropBuilder
extends Node3D

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sidewalk_prop_builder|deps=road_graph.gd,road_edge.gd,curve_sample.gd,sidewalk_prop_settings.gd,prop_side_settings.gd,prop_context.gd,prop_generator.gd,prop_bucket.gd,sidewalk_prop.gd,tree_prop_generator.gd,prop_mesh_factory.gd,road_mesh_builder.gd|callers=main.gd|risk=4
#@ai:tags=prop,sidewalk,tree,multimesh,multimesh.buffer,packed.buffer,cell,dirty.cell,hysteresis,rebuild,pool,lod
# @AI:INVARIANT one MultiMeshInstance3D per (cell, kind, species, lod); instances are reused, never freed by a rebuild
# @AI:INVARIANT every tree lod ring casts shadows through a lod2 shadow-only proxy; the visible batch never casts
# @AI:INVARIANT a rebuild only reads the graph: trees are regenerated from the seeded generators
# @AI:INVARIANT every instance transform is world space: this node never moves from the origin
# @AI:INVARIANT node bands come from the mesh builder cache: this builder never samples geometry itself
# @AI:INVARIANT the per cell cache survives camera moves; a pan re-selects, it does not regenerate
# @AI:INVARIANT a cell uploads only when its per instance lod signature changes; an unchanged cell replays its keys
# @AI:INVARIANT scale and tint are baked at generation: the upload path never calls a generator hash again
# @AI:INVARIANT only cells of the road plan are generated and uploaded, plus a 1500m engine range test
# @AI:SYNC road_mesh_builder.gd:get_edge_curve ; scatters along the same curve the sidewalk mesh used
# @AI:SYNC paint/mesh_node_paint.gd:get_node_prop_band_map ; junction and transition seam bands
# @AI:SYNC road_mesh_builder.gd:mesh_rebuilt ; one throttled rebuild per settled mesh pass
# @AI:CONSTRAINT never queue_free an instance during rebuild: recycle into _pool instead

# @AI:VAR sector cell size: mirrors the mesh builder chunk grid
const CELL_SIZE := 128.0
# @AI:VAR rebuild throttle: one drag emits graph.changed dozens of times
const REBUILD_MIN_INTERVAL_MSEC := 80
# @AI:VAR hard cap on uploaded props: guards a pathological spacing value
const MAX_PROPS := 0
# @AI:VAR culling: props follow the road plan (frustum + 1500m) and the engine range test
const PROP_VIEW_RADIUS := 1500.0
var view_radius := PROP_VIEW_RADIUS
const VISIBILITY_REFRESH_MSEC := 150
const REFILL_INTERVAL_MSEC := 500
const CAM_STEP := 8.0
const CAM_TURN_DOT := 0.999
# @AI:VAR per refresh upload budget: one pan must not re-upload dozens of cells inside one frame
const UPLOAD_BUDGET_USEC := 1500
# @AI:VAR 尖峰探针: 本节点单帧超过阈值就打印一行, 用于定位卡顿来源
const PERF_SPIKE := false
const PERF_SPIKE_USEC := 3000

# @AI:VAR lod band ends, metres: god view keeps the near ring tight, the baked far than the billboard
const LOD_DISTANCES: PackedFloat32Array = [20.0, 80.0, 250.0]
# @AI:VAR hysteresis: a level is entered at band_end * (1 + H) and left at band_end * (1 - H)
const LOD_HYSTERESIS := 0.12
# @AI:VAR every lod ring casts, through a cheap proxy: sun distance is 850m
# @AI:WHY 4: the billboard far level kept no shadow, so the forest went shadowless at 250m while the road still cast at 850m
const LOD_SHADOW_LEVELS := 4
const LOD_SHADOW_SOURCE := 2
# @AI:VAR one flat instance run: 12 transform floats, then r, g, b, a
const FLOATS_PER_INSTANCE := PropBucket.FLOATS_PER_TRANSFORM + 4

# @AI:VAR source graph + settings; settings is the global record, edges may override it
var graph: RoadGraph
var settings := SidewalkPropSettings.new()

# @AI:VAR edge id -> CurveSample provider, one generator per prop family
var _curve_source: Callable
var _generators: Array[PropGenerator] = []
var _by_kind: Dictionary[int, PropGenerator] = {}

# @AI:VAR band source: junction corners and deg-2 transition seams of the settled mesh pass
var _mesh_builder: RoadMeshBuilder

# @AI:VAR live batches keyed by Vector3i(cell.x, cell.y, (kind * SPECIES_COUNT + species) * LOD_COUNT + lod)
var _active: Dictionary[Vector3i, MultiMeshInstance3D] = {}
var _pool: Array[MultiMeshInstance3D] = []
var _shadow_active: Dictionary[Vector3i, MultiMeshInstance3D] = {}
var _shadow_pool: Array[MultiMeshInstance3D] = []
var _shadow_seen: Dictionary[Vector3i, bool] = {}

# @AI:VAR generated batches per 128m cell: the cache survives camera moves, so panning never regenerates
# @AI:SCHEMA _cell_buckets: cell:Vector2i -> Array[PropBucket]
var _cell_buckets: Dictionary[Vector2i, Array] = {}
# @AI:VAR per cell lod assignment: one byte per cached instance, same iteration order as _cell_buckets[cell]
var _cell_lod: Dictionary[Vector2i, PackedByteArray] = {}
# @AI:VAR per cell uploaded batch keys, replayed when the assignment did not change
var _cell_keys: Dictionary[Vector2i, Array] = {}

# @AI:VAR throttle state: dirty flag set by signals, flushed in _process
# @AI:VAR road gate: false until the mesh builder finished its first job, the forest must not land first
var _road_ready := false
var _dirty := false
var _last_visibility_msec := 0
var _last_refill_msec := 0
var _cam_pos := Vector3(INF, INF, INF)
var _cam_dir := Vector3.ZERO
var _last_rebuild_msec := 0
# @AI:VAR last valid camera position: a null camera must not turn the whole forest into the far lod
var _last_good_cam := Vector3.ZERO
var _has_cam := false

# @AI:VAR 错峰上传队列: 本次刷新没来得及处理的 cell, 下一帧继续
# @AI:SCHEMA _pending_seen: batch key:Vector3i -> true, the deferred cell batch must survive the recycle
var _pending_cells: Array[Vector2i] = []
var _pending_seen: Dictionary[Vector3i, bool] = {}
# @AI:VAR probe: set inside rebuild so the spike line can tell a regeneration from a visibility pass
var _probe_rebuilt := false


# @AI:FN scene node of main.tscn ; self-wires to %RoadGraph + %RoadMeshBuilder
# @AI:WHY scene order: RoadMeshBuilder sits before this node under Builder, so its setup already ran
func _ready() -> void:
	if get_owner() == null:
		return
	var source := get_node_or_null("%RoadGraph") as RoadGraph
	var mesh := get_node_or_null("%RoadMeshBuilder") as RoadMeshBuilder
	if source == null or mesh == null:
		return
	setup(source, mesh)


# @AI:BLOCK tags=api,setup,signal.wiring
# @AI:FN <=_ready ; one-time wiring, then wait for the settled mesh pass
# @AI:WHY not graph.changed: a curve read during a staged job would see half merged samples
func setup(p_graph: RoadGraph, p_mesh_builder: RoadMeshBuilder) -> void:
	graph = p_graph
	_mesh_builder = p_mesh_builder
	# @AI:WHY no builder: a standalone prop pass has no road to wait for, the gate opens at once
	_road_ready = p_mesh_builder == null
	_curve_source = Callable()
	_generators.clear()
	_by_kind.clear()
	var trees := TreePropGenerator.new()
	_generators.append(trees)
	_by_kind[trees.kind()] = trees
	# @AI:WHY deferred: the worker must not start inside _ready and fight the first frame for
	# the resource cache; the world is already playable while the gltf parses in the background
	PropMeshFactory.preload_lods.call_deferred()
	if p_mesh_builder != null:
		_curve_source = Callable(p_mesh_builder, "get_edge_curve")
		if not p_mesh_builder.mesh_rebuilt.is_connected(_on_road_rebuilt):
			p_mesh_builder.mesh_rebuilt.connect(_on_road_rebuilt)
	request_rebuild()


# @AI:FN <=HUD settings panel ; global record replaced, per-edge overrides still win
func set_settings(p_settings: SidewalkPropSettings) -> void:
	if p_settings == null:
		return
	settings = p_settings.copy()
	settings.sanitize()
	request_rebuild()


# @AI:FN graphics settings API ; update visible and pooled batches without rebuilding prop geometry
func set_view_distance(distance_m: float) -> void:
	view_radius = maxf(distance_m, CELL_SIZE)
	for instance: MultiMeshInstance3D in _active.values():
		instance.visibility_range_end = view_radius
	for instance: MultiMeshInstance3D in _pool:
		instance.visibility_range_end = view_radius
	for proxy: MultiMeshInstance3D in _shadow_active.values():
		proxy.visibility_range_end = view_radius
	for proxy: MultiMeshInstance3D in _shadow_pool:
		proxy.visibility_range_end = view_radius


# @AI:FN <=setup, set_settings, <=road_mesh_builder.gd:mesh_rebuilt ; signal body stays empty
func request_rebuild() -> void:
	_dirty = true


# @AI:FN <=request_rebuild, camera move ; rebuild at most once per REBUILD_MIN_INTERVAL_MSEC
# @AI:WHY two paths: a graph edit regenerates, a camera move only re-selects cached cells
# @AI:WHY probe wrapper: a spike line names the prop side as the frame budget breaker
func _process(_delta: float) -> void:
	if not PERF_SPIKE:
		_process_frame(_delta)
		return
	var start := Time.get_ticks_usec()
	_process_frame(_delta)
	var elapsed := Time.get_ticks_usec() - start
	if elapsed >= PERF_SPIKE_USEC:
		print("PERF SPIKE props %.2fms pending=%d cells=%d rebuild=%s" % [elapsed / 1000.0, _pending_cells.size(), _cell_buckets.size(), str(_probe_rebuilt)])
		_probe_rebuilt = false


# @AI:FN <=_process ; throttled rebuild, then the staggered visibility refresh
func _process_frame(_delta: float) -> void:
	_poll_lods()
	# @AI:WHY gate: the road and its paint must own the first visible frames, the forest follows
	# @AI:WHY correctness too: a curve read mid job sees half merged samples
	if not _road_ready:
		return
	var now := Time.get_ticks_msec()
	if _dirty:
		if now - _last_rebuild_msec < REBUILD_MIN_INTERVAL_MSEC:
			return
		rebuild()
		return
	# @AI:WHY queue: a staggered upload must drain even while the camera stands still
	if _pending_cells.is_empty():
		if now - _last_visibility_msec < VISIBILITY_REFRESH_MSEC:
			return
		if not _camera_changed():
			return
	_last_visibility_msec = now
	# @AI:WHY no refill: generation is no longer gated by the visible plan, so every cell is cached
	# on the first pass; regenerating to look for "missing" cells only re-scattered the whole graph
	_refresh_visibility()


# @AI:FN <=road_mesh_builder._finish_rebuild ; the road settled, its curves and bands are readable now
# @AI:WHY not request_rebuild directly: the first job must finish before a single tree is placed
func _on_road_rebuilt() -> void:
	_road_ready = true
	request_rebuild()


# @AI:FN <=_process_frame ; the scn lands after startup, the cached placements re-upload with it
# @AI:WHY no rebuild: placements and scale are load independent, only the lod signature went stale
# @AI:WHY refill: every cached cell is queued again, the upload budget spreads them over frames
func _poll_lods() -> void:
	match PropMeshFactory.take_lods_arrival():
		PropMeshFactory.ARRIVAL_READY:
			_cell_lod.clear()
			_pending_cells.clear()
			_pending_seen.clear()
			for cell: Vector2i in _cell_buckets:
				_pending_cells.append(cell)
		PropMeshFactory.ARRIVAL_FAILED:
			request_rebuild()


# @AI:BLOCK tags=rebuild,bucket,upload,lod,dirty.cell,recycle,cull
# @AI:FN <=_process ; full pass: resolve settings per edge, bucket the props, cache per cell
# @AI:INVARIANT a bucket is created only when at least one prop landed in it
# @AI:WHY refill_only: a camera reveal keeps the existing cache and only generates the missing cells
func rebuild(refill_only := false) -> void:
	if PERF_SPIKE:
		_probe_rebuilt = true
	_dirty = false
	_last_rebuild_msec = Time.get_ticks_msec()
	if not refill_only:
		_reset_cell_cache()
	if graph == null or not _curve_source.is_valid():
		_reset_cell_cache()
		_clear_visible()
		return
	var buckets: Array[PropBucket] = []
	var bucket_index: Dictionary[Vector3i, int] = {}
	var placed := 0
	for eid: int in graph.edges:
		var edge: RoadEdge = graph.edges[eid]
		if edge == null:
			continue
		var resolved: SidewalkPropSettings = edge.get_prop_override()
		if resolved == null:
			resolved = settings
		if resolved == null or not resolved.is_active():
			continue
		var curve_raw: Variant = _curve_source.call(eid)
		if not (curve_raw is CurveSample):
			continue
		var curve: CurveSample = curve_raw
		if curve.points.size() < 2:
			continue
		var context := PropContext.new()
		context.edge_id = eid
		context.edge = edge
		context.curve = curve
		context.settings = resolved
		placed = _collect_props(context, buckets, bucket_index, placed)
		if placed >= MAX_PROPS:
			break
	if _mesh_builder != null and placed < MAX_PROPS:
		placed = _collect_node_props(buckets, bucket_index, placed)
	_cache_buckets(buckets)
	_refresh_visibility()


# @AI:FN <=rebuild, clear ; split the generated batches into the per cell cache
func _cache_buckets(buckets: Array[PropBucket]) -> void:
	for bucket: PropBucket in buckets:
		if not _cell_buckets.has(bucket.cell):
			_cell_buckets[bucket.cell] = []
		(_cell_buckets[bucket.cell] as Array).append(bucket)


# @AI:FN <=rebuild, clear ; drop the generated cells together with their lod signature
# @AI:INVARIANT a new tree layout makes every cached signature stale: the three maps are dropped as one
func _reset_cell_cache() -> void:
	_cell_buckets.clear()
	_cell_lod.clear()
	_cell_keys.clear()


# @AI:FN <=rebuild, _process ; upload cached cells the road plan keeps, recycle the rest
# @AI:WHY cached: a camera move must not regenerate, only re-select
# @AI:WHY budget: a pan that changes dozens of cells would re-upload them all inside one frame, the tail is deferred
# @AI:RETURN true when a visible cell has no cached batches yet, the caller may refill
func _refresh_visibility() -> bool:
	var cull := _mesh_builder != null and _mesh_builder.has_visible_plan()
	var seen: Dictionary[Vector3i, bool] = {}
	var cells: Array[Vector2i] = []
	var wanted: Dictionary[Vector2i, bool] = {}
	var queued: Dictionary[Vector2i, bool] = {}
	var missing := false
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		_last_good_cam = cam.global_position
		_has_cam = true
	_shadow_seen.clear()
	if cull:
		for cell: Vector2i in _mesh_builder.visible_cells():
			if not _cell_buckets.has(cell):
				missing = true
				continue
			cells.append(cell)
	else:
		for cell: Vector2i in _cell_buckets:
			cells.append(cell)
	# @AI:WHY queue: a cell skipped by the budget stays wanted until it uploaded, the recycle below must skip it
	for cell: Vector2i in _pending_cells:
		queued[cell] = true
	for cell: Vector2i in cells:
		wanted[cell] = true
		if not queued.has(cell):
			_pending_cells.append(cell)
			queued[cell] = true
	var deadline := Time.get_ticks_usec() + UPLOAD_BUDGET_USEC
	var cursor := 0
	while cursor < _pending_cells.size():
		var cell: Vector2i = _pending_cells[cursor]
		# @AI:BOUNDARY a pending cell that left the view is dropped, its batches fall to the recycle loop
		if not wanted.has(cell):
			_pending_cells.remove_at(cursor)
			continue
		if Time.get_ticks_usec() >= deadline:
			break
		_pending_cells.remove_at(cursor)
		_upload_cell(cell, seen, _last_good_cam)
	# @AI:WHY replay: a deferred cell keeps its live batches, its keys must be marked before the recycle loop
	for cell: Vector2i in _pending_cells:
		_replay_cell_keys(cell, _pending_seen)
	# @AI:WHY iterate the registry: a batch whose cell left the plan must disappear
	for key: Vector3i in _active.keys():
		if seen.has(key) or _pending_seen.has(key):
			continue
		_recycle(key)
	var stale_shadows: Array[Vector3i] = []
	for key: Vector3i in _shadow_active:
		if not _shadow_seen.has(key):
			stale_shadows.append(key)
	for key: Vector3i in stale_shadows:
		_recycle_shadow(key)
	_pending_seen.clear()
	return missing


# @AI:FN <=_refresh_visibility ; one cell: recompute the lod signature, upload only when it changed
# @AI:INVARIANT lod is a function of distance only: the cached placements never change on a pan
func _upload_cell(cell: Vector2i, seen: Dictionary[Vector3i, bool], cam_pos: Vector3) -> void:
	var probe := Time.get_ticks_usec() if PERF_SPIKE else 0
	var buckets: Array = _cell_buckets[cell]
	var known: PackedByteArray = _cell_lod.get(cell, PackedByteArray())
	var lods := _assign_cell_lod(buckets, known, cam_pos)
	# @AI:WHY signature: a pan that keeps every tree inside its band must not touch a single buffer
	if lods == known and _replay_cell_keys(cell, seen):
		return
	var assign_done := Time.get_ticks_usec() if PERF_SPIKE else 0
	_upload_cell_batches(cell, buckets, lods, seen)
	_cell_lod[cell] = lods
	if PERF_SPIKE:
		var done := Time.get_ticks_usec()
		if done - probe >= 2000:
			print("PERF CELL cell=%s instances=%d lod=%.2fms batch=%.2fms" % [str(cell), lods.size(), (assign_done - probe) / 1000.0, (done - assign_done) / 1000.0])


# @AI:FN <=_upload_cell ; one byte of lod per cached instance, hysteresis keeps a boundary camera quiet
# @AI:INVARIANT byte order equals the _cell_buckets[cell] order: an unchanged cell compares byte for byte
func _assign_cell_lod(buckets: Array, previous: PackedByteArray, cam_pos: Vector3) -> PackedByteArray:
	var total := 0
	for bucket: PropBucket in buckets:
		total += bucket.instance_count()
	var lods := PackedByteArray()
	lods.resize(total)
	# @AI:WHY no camera yet: lod 0 keeps the first upload cheap, a distance is meaningless without a view
	if total == 0 or not _has_cam:
		return lods
	var has_previous := previous.size() == total
	var cursor := 0
	for bucket: PropBucket in buckets:
		var generator: PropGenerator = _by_kind.get(bucket.kind)
		var lod_supported := generator != null and generator.supports_lod(bucket.species)
		for i in bucket.instance_count():
			if lod_supported:
				# @AI:WHY flat rows: transform_at packs a whole Transform3D per instance, the origin is 3 float reads
				var row := i * PropBucket.FLOATS_PER_TRANSFORM
				var origin := Vector3(bucket.data[row + 3], bucket.data[row + 7], bucket.data[row + 11])
				var prev_lod := previous[cursor] if has_previous else 0
				lods[cursor] = _lod_for_distance(sqrt(origin.distance_squared_to(cam_pos)), prev_lod)
			cursor += 1
	return lods


# @AI:FN <=_upload_cell ; unchanged signature: mark the live batches seen, rebuild nothing
# @AI:INVARIANT a recycled batch is not live: a missing key forces the caller back to a full upload
func _replay_cell_keys(cell: Vector2i, seen: Dictionary[Vector3i, bool]) -> bool:
	var keys: Array = _cell_keys.get(cell, [])
	if keys.is_empty():
		return false
	for key: Vector3i in keys:
		if not _active.has(key):
			return false
	for key: Vector3i in keys:
		seen[key] = true
		if _shadow_active.has(key):
			_shadow_seen[key] = true
	return true


# @AI:FN <=_upload_cell ; group one cell by (family, species, lod), one flat buffer per group
# @AI:INVARIANT the flat run is FLOATS_PER_INSTANCE long per instance: 12 transform rows, then r, g, b, a
# @AI:WHY local buffers: a PackedFloat32Array read out of a Dictionary is copy on write, appending in place would copy the run every instance
func _upload_cell_batches(cell: Vector2i, buckets: Array, lods: PackedByteArray, seen: Dictionary[Vector3i, bool]) -> void:
	var keys: Array = []
	var base := 0
	for bucket: PropBucket in buckets:
		var count := bucket.instance_count()
		var generator: PropGenerator = _by_kind.get(bucket.kind)
		var is_shadow := generator != null and generator.supports_lod(bucket.species)
		for lod in LOD_DISTANCES.size() + 1:
			var flat := PackedFloat32Array()
			var shadow := PackedFloat32Array()
			var offset := Vector3.ZERO
			if generator != null:
				offset = generator.mesh_offset(bucket.species, lod)
			# @AI:WHY every ring: the far billboard level casts too, its proxy is the cheap lod2 mesh
			var wants_shadow := is_shadow and lod < LOD_SHADOW_LEVELS
			for i in count:
				if lods[base + i] != lod:
					continue
				# @AI:WHY inline: a packed array passed to a helper is copy on write, the append would land in the copy
				var row := i * PropBucket.FLOATS_PER_TRANSFORM
				var r0x := bucket.data[row]
				var r0y := bucket.data[row + 1]
				var r0z := bucket.data[row + 2]
				var r1x := bucket.data[row + 4]
				var r1y := bucket.data[row + 5]
				var r1z := bucket.data[row + 6]
				var r2x := bucket.data[row + 8]
				var r2y := bucket.data[row + 9]
				var r2z := bucket.data[row + 10]
				flat.append(r0x)
				flat.append(r0y)
				flat.append(r0z)
				flat.append(bucket.data[row + 3] - (r0x * offset.x + r0y * offset.y + r0z * offset.z))
				flat.append(r1x)
				flat.append(r1y)
				flat.append(r1z)
				flat.append(bucket.data[row + 7] - (r1x * offset.x + r1y * offset.y + r1z * offset.z))
				flat.append(r2x)
				flat.append(r2y)
				flat.append(r2z)
				flat.append(bucket.data[row + 11] - (r2x * offset.x + r2y * offset.y + r2z * offset.z))
				var tint := bucket.tints[i]
				flat.append(tint.r)
				flat.append(tint.g)
				flat.append(tint.b)
				flat.append(tint.a)
				# @AI:WHY tail: the shadow run is the transform half of the row just appended, no second pass
				if wants_shadow:
					var tail := flat.size() - FLOATS_PER_INSTANCE
					for k in PropBucket.FLOATS_PER_TRANSFORM:
						shadow.append(flat[tail + k])
			if flat.is_empty():
				continue
			var key := _bucket_key(cell, bucket.kind, bucket.species, lod)
			if _upload_bucket(key, generator, bucket.species, lod, flat, shadow, seen):
				keys.append(key)
		base += count
	_cell_keys[cell] = keys


# @AI:FN <=_upload_cell_batches ; fixed distance steps with hysteresis, NaN falls to the far level
# @AI:INVARIANT a level is entered at band_end * (1 + H) and left at band_end * (1 - H): a boundary camera cannot oscillate
func _lod_for_distance(distance: float, previous_lod: int) -> int:
	for i in LOD_DISTANCES.size():
		var enter := LOD_DISTANCES[i]
		if previous_lod > i:
			enter *= 1.0 - LOD_HYSTERESIS
		elif previous_lod < i:
			enter *= 1.0 + LOD_HYSTERESIS
		if distance <= enter:
			return i
	return LOD_DISTANCES.size()


# @AI:FN <=_process ; camera step or view turn, the same gate the road LOD uses
func _camera_changed() -> bool:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return false
	var pos := cam.global_position
	var dir := -cam.global_transform.basis.z
	if pos.distance_to(_cam_pos) < CAM_STEP and dir.dot(_cam_dir) > CAM_TURN_DOT:
		return false
	_cam_pos = pos
	_cam_dir = dir
	return true


# @AI:FN <=rebuild ; node pass: junction corner bands and deg-2 transition seam bands
# @AI:INVARIANT node settings: the node override wins, otherwise the global record applies
func _collect_node_props(buckets: Array[PropBucket], bucket_index: Dictionary[Vector3i, int], placed: int) -> int:
	var band_map: Dictionary[int, Array] = _mesh_builder.get_node_prop_band_map()
	if band_map.is_empty():
		return placed
	for nid: int in graph.nodes:
		if placed >= MAX_PROPS:
			return placed
		var resolved: SidewalkPropSettings = graph.get_node_prop_override(nid)
		if resolved == null:
			resolved = settings
		if resolved == null or not resolved.is_active():
			continue
		if not band_map.has(nid):
			continue
		var bands: Array[PackedVector3Array] = band_map[nid]
		if bands.is_empty():
			continue
		var context := PropContext.new()
		context.node_id = int(nid)
		context.edge = null
		context.curve = null
		context.settings = resolved
		context.bands = bands
		placed = _collect_props(context, buckets, bucket_index, placed)
	return placed


# @AI:FN <=rebuild ; run every generator, bucket each prop by 128m cell, family and species
func _collect_props(context: PropContext, buckets: Array[PropBucket], bucket_index: Dictionary[Vector3i, int], placed: int) -> int:
	for generator: PropGenerator in _generators:
		var props := generator.generate(context)
		for prop: SidewalkProp in props:
			if placed >= MAX_PROPS:
				return placed
			# @AI:BOUNDARY a generator may only emit its own family: another mesh hook would draw it
			if prop.kind != generator.kind():
				continue
			# @AI:INVARIANT species stays below SPECIES_COUNT: _bucket_key packs kind and species
			if prop.species < 0 or prop.species >= PropSideSettings.SPECIES_COUNT:
				continue
			var origin := prop.transform.origin
			var cell := _cell_of(origin)
			# @AI:WHY cached cell: a refill must not append the same placement twice, and a visible plan
			# @AI:WHY no longer gates generation, so a pan re-uses the cache instead of regenerating
			if _cell_buckets.has(cell):
				continue
			# @AI:WHY generation time: scale and tint only depend on the origin, a re-selection must not hash them again
			var scale := generator.instance_scale(prop.species, 0, origin)
			# @AI:BOUNDARY a non-finite or non-positive scale would collapse the tree into the ground
			if not is_finite(scale) or scale <= 0.0:
				scale = 1.0
			_bucket_for(buckets, bucket_index, cell, prop.kind, prop.species).add(prop.transform, scale, generator.instance_tint(prop.species, origin))
			placed += 1
	return placed


# @AI:FN <=no in-app caller today: kept for a future selective filter ; true when a cell still needs batches: uncached and inside the road plan
func _cell_wanted(cell: Vector2i) -> bool:
	if _cell_buckets.has(cell):
		return false
	if _mesh_builder == null or not _mesh_builder.has_visible_plan():
		return true
	return _mesh_builder.is_cell_visible(cell)


# @AI:FN <=_collect_props, _bucket_for ; floor the world position onto the 128m grid
func _cell_of(origin: Vector3) -> Vector2i:
	return Vector2i(int(floorf(origin.x / CELL_SIZE)), int(floorf(origin.z / CELL_SIZE)))


# @AI:FN <=_collect_props ; one bucket per (cell, kind, species), appended in first-seen order
# @AI:INVARIANT the caller adds the placement: the bucket only stores packed rows and tints
func _bucket_for(buckets: Array[PropBucket], bucket_index: Dictionary[Vector3i, int], cell: Vector2i, kind: int, species: int) -> PropBucket:
	var key := _bucket_key(cell, kind, species, 0)
	if bucket_index.has(key):
		return buckets[bucket_index[key]]
	var bucket := PropBucket.new()
	bucket.cell = cell
	bucket.kind = kind
	bucket.species = species
	bucket.lod = 0
	buckets.append(bucket)
	bucket_index[key] = buckets.size() - 1
	return bucket


# @AI:FN <=_bucket_for, _upload_cell_batches, rebuild seen set ; one namespace: cell + family + species + lod
# @AI:INVARIANT species stays below SPECIES_COUNT and lod below LOD_COUNT: the packed z coordinate cannot collide
func _bucket_key(cell: Vector2i, kind: int, species: int, lod: int) -> Vector3i:
	return Vector3i(cell.x, cell.y, (kind * PropSideSettings.SPECIES_COUNT + species) * PropMeshFactory.LOD_COUNT + lod)


# @AI:FN <=_upload_cell_batches ; one MultiMesh per (cell, family, species, lod), buffer written in one call
# @AI:INVARIANT mesh is assigned before instance_count: a mesh swap resets the count
# @AI:WHY buffer: one upload replaces N set_instance_transform plus N set_instance_color calls
func _upload_bucket(key: Vector3i, generator: PropGenerator, species: int, lod: int, flat: PackedFloat32Array, shadow: PackedFloat32Array, seen: Dictionary[Vector3i, bool]) -> bool:
	var instance: MultiMeshInstance3D = _active.get(key)
	var mesh: ArrayMesh = null
	if generator != null:
		mesh = generator.mesh_for(species, lod)
	# @AI:BOUNDARY an unregistered family or a missing mesh retires the stale batch
	if mesh == null:
		if instance != null:
			_recycle(key)
		return false
	if instance == null:
		instance = _take_instance()
		instance.name = "PropCell%d_%d_%d" % [key.x, key.y, key.z]
		_active[key] = instance
	var multimesh := instance.multimesh
	# @AI:HAZARD transform_format, use_colors and mesh are writable only while the buffer is empty
	multimesh.instance_count = 0
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_colors = true
	multimesh.mesh = mesh
	multimesh.instance_count = flat.size() / FLOATS_PER_INSTANCE
	multimesh.buffer = flat
	instance.material_override = generator.material_for(species)
	# @AI:WHY proxy: the lod0 mesh is 607k triangles, casting it every frame dropped the frame rate even when no tree was on screen
	var casts := lod < LOD_SHADOW_LEVELS
	if lod < LOD_SHADOW_LEVELS and generator.supports_lod(species):
		casts = not _upload_shadow_bucket(key, generator, species, shadow)
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if casts else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	instance.visible = true
	seen[key] = true
	return true


# @AI:FN <=_upload_bucket ; shadow only batch on a cheap lod mesh, same transforms, no colour buffer
# @AI:WHY the sun frustum covers casters behind the camera: the visible mesh must never own the shadow draw
func _upload_shadow_bucket(key: Vector3i, generator: PropGenerator, species: int, flat: PackedFloat32Array) -> bool:
	var mesh := generator.mesh_for(species, LOD_SHADOW_SOURCE)
	if mesh == null or flat.is_empty():
		return false
	var proxy: MultiMeshInstance3D = _shadow_active.get(key)
	if proxy == null:
		proxy = _take_shadow_proxy()
		_shadow_active[key] = proxy
	var multimesh := proxy.multimesh
	# @AI:HAZARD transform_format, use_colors and mesh are writable only while the buffer is empty
	multimesh.instance_count = 0
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_colors = false
	multimesh.mesh = mesh
	multimesh.instance_count = flat.size() / PropBucket.FLOATS_PER_TRANSFORM
	multimesh.buffer = flat
	proxy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	proxy.visible = true
	_shadow_seen[key] = true
	return true


# @AI:FN <=_upload_bucket ; recycle a hidden instance or create one under this node
# @AI:WHY range: the engine drops a whole cell batch by distance before any draw is submitted
func _take_instance() -> MultiMeshInstance3D:
	if not _pool.is_empty():
		return _pool.pop_back()
	var created := MultiMeshInstance3D.new()
	var multimesh := MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	created.multimesh = multimesh
	created.visibility_range_end = view_radius
	created.visibility_range_end_margin = CELL_SIZE * 0.5
	add_child(created)
	return created


# @AI:FN <=rebuild, _clear_visible ; hide + recycle, never free
func _recycle(key: Vector3i) -> void:
	var instance: MultiMeshInstance3D = _active.get(key)
	_active.erase(key)
	if instance == null or not is_instance_valid(instance):
		return
	_hide(instance)
	_pool.append(instance)


# @AI:FN <=_recycle, clear ; drop every instance of one batch, the node stays in the tree
func _hide(instance: MultiMeshInstance3D) -> void:
	var multimesh := instance.multimesh
	if multimesh != null:
		multimesh.instance_count = 0
	instance.visible = false


# @AI:FN <=_upload_bucket ; recycle a hidden shadow batch or create one under this node
func _take_shadow_proxy() -> MultiMeshInstance3D:
	if not _shadow_pool.is_empty():
		return _shadow_pool.pop_back()
	var created := MultiMeshInstance3D.new()
	var multimesh := MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	created.multimesh = multimesh
	created.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	created.visibility_range_end = view_radius
	created.visibility_range_end_margin = CELL_SIZE * 0.5
	add_child(created)
	return created


# @AI:FN <=_refresh_visibility, _clear_visible ; hide + recycle a shadow proxy, never free
func _recycle_shadow(key: Vector3i) -> void:
	var proxy: MultiMeshInstance3D = _shadow_active.get(key)
	_shadow_active.erase(key)
	if proxy == null or not is_instance_valid(proxy):
		return
	_hide(proxy)
	_shadow_pool.append(proxy)


# @AI:FN <=rebuild when graph or curve source missing ; hide every batch
func _clear_visible() -> void:
	for key: Vector3i in _active.keys():
		_recycle(key)
	for key: Vector3i in _shadow_active.keys():
		_recycle_shadow(key)


# @AI:FN <=HUD stats, main metrics ; uploaded instances of every visible batch
func prop_count() -> int:
	var total := 0
	for key: Vector3i in _active:
		var instance: MultiMeshInstance3D = _active[key]
		if instance == null or not is_instance_valid(instance) or not instance.visible:
			continue
		if instance.multimesh == null:
			continue
		total += instance.multimesh.instance_count
	return total


# @AI:FN <=no in-app caller today: teardown/test hook ; every batch dropped and every pooled node freed
func clear() -> void:
	for key: Vector3i in _active.keys():
		_recycle(key)
	for key: Vector3i in _shadow_active.keys():
		_recycle_shadow(key)
	_active.clear()
	_shadow_active.clear()
	_reset_cell_cache()
	for instance: MultiMeshInstance3D in _pool:
		if is_instance_valid(instance):
			instance.queue_free()
	_pool.clear()
	for proxy: MultiMeshInstance3D in _shadow_pool:
		if is_instance_valid(proxy):
			proxy.queue_free()
	_shadow_pool.clear()
	_dirty = false
