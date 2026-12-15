class_name SignalController
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.signal_controller|deps=signal_plan.gd|callers=main.gd,follow_system.gd|risk=3
#@ai:tags=sim,signal,phase,timing,controller,junction
# @AI:SKELETON empty implementation, signature change must sync docs/05_planning/P0-P2细化执行单.md 4.3
# @AI:INVARIANT state_for is the only timing source for vehicles; callers never own a clock
# @AI:INVARIANT -1 means no plan, the caller falls back to the yield rule table
# @AI:CONSTRAINT core only; never reference rendering types

const STATE_NONE := -1

# @AI:VAR signature sentinel: a node without a usable plan, its stop lines stay released
const SIG_NO_PLAN := -2

# @AI:VAR node id -> plan ; _time is the shared clock in seconds
var _plans: Dictionary[int, SignalPlan] = {}
var _time := 0.0


# @AI:FN =>state_for ; advances the shared clock
func tick(delta: float) -> void:
	_time += delta


# @AI:FN <=FollowSystem ; phase timeline lookup, no per-frame allocation
func state_for(node_id: int, arm_index: int) -> int:
	# @AI:WHY single lookup: has() + [] resolved node_id twice per call on the per-vehicle path
	var plan := _plans.get(node_id) as SignalPlan
	if plan == null:
		return STATE_NONE
	var cycle := plan.cycle_length()
	if cycle <= 0.0:
		return STATE_NONE
	var t := fposmod(_time + plan.offset, cycle)
	var cursor := 0.0
	for phase in plan.phases:
		var arms: PackedInt32Array = phase.get("arms", PackedInt32Array())
		var green := float(phase.get("green", 0.0))
		if t < cursor + green:
			return _arm_state(arms, arm_index, SignalPlan.State.GREEN)
		cursor += green
		var yellow := float(phase.get("yellow", 0.0))
		if t < cursor + yellow:
			return _arm_state(arms, arm_index, SignalPlan.State.YELLOW)
		cursor += yellow
		# @AI:WHY explicit all-red window: without it the next phase would read green too early
		var all_red := float(phase.get("all_red", 0.0))
		if t < cursor + all_red:
			return SignalPlan.State.RED
		cursor += all_red
	return SignalPlan.State.RED


# @AI:FN <=crossing_system tick ; one int per junction, an equal value means every arm keeps its lamp
# @AI:WHY per node instead of per arm: the barrier table only needs a rebuild when a phase boundary passes
# @AI:SCHEMA bits 3.. : phase index ; bits 1..0 : 0 green, 1 yellow, 2 all red, 3 past the last phase
func phase_signature(node_id: int) -> int:
	var plan := _plans.get(node_id) as SignalPlan
	if plan == null:
		return SIG_NO_PLAN
	var cycle := plan.cycle_length()
	if cycle <= 0.0:
		return SIG_NO_PLAN
	var t := fposmod(_time + plan.offset, cycle)
	var cursor := 0.0
	var index := 0
	for phase in plan.phases:
		var green := float(phase.get("green", 0.0))
		if t < cursor + green:
			return index << 2
		cursor += green
		var yellow := float(phase.get("yellow", 0.0))
		if t < cursor + yellow:
			return (index << 2) | 1
		cursor += yellow
		var all_red := float(phase.get("all_red", 0.0))
		if t < cursor + all_red:
			return (index << 2) | 2
		cursor += all_red
		index += 1
	return (index << 2) | 3


# @AI:FN <=main.gd signal_plan_changed ; takes effect on the same frame
func set_plan(plan: SignalPlan) -> void:
	if plan == null:
		return
	_plans[plan.node_id] = plan


# @AI:FN <=main.gd
func remove_plan(node_id: int) -> void:
	_plans.erase(node_id)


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
	var row: Dictionary = plan.status_at(fposmod(_time + plan.offset, cycle))
	row["phase_count"] = plan.phases.size()
	row["cycle"] = cycle
	return row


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
	_time = float(data.get("time", 0.0))
	var plans: Dictionary = data.get("plans", {})
	for key in plans:
		var node_id := int(key)
		_plans[node_id] = SignalPlan.from_dict(node_id, plans[key])


# @AI:FN <=state_for ; arm outside the phase arms stays RED
static func _arm_state(arms: PackedInt32Array, arm_index: int, state: int) -> int:
	if arms.has(arm_index):
		return state
	return SignalPlan.State.RED
