class_name SignalPlan
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=signal_plan_model|deps=signal_conflict.gd|callers=signal_controller.gd,main_ui.gd|risk=3
#@ai:tags=signal,plan,phase,timing,save
# @AI:INVARIANT at least one phase; cycle_length == sum of green + yellow + all_red
# @AI:INVARIANT green/yellow/all_red clamped to [MIN_TIMING, MAX_TIMING] = 0..600 s; a plan never returns null
# @AI:CONSTRAINT core layer: no mesh type here; arms are plain arm indices

# @AI:VAR phase timing bounds, seconds; 0 means the window is skipped entirely
const MIN_TIMING := 0.0
const MAX_TIMING := 600.0
const MIN_GREEN := 0.0
const MAX_GREEN := 600.0
const DEFAULT_GREEN := 25.0
const DEFAULT_YELLOW := 3.0
const DEFAULT_ALL_RED := 2.0

# @AI:VAR lamp state order matches SignalUnit.State, so no mapping is needed
enum State {
	GREEN,
	YELLOW,
	RED
}

# @AI:VAR junction id this plan drives; -1 = unbound
var node_id: int = -1

# @AI:SPARE cycle offset seconds: stored for green wave later, phase_at ignores it
var offset: float = 0.0

# @AI:VAR phase list; arms = arm indices released together in that phase
# @AI:SCHEMA phases[]: green:float ; yellow:float ; all_red:float ; arms:PackedInt32Array
var phases: Array[Dictionary] = []


# @AI:FN =>HUD timing edit, sim_world.set_signal_phase_timing ; single clamp for every phase field
static func clamp_timing(value: float) -> float:
	return clampf(value, MIN_TIMING, MAX_TIMING)


# @AI:FN =>signal_controller.gd ; full cycle in seconds, 0 when empty
func cycle_length() -> float:
	var total := 0.0
	for phase in phases:
		total += float(phase.get("green", DEFAULT_GREEN))
		total += float(phase.get("yellow", DEFAULT_YELLOW))
		total += float(phase.get("all_red", DEFAULT_ALL_RED))
	return total


# @AI:FN =>signal_controller.gd ; t wrapped into the cycle, offset not applied yet
func phase_at(t: float) -> Dictionary:
	if phases.is_empty():
		return {"index": -1, "state": State.RED}
	var cycle := cycle_length()
	if cycle <= 0.0:
		return {"index": -1, "state": State.RED}
	var local := fposmod(t, cycle)
	for i in phases.size():
		var phase := phases[i]
		var green := float(phase.get("green", DEFAULT_GREEN))
		var yellow := float(phase.get("yellow", DEFAULT_YELLOW))
		var all_red := float(phase.get("all_red", DEFAULT_ALL_RED))
		if local < green:
			return {"index": i, "state": State.GREEN}
		local -= green
		if local < yellow:
			return {"index": i, "state": State.YELLOW}
		local -= yellow
		if local < all_red:
			return {"index": i, "state": State.RED}
		local -= all_red
	return {"index": phases.size() - 1, "state": State.RED}


# @AI:FN <=signal_controller.status_for ; called by signal_controller.status_for for the HUD panel
# @AI:SCHEMA {index:int ; state:int (State) ; remaining:float seconds of the current lamp window}
# @AI:WHY remaining: the panel counts down a lamp window, phase_at alone cannot say how long is left
func status_at(t: float) -> Dictionary:
	if phases.is_empty():
		return {"index": -1, "state": State.RED, "remaining": 0.0}
	var cycle := cycle_length()
	if cycle <= 0.0:
		return {"index": -1, "state": State.RED, "remaining": 0.0}
	var local := fposmod(t, cycle)
	for i in phases.size():
		var phase := phases[i]
		var green := float(phase.get("green", DEFAULT_GREEN))
		var yellow := float(phase.get("yellow", DEFAULT_YELLOW))
		var all_red := float(phase.get("all_red", DEFAULT_ALL_RED))
		if local < green:
			return {"index": i, "state": State.GREEN, "remaining": maxf(0.0, green - local)}
		local -= green
		if local < yellow:
			return {"index": i, "state": State.YELLOW, "remaining": maxf(0.0, yellow - local)}
		local -= yellow
		if local < all_red:
			return {"index": i, "state": State.RED, "remaining": maxf(0.0, all_red - local)}
		local -= all_red
	return {"index": phases.size() - 1, "state": State.RED, "remaining": 0.0}


