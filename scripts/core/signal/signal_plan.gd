class_name SignalPlan
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=signal_plan_model|deps=signal_conflict.gd|callers=signal_controller.gd,main_ui.gd|risk=3
#@ai:tags=signal,plan,phase,timing,save
# @AI:INVARIANT at least one phase; cycle_length == sum of green + yellow + all_red
# @AI:INVARIANT green/yellow/all_red clamped to [MIN_TIMING, MAX_TIMING] = 0..600 s; a plan never returns null
# Lane commands are keyed by road and slot, independent of the angular order of the arms.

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
	RED,
	ENTER_WAIT,
}

enum Mode { STOP, GO, ENTER_WAIT }
const WALK_SLOT := -1
const BIKE_LEFT_SLOT := -2
const BIKE_RIGHT_SLOT := -3

# @AI:VAR junction id this plan drives; -1 = unbound
var node_id: int = -1

# The controller applies the offset before querying the local timeline.
var offset: float = 0.0

# @AI:VAR phase list; arms = arm indices released together in that phase
# @AI:SCHEMA phases[]: green, yellow, all_red, arms, modes (road:slot -> Mode)
var phases: Array[Dictionary] = []


static func lane_key(edge_id: int, slot: int) -> String:
	return "%d:%d" % [edge_id, slot]


func add_phase() -> void:
	phases.append(_phase_pack(PackedInt32Array()))


func controls_lane(key: String) -> bool:
	for phase in phases:
		if phase.get("modes", {}).has(key):
			return true
	return false


func lane_mode(phase_index: int, key: String, arm: int) -> int:
	if phase_index < 0 or phase_index >= phases.size():
		return Mode.STOP
	var phase := phases[phase_index]
	var modes: Dictionary = phase.get("modes", {})
	if modes.has(key):
		return int(modes[key])
	# Old plans release entire arms. A crossing across that arm must wait.
	var arms: PackedInt32Array = phase.get("arms", PackedInt32Array())
	if key.ends_with(":-1"):
		return Mode.GO if not arms.is_empty() and not arms.has(arm) else Mode.STOP
	return Mode.GO if arms.has(arm) else Mode.STOP


func set_lane_mode(phase_index: int, key: String, mode: int) -> void:
	if phase_index < 0 or phase_index >= phases.size():
		return
	var phase := phases[phase_index]
	if not phase.has("modes"):
		phase["modes"] = {}
	phase["modes"][key] = clampi(mode, Mode.STOP, Mode.ENTER_WAIT)


func remap_lanes(edge_id: int, index_map: PackedInt32Array) -> void:
	for phase in phases:
		var modes: Dictionary = phase.get("modes", {})
		if modes.is_empty():
			continue
		var moved := {}
		for old_slot in index_map.size():
			var key := lane_key(edge_id, old_slot)
			if not modes.has(key):
				continue
			if index_map[old_slot] >= 0:
				moved[lane_key(edge_id, index_map[old_slot])] = modes[key]
			modes.erase(key)
		modes.merge(moved, true)


func validation_error() -> String:
	if phases.is_empty():
		return "请至少保留一个相位"
	var entering := {}
	var released := {}
	for phase in phases:
		for value: float in _phase_timing(phase).values():
			if not is_finite(value) or value < MIN_TIMING or value > MAX_TIMING:
				return "红、黄、绿灯时长须在 0 到 600 秒之间"
		if float(phase.get("green", DEFAULT_GREEN)) <= 0.0:
			continue
		var modes: Dictionary = phase.get("modes", {})
		for key: String in modes:
			if modes[key] == Mode.ENTER_WAIT:
				entering[key] = true
			elif modes[key] == Mode.GO:
				released[key] = true
	if cycle_length() <= 0.0:
		return "周期总时长必须大于零"
	for key: String in entering:
		if not released.has(key):
			var parts := key.split(":")
			if parts.size() == 2:
				return "道路 #%s 第 %d 车道设置了进区，请在另一相位放行并设置绿灯时长" % [parts[0], int(parts[1]) + 1]
			return "请为每条进区车道设置有效的放行相位"
	return ""


# @AI:FN =>HUD timing edit, sim_world.set_signal_phase_timing ; single clamp for every phase field
static func clamp_timing(value: float) -> float:
	return clampf(value, MIN_TIMING, MAX_TIMING) if is_finite(value) else MIN_TIMING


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
	var window := window_at(t, cycle_length())
	return {"index": int(window.x), "state": int(window.y)}


func status_at(t: float) -> Dictionary:
	var window := window_at(t, cycle_length())
	return {"index": int(window.x), "state": int(window.y), "remaining": window.z}


# Single timeline for the lamp cache, barriers and countdown. Only the result
# is packed (phase index, state, remaining seconds), boundaries use float64.
func window_at(t: float, cycle: float) -> Vector3:
	if cycle <= 0.0:
		return Vector3(-1, State.RED, 0)
	var local := fposmod(t, cycle)
	var end := 0.0
	for i in phases.size():
		var phase := phases[i]
		end += float(phase.get("green", DEFAULT_GREEN))
		if local < end:
			return Vector3(i, State.GREEN, end - local)
		end += float(phase.get("yellow", DEFAULT_YELLOW))
		if local < end:
			return Vector3(i, State.YELLOW, end - local)
		end += float(phase.get("all_red", DEFAULT_ALL_RED))
		if local < end:
			return Vector3(i, State.RED, end - local)
	return Vector3(phases.size() - 1, State.RED, 0)


# @AI:FN =>SessionSnapshot.to_dict ; arms become a plain Array so ConfigFile round-trips
func to_dict() -> Dictionary:
	var rows: Array[Dictionary] = []
	for phase in phases:
		var row := _phase_timing(phase)
		row["arms"] = _arms_array(phase.get("arms", PackedInt32Array()))
		row["modes"] = phase.get("modes", {}).duplicate()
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
		row["modes"] = phase.get("modes", {}).duplicate()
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
	var modes := {}
	var raw_modes: Variant = entry.get("modes", {})
	if raw_modes is Dictionary:
		for key in raw_modes:
			if key is String and raw_modes[key] is int:
				var mode := int(raw_modes[key])
				modes[key] = mode if mode >= Mode.STOP and mode <= Mode.ENTER_WAIT else Mode.STOP
	return {
		"green": clamp_timing(float(entry.get("green", DEFAULT_GREEN))),
		"yellow": clamp_timing(float(entry.get("yellow", DEFAULT_YELLOW))),
		"all_red": clamp_timing(float(entry.get("all_red", DEFAULT_ALL_RED))),
		"arms": arms,
		"modes": modes,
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
