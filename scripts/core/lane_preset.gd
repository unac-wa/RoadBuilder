class_name LanePreset
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=lane_preset_model|deps=lane.gd,lane_group.gd,road_edge.gd|callers=road_graph.gd,hud_editor.gd,main_ui.gd|risk=2
#@ai:tags=lane.preset,save,apply,speed.marking,config
# @AI:INVARIANT a preset stores lane structure, speed limits and sparse marking overrides only
# @AI:INVARIANT storage keeps pairs as [[slot, value], ...]: typed dicts do not round-trip
# @AI:HAZARD load never trusts the file: every row is clamped through Lane/RoadEdge helpers

const STORAGE_PATH := "user://lane_presets.cfg"
const STORAGE_SECTION := "presets"
const STORAGE_KEY := "list"

# @AI:VAR display label + saved lane stack
var name := ""
var lanes: Array[Lane] = []

# @AI:VAR per lane speed limits, index matches lanes; 0 = unset
var speeds: PackedInt32Array = []

# @AI:VAR sparse marking overrides copied from RoadEdge
var forms: Dictionary[int, int] = {}
var patterns: Dictionary[int, int] = {}
var colors: Dictionary[int, int] = {}


# @AI:BLOCK tags=preset.serialize,config.file,codec
# @AI:FN <=hud_editor save ; snapshot of the selected edge
static func from_edge(edge: RoadEdge, preset_name: String) -> LanePreset:
	var preset := LanePreset.new()
	preset.name = preset_name
	for lane in edge.lane_group.lanes:
		preset.lanes.append(lane.copy())
	preset.speeds = edge.lane_group.speed_limits.duplicate()
	preset.forms = edge.marking_forms.duplicate()
	preset.patterns = edge.marking_patterns.duplicate()
	preset.colors = edge.marking_colors.duplicate()
	return preset


# @AI:FN <=road_graph.apply_lane_preset ; replaces lanes + marking overrides in place
func apply_to(edge: RoadEdge) -> void:
	edge.lane_group.replace_lanes(lanes, speeds)
	edge.marking_forms = forms.duplicate()
	edge.marking_patterns = patterns.duplicate()
	edge.marking_colors = colors.duplicate()


# @AI:FN <=save_all ; plain dictionary so ConfigFile can persist it
func to_dict() -> Dictionary:
	var lane_rows: Array[Dictionary] = []
	for lane in lanes:
		lane_rows.append({
			"width": lane.width,
			"kind": lane.kind,
			"forward": lane.forward,
		})
	return {
		"name": name,
		"lanes": lane_rows,
		"speeds": Array(speeds),
		"forms": _pairs(forms),
		"patterns": _pairs(patterns),
		"colors": _pairs(colors),
	}


# @AI:FN <=load_all ; rebuilds typed lanes and clamped marking maps
static func from_dict(data: Dictionary) -> LanePreset:
	var preset := LanePreset.new()
	preset.name = String(data.get("name", ""))
	var lane_rows: Variant = data.get("lanes", [])
	if lane_rows is Array:
		for row in lane_rows:
			if not row is Dictionary:
				continue
			var kind := Lane.clamp_kind(int(row.get("kind", Lane.Kind.MOTOR)))
			# @AI:WHY per kind fallback: a median row without width must not inflate to 3.5 m
			var fallback := Lane.DEFAULT_MEDIAN_WIDTH if Lane.is_median(kind) else Lane.DEFAULT_WIDTH
			preset.lanes.append(Lane.new(
				clampf(float(row.get("width", fallback)), 0.2, 20.0),
				kind,
				bool(row.get("forward", true))))
	var raw_speeds: Variant = data.get("speeds", [])
	if raw_speeds is Array or raw_speeds is PackedInt32Array:
		for value in raw_speeds:
			preset.speeds.append(LaneGroup.snap_speed(int(value)))
	_fill_pairs(data.get("forms", []), preset.forms)
	_fill_pairs(data.get("patterns", []), preset.patterns)
	_fill_pairs(data.get("colors", []), preset.colors)
	return preset


# @AI:FN <=load_all ; every stored preset, bad rows skipped
static func load_all() -> Array[LanePreset]:
	var presets: Array[LanePreset] = []
	var config := ConfigFile.new()
	if config.load(STORAGE_PATH) != OK:
		return presets
	var rows: Variant = config.get_value(STORAGE_SECTION, STORAGE_KEY, [])
	if not rows is Array:
		return presets
	for row in rows:
		if row is Dictionary:
			presets.append(from_dict(row))
	return presets


# @AI:FN <=hud_editor save/delete ; full overwrite keeps the file in sync with memory
static func save_all(presets: Array[LanePreset]) -> void:
	var rows: Array = []
	for preset in presets:
		rows.append(preset.to_dict())
	var config := ConfigFile.new()
	config.set_value(STORAGE_SECTION, STORAGE_KEY, rows)
	config.save(STORAGE_PATH)


# @AI:FN <=to_dict ; typed map -> [[slot, value], ...]
static func _pairs(source: Dictionary[int, int]) -> Array[Array]:
	var rows: Array[Array] = []
	for slot in source:
		rows.append([int(slot), int(source[slot])])
	return rows


# @AI:FN <=from_dict ; [[slot, value], ...] -> typed map, AUTO values dropped
static func _fill_pairs(raw: Variant, target: Dictionary[int, int]) -> void:
	if not raw is Array:
		return
	for row in raw:
		if not row is Array or row.size() != 2:
			continue
		var value := int(row[1])
		if value <= 0:
			continue
		target[int(row[0])] = value
