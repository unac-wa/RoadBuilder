class_name SignalController
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.signal_controller|deps=signal_plan.gd|callers=main.gd,follow_system.gd|risk=3
#@ai:tags=sim,signal,phase,timing,controller,junction
# @AI:INVARIANT lane_state drives both the signal heads and the vehicle barriers.
# @AI:INVARIANT -1 means no plan, the caller falls back to the yield rule table
# @AI:CONSTRAINT core only; never reference rendering types

const STATE_NONE := -1

# @AI:VAR signature sentinel: a node without a usable plan, its stop lines stay released
const SIG_NO_PLAN := -2

# @AI:VAR node id -> plan ; _time is the shared clock in seconds
var _plans: Dictionary[int, SignalPlan] = {}
var _time := 0.0
var revision := 0
var lamp_revision := 0
var _signatures: Dictionary[int, int] = {}


# @AI:FN =>state_for ; advances the shared clock
func tick(delta: float) -> void:
	_time += delta
	for node_id in _plans:
		var signature := _read_signature(_plans[node_id])
		if signature != _signatures[node_id]:
			_signatures[node_id] = signature
			lamp_revision += 1


# @AI:FN <=FollowSystem ; phase timeline lookup, no per-frame allocation
func state_for(node_id: int, arm_index: int) -> int:
	return lane_state(node_id, arm_index, "", false)


func lane_state(node_id: int, arm_index: int, key: String, has_wait: bool) -> int:
	var signature := phase_signature(node_id)
	if signature == SIG_NO_PLAN:
		return STATE_NONE
	var window := signature & 3
	if window >= SignalPlan.State.RED:
		return SignalPlan.State.RED
	var mode := _plans[node_id].lane_mode(signature >> 2, key, arm_index)
	if mode == SignalPlan.Mode.GO:
		return window
	if mode == SignalPlan.Mode.ENTER_WAIT and has_wait and window == SignalPlan.State.GREEN:
		return SignalPlan.State.ENTER_WAIT
	return SignalPlan.State.RED


# @AI:FN <=crossing_system tick ; one int per junction, an equal value means every arm keeps its lamp
# @AI:WHY per node instead of per arm: the barrier table only needs a rebuild when a phase boundary passes
# @AI:SCHEMA bits 2.. : phase index ; bits 1..0 : 0 green, 1 yellow, 2 all red
func phase_signature(node_id: int) -> int:
	return _signatures.get(node_id, SIG_NO_PLAN)


func _read_signature(plan: SignalPlan) -> int:
	var window := plan.window_at(_time + plan.offset, plan.cycle_length())
	if window.x < 0:
		return SIG_NO_PLAN
	return (int(window.x) << 2) | int(window.y)


# @AI:FN <=main.gd signal_plan_changed ; takes effect on the same frame
func set_plan(plan: SignalPlan) -> void:
	if plan == null:
		return
	_plans[plan.node_id] = plan
	_signatures[plan.node_id] = _read_signature(plan)
	lamp_revision += 1
	revision += 1


# @AI:FN <=main.gd
func remove_plan(node_id: int) -> void:
	_plans.erase(node_id)
	_signatures.erase(node_id)
	lamp_revision += 1
	revision += 1


# @AI:FN <=main.gd
func has_plan(node_id: int) -> bool:
	return _plans.has(node_id)


# @AI:FN =>sim_world.signal_phase_timings, sim_world.set_signal_phase_timing ; null when unbound
func plan_for(node_id: int) -> SignalPlan:
	return _plans.get(node_id) as SignalPlan


# @AI:FN <=sim_world.signal_statuses, HUD signal panel ; read-only lamp snapshot, no clock mutation
# @AI:SCHEMA {index:int ; phase_count:int ; state:int (SignalPlan.State) ; remaining:float ; cycle:float}
# @AI:WHY wrap here: offset belongs to the controller clock, SignalPlan just walks a cycle position
func status_for(node_id: int) -> Dictionary:
	var plan := _plans.get(node_id) as SignalPlan
	if plan == null:
		return {"index": -1, "phase_count": 0, "state": SignalPlan.State.RED, "remaining": 0.0, "cycle": 0.0}
	var cycle := plan.cycle_length()
	if cycle <= 0.0:
		return {"index": -1, "phase_count": 0, "state": SignalPlan.State.RED, "remaining": 0.0, "cycle": 0.0}
	var window := plan.window_at(_time + plan.offset, cycle)
	return {"index": int(window.x), "phase_count": plan.phases.size(), "state": int(window.y),
		"remaining": window.z, "cycle": cycle}


# @AI:FN =>SaveSlot
# @AI:SCHEMA {time: float, plans: Dictionary(node_id:int -> SignalPlan.to_dict())}
func to_dict() -> Dictionary:
	var plans := {}
	for node_id in _plans:
		plans[node_id] = _plans[node_id].to_dict()
	return {"time": _time, "plans": plans}


# @AI:FN <=SaveSlot ; int() absorbs string keys produced by JSON
func from_dict(data: Dictionary) -> void:
	_plans.clear()
	_signatures.clear()
	lamp_revision += 1
	revision += 1
	_time = float(data.get("time", 0.0))
	var plans: Dictionary = data.get("plans", {})
	for key in plans:
		var node_id := int(key)
		set_plan(SignalPlan.from_dict(node_id, plans[key]))
