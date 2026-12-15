class_name MeshLayer
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_layer_binding|deps=surface_builder.gd|callers=road_mesh_builder.gd|risk=2
#@ai:tags=mesh,layer,surface,array,buffer.reuse
# @AI:INVARIANT instance.mesh is assigned once, on the first upload
# @AI:INVARIANT every later upload refills that same ArrayMesh; only its surface is replaced
# @AI:WHY reuse: a new ArrayMesh per rebuild re-creates the Mesh RID and re-registers every surface

# @AI:VAR layer instance + shared material
var instance: MeshInstance3D
var material: Material
# @AI:VAR reusable ArrayMesh, created lazily by the first upload
var _mesh: ArrayMesh


# @AI:FN <=road_mesh_builder.setup ; solid layers cast, overlay ribbons stay shadowless
func _init(parent: Node3D, layer_name: String, p_material: Material, p_cast_shadow := false) -> void:
	material = p_material
	instance = MeshInstance3D.new()
	instance.name = layer_name
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if p_cast_shadow else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(instance)


# @AI:FN <=road_mesh_builder.rebuild ; empty builder clears the surface, so the layer still blanks out
# @AI:SYNC surface_builder.gd:build_into
func upload(surface: SurfaceBuilder) -> void:
	if _mesh == null:
		_mesh = ArrayMesh.new()
		instance.mesh = _mesh
	surface.build_into(_mesh, material)