# @AI:FN =>SessionSnapshot.to_dict ; arms become a plain Array so ConfigFile round-trips
func to_dict() -> Dictionary:
	var rows: Array[Dictionary] = []
	for phase in phases:
		var row := _phase_timing(phase)
		row["arms"] = _arms_array(phase.get("arms", PackedInt32Array()))
		rows.append(row)
	return {
		"node_id": node_id,
		"offset": offset,
		"phases": rows,
	}


# @AI:FN <=save load path ; corrupt input degrades to a legal single-phase plan
static func from_dict(p_node_id: int, data: Dictionary) -> SignalPlan:
	var plan := SignalPlan.new()
	plan.node_id = p_node_id
	plan.offset = float(data.get("offset", 0.0))
	var arm_count := int(data.get("arm_count", 0))
	var raw_phases: Variant = data.get("phases", [])
	if raw_phases is Array:
		for entry in raw_phases:
			if entry is Dictionary:
				plan.phases.append(_phase_from_dict(entry, arm_count))
	if plan.phases.is_empty():
		plan.phases.append(_phase_pack(PackedInt32Array()))
	if arm_count > 0:
		plan._cover_missing_arms(arm_count)
	return plan


# @AI:FN <=editor default, HUD reset ; cluster arms by arm angle
static func make_default(p_node_id: int, arm_angles: PackedFloat32Array) -> SignalPlan:
	var plan := SignalPlan.new()
	plan.node_id = p_node_id
	var arm_count := arm_angles.size()
	if arm_count <= 0:
		plan.phases.append(_phase_pack(PackedInt32Array()))
		return plan
	if arm_count <= 2:
		plan.phases.append(_phase_pack(_all_arms(arm_count)))
		return plan
	var groups: Array[PackedInt32Array] = []
	if arm_count == 3:
		groups = _groups_three(arm_angles)
	elif arm_count == 4:
		groups = _groups_four(arm_angles)
	else:
		groups = _groups_greedy(arm_angles)
	for group in groups:
		plan.phases.append(_phase_pack(group))
	if plan.phases.is_empty():
		plan.phases.append(_phase_pack(_all_arms(arm_count)))
	return plan


# @AI:FN =>HUD copy before edit ; deep copy, no phase dict shared
func duplicate_plan() -> SignalPlan:
	var copy := SignalPlan.new()
	copy.node_id = node_id
	copy.offset = offset
	for phase in phases:
		var row := _phase_timing(phase)
		row["arms"] = _arms_copy(phase.get("arms", PackedInt32Array()))
		copy.phases.append(row)
	return copy


# @AI:FN <=to_dict ; packed to plain array for storage
func _arms_array(arms: Variant) -> Array[int]:
	var rows: Array[int] = []
	if arms is PackedInt32Array or arms is Array:
		for item in arms:
			rows.append(int(item))
	return rows


# @AI:FN <=from_dict ; out-of-range index dropped when arm_count is known
static func _phase_from_dict(entry: Dictionary, arm_count: int) -> Dictionary:
	var arms := PackedInt32Array()
	var raw_arms: Variant = entry.get("arms", [])
	if raw_arms is PackedInt32Array or raw_arms is Array:
		for item in raw_arms:
			var index := int(item)
			if index < 0:
				continue
			if arm_count > 0 and index >= arm_count:
				continue
			if not arms.has(index):
				arms.append(index)
	return {
		"green": clampf(float(entry.get("green", DEFAULT_GREEN)), MIN_TIMING, MAX_TIMING),
		"yellow": clampf(float(entry.get("yellow", DEFAULT_YELLOW)), MIN_TIMING, MAX_TIMING),
		"all_red": clampf(float(entry.get("all_red", DEFAULT_ALL_RED)), MIN_TIMING, MAX_TIMING),
		"arms": arms,
	}


# @AI:FN <=to_dict, duplicate_plan ; detached copy of a stored arms column
static func _arms_copy(source: Variant) -> PackedInt32Array:
	var arms := PackedInt32Array()
	if source is PackedInt32Array or source is Array:
		for item in source:
			arms.append(int(item))
	return arms


