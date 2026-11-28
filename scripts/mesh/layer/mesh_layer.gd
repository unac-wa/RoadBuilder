class_name MeshLayer
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_layer_binding|deps=surface_builder.gd|callers=road_mesh_builder.gd|risk=2
#@ai:tags=mesh,layer,surface,array
# @AI:INVARIANT instance.mesh is written only through upload(); assignment forces re-upload

# @AI:VAR layer instance + shared material
var instance: MeshInstance3D
var material: Material


# @AI:FN <=road_mesh_builder.setup ; creates a shadowless layer node
func _init(parent: Node3D, layer_name: String, p_material: Material) -> void:
	material = p_material
	instance = MeshInstance3D.new()
	instance.name = layer_name
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(instance)


# @AI:FN <=road_mesh_builder.rebuild ; empty builder clears the layer
func upload(surface: SurfaceBuilder) -> void:
	instance.mesh = surface.build(material)
