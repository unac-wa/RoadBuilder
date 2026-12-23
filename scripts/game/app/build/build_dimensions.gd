extends RefCounted

# Numeric overrides apply to one placement. Empty fields keep following the cursor.
enum Field { DISTANCE, ANGLE, RISE }
const LABELS := ["距离 m", "方位 °", "高差 m"]
var active := -1
var fields := PackedStringArray(["", "", ""])


func clear() -> void:
	active = -1
	fields.fill("")


func clear_planar_dimensions() -> void:
	fields[Field.DISTANCE] = ""
	fields[Field.ANGLE] = ""
	active = -1 if fields[Field.RISE].is_empty() else Field.DISTANCE


func input(event: InputEventKey) -> bool:
	var key := event.keycode
	# Delete belongs to the active field even when it is already empty.
	if active >= 0 and (key == KEY_DELETE or (event.ctrl_pressed and key == KEY_BACKSPACE)):
		fields[active] = ""
		return true
	if event.ctrl_pressed or event.alt_pressed or event.meta_pressed:
		return false
	if key == KEY_TAB and active >= 0:
		active = posmod(active + (-1 if event.shift_pressed else 1), fields.size())
		return true
	if key == KEY_BACKSPACE and active >= 0:
		if fields[active].is_empty() and active > 0:
			active -= 1
		else:
			fields[active] = fields[active].left(-1)
		return true
	var digit := -1
	if key >= KEY_0 and key <= KEY_9:
		digit = key - KEY_0
	elif key >= KEY_KP_0 and key <= KEY_KP_9:
		digit = key - KEY_KP_0
	var decimal := key == KEY_PERIOD or key == KEY_KP_PERIOD
	if digit < 0 and not decimal:
		if active != Field.RISE or (key != KEY_MINUS and key != KEY_KP_SUBTRACT):
			return false
		fields[active] = fields[active].substr(1) if fields[active].begins_with("-") else "-" + fields[active]
		return true
	if active < 0:
		active = Field.DISTANCE
	if fields[active].length() < 10:
		if digit >= 0:
			fields[active] += str(digit)
		elif not fields[active].contains("."):
			fields[active] += "."
	return true


func entered_distance() -> float:
	var value := fields[Field.DISTANCE]
	return clampf(value.to_float(), 0.0, BuildConstraint.DISTANCE_MAX) if value.is_valid_float() else NAN


func entered_bearing() -> float:
	var value := fields[Field.ANGLE]
	return value.to_float() if value.is_valid_float() else NAN


func has_rise() -> bool:
	return fields[Field.RISE].is_valid_float()


func is_position_fixed() -> bool:
	return fields[Field.DISTANCE].is_valid_float() and fields[Field.ANGLE].is_valid_float()


func end_height(start: float, fallback: float) -> float:
	if has_rise():
		return start + fields[Field.RISE].to_float()
	return fallback


func error(height: float, endpoint: bool) -> String:
	for i in fields.size():
		if i == Field.RISE and not endpoint:
			continue
		if not fields[i].is_empty() and not fields[i].is_valid_float():
			return "请补全" + LABELS[i]
	if not fields[Field.DISTANCE].is_empty():
		var distance := fields[Field.DISTANCE].to_float()
		if distance <= 0.0 or distance > BuildConstraint.DISTANCE_MAX:
			return "距离须大于 0 且不超过 %.0f m" % BuildConstraint.DISTANCE_MAX
	if fields[Field.ANGLE].to_float() > BuildConstraint.ANGLE_MAX:
		return "方位须在 0° 到 360° 之间"
	if endpoint and (not is_finite(height) or height < RoadGraph.HEIGHT_MIN or height > RoadGraph.HEIGHT_MAX):
		return "终点标高范围 %.0f 至 %.0f m" % [RoadGraph.HEIGHT_MIN, RoadGraph.HEIGHT_MAX]
	return ""


func caption() -> String:
	if active < 0:
		return "数字输入尺寸"
	var parts := PackedStringArray()
	for i in fields.size():
		var value := "—" if fields[i].is_empty() else fields[i]
		var item := "%s %s" % [LABELS[i], value]
		parts.append("【%s】" % item if active == i else item)
	return "  ".join(parts) + "\nTab 切换   Del 清本栏   Enter 落点   Esc 退出输入"
