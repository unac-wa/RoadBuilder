class_name PropMeshFactory
extends RefCounted

const ProceduralTreeMesh = preload("res://scripts/mesh/props/procedural_tree_mesh.gd")
const LOD_COUNT := 4

# Preload the six small Blender meshes so exports include them without a Blender dependency.
const STREET_MODELS := [
	[preload("res://models/vegetation/tree_1_0.res"), preload("res://models/vegetation/tree_1_1.res")],
	[preload("res://models/vegetation/tree_2_0.res"), preload("res://models/vegetation/tree_2_1.res")],
	[preload("res://models/vegetation/tree_3_0.res"), preload("res://models/vegetation/tree_3_1.res")],
]
const SHOOTS := preload("res://models/vegetation/shoots.res")
const FIRST_SOLID_LOD := 2
const FOLIAGE_SHADER := preload("res://scripts/mesh/props/foliage.gdshader")
const SOLID_SHADER := preload("res://scripts/mesh/props/solid_canopy.gdshader")
static var _foliage: ShaderMaterial

static var _meshes: Dictionary[int, ArrayMesh] = {}
static var _material: ShaderMaterial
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
		for level in range(FIRST_SOLID_LOD, LOD_COUNT):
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
	if level < FIRST_SOLID_LOD:
		return STREET_MODELS[resolved - 1][level]
	var key := resolved * LOD_COUNT + level
	if not _meshes.has(key):
		finish_preload(true)
		var geometry: ProceduralTreeMesh.Geometry = _prepared.get(key)
		if geometry == null:
			geometry = ProceduralTreeMesh.build(resolved, level)
		_meshes[key] = geometry.mesh()
		_prepared.erase(key)
	return _meshes[key]


static func tree_material(_species: int, lod := 0) -> Material:
	if lod < FIRST_SOLID_LOD:
		if _foliage == null:
			_foliage = ShaderMaterial.new()
			_foliage.shader = FOLIAGE_SHADER
			_foliage.set_shader_parameter(&"shoots", SHOOTS)
		return _foliage
	if _material == null:
		_material = ShaderMaterial.new()
		_material.shader = SOLID_SHADER
		_material.set_shader_parameter(&"detail", _leaf_detail())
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
