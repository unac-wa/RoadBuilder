class_name CrossingSystem
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim.crossing_system|deps=lane_graph.gd,signal_controller.gd,signal_plan.gd|callers=sim_world.gd,follow_system.gd|risk=3
#@ai:tags=sim,crossing,stop.line,signal,barrier,red.light,yellow.light,pedestrian,yield,request
# @AI:IMPL stop line barrier provider for FollowSystem: one row per lane id, rebuilt every sim step
# @AI:IMPL red = hard stop, yellow = soft stop, green and no plan = no barrier
# @AI:IMPL a blocked lane parks its nose HOLD_MIN .. HOLD_MIN + HOLD_SPAN behind the painted line
# @AI:INVARIANT barrier_for and is_hard accept any int: an unknown id reads as no barrier
# @AI:INVARIANT tick runs before FollowSystem.tick, so a car sees the light state of this frame
# @AI:INVARIANT the three columns only resize when the lane table size changes; tick allocates nothing
# @AI:SPARE pedestrian request/yield arbitration is not implemented in this stage
# @AI:CONSTRAINT no Node, no mesh, no Log; must run headless under --script

# @AI:VAR sentinel: this lane end carries no stop line barrier
const NO_BARRIER := -1.0

# @AI:VAR fallback for an unknown lane: yellow is a soft stop, so an unknown id stays drivable
const DEFAULT_YELLOW_HARD := false

# @AI:VAR nose parking band behind the painted line, metres, drawn once per lane and kept fixed
const HOLD_MIN := 0.2
const HOLD_SPAN := 0.6

# @AI:VAR per lane id: stop line in metres, NO_BARRIER when the lane is released
var stop_s := PackedFloat32Array()

# @AI:VAR per lane id: 1 = red hard stop, 0 = yellow soft stop
var hard := PackedByteArray()

# @AI:VAR per lane id: random nose gap behind the line, so a queue never parks in a perfect row
var hold := PackedFloat32Array()

# @AI:VAR master switch: false releases every lane, the columns keep their size
var enabled := true


# @AI:FN <=sim_world when the lane table is rebuilt ; size both columns once, then release all
func setup(lanes: LaneGraph) -> void:
	var total := lanes.total_lanes if lanes != null else 0
	_ensure(total)
	clear()


# @AI:FN <=sim_world step, before FollowSystem.tick ; rebuild every lane barrier from the lights
# @AI:WHY fill instead of tracking dirty lanes: fill is one memcpy and keeps the rows consistent
func tick(lanes: LaneGraph, signals: SignalController) -> void:
	if lanes == null or signals == null or not enabled:
		clear()
		return
	_ensure(lanes.total_lanes)
	clear()
	for lane_id in lanes.total_lanes:
		if not lanes.is_valid(lane_id):
			continue
		var line := lanes.stop_line_of(lane_id)
		if line < 0.0:
			continue
		var arm := lanes.arm_of(lane_id)
		if arm < 0:
			continue
		var node := lanes.exit_node[lane_id]
		if not signals.has_plan(node):
			continue
		var state := signals.state_for(node, arm)
		# @AI:WHY GREEN and STATE_NONE share the release path: no plan means no light to obey
		if state == SignalPlan.State.GREEN or state == SignalController.STATE_NONE:
			continue
		stop_s[lane_id] = line
		hard[lane_id] = 0 if state == SignalPlan.State.YELLOW else 1


# @AI:FN <=FollowSystem._apply_barrier ; stop line metres, NO_BARRIER when free or unknown
func barrier_for(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= stop_s.size():
		return NO_BARRIER
	return stop_s[lane_id]


# @AI:FN <=FollowSystem._apply_barrier ; nose gap the car must keep behind that line, metres
func hold_gap(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= hold.size():
		return HOLD_MIN
	return hold[lane_id]


# @AI:FN <=FollowSystem._apply_barrier ; true only on red: yellow yields when braking is impossible
func is_hard(lane_id: int) -> bool:
	if lane_id < 0 or lane_id >= hard.size():
		return DEFAULT_YELLOW_HARD
	return hard[lane_id] == 1


# @AI:FN <=setup, tick, sim_world signal off ; release every lane, the table size is kept
func clear() -> void:
	stop_s.fill(NO_BARRIER)
	hard.fill(0)


# @AI:FN <=setup, tick ; resize only when the lane table changed, so no per frame allocation
func _ensure(total: int) -> void:
	if stop_s.size() == total and hard.size() == total and hold.size() == total:
		return
	stop_s.resize(total)
	hard.resize(total)
	hold.resize(total)
	for lane_id in total:
		hold[lane_id] = _hold_for(lane_id)


# @AI:FN <=_ensure ; stable pseudo random park gap, the same lane keeps the same gap every rebuild
static func _hold_for(lane_id: int) -> float:
	var h := (lane_id * 374761393 + 668265263 + 1442695041) & 0xFFFFFFFF
	h = (h ^ (h >> 13)) & 0xFFFFFFFF
	h = (h * 1274126177) & 0xFFFFFFFF
	h = (h ^ (h >> 16)) & 0xFFFFFFFF
	return HOLD_MIN + HOLD_SPAN * (float((h >> 8) & 0xFFFF) / 65536.0)
