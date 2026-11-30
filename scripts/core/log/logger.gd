class_name RoadLogger
extends Node

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=logger_core|deps=log_file_sink.gd|callers=main.gd,main_base.gd,main_ui.gd,road_graph.gd,save_slot.gd,session_snapshot.gd,road_mesh_builder.gd|risk=3
#@ai:tags=log,level,trace,async,format,rotate
# @AI:INVARIANT every row carries timestamp(ms), level, trace id, module, function, message
# @AI:INVARIANT ERROR and FATAL carry a captured stack in debug builds
# @AI:INVARIANT disk writes run on a worker thread: the game thread only formats and enqueues
# @AI:HAZARD a failed sink write degrades to console and never aborts the caller

enum Level {
	DEBUG = 0,
	INFO = 1,
	WARN = 2,
	ERROR = 3,
	FATAL = 4,
}

const LEVEL_NAMES := ["DEBUG", "INFO", "WARN", "ERROR", "FATAL"]

const CONFIG_PATH := "user://logs/log.cfg"
const SELF_FILE := "logger.gd"

# @AI:VAR async queue: bounded so a runaway producer cannot exhaust memory
const QUEUE_CAP := 20000
const MAX_FAIL_STREAK := 3
const STACK_DEPTH := 8
const FLUSH_TIMEOUT_MS := 1000

# @AI:VAR filters: a row is kept when it passes either the console or the file gate
var _console_level: int = Level.INFO
var _file_level: int = Level.DEBUG
var _min_level: int = Level.DEBUG

# @AI:VAR trace state: _session_trace always exists, _trace switches per user action
var _session_trace := ""
var _trace := ""
var _trace_tag := ""
var _trace_counter := 0

# @AI:VAR async plumbing: queue + semaphore + worker thread
var _queue: PackedStringArray = []
var _mutex := Mutex.new()
var _sem := Semaphore.new()
var _thread: Thread = null
var _running := false
var _async := true

# @AI:VAR sink + health: degraded means the file gate fell back to console only
var _sink: LogFileSink = null
var _degraded := false
var _fail_streak := 0
var _configured := false
var _written := 0
var _dropped := 0



# @AI:FN autoload entry ; default config then one startup row
func _ready() -> void:
	configure()
	info("logger ready console=%s file=%s async=%s dir=%s" % [
		LEVEL_NAMES[_console_level], LEVEL_NAMES[_file_level], str(_async), _sink_path()], "logger", "_ready")


# @AI:FN engine shutdown ; flush the queue before the sink closes
func _exit_tree() -> void:
	info("logger shutdown written=%d dropped=%d degraded=%s" % [_written, _dropped, str(_degraded)], "logger", "_exit_tree")
	shutdown()


# @AI:FN main window close ; best-effort flush, the tree exit does the real shutdown
func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		flush()



# @AI:BLOCK tags=log.api,level
# @AI:FN public API ; debug detail rows
func debug(message: String, module: String = "", func_name: String = "") -> void:
	_emit(Level.DEBUG, message, module, func_name, "")


# @AI:FN public API ; business milestones
func info(message: String, module: String = "", func_name: String = "") -> void:
	_emit(Level.INFO, message, module, func_name, "")


# @AI:FN public API ; rejected or degraded paths
func warn(message: String, module: String = "", func_name: String = "") -> void:
	_emit(Level.WARN, message, module, func_name, "")


# @AI:FN public API ; failed operation with an error token and a stack
func error(message: String, err: Variant = "", module: String = "", func_name: String = "") -> void:
	_emit(Level.ERROR, message, module, func_name, _stringify(err))


# @AI:FN public API ; unrecoverable state
func fatal(message: String, err: Variant = "", module: String = "", func_name: String = "") -> void:
	_emit(Level.FATAL, message, module, func_name, _stringify(err))



# @AI:BLOCK tags=trace,context
# @AI:FN <=main.gd:_set_tool, main_ui.gd:_on_save_requested, _on_load_requested, _on_slot_delete_requested ; start a request chain, every row inherits it
func begin_trace(tag: String = "") -> String:
	_trace_counter += 1
	_trace = _make_trace_id()
	_trace_tag = tag
	info("trace begin tag=%s" % tag, "logger", "begin_trace")
	return _trace


# @AI:FN <=main.gd handler end ; back to the session trace
func end_trace() -> void:
	if _trace.is_empty():
		return
	info("trace end tag=%s" % _trace_tag, "logger", "end_trace")
	_trace = _session_trace
	_trace_tag = ""


# @AI:FN <=formatter ; active trace, session trace as the guaranteed fallback
func current_trace() -> String:
	return _trace if not _trace.is_empty() else _session_trace



