class_name PropMeshFactory
extends RefCounted

const ProceduralTreeMesh = preload("res://scripts/mesh/props/procedural_tree_mesh.gd")
const LOD_COUNT := 4

# All species share one opaque material. Instance tint multiplies the baked vertex colours.
static var _meshes: Dictionary[int, ArrayMesh] = {}
static var _material: StandardMaterial3D
static var _worker: Thread
static var _prepared: Dictionary[int, ProceduralTreeMesh.Geometry] = {}
static var _started := false


# Only packed CPU arrays are built off-thread. The first visible batch
# creates its ArrayMesh on the main thread and releases those arrays.
static func preload_lods() -> void:
	if _started:
		return
	_started = true
	_worker = Thread.new()
	if _worker.start(_prepare_geometry) != OK:
		_worker = null


static func _prepare_geometry() -> Dictionary[int, ProceduralTreeMesh.Geometry]:
	var result: Dictionary[int, ProceduralTreeMesh.Geometry] = {}
	for species in range(1, PropSideSettings.SPECIES_COUNT):
		for level in LOD_COUNT:
			result[species * LOD_COUNT + level] = ProceduralTreeMesh.build(species, level)
	return result


static func finish_preload(block := false) -> bool:
	if _worker == null:
		return true
	if not block and _worker.is_alive():
		return false
	_prepared = _worker.wait_to_finish()
	_worker = null
	for key: int in _meshes:
		_prepared.erase(key)
	return true


static func tree_mesh(species: int, lod := 0) -> ArrayMesh:
	var resolved := resolve_species(species)
	var level := clampi(lod, 0, LOD_COUNT - 1)
	var key := resolved * LOD_COUNT + level
	if not _meshes.has(key):
		finish_preload(true)
		var geometry: ProceduralTreeMesh.Geometry = _prepared.get(key)
		if geometry == null:
			geometry = ProceduralTreeMesh.build(resolved, level)
		_meshes[key] = geometry.mesh()
		_prepared.erase(key)
	return _meshes[key]


static func tree_material(_species: int) -> StandardMaterial3D:
	if _material == null:
		_material = StandardMaterial3D.new()
		_material.vertex_color_use_as_albedo = true
		_material.vertex_color_is_srgb = true
		_material.roughness = 0.9
		_material.albedo_texture = _leaf_detail()
		_material.uv1_triplanar = true
		_material.uv1_scale = Vector3.ONE * 0.5
	return _material


static func resolve_species(species: int) -> int:
	if species == PropSideSettings.Species.CONIFER or species == PropSideSettings.Species.SHRUB:
		return species
	return PropSideSettings.Species.BROADLEAF


# Mipmaps average fine canopy shading to a stable colour beyond street level.
static func _leaf_detail() -> NoiseTexture2D:
	var noise := FastNoiseLite.new()
	noise.frequency = 0.16
	noise.fractal_octaves = 3
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 0.43, 0.55, 1.0])
	gradient.colors = PackedColorArray([Color(0.32, 0.35, 0.29), Color(0.66, 0.69, 0.61), Color.WHITE, Color.WHITE])
	var texture := NoiseTexture2D.new()
	texture.width = 256
	texture.height = 256
	texture.seamless = true
	texture.generate_mipmaps = true
	texture.color_ramp = gradient
	texture.noise = noise
	return texture
