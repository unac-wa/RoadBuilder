extends RefCounted

# Presets for gameplay, with +Z as south. Density is expressed in percent.
const LABELS := {
	"auto": "自动 · 按用地规模", "garden": "洋房与小高层", "tower": "高层板楼",
	"chinese": "新中式庭院", "compact": "紧凑低层",
}
const PRESETS := {
	"garden": {
		"target_far": 1.9, "max_density": 28.0, "max_height": 48.0, "sun_coeff": 1.15,
		"spacing": 9.0, "setback": 5.0, "floor_height": 3.1, "roof_extra": 0.45,
	},
	"tower": {
		"target_far": 2.9, "max_density": 22.0, "max_height": 80.0, "sun_coeff": 1.0,
		"spacing": 13.0, "setback": 6.0, "floor_height": 3.0, "roof_extra": 0.45,
	},
	"chinese": {
		"target_far": 1.6, "max_density": 30.0, "max_height": 32.0, "sun_coeff": 1.2,
		"spacing": 6.0, "setback": 5.0, "floor_height": 3.15, "roof_extra": 2.4,
	},
}
const FAR_RANGE := Vector2(0.5, 4.0)
const SUN_RANGE := Vector2(0.8, 1.8)


static func resolve(boundary: PackedVector2Array, requested: String) -> String:
	if requested != "auto":
		return requested
	var box := Rect2(boundary[0], Vector2.ZERO)
	for p in boundary:
		box = box.expand(p)
	return "garden" if box.size.x >= 75.0 and box.size.y >= 55.0 and area(boundary) >= 4500.0 else "compact"


static func settings(profile: String, options: Dictionary) -> Dictionary:
	var result: Dictionary = PRESETS[profile].duplicate()
	result.profile = profile
	result.path_width = 2.5
	for key in ["target_far", "sun_coeff"]:
		var value: Variant = options.get(key)
		var limits := FAR_RANGE if key == "target_far" else SUN_RANGE
		if (value is int or value is float) and is_finite(value):
			result[key] = clampf(value, limits.x, limits.y)
	return result


static func area(points: PackedVector2Array) -> float:
	var twice := 0.0
	for i in range(2, points.size()):
		twice += (points[i - 1] - points[0]).cross(points[i] - points[0])
	return absf(twice) * 0.5


# Include the part of retained buildings, other blocks and templates inside the
# parcel. The same accounting is used for generation budgets and the readout.
static func measure(boundary: PackedVector2Array, buildings: Dictionary) -> Dictionary:
	var site := area(boundary)
	var base := 0.0
	var floor_area := 0.0
	var peak := 0.0
	var count := 0
	for row: Dictionary in buildings.values():
		var inside := 0.0
		for piece in Geometry2D.intersect_polygons(boundary, row.footprint):
			inside += area(piece)
		if inside < 0.001:
			continue
		base += inside
		floor_area += inside * row.floors
		peak = maxf(peak, height(row))
		count += 1
	return {"site": site, "base": base, "floor_area": floor_area, "count": count,
		"far": floor_area / site, "density": base * 100.0 / site, "peak": peak}


static func height(row: Dictionary) -> float:
	var roof_extra := 0.0
	match row.roof:
		"hip": roof_extra = 2.4
		"parapet": roof_extra = 0.45
	return row.floors * row.floor_height + roof_extra


static func describe(block: Dictionary, buildings: Dictionary) -> String:
	var metrics := measure(block.boundary, buildings)
	var config: Dictionary = block.settings
	var profile: String = config.get("profile", "compact")
	var summary := "%s · %.2f 公顷 · %d 栋\n容积率 %.2f · 密度 %.1f%% · 最高 %.1f m" % [
		LABELS[profile], metrics.site / 10000.0, metrics.count, metrics.far, metrics.density, metrics.peak]
	if PRESETS.has(profile):
		var excess := PackedStringArray()
		if metrics.far > config.target_far + 0.001:
			excess.append("容积率")
		if metrics.density > config.max_density + 0.001:
			excess.append("密度")
		if metrics.peak > config.max_height + 0.001:
			excess.append("高度")
		if not excess.is_empty():
			summary += "\n超过方案上限 · " + "、".join(excess)
	return summary
