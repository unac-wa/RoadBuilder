class_name SignalSpec
extends RefCounted

# One approach and its crossing. The node is the panel owner for grouped junctions.
var node_id := -1
var edge_id := -1
var pos := Vector3.ZERO
var dir := Vector3.ZERO
var vehicle_pole_pos := Vector3.ZERO
var right_pole := 0.0
var left_pole := 0.0
var has_crosswalk := false
var lane_slots := PackedInt32Array()
var lane_kinds := PackedInt32Array()
var lane_offsets := PackedFloat32Array()


func same_layout(other: SignalSpec) -> bool:
	return has_crosswalk == other.has_crosswalk and lane_slots == other.lane_slots and lane_kinds == other.lane_kinds


func same_placement(other: SignalSpec) -> bool:
	return pos.is_equal_approx(other.pos) and dir.is_equal_approx(other.dir) \
		and vehicle_pole_pos.is_equal_approx(other.vehicle_pole_pos) \
		and is_equal_approx(right_pole, other.right_pole) and is_equal_approx(left_pole, other.left_pole) \
		and lane_offsets == other.lane_offsets
