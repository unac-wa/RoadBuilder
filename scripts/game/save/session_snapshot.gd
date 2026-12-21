class_name SessionSnapshot
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=session_snapshot|deps=road_state.gd,road_defaults.gd,camera_pose.gd,view_flags.gd|callers=save_slot.gd,main_ui.gd|risk=2
#@ai:tags=save,session,snapshot,record
# @AI:INVARIANT one snapshot owns every record a save needs: nothing else is written to disk
# @AI:INVARIANT capture deep-copies, apply writes in place: no live object is shared with a slot
# @AI:INVARIANT migrate only reshapes dictionaries: no disk io, input never mutated

# @AI:VAR on-disk schema version; bump when a key renames or a block changes shape
const CURRENT_VERSION := 2

# @AI:VAR step table: version -> Callable(Dictionary) -> Dictionary, one entry per upgrade
static var MIGRATIONS := {1: _add_buildings}

# @AI:VAR one full save record: topology + new-road defaults + camera pose + display gates
var road := RoadState.new()
var defaults := RoadDefaults.new()
var camera := CameraPose.new()
var flags := ViewFlags.new()
var buildings: Dictionary = {}


static func _add_buildings(data: Dictionary) -> Dictionary:
	data["buildings"] = {}
	return data


func has_buildings() -> bool:
	for key in ["blocks", "buildings"]:
		if buildings.get(key) is Dictionary and not buildings[key].is_empty():
			return true
	return false


# @AI:FN <=main_ui.gd:_on_save_requested ; freezes the live session into detached records
static func capture(graph: RoadGraph, defaults_source: RoadDefaults, rig: CameraRig, auto_junction_on: bool, building_data: Dictionary = {}) -> SessionSnapshot:
	var record := SessionSnapshot.new()
	record.buildings = building_data.duplicate(true)
	record.road = RoadState.capture(graph)
	record.defaults = defaults_source.copy() if defaults_source != null else RoadDefaults.new()
	record.camera = CameraPose.capture(rig)
	record.flags = ViewFlags.capture(auto_junction_on)
	Log.debug("snapshot captured nodes=%d edges=%d custom=%d" % [
		record.road.nodes.size(), record.road.edges.size(), record.road.custom_markings.size()], "session_snapshot", "capture")
	return record


# @AI:FN <=main_ui.gd:_on_load_requested ; restores every record, graph rebuild fires once
func apply_to(graph: RoadGraph, defaults_target: RoadDefaults, rig: CameraRig) -> void:
	Log.debug("snapshot apply begin nodes=%d edges=%d" % [road.nodes.size(), road.edges.size()], "session_snapshot", "apply_to")
	road.apply_to(graph)
	if defaults_target != null:
		# @AI:WHY in place: the scene keeps its own RoadDefaults reference alive
		defaults_target.copy_from(defaults)
	camera.apply_to(rig)
	Log.info("snapshot apply ok nodes=%d edges=%d" % [graph.nodes.size(), graph.edges.size()], "session_snapshot", "apply_to")


# @AI:FN <=SaveSlot.write ; nested records, keys stay strings, version on top
func to_dict() -> Dictionary:
	return {
		"version": CURRENT_VERSION,
		"road": road.to_dict(),
		"defaults": defaults.to_dict(),
		"camera": camera.to_dict(),
		"flags": flags.to_dict(),
		"buildings": buildings.duplicate(true),
	}


# @AI:FN <=SaveSlot.read ; one step per version bump, unknown version returned as-is
static func migrate(data: Dictionary, from_version: int) -> Dictionary:
	var result := data.duplicate(true)
	var version := from_version
	if version > CURRENT_VERSION:
		Log.warn("migrate: version %d newer than %d, kept as-is" % [version, CURRENT_VERSION], "session_snapshot", "migrate")
		return result
	while version < CURRENT_VERSION:
		if not MIGRATIONS.has(version):
			Log.warn("migrate: no step for version %d, kept as-is" % version, "session_snapshot", "migrate")
			return result
		var step: Callable = MIGRATIONS[version]
		result = step.call(result)
		version += 1
	result["version"] = CURRENT_VERSION
	return result


# @AI:FN <=SaveSlot.read ; a corrupt block degrades to an empty session, never null
static func from_dict(data: Dictionary) -> SessionSnapshot:
	var record := SessionSnapshot.new()
	if data.get("buildings") is Dictionary:
		record.buildings = data.buildings.duplicate(true)
	var raw_road: Variant = data.get("road", {})
	if raw_road is Dictionary:
		record.road = RoadState.from_dict(raw_road)
	else:
		Log.warn("snapshot road block missing, empty session used", "session_snapshot", "from_dict")
	var raw_defaults: Variant = data.get("defaults", {})
	if raw_defaults is Dictionary:
		record.defaults = RoadDefaults.from_dict(raw_defaults)
	else:
		Log.warn("snapshot defaults block missing, defaults kept", "session_snapshot", "from_dict")
	var raw_camera: Variant = data.get("camera", {})
	if raw_camera is Dictionary:
		record.camera = CameraPose.from_dict(raw_camera)
	else:
		Log.warn("snapshot camera block missing, pose kept", "session_snapshot", "from_dict")
	var raw_flags: Variant = data.get("flags", {})
	if raw_flags is Dictionary:
		record.flags = ViewFlags.from_dict(raw_flags)
	else:
		Log.warn("snapshot flags block missing, gates kept", "session_snapshot", "from_dict")
	return record
