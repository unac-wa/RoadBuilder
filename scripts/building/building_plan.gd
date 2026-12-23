extends RefCounted

# Only this data is saved. Road matches and meshes are derived from each committed plan.
const Layout = preload("res://scripts/building/building_layout.gd")
const Community = preload("res://scripts/building/community_spec.gd")
const CommunityLayout = preload("res://scripts/building/community_layout.gd")
const Roads = preload("res://scripts/building/building_roads.gd")
const DEFAULT_SETTINGS := {"seed": 1, "spacing": 2.0, "setback": 1.5, "path_width": 2.0}
const TEMPLATE_SIZE := Vector2(12, 9)


static func empty() -> Dictionary:
	return {"next_id": 1, "blocks": {}, "buildings": {}}


static func from_save(data: Dictionary) -> Dictionary:
	if not data.get("blocks") is Dictionary or not data.get("buildings") is Dictionary:
		return empty()
	var result := empty()
	if data.get("next_id") is int:
		result.next_id = maxi(1, data.next_id)
	for id in data.blocks:
		var block: Variant = data.blocks[id]
		if not id is int or id <= 0 or not block is Dictionary or not block.get("boundary") is PackedVector2Array:
			continue
		if not Layout.validate_boundary(block.boundary).is_empty():
			continue
		var settings := DEFAULT_SETTINGS.duplicate()
		if block.get("settings") is Dictionary:
			var profile: Variant = block.settings.get("profile")
			if profile is String and Community.PRESETS.has(profile):
				settings = Community.settings(profile, block.settings)
				settings.seed = 1
			for key in DEFAULT_SETTINGS:
				var value: Variant = block.settings.get(key)
				if (value is int or value is float) and is_finite(value):
					if key == "seed":
						settings.seed = int(value)
					elif value >= 0.0 and (key != "path_width" or value > 0.0):
						settings[key] = float(value)
		var edges: Array = []
		if block.get("sidewalk_edges") is Array:
			for value: Variant in block.sidewalk_edges:
				if value is int and value > 0:
					edges.append(value)
		result.blocks[id] = {"id": id, "boundary": block.boundary, "settings": settings, "sidewalk_edges": edges}
		result.next_id = maxi(result.next_id, id + 1)
	for id in data.buildings:
		var row: Variant = data.buildings[id]
		if not id is int or id <= 0 or not row is Dictionary or not row.get("footprint") is PackedVector2Array:
			continue
		if not row.get("entrance") is Vector2 or not row.entrance.is_finite() or not Layout.validate_boundary(row.footprint).is_empty():
			continue
		if not row.get("block_id", -1) is int:
			continue
		var owner: int = row.get("block_id", -1)
		if owner >= 0 and not result.blocks.has(owner):
			continue
		var record := _record(id, owner, row.footprint, row.entrance)
		record.merge(row.duplicate(true), true)
		record.erase("network")
		record.id = id
		record.floors = clampi(record.floors, 1, 30) if record.floors is int else 2
		if not (record.floor_height is float or record.floor_height is int) or not is_finite(record.floor_height) or record.floor_height < 1.0:
			record.floor_height = 3.2
		if not record.overrides is Dictionary:
			record.overrides = {}
		if record.has("profile"):
			if not record.profile is String or not Community.PRESETS.has(record.profile):
				record.erase("profile")
			else:
				record.units = clampi(record.units, 1, 6) if record.get("units") is int else 1
		result.buildings[id] = record
		result.next_id = maxi(result.next_id, id + 1)
	return result


static func _record(id: int, block_id: int, footprint: PackedVector2Array, entrance: Vector2) -> Dictionary:
	return {
		"id": id, "block_id": block_id,
		"source": "template" if block_id < 0 else "generated",
		"footprint": footprint, "entrance": entrance, "angle": (footprint[1] - footprint[0]).angle(),
		"floors": 2, "floor_height": 3.2, "roof": "flat", "facade": "warm",
		"overrides": {}, "preserved": block_id < 0,
	}


