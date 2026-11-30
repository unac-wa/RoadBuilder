class_name SidewalkPropBuilder
extends Node3D

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sidewalk_prop_builder|deps=road_graph.gd,road_edge.gd,curve_sample.gd,sidewalk_prop_settings.gd,prop_side_settings.gd,prop_context.gd,prop_generator.gd,prop_bucket.gd,sidewalk_prop.gd,tree_prop_generator.gd,road_mesh_builder.gd|callers=main.gd|risk=4
#@ai:tags=prop,sidewalk,tree,multimesh,cell,batch,rebuild,throttle,pool,node.band,junction.prop,node.props
# @AI:INVARIANT one MultiMeshInstance3D per (cell, kind, species); instances are reused, never freed by a rebuild
# @AI:INVARIANT a rebuild only reads the graph: trees are regenerated from the seeded generators
# @AI:INVARIANT every instance transform is world space: this node never moves from the origin
# @AI:INVARIANT node bands come from the mesh builder cache: this builder never samples geometry itself
# @AI:SYNC road_mesh_builder.gd:get_edge_curve ; scatters along the same curve the sidewalk mesh used
# @AI:SYNC road_mesh_junction.gd:get_node_prop_band_map ; junction and transition seam bands
# @AI:SYNC road_mesh_builder.gd:mesh_rebuilt ; one throttled rebuild per settled mesh pass
# @AI:CONSTRAINT never queue_free an instance during rebuild: recycle into _pool instead

# @AI:VAR sector cell size: mirrors the mesh builder chunk grid
const CELL_SIZE := 128.0
# @AI:VAR rebuild throttle: one drag emits graph.changed dozens of times
const REBUILD_MIN_INTERVAL_MSEC := 80
# @AI:VAR hard cap on uploaded props: guards a pathological spacing value
const MAX_PROPS := 20000

# @AI:VAR source graph + settings; settings is the global record, edges may override it
var graph: RoadGraph
var settings := SidewalkPropSettings.new()

# @AI:VAR edge id -> CurveSample provider, one generator per prop family
var _curve_source: Callable
var _generators: Array[PropGenerator] = []
var _by_kind: Dictionary[int, PropGenerator] = {}

# @AI:VAR band source: junction corners and deg-2 transition seams of the settled mesh pass
var _mesh_builder: RoadMeshBuilder

# @AI:VAR live batches keyed by Vector3i(cell.x, cell.y, kind * SPECIES_COUNT + species)
var _active: Dictionary[Vector3i, MultiMeshInstance3D] = {}
var _pool: Array[MultiMeshInstance3D] = []

# @AI:VAR throttle state: dirty flag set by signals, flushed in _process
var _dirty := false
var _last_rebuild_msec := 0


# @AI:BLOCK tags=api,setup,signal.wiring
# @AI:FN <=main.gd:_ready ; one-time wiring, then wait for the settled mesh pass
# @AI:WHY not graph.changed: a curve read during a staged job would see half merged samples
func setup(p_graph: RoadGraph, p_mesh_builder: RoadMeshBuilder) -> void:
	graph = p_graph
	_mesh_builder = p_mesh_builder
	_curve_source = Callable()
	_generators.clear()
	_by_kind.clear()
	var trees := TreePropGenerator.new()
	_generators.append(trees)
	_by_kind[trees.kind()] = trees
	if p_mesh_builder != null:
		_curve_source = Callable(p_mesh_builder, "get_edge_curve")
		if not p_mesh_builder.mesh_rebuilt.is_connected(request_rebuild):
			p_mesh_builder.mesh_rebuilt.connect(request_rebuild)
	request_rebuild()


# @AI:FN <=HUD settings panel ; global record replaced, per-edge overrides still win
func set_settings(p_settings: SidewalkPropSettings) -> void:
	if p_settings == null:
		return
	settings = p_settings.copy()
	settings.sanitize()
	request_rebuild()


# @AI:FN <=setup, set_settings, <=road_mesh_builder.gd:mesh_rebuilt ; signal body stays empty
func request_rebuild() -> void:
	_dirty = true


# @AI:FN <=request_rebuild ; rebuild at most once per REBUILD_MIN_INTERVAL_MSEC
func _process(_delta: float) -> void:
	if not _dirty:
		return
	if Time.get_ticks_msec() - _last_rebuild_msec < REBUILD_MIN_INTERVAL_MSEC:
		return
	rebuild()


