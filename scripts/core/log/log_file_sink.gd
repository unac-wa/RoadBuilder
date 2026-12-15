class_name LogFileSink
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=log_file_sink|deps=none|callers=logger.gd|risk=2
#@ai:tags=log,sink,file,rotate,retention,name
# @AI:INVARIANT writes happen on the logger worker thread only: no reentrancy
# @AI:INVARIANT one file per day, size rotation appends .1 .. .N beside it
# @AI:INVARIANT the file prefix comes from configuration or the project name, never hardcoded
# @AI:HAZARD a failed write must return false and never throw: caller degrades to console

const EXT := ".log"

const DEFAULT_DIR := "user://logs"
const DEFAULT_MAX_BYTES := 8 * 1024 * 1024
const DEFAULT_MAX_BACKUPS := 3
const DEFAULT_RETENTION_DAYS := 7
const DEFAULT_MAX_FILES := 20
const FALLBACK_NAME := "app"

# @AI:VAR sink config: resolved once by logger.gd:configure
var log_dir := DEFAULT_DIR
var base_name := default_base_name()
var max_bytes := DEFAULT_MAX_BYTES
var max_backups := DEFAULT_MAX_BACKUPS
var retention_days := DEFAULT_RETENTION_DAYS
var max_files := DEFAULT_MAX_FILES

# @AI:VAR open state: _date drives the daily rollover, _size the size rotation
var _file: FileAccess = null
var _date := ""
var _size := 0
var _closed := false


# @AI:FN <=logger.gd:configure, tests ; sanitized project name as the default prefix
static func default_base_name() -> String:
	return _sanitize(String(ProjectSettings.get_setting("application/config/name", "")))


# @AI:FN <=default_base_name, configure ; keep only a-z0-9 underscore, fallback when empty
static func _sanitize(file_name: String) -> String:
	var raw := file_name.strip_edges().to_lower()
	var safe := ""
	for index in raw.length():
		var code := raw.unicode_at(index)
		var is_digit := code >= 48 and code <= 57
		var is_alpha := code >= 97 and code <= 122
		if is_digit or is_alpha:
			safe += char(code)
		elif not safe.is_empty() and not safe.ends_with("_"):
			safe += "_"
	safe = safe.trim_suffix("_")
	return safe if not safe.is_empty() else FALLBACK_NAME



# @AI:FN <=logger.gd:configure ; size+retention knobs before open
func configure(dir_path: String, size_limit: int, backups: int, days: int, file_limit: int, file_name: String = "") -> void:
	log_dir = dir_path if not dir_path.is_empty() else DEFAULT_DIR
	base_name = _sanitize(file_name) if not file_name.is_empty() else default_base_name()
	max_bytes = maxi(size_limit, 1024)
	max_backups = maxi(backups, 0)
	retention_days = maxi(days, 1)
	max_files = maxi(file_limit, 1)


# @AI:FN <=logger.gd:configure ; create dir, purge old files, open today's log
func open() -> bool:
	if DirAccess.open(log_dir) == null:
		var root := DirAccess.open("user://")
		if root == null:
			return false
		if root.make_dir_recursive(log_dir.trim_prefix("user://")) != OK:
			return false
	_closed = false
	purge()
	return _open_for_today()


# @AI:FN <=logger.gd:shutdown ; flush and release the handle
func close() -> void:
	_closed = true
	if _file != null:
		_file.flush()
		_file.close()
		_file = null


# @AI:FN <=logger worker ; append one line, rotate on day/size boundary
func write_line(line: String) -> bool:
	if _closed:
		return false
	if _file == null:
		if not _open_for_today():
			return false
	elif _date != _today_key():
		if not _open_for_today():
			return false
	if _size + line.length() + 2 > max_bytes:
		if not _rotate():
			return false
	var payload := line if line.ends_with("\n") else line + "\n"
	_file.store_string(payload)
	_file.flush()
	_size += payload.length()
	return _file.get_error() == OK


# @AI:FN <=write_line ; push current bytes into the next backup slot
func _rotate() -> bool:
	if _file != null:
		_file.flush()
		_file.close()
		_file = null
	var base := _path_for(_date)
	if max_backups <= 0:
		_remove(base)
	else:
		_remove("%s.%d" % [base, max_backups])
		for i in range(max_backups - 1, 0, -1):
			var src := "%s.%d" % [base, i]
			if FileAccess.file_exists(src):
				_rename(src, "%s.%d" % [base, i + 1])
		if FileAccess.file_exists(base):
			_rename(base, "%s.1" % base)
	return _open_for_today()


# @AI:FN <=open, write_line, _rotate ; reopen the file of the current day
func _open_for_today() -> bool:
	if _file != null:
		_file.flush()
		_file.close()
		_file = null
	_date = _today_key()
	var path := _path_for(_date)
	_file = FileAccess.open(path, FileAccess.READ_WRITE)
	if _file == null:
		_file = FileAccess.open(path, FileAccess.WRITE)
	if _file == null:
		return false
	_size = _file.get_length()
	_file.seek_end()
	_closed = false
	return true


# @AI:FN <=open ; drop files past retention days, then cap the total count
func purge() -> void:
	var dir := DirAccess.open(log_dir)
	if dir == null:
		return
	var keep: PackedStringArray = PackedStringArray()
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while not file_name.is_empty():
		if not dir.current_is_dir() and file_name.begins_with(base_name) and file_name.ends_with(EXT):
			keep.append(file_name)
		file_name = dir.get_next()
	dir.list_dir_end()
	keep.sort()
	var now := Time.get_unix_time_from_system()
	var cutoff := now - float(retention_days) * 86400.0
	var alive: PackedStringArray = PackedStringArray()
	for name in keep:
		var stamp := _date_from_name(name)
		if stamp > 0.0 and stamp < cutoff:
			dir.remove(name)
			continue
		alive.append(name)
	var overflow := alive.size() - max_files
	for i in range(maxi(overflow, 0)):
		dir.remove(alive[i])


# @AI:FN <=purge ; YYYYMMDD inside the file name, 0 when unparseable
func _date_from_name(file_name: String) -> float:
	var core := file_name.trim_prefix(base_name).trim_prefix("-")
	var parts := core.split(".", false)
	if parts.is_empty() or parts[0].length() != 8 or not parts[0].is_valid_int():
		return 0.0
	var raw := parts[0]
	var dict := {
		&"year"  : int(raw.substr(0, 4)),
		&"month" : int(raw.substr(4, 2)),
		&"day"   : int(raw.substr(6, 2)),
		&"hour"  : 0,
		&"minute": 0,
		&"second": 0,
	}
	return Time.get_unix_time_from_datetime_dict(dict)


# @AI:FN <=write_line, _rotate, _open_for_today ; YYYYMMDD of now
func _today_key() -> String:
	var now := Time.get_datetime_dict_from_system()
	return "%04d%02d%02d" % [int(now["year"]), int(now["month"]), int(now["day"])]


# @AI:FN <=_rotate, _open_for_today ; one naming source for the current day
func _path_for(date_key: String) -> String:
	return "%s/%s-%s%s" % [log_dir, base_name, date_key, EXT]


# @AI:FN <=_rotate ; same-dir rename by relative name
func _rename(from_path: String, to_path: String) -> void:
	var dir := DirAccess.open(log_dir)
	if dir == null:
		return
	dir.rename(from_path.get_file(), to_path.get_file())


# @AI:FN <=_rotate ; same-dir delete by relative name
func _remove(path: String) -> void:
	var dir := DirAccess.open(log_dir)
	if dir == null:
		return
	dir.remove(path.get_file())