# @AI:FN <=to_dict, duplicate_plan ; timing triple copied verbatim into a fresh record
static func _phase_timing(phase: Dictionary) -> Dictionary:
	return {
		"green": float(phase.get("green", DEFAULT_GREEN)),
		"yellow": float(phase.get("yellow", DEFAULT_YELLOW)),
		"all_red": float(phase.get("all_red", DEFAULT_ALL_RED)),
	}


# @AI:FN <=from_dict ; every arm must appear at least once, missing ones join phase 0
func _cover_missing_arms(arm_count: int) -> void:
	var first: Dictionary = phases[0]
	var arms := _arms_copy(first.get("arms", PackedInt32Array()))
	for arm in arm_count:
		if _arm_covered(arm):
			continue
		arms.append(arm)
	first["arms"] = arms


# @AI:FN <=_cover_missing_arms ; single scan over every phase
func _arm_covered(arm: int) -> bool:
	for phase in phases:
		var arms: Variant = phase.get("arms", PackedInt32Array())
		if arms is PackedInt32Array or arms is Array:
			if arms.has(arm):
				return true
	return false


# @AI:FN <=make_default ; one phase record with default timing
static func _phase_pack(arms: PackedInt32Array) -> Dictionary:
	return {
		"green": DEFAULT_GREEN,
		"yellow": DEFAULT_YELLOW,
		"all_red": DEFAULT_ALL_RED,
		"arms": arms,
	}


# @AI:FN <=make_default ; every arm index in 0 .. count-1
static func _all_arms(count: int) -> PackedInt32Array:
	var arms := PackedInt32Array()
	for arm in count:
		arms.append(arm)
	return arms


# @AI:FN <=make_default ; unsigned angle distance, 0..180
static func _angle_span(a_deg: float, b_deg: float) -> float:
	return absf(wrapf(b_deg - a_deg, -180.0, 180.0))


# @AI:FN <=make_default ; main road pair = most nearly opposite, third arm alone
static func _groups_three(arm_angles: PackedFloat32Array) -> Array[PackedInt32Array]:
	var best_a := 0
	var best_b := 1
	var best_score := INF
	for i in 3:
		for j in range(i + 1, 3):
			var score := absf(180.0 - _angle_span(arm_angles[i], arm_angles[j]))
			if score < best_score:
				best_score = score
				best_a = i
				best_b = j
	var groups: Array[PackedInt32Array] = []
	groups.append(PackedInt32Array([best_a, best_b]))
	for arm in 3:
		if arm != best_a and arm != best_b:
			groups.append(PackedInt32Array([arm]))
			break
	return groups


# @AI:FN <=make_default ; pair arm 0 with its opposite, the rest form phase 2
static func _groups_four(arm_angles: PackedFloat32Array) -> Array[PackedInt32Array]:
	var partner := 1
	var best_score := INF
	for j in range(1, 4):
		var score := absf(180.0 - _angle_span(arm_angles[0], arm_angles[j]))
		if score < best_score:
			best_score = score
			partner = j
	var rest := PackedInt32Array()
	for arm in 4:
		if arm != 0 and arm != partner:
			rest.append(arm)
	var groups: Array[PackedInt32Array] = []
	groups.append(PackedInt32Array([0, partner]))
	groups.append(rest)
	return groups


# @AI:FN <=make_default ; >=5 arms: grow each phase with the least conflicting arm
static func _groups_greedy(arm_angles: PackedFloat32Array) -> Array[PackedInt32Array]:
	var pending: Array[int] = []
	for arm in arm_angles.size():
		pending.append(arm)
	var groups: Array[PackedInt32Array] = []
	while not pending.is_empty():
		var group: Array[int] = [pending[0]]
		pending.remove_at(0)
		while not pending.is_empty():
			var best := -1
			var best_score := 1 << 30
			for index in pending.size():
				var score := 0
				for member in group:
					if SignalConflict.conflict(arm_angles, member, pending[index]):
						score += 1
				if score < best_score:
					best_score = score
					best = index
			if best_score > 0:
				break
			group.append(pending[best])
			pending.remove_at(best)
		groups.append(PackedInt32Array(group))
	return groups
