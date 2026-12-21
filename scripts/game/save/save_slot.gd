class_name SaveSlot
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=save_slot_storage|deps=session_snapshot.gd|callers=hud_editor.gd,main_ui.gd|risk=2
#@ai:tags=save,slot,storage,config.file
# @AI:INVARIANT slot count is not fixed: one section per existing slot, ids never reused implicitly
# @AI:INVARIANT read always returns a fresh SessionSnapshot: slots and the live scene share nothing
# @AI:HAZARD a hand-edited file must only cost one bad slot: rows are parsed defensively

const STORAGE_PATH := "user://saves.cfg"
const SECTION_PREFIX := "slot_"
# @AI:CONST boot target: a slot whose user name part is this one is loaded at startup
const DEFAULT_NAME := "default"
# @AI:CONST name layout is `user text · YYMMDD:HH:MM`, the separator splits the two halves
const NAME_SEPARATOR := " · "

# @AI:VAR list row: index is the section id, version is the stored schema, 0 when absent
var index := 0
var name := ""
var saved_at := ""
var node_count := 0
var edge_count := 0
var version := 0



# @AI:FN <=hud_editor.gd:reload_saves ; every stored slot, ascending id
static func list_all() -> Array[SaveSlot]:
	var slots: Array[SaveSlot] = []
	var config := ConfigFile.new()
	if config.load(STORAGE_PATH) != OK:
		Log.debug("save list: no storage yet", "save_slot", "list_all")
		return slots
	for section in config.get_sections():
		if not section.begins_with(SECTION_PREFIX):
			continue
		var raw := section.trim_prefix(SECTION_PREFIX)
		var slot_id := int(raw) if raw.is_valid_int() else 0
		if slot_id <= 0:
			continue
		var slot := _meta_from(config, section, slot_id)
		if slot != null:
			slots.append(slot)
	slots.sort_custom(func(a: SaveSlot, b: SaveSlot) -> bool: return a.index < b.index)
	Log.debug("save list slots=%d" % slots.size(), "save_slot", "list_all")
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


# @AI:FN <=main_ui.gd:_try_load_default_slot ; newest slot whose user name part equals base, null when none
static func find_by_base_name(base: String) -> SaveSlot:
	var found: SaveSlot = null
	for slot in list_all():
		if slot.name.get_slice(NAME_SEPARATOR, 0).strip_edges() != base:
			continue
		if found == null or slot.saved_at > found.saved_at:
			found = slot
	return found


# @AI:FN <=main_ui.gd:_on_save_requested ; overwrite one slot with a detached snapshot
static func write(slot_index: int, slot_name: String, record: SessionSnapshot) -> bool:
	if slot_index <= 0 or record == null:
		Log.warn("save write rejected slot=%d record=%s" % [slot_index, str(record == null)], "save_slot", "write")
		return false
	var node_count := record.road.nodes.size()
	var edge_count := record.road.edges.size()
	Log.debug("save write begin slot=%d name=%s nodes=%d edges=%d" % [
		slot_index, slot_name, node_count, edge_count], "save_slot", "write")
	var config := ConfigFile.new()
	config.load(STORAGE_PATH)
	var section := section_name(slot_index)
	config.set_value(section, "name", slot_name)
	config.set_value(section, "time", Time.get_datetime_string_from_system(false, true))
	config.set_value(section, "nodes", node_count)
	config.set_value(section, "edges", edge_count)
	config.set_value(section, "version", SessionSnapshot.CURRENT_VERSION)
	# @AI:WHY to_dict: the file freezes a copy, later scene edits stay isolated
	config.set_value(section, "data", record.to_dict())
	var err := config.save(STORAGE_PATH)
	if err != OK:
		Log.error("save write failed slot=%d path=%s" % [slot_index, STORAGE_PATH], err, "save_slot", "write")
		return false
	Log.info("save write ok slot=%d bytes=%d" % [slot_index, _file_size(STORAGE_PATH)], "save_slot", "write")
	return true


# @AI:FN <=main_ui.gd:_on_load_requested ; null when the slot is missing, empty or too new
static func read(slot_index: int) -> SessionSnapshot:
	var config := ConfigFile.new()
	var load_err := config.load(STORAGE_PATH)
	if load_err != OK:
		Log.warn("save read: storage load failed slot=%d" % slot_index, "save_slot", "read")
		return null
	var raw: Variant = config.get_value(section_name(slot_index), "data", {})
	if not raw is Dictionary or raw.is_empty():
		Log.warn("save read: slot=%d has no payload" % slot_index, "save_slot", "read")
		return null
	# @AI:WHY missing version == legacy v1: never guess forward, upgrade step by step
	var version := int(raw.get("version", 1))
	if version > SessionSnapshot.CURRENT_VERSION:
		Log.warn("save read: slot=%d version=%d newer than %d" % [slot_index, version, SessionSnapshot.CURRENT_VERSION], "save_slot", "read")
		return null
	var record := SessionSnapshot.from_dict(SessionSnapshot.migrate(raw, version))
	if not record.road.has_content() and not record.has_buildings():
		Log.warn("save read: slot=%d payload has no content" % slot_index, "save_slot", "read")
		return null
	Log.info("save read ok slot=%d nodes=%d edges=%d" % [
		slot_index, record.road.nodes.size(), record.road.edges.size()], "save_slot", "read")
	return record


# @AI:FN <=main_ui.gd:_on_slot_delete_requested ; one section dropped, file rewritten
static func erase(slot_index: int) -> bool:
	var config := ConfigFile.new()
	if config.load(STORAGE_PATH) != OK:
		Log.warn("save erase: storage load failed slot=%d" % slot_index, "save_slot", "erase")
		return false
	var section := section_name(slot_index)
	if not config.has_section(section):
		Log.warn("save erase: slot=%d not found" % slot_index, "save_slot", "erase")
		return false
	config.erase_section(section)
	var err := config.save(STORAGE_PATH)
	if err != OK:
		Log.error("save erase failed slot=%d" % slot_index, err, "save_slot", "erase")
		return false
	Log.info("save erase ok slot=%d" % slot_index, "save_slot", "erase")
	return true


# @AI:FN <=list_all, write, read, erase ; single source of the section name
static func section_name(slot_index: int) -> String:
	return "%s%d" % [SECTION_PREFIX, slot_index]


# @AI:FN <=write ; bytes on disk, 0 when the file is missing
static func _file_size(path: String) -> int:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return 0
	var size := file.get_length()
	file.close()
	return size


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
	slot.version = int(config.get_value(section, "version", 0))
	if slot.name.is_empty():
		slot.name = "存档 %d" % slot_index
	return slot
