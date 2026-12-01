class_name SectorLayer
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_sector_layer|deps=surface_builder.gd|callers=road_mesh_builder.gd|risk=3
#@ai:tags=mesh,layer,sector,chunk,pool,lod,visibility
# @AI:INVARIANT one MeshInstance3D per visible chunk, keyed by (cell_size, key); pool reuses them
# @AI:INVARIANT clearing a chunk drops its mesh: a stale chunk must recompose when shown again
# @AI:CONSTRAINT never queue_free an instance: toggling LOD would allocate a node per switch

# @AI:VAR layer binding: shared material + parent node own visibility and shading
var material: Material
var parent: Node3D

# @AI:VAR instance pool: active chunk -> instance, hidden instances stay as children
# @AI:SCHEMA _active: chunk:Vector3i -> MeshInstance3D
var _active: Dictionary[Vector3i, MeshInstance3D] = {}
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


# @AI:FN <=road_mesh_builder._upload_chunk_cell ; swap one chunk mesh, instance reused
# @AI:WHY empty surface clears: a chunk that lost its paint must not keep the old mesh
func upload_cell(cell_size: float, key: Vector2i, surface: SurfaceBuilder) -> void:
	if surface == null or surface.is_empty():
		clear_cell(cell_size, key)
		return
	var id := _cell_id(cell_size, key)
	var instance: MeshInstance3D = _active.get(id)
	if instance == null:
		instance = _take_instance()
		_active[id] = instance
	instance.mesh = surface.build(material)
	instance.visible = true


# @AI:FN <=road_mesh_builder._upload_chunk_cell ; hide + recycle, never free
func clear_cell(cell_size: float, key: Vector2i) -> void:
	var id := _cell_id(cell_size, key)
	var instance: MeshInstance3D = _active.get(id)
	if instance == null:
		return
	_active.erase(id)
	instance.mesh = null
	instance.visible = false
	_pool.append(instance)


# @AI:FN <=road_mesh_builder._apply_visibility ; hide every active chunk outside the plan
func hide_others(visible_cells: Dictionary[Vector3i, bool]) -> void:
	for chunk in _active.keys():
		var id: Vector3i = chunk
		if visible_cells.has(id):
			continue
		var instance: MeshInstance3D = _active[id]
		_active.erase(id)
		instance.mesh = null
		instance.visible = false
		_pool.append(instance)


# @AI:FN <=road_mesh_builder._apply_visibility ; mesh presence probe for the compose queue
func has_cell(cell_size: float, key: Vector2i) -> bool:
	return _active.has(_cell_id(cell_size, key))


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


# @AI:FN <=upload_cell, clear_cell, has_cell ; one namespace: cell size + key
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