# @AI:BLOCK tags=config,lifecycle
# @AI:FN autoload ready, tests ; load cfg, open sink, start worker
func configure(overrides: Dictionary = {}) -> void:
	if _running:
		shutdown()
	var cfg := _read_config()
	cfg.merge(overrides, true)
	_console_level = _parse_level(cfg.get("console_level", "INFO"), Level.INFO)
	_file_level = _parse_level(cfg.get("file_level", "DEBUG"), Level.DEBUG)
	_min_level = mini(_console_level, _file_level)
	_async = bool(cfg.get("async", true))
	_session_trace = _make_trace_id()
	_trace = _session_trace
	_trace_counter = 0
	_degraded = false
	_fail_streak = 0
	_sink = LogFileSink.new()
	_sink.configure(
		String(cfg.get("dir", LogFileSink.DEFAULT_DIR)),
		int(cfg.get("max_size_bytes", LogFileSink.DEFAULT_MAX_BYTES)),
		int(cfg.get("max_backups", LogFileSink.DEFAULT_MAX_BACKUPS)),
		int(cfg.get("retention_days", LogFileSink.DEFAULT_RETENTION_DAYS)),
		int(cfg.get("max_files", LogFileSink.DEFAULT_MAX_FILES)))
	if not _sink.open():
		_degraded = true
		_sink = null
		print("[WARN ] log sink unavailable, console fallback active")
	_configured = true
	if _async and not _degraded:
		_start_worker()
	if _degraded:
		fatal("log file sink unavailable", _sink_path(), "logger", "configure")


# @AI:FN <=configure, tests ; stats for verification
func shutdown() -> void:
	if _running:
		_running = false
		_sem.post()
		if _thread != null:
			_thread.wait_to_finish()
			_thread = null
	_drain()
	if _sink != null:
		_sink.close()


# @AI:FN <=main window close, tests ; block until the queue is empty or timeout
func flush() -> void:
	var deadline := Time.get_ticks_msec() + FLUSH_TIMEOUT_MS
	while _pending() > 0 and Time.get_ticks_msec() < deadline:
		if not _running:
			break
		OS.delay_msec(2)
	if not _running:
		_drain()


# @AI:FN <=tests ; observable health snapshot
func stats() -> Dictionary:
	return {
		"written": _written,
		"dropped": _dropped,
		"pending": _pending(),
		"degraded": _degraded,
		"async": _async,
		"console_level": LEVEL_NAMES[_console_level],
		"file_level": LEVEL_NAMES[_file_level],
		"trace": current_trace(),
		"file": _sink_path(),
	}


# @AI:FN <=configure ; config file overrides, empty when absent
func _read_config() -> Dictionary:
	var config := ConfigFile.new()
	if config.load(CONFIG_PATH) != OK:
		return {}
	var result: Dictionary = {}
	for key in ["console_level", "file_level", "async", "dir", "max_size_bytes", "max_backups", "retention_days", "max_files"]:
		if config.has_section_key("log", key):
			result[key] = config.get_value("log", key)
	return result


# @AI:FN <=configure ; level from name or int, fallback otherwise
func _parse_level(value: Variant, fallback: int) -> int:
	if value is int or value is float:
		return clampi(int(value), Level.DEBUG, Level.FATAL)
	var index := LEVEL_NAMES.find(String(value).to_upper())
	return index if index != -1 else fallback


# @AI:FN <=configure ; worker thread owns every disk write
func _start_worker() -> void:
	_thread = Thread.new()
	_running = true
	var err := _thread.start(Callable(self, "_worker"))
	if err != OK:
		_running = false
		_thread = null
		_async = false
		print("[WARN ] log worker start failed (%d), synchronous fallback" % err)



# @AI:BLOCK tags=format,emit
# @AI:FN <=debug..fatal ; single writer of every row
func _emit(level: int, message: String, module: String, func_name: String, err_text: String) -> void:
	if not _configured:
		configure()
	if level < _min_level:
		return
	var caller := _capture_caller(level, module, func_name)
	var row_module := module if not module.is_empty() else String(caller.get("module", "-"))
	var row_func := func_name if not func_name.is_empty() else String(caller.get("func", "-"))
	var line := _format(level, row_module, row_func, message, err_text)
	if level >= Level.ERROR:
		for frame in caller.get("frames", PackedStringArray()):
			line += "\n\tat %s" % frame
	if level >= _console_level:
		print(line)
	if _sink != null and level >= _file_level:
		_enqueue(line)