# @AI:BLOCK tags=rebuild,bucket,upload,recycle
# @AI:FN <=_process ; full pass: resolve settings per edge, bucket the props, upload the batches
# @AI:INVARIANT a bucket is created only when at least one prop landed in it
func rebuild() -> void:
	_dirty = false
	_last_rebuild_msec = Time.get_ticks_msec()
	if graph == null or not _curve_source.is_valid():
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
	var seen: Dictionary[Vector3i, bool] = {}
	for bucket: PropBucket in buckets:
		seen[_bucket_key(bucket.cell, bucket.kind, bucket.species)] = true
		_upload_bucket(bucket)
	# @AI:WHY iterate the registry: a batch that lost every prop must disappear
	for key: Vector3i in _active.keys():
		if seen.has(key):
			continue
		_recycle(key)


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
			_bucket_for(buckets, bucket_index, prop).transforms.append(prop.transform)
			placed += 1
	return placed


# @AI:FN <=_collect_props ; one bucket per (cell, kind, species), appended in first-seen order
func _bucket_for(buckets: Array[PropBucket], bucket_index: Dictionary[Vector3i, int], prop: SidewalkProp) -> PropBucket:
	var origin := prop.transform.origin
	var cell := Vector2i(int(floorf(origin.x / CELL_SIZE)), int(floorf(origin.z / CELL_SIZE)))
	var key := _bucket_key(cell, prop.kind, prop.species)
	if bucket_index.has(key):
		return buckets[bucket_index[key]]
	var bucket := PropBucket.new()
	bucket.cell = cell
	bucket.kind = prop.kind
	bucket.species = prop.species
	buckets.append(bucket)
	bucket_index[key] = buckets.size() - 1
	return bucket


# @AI:FN <=_bucket_for, rebuild seen set, _upload_bucket ; one namespace: cell + family + species
# @AI:INVARIANT species stays below SPECIES_COUNT: the packed z coordinate cannot collide
func _bucket_key(cell: Vector2i, kind: int, species: int) -> Vector3i:
	return Vector3i(cell.x, cell.y, kind * PropSideSettings.SPECIES_COUNT + species)


# @AI:FN <=rebuild ; one MultiMesh per bucket: family mesh + shared material, world transforms
# @AI:INVARIANT mesh is assigned before instance_count: a mesh swap resets the count
func _upload_bucket(bucket: PropBucket) -> void:
	var key := _bucket_key(bucket.cell, bucket.kind, bucket.species)
	var instance: MultiMeshInstance3D = _active.get(key)
	var generator: PropGenerator = _by_kind.get(bucket.kind)
	var mesh: ArrayMesh = null
	if generator != null:
		mesh = generator.mesh_for(bucket.species)
	# @AI:BOUNDARY an unregistered family or a missing mesh retires the stale batch
	if bucket.transforms.is_empty() or mesh == null:
		if instance != null:
			_recycle(key)
		return
	if instance == null:
		instance = _take_instance()
		instance.name = "PropCell%d_%d_%d" % [key.x, key.y, key.z]
		_active[key] = instance
	var multimesh := instance.multimesh
	# @AI:HAZARD transform_format and mesh are writable only while the buffer is empty
	multimesh.instance_count = 0
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.mesh = mesh
	multimesh.instance_count = bucket.transforms.size()
	for i in bucket.transforms.size():
		multimesh.set_instance_transform(i, bucket.transforms[i])
	instance.material_override = generator.material_for()
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	instance.visible = true


# @AI:FN <=_upload_bucket ; recycle a hidden instance or create one under this node
func _take_instance() -> MultiMeshInstance3D:
	if not _pool.is_empty():
		return _pool.pop_back()
	var created := MultiMeshInstance3D.new()
	var multimesh := MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	created.multimesh = multimesh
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


# @AI:FN <=rebuild when graph or curve source missing ; hide every batch
func _clear_visible() -> void:
	for key: Vector3i in _active.keys():
		_recycle(key)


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
	_active.clear()
	for instance: MultiMeshInstance3D in _pool:
		if is_instance_valid(instance):
			instance.queue_free()
	_pool.clear()
	_dirty = false
