class_name CameraPose
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=camera_pose_record|deps=camera_rig.gd|callers=session_snapshot.gd|risk=1
#@ai:tags=save,camera,pose,record
# @AI:INVARIANT clamps live in CameraRig.set_pose: this record only carries raw values

# @AI:VAR orbit pose: target is the look-at point, distance along the spherical offset
var target := Vector3.ZERO
var distance := CameraRig.DEFAULT_DISTANCE
var yaw := deg_to_rad(CameraRig.YAW_DEFAULT)
var pitch := deg_to_rad(CameraRig.PITCH_DEFAULT)



# @AI:FN <=SessionSnapshot.capture ; snapshot of the live orbit state
static func capture(rig: CameraRig) -> CameraPose:
	var pose := CameraPose.new()
	if rig == null:
		return pose
	pose.target = rig.target
	pose.distance = rig.distance
	pose.yaw = rig.yaw
	pose.pitch = rig.pitch
	return pose


# @AI:FN <=SessionSnapshot.apply_to ; CameraRig clamps every field on the way in
func apply_to(rig: CameraRig) -> void:
	if rig == null:
		return
	rig.set_pose(target, distance, yaw, pitch)


# @AI:FN <=SessionSnapshot.to_dict ; plain record, Vector3 round-trips natively
func to_dict() -> Dictionary:
	return {
		"target": target,
		"distance": distance,
		"yaw": yaw,
		"pitch": pitch,
	}


# @AI:FN <=SessionSnapshot.from_dict ; missing or wrong-typed rows fall back to defaults
static func from_dict(data: Dictionary) -> CameraPose:
	var pose := CameraPose.new()
	var raw_target: Variant = data.get("target", Vector3.ZERO)
	if raw_target is Vector3:
		pose.target = Vector3(raw_target.x, 0.0, raw_target.z)
	pose.distance = float(data.get("distance", pose.distance))
	pose.yaw = float(data.get("yaw", pose.yaw))
	pose.pitch = float(data.get("pitch", pose.pitch))
	return pose
