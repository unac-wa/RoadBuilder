class_name SectorLayer
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_sector_layer|deps=surface_builder.gd|callers=road_mesh_builder.gd|risk=3
#@ai:tags=mesh,layer,sector,chunk,pool,lod,visibility,retain,hide,show,deferred
# @AI:INVARIANT one MeshInstance3D per composed chunk, keyed by (cell_size, key); it may be hidden
# @AI:INVARIANT hiding keeps the mesh: a chunk back in the plan toggles visible, it never composes
# @AI:INVARIANT a chunk leaving the plan is only hidden by flush_deferred, after its replacement landed
# @AI:CONSTRAINT never queue_free an instance outside discard: toggling LOD must not allocate a node
# @AI:CONSTRAINT a dirty chunk must be invalidated: a retained stale mesh would never refresh

# @AI:VAR retained hidden chunks per layer: caps the mesh memory of the whole layer
const HIDDEN_CAP := 64
# @AI:VAR deferred chunks per layer: a camera that never stops moving must not pile up old chunks
const DEFERRED_CAP := 24

# @AI:VAR layer binding: shared material + parent node own visibility and shading
var material: Material
var parent: Node3D

# @AI:VAR retained chunk table: id -> instance, a hidden chunk keeps its mesh for an instant show
# @AI:SCHEMA _active: chunk:Vector3i -> MeshInstance3D
var _active: Dictionary[Vector3i, MeshInstance3D] = {}
# @AI:VAR composed-but-empty ids: without it every plan refresh re-walks an empty chunk
var _empty: Dictionary[Vector3i, bool] = {}
# @AI:VAR deferred hide: a chunk out of the plan stays drawn until the replacement mesh lands
var _deferred: Dictionary[Vector3i, bool] = {}
# @AI:VAR hidden FIFO: oldest entry is evicted first, stale ids are skipped on trim
var _hidden: Array[Vector3i] = []
var _hidden_ids: Dictionary[Vector3i, bool] = {}
var _pool: Array[MeshInstance3D] = []
var _layer_name := ""
var _cast_shadow := false
var _serial := 0


# @AI:FN <=road_mesh_builder.setup ; solid layers cast, overlay ribbons stay shadowless
func _init(p_parent: Node3D, layer_name: String, p_material: Material, p_cast_shadow := false) -> void:
	parent = p_parent
	_layer_name = layer_name
	material = p_material
	_cast_shadow = p_cast_shadow


# @AI:FN <=upload/mesh_sector_publisher.gd:upload_chunk_cell ; swap one chunk mesh, instance reused
# @AI:WHY empty surface clears: a chunk that lost its paint must not keep the old mesh
func upload_cell(cell_size: float, key: Vector2i, surface: SurfaceBuilder) -> void:
	if surface == null or surface.is_empty():
		clear_cell(cell_size, key)
		return
	var id := _cell_id(cell_size, key)
	_empty.erase(id)
	_deferred.erase(id)
	_hidden_ids.erase(id)
	var instance: MeshInstance3D = _active.get(id)
	if instance == null:
		instance = _take_instance()
		_active[id] = instance
	instance.mesh = surface.build(material)
	instance.visible = true


# @AI:FN <=road_mesh_builder._apply_visibility ; cached chunk rejoins the plan without a compose
# @AI:WHY no upload: the mesh already matches the cached parts, only the flag changed
func show_cell(cell_size: float, key: Vector2i) -> void:
	var id := _cell_id(cell_size, key)
	var instance: MeshInstance3D = _active.get(id)
	if instance == null:
		return
	_deferred.erase(id)
	_hidden_ids.erase(id)
	if not instance.visible:
		instance.visible = true


# @AI:FN <=road_mesh_builder._sync_overlay_cell ; hide but keep the mesh for a later instant show
func hide_cell(cell_size: float, key: Vector2i) -> void:
	var id := _cell_id(cell_size, key)
	_deferred.erase(id)
	_hide_now(id)
	_trim_hidden()


# @AI:FN <=road_mesh_builder._apply_visibility ; out-of-plan chunks keep drawing until the swap lands
# @AI:WHY deferred: a tier change replaces every chunk key, an instant hide would open a hole
func hide_others(visible_cells: Dictionary[Vector3i, bool]) -> void:
	for chunk in _active.keys():
		var id: Vector3i = chunk
		if visible_cells.has(id):
			continue
		var instance: MeshInstance3D = _active[id]
		if instance.visible:
			_deferred[id] = true
	_trim_deferred()


# @AI:FN <=upload/mesh_lod_planner.gd:_apply_visibility, drain_compose ; hide every deferred chunk at once
# @AI:WHY afterwards: the replacement meshes are drawn, so the old geometry can drop without a gap
func flush_deferred() -> void:
	if _deferred.is_empty():
		return
	for chunk in _deferred.keys():
		_hide_now(chunk)
	_deferred.clear()
	_trim_hidden()


