class_name RoadPreset
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_preset_model|deps=road_edge.gd,lane_group.gd,lane.gd|callers=main_ui.gd,hud_build_bar.gd,road_graph.gd|risk=2
#@ai:tags=build,preset,config,category,search,lane.group
# @AI:INVARIANT a preset stores surface params + lane stack + sparse marking overrides only
# @AI:INVARIANT curve fields (ctrl, tangents, offsets) are never stored: geometry stays with the road
# @AI:HAZARD load never trusts the file: lanes and floats go through LaneGroup.from_dict clamps

const STORAGE_PATH := "user://road_presets.cfg"
const STORAGE_SECTION := "presets"
const STORAGE_KEY := "list"
const CATEGORY_ALL := "全部"
const SIDEWALK_ID := "builtin:sidewalk"
const CATEGORY_CUSTOM := "自定义"

# @AI:VAR stable id, display name, category bucket shown as a filter chip
var id := ""
var name := ""
var category := ""
var kind: RoadEdge.Kind = RoadEdge.Kind.ROAD
var width := RoadEdge.DEFAULT_WIDTH
var sidewalk_left := RoadEdge.DEFAULT_SIDEWALK
var sidewalk_right := RoadEdge.DEFAULT_SIDEWALK
var stop_solid := RoadEdge.DEFAULT_STOP_SOLID

# @AI:VAR lane stack as LaneGroup.to_dict rows; empty = graph default stack
var lane_group: Dictionary = {}

# @AI:VAR sparse marking overrides, [[slot, value], ...] pairs like LanePreset
var forms: Array = []
var patterns: Array = []
var colors: Array = []


# @AI:BLOCK tags=preset.build,apply
# @AI:FN <=hud build bar save ; snapshot of one existing road
static func from_edge(edge: RoadEdge, preset_name: String, preset_category: String) -> RoadPreset:
	var preset := RoadPreset.new()
	preset.id = "user:%d" % Time.get_ticks_usec()
	preset.name = preset_name
	preset.category = preset_category
	preset.kind = edge.kind
	preset.width = edge.width
	preset.sidewalk_left = edge.sidewalk_left
	preset.sidewalk_right = edge.sidewalk_right
	preset.stop_solid = edge.stop_solid
	preset.lane_group = edge.lane_group.to_dict()
	preset.forms = _pairs(edge.marking_forms)
	preset.patterns = _pairs(edge.marking_patterns)
	preset.colors = _pairs(edge.marking_colors)
	return preset


# @AI:FN <=same name save ; snapshot of the live build defaults (no edge selected)
static func from_defaults(defaults: RoadDefaults, lane_source: LaneGroup, preset_name: String, preset_category: String) -> RoadPreset:
	var preset := RoadPreset.new()
	preset.id = "user:%d" % Time.get_ticks_usec()
	preset.name = preset_name
	preset.category = preset_category
	preset.width = defaults.width
	preset.sidewalk_left = defaults.sidewalk_left
	preset.sidewalk_right = defaults.sidewalk_right
	preset.stop_solid = defaults.stop_solid
	# @AI:WHY fallback stack: a card without lanes would read as a zero lane road
	preset.lane_group = lane_source.to_dict() if lane_source != null else LaneGroup.make_default().to_dict()
	return preset


# @AI:FN <=road_graph.apply_road_preset, _add_edge preset branch
# @AI:INVARIANT keep_width only skips the width: every other field is replaced
func write_to(edge: RoadEdge, keep_width := false) -> void:
	edge.kind = kind
	if not keep_width:
		edge.width = clampf(width, 1.0, 80.0)
	if edge.is_sidewalk():
		edge.enforce_kind()
		return
	edge.sidewalk_left = clampf(sidewalk_left, 0.0, 20.0)
	edge.sidewalk_right = clampf(sidewalk_right, 0.0, 20.0)
	edge.stop_solid = clampf(stop_solid, 0.0, 200.0)
	var replaced := LaneGroup.from_dict(lane_group) if not lane_group.is_empty() else LaneGroup.make_default()
	edge.lane_group = replaced
	edge.marking_forms = _map(forms)
	edge.marking_patterns = _map(patterns)
	edge.marking_colors = _map(colors)


