extends SceneTree

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=logger_selftest|deps=logger.gd,log_file_sink.gd|callers=none|risk=2
#@ai:tags=test,log,format,rotate,retention,async,switch
# @AI:INVARIANT exits 0 only when every assertion passed
# @AI:FN run: godot --headless --path <project> --script res://tests/test_logger.gd

const TEST_DIR := "user://logs_test"
const FORMAT_PATTERN := "^\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}:\\d{2}\\.\\d{3} \\[(DEBUG|INFO |WARN |ERROR|FATAL)\\] \\[tid=[0-9a-f]{8}\\] \\[[^\\]]+\\] [^|]+\\| "

var _failures := 0



# @AI:FN engine entry ; runs every case, then quits with the verdict
func _initialize() -> void:
	_clean_dir(TEST_DIR)
	Log.configure({
		"dir": TEST_DIR,
		"async": false,
		"console_level": "FATAL",
		"file_level": "DEBUG",
		"max_size_bytes": 2048,
		"max_backups": 2,
		"retention_days": 1,
		"max_files": 8,
	})
	_test_levels()
	_test_trace()
	_test_rotation()
	var stats := Log.stats()
	_assert(int(stats["written"]) > 0, "sink wrote rows")
	Log.shutdown()
	_test_async()
	_test_retention()
	_test_switch()
	print("RESULT %s" % ("PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


# @AI:FN <=_initialize ; five levels, format regex, error stack
func _test_levels() -> void:
	Log.debug("debug row", "unit", "debug_case")
	Log.info("info row", "unit", "info_case")
	Log.warn("warn row", "unit", "warn_case")
	Log.error("error row", "E_TEST", "unit", "error_case")
	Log.fatal("fatal row", "E_TEST", "unit", "fatal_case")
	Log.flush()
	var text := _read_all(TEST_DIR)
	var regex := RegEx.new()
	regex.compile(FORMAT_PATTERN)
	var rows := text.split("\n", false)
	var matched := 0
	for row in rows:
		if row.begins_with("\t"):
			continue
		if regex.search(row) != null:
			matched += 1
	_assert(matched >= 5, "format rows matched=%d" % matched)
	for level in ["DEBUG", "INFO ", "WARN ", "ERROR", "FATAL"]:
		_assert(text.contains("[%s] [tid=" % level), "level row %s present" % level.strip_edges())
	_assert(text.contains("error row") and text.contains("fatal row"), "error/fatal payload present")
	_assert(text.contains("\n\tat "), "error stack captured")


# @AI:FN <=_initialize ; begin/end trace switches the tid column
func _test_trace() -> void:
	var session := Log.current_trace()
	var trace := Log.begin_trace("unit_case")
	_assert(trace.length() == 8, "trace id is 8 hex")
	_assert(trace != session, "trace id differs from session")
	Log.info("inside trace", "unit", "trace_case")
	Log.end_trace()
	_assert(Log.current_trace() == session, "end_trace restores session trace")
	Log.flush()
	var text := _read_all(TEST_DIR)
	_assert(text.contains("inside trace"), "trace row written")


# @AI:FN <=_initialize ; size rotation produces one backup
func _test_rotation() -> void:
	for i in range(60):
		Log.debug("rotation filler %d %s" % [i, "x".repeat(40)], "unit", "rotation_case")
	Log.flush()
	var key := _today_key()
	var backup := "%s/%s-%s.log.1" % [TEST_DIR, LogFileSink.default_base_name(), key]
	_assert(FileAccess.file_exists(backup), "size rotation created backup")


# @AI:FN <=_initialize ; async logger never blocks the caller frame
func _test_async() -> void:
	var async_dir := "%s_async" % TEST_DIR
	_clean_dir(async_dir)
	Log.configure({
		"dir": async_dir,
		"async": true,
		"console_level": "FATAL",
		"file_level": "DEBUG",
		"max_size_bytes": 65536,
		"max_backups": 2,
		"retention_days": 1,
		"max_files": 8,
	})
	_assert(bool(Log.stats()["async"]), "worker thread started")
	var started := Time.get_ticks_msec()
	for i in range(500):
		Log.info("async filler %d" % i, "unit", "async_case")
	var cost := Time.get_ticks_msec() - started
	_assert(cost < 1500, "async enqueue cost_ms=%d" % cost)
	Log.shutdown()
	var text := _read_all(async_dir)
	var rows := text.count("async filler")
	_assert(rows >= 500, "async rows flushed=%d" % rows)
	_clean_dir(async_dir)


# @AI:FN <=_initialize ; files past retention are purged
func _test_retention() -> void:
	var stale := "%s/%s-20000101.log" % [TEST_DIR, LogFileSink.default_base_name()]
	var file := FileAccess.open(stale, FileAccess.WRITE)
	if file != null:
		file.store_string("stale row\n")
		file.close()
	var sink := LogFileSink.new()
	sink.configure(TEST_DIR, 2048, 2, 1, 8)
	sink.purge()
	_assert(not FileAccess.file_exists(stale), "retention purged stale file")
	_clean_dir(TEST_DIR)


# @AI:FN <=_initialize ; master switch mutes console and file, then resumes
func _test_switch() -> void:
	var switch_dir := "%s_switch" % TEST_DIR
	_clean_dir(switch_dir)
	Log.configure({
		"dir": switch_dir,
		"async": false,
		"console_level": "FATAL",
		"file_level": "DEBUG",
		"max_size_bytes": 65536,
		"max_backups": 1,
		"retention_days": 1,
		"max_files": 4,
	})
	Log.info("switch row on", "unit", "switch_case")
	Log.set_enabled(false)
	_assert(not Log.is_enabled(), "switch reports disabled")
	Log.info("switch row off", "unit", "switch_case")
	Log.flush()
	var text := _read_all(switch_dir)
	_assert(text.contains("switch row on"), "row before disable written")
	_assert(not text.contains("switch row off"), "row while disabled muted")
	Log.set_enabled(true)
	Log.info("switch row resumed", "unit", "switch_case")
	Log.flush()
	text = _read_all(switch_dir)
	_assert(text.contains("switch row resumed"), "row after enable written")
	Log.shutdown()
	_clean_dir(switch_dir)


# @AI:FN <=_initialize ; assertion sink
func _assert(condition: bool, label: String) -> void:
	if condition:
		print("PASS %s" % label)
		return
	_failures += 1
	print("FAIL %s" % label)


# @AI:FN <=tests ; concatenated text of every log and backup
func _read_all(dir_path: String) -> String:
	var text := ""
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return text
	var prefix := LogFileSink.default_base_name()
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while not file_name.is_empty():
		if not dir.current_is_dir() and file_name.begins_with(prefix):
			var file := FileAccess.open("%s/%s" % [dir_path, file_name], FileAccess.READ)
			if file != null:
				text += file.get_as_text()
				file.close()
		file_name = dir.get_next()
	dir.list_dir_end()
	return text


# @AI:FN <=_clean_dir ; remove every generated log file
func _clean_dir(dir_path: String) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while not file_name.is_empty():
		if not dir.current_is_dir():
			dir.remove(file_name)
		file_name = dir.get_next()
	dir.list_dir_end()


# @AI:FN <=_test_rotation ; same day key format as the sink
func _today_key() -> String:
	var now := Time.get_datetime_dict_from_system()
	return "%04d%02d%02d" % [int(now["year"]), int(now["month"]), int(now["day"])]
