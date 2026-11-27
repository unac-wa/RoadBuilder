class_name SaveSlot
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=save_slot_storage|deps=session_snapshot.gd|callers=hud_editor.gd,main_ui.gd|risk=2
#@ai:tags=save,slot,storage,config.file
# @AI:INVARIANT slot count is not fixed: one section per existing slot, ids never reused implicitly
# @AI:INVARIANT read always returns a fresh SessionSnapshot: slots and the live scene share nothing
# @AI:HAZARD a hand-edited file must only cost one bad slot: rows are parsed defensively

const STORAGE_PATH := "user://saves.cfg"
const SECTION_PREFIX := "slot_"

# @AI:VAR list row: index is the section id, list_all never loads the payload
var index := 0
var name := ""
var saved_at := ""
var node_count := 0
var edge_count := 0



# @AI:FN <=hud_editor.gd:reload_saves ; every stored slot, ascending id
static func list_all() -> Array[SaveSlot]:
	var slots: Array[SaveSlot] = []
	var config := ConfigFile.new()
	if config.load(STORAGE_PATH) != OK:
		return slots
	for section in config.get_sections():
		if not section.begins_with(SECTION_PREFIX):
			continue
		var raw := section.trim_prefix(SECTION_PREFIX)
		if not raw.is_valid_int() or int(raw) <= 0:
			continue
		var slot := _meta_from(config, section, int(raw))
		if slot != null:
			slots.append(slot)
	slots.sort_custom(func(a: SaveSlot, b: SaveSlot) -> bool: return a.index < b.index)
	return slots


# @AI:FN <=main_ui.gd:_on_save_requested ; smallest free id, so new slots never overwrite
static func next_index() -> int:
	var used := PackedInt32Array()
	for slot in list_all():
		used.append(slot.index)
	var candidate := 1
	while used.has(candidate):
		candidate += 1
	return candidate


# @AI:FN <=main_ui.gd:_on_save_requested ; overwrite one slot with a detached snapshot
static func write(slot_index: int, slot_name: String, record: SessionSnapshot) -> void:
	if slot_index <= 0 or record == null:
		return
	var config := ConfigFile.new()
	config.load(STORAGE_PATH)
	var section := section_name(slot_index)
	config.set_value(section, "name", slot_name)
	config.set_value(section, "time", Time.get_datetime_string_from_system(false, true))
	config.set_value(section, "nodes", record.road.nodes.size())
	config.set_value(section, "edges", record.road.edges.size())
	# @AI:WHY to_dict: the file freezes a copy, later scene edits stay isolated
	config.set_value(section, "data", record.to_dict())
	config.save(STORAGE_PATH)


# @AI:FN <=main_ui.gd:_on_load_requested ; null when the slot is missing or has no payload
static func read(slot_index: int) -> SessionSnapshot:
	var config := ConfigFile.new()
	if config.load(STORAGE_PATH) != OK:
		return null
	var raw: Variant = config.get_value(section_name(slot_index), "data", {})
	if not raw is Dictionary or raw.is_empty():
		return null
	var record := SessionSnapshot.from_dict(raw)
	if not record.road.has_content():
		return null
	return record


# @AI:FN <=main_ui.gd:_on_slot_delete_requested ; one section dropped, file rewritten
static func erase(slot_index: int) -> void:
	var config := ConfigFile.new()
	if config.load(STORAGE_PATH) != OK:
		return
	var section := section_name(slot_index)
	if not config.has_section(section):
		return
	config.erase_section(section)
	config.save(STORAGE_PATH)


# @AI:FN <=list_all, write, read, erase ; single source of the section name
static func section_name(slot_index: int) -> String:
	return "%s%d" % [SECTION_PREFIX, slot_index]


# @AI:FN <=main_ui.gd:_on_save_requested ; YYMMDD:HH:MM suffix appended to the user name
static func date_stamp() -> String:
	var now := Time.get_datetime_dict_from_system()
	return "%02d%02d%02d:%02d:%02d" % [
		int(now["year"]) % 100,
		int(now["month"]),
		int(now["day"]),
		int(now["hour"]),
		int(now["minute"])]


# @AI:FN <=list_all ; metadata row, defaults filled when a key is missing
static func _meta_from(config: ConfigFile, section: String, slot_index: int) -> SaveSlot:
	if not config.has_section(section):
		return null
	var slot := SaveSlot.new()
	slot.index = slot_index
	slot.name = String(config.get_value(section, "name", ""))
	slot.saved_at = String(config.get_value(section, "time", ""))
	slot.node_count = int(config.get_value(section, "nodes", 0))
	slot.edge_count = int(config.get_value(section, "edges", 0))
	if slot.name.is_empty():
		slot.name = "存档 %d" % slot_index
	return slot