# @AI:FN <=_add_edge preset branch ; defaults stack copied from the preset
func apply_to_defaults(defaults: RoadDefaults, lane_target: LaneGroup) -> void:
	if kind == RoadEdge.Kind.SIDEWALK:
		return
	defaults.width = width
	defaults.sidewalk_left = sidewalk_left
	defaults.sidewalk_right = sidewalk_right
	defaults.stop_solid = stop_solid
	if lane_target == null or lane_group.is_empty():
		return
	var replaced := LaneGroup.from_dict(lane_group)
	lane_target.replace_lanes(replaced.lanes, replaced.speed_limits)


# @AI:FN <=hud build bar card ; one line of numbers under the preset name
func summary() -> String:
	if kind == RoadEdge.Kind.SIDEWALK:
		return "%.1f m · 步行" % width
	return "%.1f m · %d 车道" % [width, lane_count()]


# @AI:FN <=summary ; lane count read from the stored rows without building lanes
func lane_count() -> int:
	if kind == RoadEdge.Kind.SIDEWALK:
		return 0
	var rows: Variant = lane_group.get("lanes", [])
	return rows.size() if rows is Array else 0


# @AI:BLOCK tags=preset.serialize,config.file,seed
# @AI:FN <=save_all ; plain dictionary, typed records do not round-trip
func to_dict() -> Dictionary:
	return {
		"id": id,
		"name": name,
		"category": category,
		"kind": kind,
		"width": width,
		"sidewalk_left": sidewalk_left,
		"sidewalk_right": sidewalk_right,
		"stop_solid": stop_solid,
		"lane_group": lane_group,
		"forms": forms,
		"patterns": patterns,
		"colors": colors,
	}


# @AI:FN <=load_all ; rebuild one preset, every numeric clamped
static func from_dict(data: Dictionary) -> RoadPreset:
	var preset := RoadPreset.new()
	preset.id = String(data.get("id", ""))
	preset.name = String(data.get("name", ""))
	preset.category = String(data.get("category", CATEGORY_CUSTOM))
	preset.kind = RoadEdge.kind_from_value(data.get("kind"))
	var default_width := RoadEdge.DEFAULT_SIDEWALK_WIDTH if preset.kind == RoadEdge.Kind.SIDEWALK else RoadEdge.DEFAULT_WIDTH
	preset.width = clampf(float(data.get("width", default_width)), 1.0, 80.0)
	preset.sidewalk_left = clampf(float(data.get("sidewalk_left", RoadEdge.DEFAULT_SIDEWALK)), 0.0, 20.0)
	preset.sidewalk_right = clampf(float(data.get("sidewalk_right", RoadEdge.DEFAULT_SIDEWALK)), 0.0, 20.0)
	preset.stop_solid = clampf(float(data.get("stop_solid", RoadEdge.DEFAULT_STOP_SOLID)), 0.0, 200.0)
	var raw_group: Variant = data.get("lane_group", {})
	if raw_group is Dictionary:
		preset.lane_group = raw_group
	var raw_forms: Variant = data.get("forms", [])
	if raw_forms is Array:
		preset.forms = raw_forms
	var raw_patterns: Variant = data.get("patterns", [])
	if raw_patterns is Array:
		preset.patterns = raw_patterns
	var raw_colors: Variant = data.get("colors", [])
	if raw_colors is Array:
		preset.colors = raw_colors
	if preset.id.is_empty():
		preset.id = "user:%s" % preset.name
	return preset


# @AI:FN <=hud build bar ready ; built-ins plus saved rows, seeds when the file is new
static func load_all() -> Array[RoadPreset]:
	var presets: Array[RoadPreset] = []
	var config := ConfigFile.new()
	if config.load(STORAGE_PATH) == OK:
		var rows: Variant = config.get_value(STORAGE_SECTION, STORAGE_KEY, [])
		if rows is Array:
			for row in rows:
				if row is Dictionary:
					if row.get("id") != SIDEWALK_ID:
						presets.append(from_dict(row))
	if presets.is_empty():
		presets = seeds()
		save_all(presets)
	else:
		presets.append(sidewalk())
	return presets