static func template_outline(center: Vector2, angle: float) -> PackedVector2Array:
	var half := TEMPLATE_SIZE * 0.5
	var points := PackedVector2Array()
	for sign_xy: Vector2 in [Vector2(-1, -1), Vector2(1, -1), Vector2.ONE, Vector2(-1, 1)]:
		points.append(center + (half * sign_xy).rotated(angle))
	return points


static func place(data: Dictionary, center: Vector2, angle: float, roads: Dictionary, links: Array) -> Dictionary:
	var footprint := template_outline(center, angle)
	if not Layout.fits(footprint, _obstacles(data, roads, links), DEFAULT_SETTINGS.setback):
		return {"error": "模板与道路、建筑或步道过近，请换个位置"}
	var next := data.duplicate(true)
	var id: int = next.next_id
	var record := _record(id, -1, footprint, footprint[0].lerp(footprint[1], 0.5))
	record.template = "house"
	record.parameters = {"size": TEMPLATE_SIZE, "angle": angle}
	next.buildings[id] = record
	next.next_id += 1
	return {"state": next, "selected": id, "block_id": -1, "count": 1, "outside": 0}


static func generate(data: Dictionary, boundary: PackedVector2Array, seed_value: int, roads: Dictionary,
		links: Array, block_id := -1, options: Dictionary = {}) -> Dictionary:
	var error := Layout.validate_boundary(boundary)
	if not error.is_empty():
		return {"error": error}
	var next := data.duplicate(true)
	var outside := 0
	var settings := DEFAULT_SETTINGS.duplicate()
	var old_edges: Array = []
	if block_id >= 0:
		if not next.blocks.has(block_id):
			return {"error": "区块已不存在，请重新选择"}
		var block: Dictionary = next.blocks[block_id]
		settings = block.settings
		old_edges = block.get("sidewalk_edges", [])
		var removed: Array = []
		for record: Dictionary in next.buildings.values():
			if record.block_id != block_id:
				continue
			if record.preserved:
				if not Geometry2D.clip_polygons(record.footprint, boundary).is_empty():
					outside += 1
			else:
				removed.append(record.id)
		_remove_rows(next, removed)
		block.boundary = boundary.duplicate()
	else:
		block_id = next.next_id
		next.next_id += 1
		next.blocks[block_id] = {"id": block_id, "boundary": boundary.duplicate(), "settings": settings, "sidewalk_edges": []}
	var previous: String = settings.get("profile", "compact") if data.blocks.has(block_id) else "auto"
	var requested: String = options.get("profile", previous)
	var profile := Community.resolve(boundary, requested)
	if Community.PRESETS.has(profile):
		settings = Community.settings(profile, settings if options.is_empty() else options)
	elif profile == "compact":
		if settings.has("profile"):
			settings = DEFAULT_SETTINGS.duplicate()
	else:
		return {"error": "请选择有效的住宅方案"}
	# Retained sidewalk edges share their block's width. Do not resize them on a profile switch.
	if not old_edges.is_empty():
		settings.path_width = data.blocks[block_id].settings.path_width
	settings.seed = seed_value
	next.blocks[block_id].settings = settings
	var layout_roads := Roads.without_edges(roads, old_edges)
	var obstacles := _obstacles(next, layout_roads, links)
	var layout: Dictionary
	if profile == "compact":
		layout = Layout.generate(boundary, settings, obstacles, Roads.street_axis(boundary, layout_roads))
	else:
		var occupied := Community.measure(boundary, next.buildings)
		var budget := settings.duplicate()
		budget.used_base = occupied.base
		budget.used_floor = occupied.floor_area
		budget.retained = []
		for row: Dictionary in next.buildings.values():
			budget.retained.append({"footprint": row.footprint, "height": Community.height(row)})
		layout = CommunityLayout.generate(boundary, budget, obstacles)
	if not layout.error.is_empty():
		return {"error": layout.error}
	if layout.buildings.is_empty():
		if profile != "compact":
			return {"error": "当前退距、间距或容积率下放不下新楼栋。可扩大用地或改选紧凑低层。"}
		return {"error": "退距后没有足够空间容纳建筑及入口步道，试试扩大区块"}
	for candidate: Dictionary in layout.buildings:
		var id: int = next.next_id
		next.next_id += 1
		var record := _record(id, block_id, candidate.footprint, candidate.entrance)
		record.floors = candidate.floors
		record.facade = "cool" if hash(candidate.entrance) % 3 == 0 else "warm"
		if profile != "compact":
			record.profile = profile
			record.units = candidate.units
			record.floor_height = settings.floor_height
			record.roof = "hip" if profile == "chinese" else "parapet"
			record.facade = "cool" if profile == "tower" else "warm"
		next.buildings[id] = record
	var entrances := {}
	for candidate: Dictionary in layout.buildings:
		entrances[candidate.entrance] = true
	var sidewalks: Array[PackedVector2Array] = []
	for network: Array in layout.networks:
		for line: PackedVector2Array in network:
			if line.size() < 2 or entrances.has(line[0]):
				continue
			sidewalks.append(line)
	return {
		"state": next, "selected": -1, "block_id": block_id, "count": layout.buildings.size(),
		"outside": outside, "sidewalks": sidewalks, "old_edges": old_edges,
	}