# @AI:FN <=_emit ; fixed field order, ms timestamp, 8-hex trace id
func _format(level: int, module: String, func_name: String, message: String, err_text: String) -> String:
	var err_part := "" if err_text.is_empty() else " | err=%s" % err_text
	return "%s [%-5s] [tid=%s] [%s] %s | %s%s" % [
		_timestamp(),
		LEVEL_NAMES[level],
		current_trace(),
		module if not module.is_empty() else "-",
		func_name if not func_name.is_empty() else "-",
		message,
		err_part,
	]


# @AI:FN <=_emit ; local wall clock plus sub-second milliseconds
func _timestamp() -> String:
	var unix := Time.get_unix_time_from_system()
	var msec := int((unix - floor(unix)) * 1000.0)
	var now := Time.get_datetime_dict_from_system()
	return "%04d-%02d-%02d %02d:%02d:%02d.%03d" % [
		int(now["year"]), int(now["month"]), int(now["day"]),
		int(now["hour"]), int(now["minute"]), int(now["second"]), msec]


# @AI:FN <=_emit ; caller module/function and error stack, debug builds only
# @AI:WHY release builds return no stack: explicit module/function args stay authoritative
func _capture_caller(level: int, module: String, func_name: String) -> Dictionary:
	var result: Dictionary = {"module": "-", "func": "-", "frames": PackedStringArray()}
	if not OS.is_debug_build():
		return result
	if level < Level.ERROR and not module.is_empty() and not func_name.is_empty():
		return result
	var frames := PackedStringArray()
	var module_found := ""
	var func_found := ""
	for frame in get_stack():
		if not frame is Dictionary:
			continue
		var file := String(frame.get("file", ""))
		if file.get_file() == SELF_FILE:
			continue
		if module_found.is_empty():
			module_found = file.get_basename().get_file()
			func_found = String(frame.get("function", ""))
		if frames.size() < STACK_DEPTH:
			frames.append("%s %s:%d" % [String(frame.get("function", "")), file, int(frame.get("line", 0))])
	result["module"] = module_found if not module_found.is_empty() else "-"
	result["func"] = func_found if not func_found.is_empty() else "-"
	result["frames"] = frames
	return result


# @AI:FN <=_emit, main.gd action start ; unique 8 hex per trace
func _make_trace_id() -> String:
	var unix := int(Time.get_unix_time_from_system() * 1000.0)
	var salt := Time.get_ticks_usec() + _trace_counter * 7919 + OS.get_process_id()
	var raw := unix ^ salt
	return "%08x" % (raw & 0xffffffff)


# @AI:FN <=error, fatal ; one string token for any error payload
func _stringify(value: Variant) -> String:
	if value == null:
		return ""
	if value is String:
		return value
	if value is int:
		return error_string(value)
	return str(value)


# @AI:FN <=configure ; exposed for diagnostics
func _sink_path() -> String:
	if _sink == null:
		return ""
	return _sink.log_dir



# @AI:BLOCK tags=queue,worker
# @AI:FN <=_emit ; bounded enqueue, drops are counted and reported
func _enqueue(line: String) -> void:
	_mutex.lock()
	if _queue.size() >= QUEUE_CAP:
		_mutex.unlock()
		_dropped += 1
		if _dropped == 1 or _dropped % 100 == 0:
			print("[WARN ] log queue full, dropped=%d" % _dropped)
		return
	_queue.append(line)
	_mutex.unlock()
	if _running:
		_sem.post()
	else:
		_drain()


# @AI:FN <=_start_worker ; drain batch per wake, exit when shutdown signals
func _worker() -> void:
	while _running:
		_sem.wait()
		_drain()
	_drain()


# @AI:FN <=_worker, flush, shutdown ; move one batch from queue to sink
func _drain() -> void:
	var batch: PackedStringArray = []
	_mutex.lock()
	if not _queue.is_empty():
		batch = _queue.duplicate()
		_queue.clear()
	_mutex.unlock()
	for line in batch:
		_write_one(line)


# @AI:FN <=_drain ; sink write with console fallback and degradation
func _write_one(line: String) -> void:
	if _sink == null or _degraded:
		print(line)
		return
	if _sink.write_line(line):
		_written += 1
		_fail_streak = 0
		return
	_fail_streak += 1
	print(line)
	if _fail_streak >= MAX_FAIL_STREAK and not _degraded:
		_degraded = true
		_sink.close()
		push_warning("log file sink degraded, console fallback active")


# @AI:FN <=flush, stats ; queue depth under the mutex
func _pending() -> int:
	_mutex.lock()
	var size := _queue.size()
	_mutex.unlock()
	return size