# @AI:FN <=load_all, hud build bar save/delete ; full overwrite keeps the file in sync
static func save_all(presets: Array[RoadPreset]) -> void:
	var rows: Array = []
	for preset in presets:
		rows.append(preset.to_dict())
	var config := ConfigFile.new()
	config.set_value(STORAGE_SECTION, STORAGE_KEY, rows)
	config.save(STORAGE_PATH)


# @AI:FN <=load_all ; built-in cards, ids stay stable so a saved layout never dangles
static func seeds() -> Array[RoadPreset]:
	var result: Array[RoadPreset] = []
	result.append(_seed("builtin.main", "城市主干路", "城市道路", 20.0, 4.0, 4.0, [
		[3.5, Lane.Kind.MOTOR, true], [3.5, Lane.Kind.MOTOR, true],
		[1.5, Lane.Kind.MEDIAN_GREEN, true],
		[3.5, Lane.Kind.MOTOR, false], [3.5, Lane.Kind.MOTOR, false],
	]))
	result.append(_seed("builtin.four", "双向四车道", "城市道路", 14.0, 3.0, 3.0, [
		[3.5, Lane.Kind.MOTOR, true], [3.5, Lane.Kind.MOTOR, true],
		[3.5, Lane.Kind.MOTOR, false], [3.5, Lane.Kind.MOTOR, false],
	]))
	result.append(_seed("builtin.two", "双向两车道", "支路", 8.0, 2.0, 2.0, [
		[3.5, Lane.Kind.MOTOR, true], [3.5, Lane.Kind.MOTOR, false],
	]))
	result.append(_seed("builtin.oneway", "单行道", "支路", 5.0, 1.0, 1.0, [
		[3.5, Lane.Kind.MOTOR, true],
	]))
	result.append(_seed("builtin.ramp", "高速匝道", "快速路", 7.5, 0.5, 0.5, [
		# LaneGraph 中 false 从 a 驶向 b，按绘制顺序行驶。
		[3.75, Lane.Kind.MOTOR, false],
	]))
	result.append(_seed("builtin.bike", "非机动车道", "支路", 4.0, 1.0, 1.0, [
		[2.5, Lane.Kind.BIKE, true],
	]))
	result.append(sidewalk())
	return result


static func sidewalk() -> RoadPreset:
	var preset := _seed(SIDEWALK_ID, "人行道", "步行道路", RoadEdge.DEFAULT_SIDEWALK_WIDTH, 0.0, 0.0, [])
	preset.kind = RoadEdge.Kind.SIDEWALK
	preset.stop_solid = 0.0
	return preset


# @AI:FN <=seeds ; one built-in row, rows are [width, kind, forward]
static func _seed(preset_id: String, preset_name: String, bucket: String, preset_width: float, left: float, right: float, rows: Array) -> RoadPreset:
	var preset := RoadPreset.new()
	preset.id = preset_id
	preset.name = preset_name
	preset.category = bucket
	preset.width = preset_width
	preset.sidewalk_left = left
	preset.sidewalk_right = right
	var lanes: Array = []
	for row in rows:
		lanes.append({"width": float(row[0]), "kind": int(row[1]), "forward": bool(row[2]), "setback": 0.0})
	preset.lane_group = {"offset": 0.0, "lanes": lanes, "speeds": []}
	return preset


# @AI:FN <=to_dict ; typed map -> [[slot, value], ...]
static func _pairs(source: Dictionary) -> Array:
	var rows: Array = []
	for slot in source:
		rows.append([int(slot), int(source[slot])])
	return rows


# @AI:FN <=from_dict, write_to ; [[slot, value], ...] -> typed int map, AUTO rows dropped
static func _map(raw: Array) -> Dictionary[int, int]:
	var result: Dictionary[int, int] = {}
	for row in raw:
		if not row is Array or row.size() != 2:
			continue
		var value := int(row[1])
		if value <= 0:
			continue
		result[int(row[0])] = value
	return result