# The walk network is now a set of road edges; moving a door only changes data.
static func move_entrance(data: Dictionary, id: int, wall: int, roads: Dictionary) -> Dictionary:
	var next := data.duplicate(true)
	var row: Dictionary = next.buildings[id]
	var points: PackedVector2Array = row.footprint
	var a := points[wall]
	var b := points[(wall + 1) % points.size()]
	var door := a.lerp(b, 0.5)
	if door.is_equal_approx(row.entrance):
		return {"error": "入口已在这面墙上"}
	var width: float = DEFAULT_SETTINGS.path_width
	if row.block_id >= 0:
		width = next.blocks[row.block_id].settings.path_width
	if a.distance_to(b) < width:
		return {"error": "这面墙太短，无法留出入口通道"}
	if row.block_id >= 0:
		var footprints: Array = []
		for other: Dictionary in next.buildings.values():
			footprints.append(other.footprint)
		if not Roads.reachable(door, roads, footprints, width):
			return {"error": "此处无法接入区块步道或临街人行道，原入口已保留"}
	row.entrance = door
	row.preserved = true
	return {"state": next}


static func _bounds_for(polygons: Array) -> Array[Rect2]:
	var result: Array[Rect2] = []
	for polygon: PackedVector2Array in polygons:
		result.append(Roads._bounds(polygon))
	return result


static func remove(data: Dictionary, building_id: int, block_id: int) -> Dictionary:
	var next := data.duplicate(true)
	if building_id >= 0:
		if block_id < 0:
			next.buildings.erase(building_id)
		else:
			_remove_rows(next, [building_id])
	elif block_id >= 0:
		for record: Dictionary in next.buildings.values():
			if record.block_id == block_id:
				next.buildings.erase(record.id)
		next.blocks.erase(block_id)
	return next


static func _remove_rows(data: Dictionary, removed: Array) -> void:
	for id in removed:
		data.buildings.erase(id)


static func _obstacles(data: Dictionary, roads: Dictionary, links: Array) -> Array:
	var polygons: Array = roads.obstacles.duplicate()
	for row: Dictionary in data.buildings.values():
		polygons.append(row.footprint)
	for link: Dictionary in links:
		# Ignore access corridors whose entire group is being regenerated.
		if not link.users.any(func(id: int) -> bool: return data.buildings.has(id)):
			continue
		polygons.append(link.corridor)
	return polygons


static func corridor(line: PackedVector2Array, width: float) -> Array:
	return Geometry2D.offset_polyline(line, width * 0.5, Geometry2D.JOIN_MITER, Geometry2D.END_BUTT)