# @AI:FN <=upload/mesh_sector_publisher.gd:_collect_dirty_chunks ; invalidate one chunk, its next show composes
# @AI:WHY forget: a dirty chunk must not keep a retained mesh, the old geometry is stale
func clear_cell(cell_size: float, key: Vector2i) -> void:
	var id := _cell_id(cell_size, key)
	_empty.erase(id)
	_deferred.erase(id)
	_hidden_ids.erase(id)
	var instance: MeshInstance3D = _active.get(id)
	if instance == null:
		return
	_active.erase(id)
	instance.mesh = null
	instance.visible = false
	_pool.append(instance)


# @AI:FN <=upload/mesh_sector_publisher.gd:upload_chunk_cell ; composed and empty, keep the id to skip re-compose
func mark_empty(cell_size: float, key: Vector2i) -> void:
	var id := _cell_id(cell_size, key)
	_deferred.erase(id)
	_hidden_ids.erase(id)
	var instance: MeshInstance3D = _active.get(id)
	if instance != null:
		_active.erase(id)
		instance.mesh = null
		instance.visible = false
		_pool.append(instance)
	_empty[id] = true


# @AI:FN <=road_mesh_builder._apply_visibility ; composed probe: a mesh exists or the chunk is empty
func has_cell(cell_size: float, key: Vector2i) -> bool:
	var id := _cell_id(cell_size, key)
	return _active.has(id) or _empty.has(id)


# @AI:FN <=upload/mesh_sector_publisher.gd:clear ; full job: every cached mesh is stale, keep nodes
func clear_cache() -> void:
	_deferred.clear()
	_hidden.clear()
	_hidden_ids.clear()
	_empty.clear()
	for instance: MeshInstance3D in _active.values():
		instance.mesh = null
		instance.visible = false
		_pool.append(instance)
	_active.clear()


# @AI:FN <=road_mesh_builder._setup_arrow_stickers ; teardown of a replaced layer, nodes are freed
# @AI:WHY discard: a rebuilt sticker table creates new layers, the old chunk nodes must not linger
func discard() -> void:
	for instance: MeshInstance3D in _active.values():
		if is_instance_valid(instance):
			instance.queue_free()
	for instance: MeshInstance3D in _pool:
		if is_instance_valid(instance):
			instance.queue_free()
	_active.clear()
	_pool.clear()
	_empty.clear()
	_deferred.clear()
	_hidden.clear()
	_hidden_ids.clear()


# @AI:FN <=upload_cell, show_cell, hide_cell, clear_cell, mark_empty, has_cell ; one namespace
func _cell_id(cell_size: float, key: Vector2i) -> Vector3i:
	return Vector3i(int(cell_size), key.x, key.y)


# @AI:FN <=upload_cell ; recycle a hidden instance or create one under the layer parent
func _take_instance() -> MeshInstance3D:
	if not _pool.is_empty():
		var reused: MeshInstance3D = _pool.pop_back()
		return reused
	_serial += 1
	var instance := MeshInstance3D.new()
	instance.name = "%s#%d" % [_layer_name, _serial]
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if _cast_shadow else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(instance)
	return instance


# @AI:FN <=hide_cell, flush_deferred ; one hide: mesh stays, the FIFO remembers it for eviction
func _hide_now(id: Vector3i) -> void:
	var instance: MeshInstance3D = _active.get(id)
	if instance == null or not instance.visible:
		return
	instance.visible = false
	_hidden_ids[id] = true
	_hidden.append(id)


# @AI:FN <=hide_others ; force the oldest deferred chunk down once the set outgrows its cap
# @AI:WHY cap: a camera that keeps composing would otherwise keep every left chunk drawn
func _trim_deferred() -> void:
	var overflow := _deferred.size() - DEFERRED_CAP
	if overflow <= 0:
		return
	for chunk in _deferred.keys():
		if overflow <= 0:
			break
		var id: Vector3i = chunk
		_deferred.erase(id)
		_hide_now(id)
		overflow -= 1
	_trim_hidden()


# @AI:FN <=hide_cell, flush_deferred ; drop the oldest hidden mesh past the cap, never a visible one
# @AI:WHY stale ids: show_cell clears the flag but the FIFO entry stays until it reaches the front
func _trim_hidden() -> void:
	while _hidden.size() > HIDDEN_CAP:
		var id: Vector3i = _hidden[0]
		_hidden.remove_at(0)
		if not _hidden_ids.has(id):
			continue
		_hidden_ids.erase(id)
		var instance: MeshInstance3D = _active.get(id)
		if instance == null:
			continue
		_active.erase(id)
		instance.mesh = null
		instance.visible = false
		_pool.append(instance)
