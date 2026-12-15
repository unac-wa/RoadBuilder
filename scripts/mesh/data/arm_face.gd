class_name ArmFace
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=arm_face_frame|deps=none|callers=road_mesh_builder.gd,main.gd,arm_handle_data.gd|risk=3
#@ai:tags=junction,arm.face,geometry,face
# @AI:INVARIANT center == node + outward*trim + left*lateral
# @AI:INVARIANT outward/left are flat (y=0) orthonormal directions

# @AI:VAR face origin + frame
var center := Vector3.ZERO
var outward := Vector3.ZERO
var left := Vector3.ZERO

# @AI:VAR face dimensions and shifts
var half_width := 0.0
var lateral := 0.0
var slide := 0.0
