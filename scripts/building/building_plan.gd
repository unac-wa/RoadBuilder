extends RefCounted

# Only this data is saved. Road matches and meshes are derived from each committed plan.
const Layout = preload("res://scripts/building/building_layout.gd")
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
		if not Layout.validate_boundary(block.boundary).is_empty() or not block.get("networks") is Array:
			continue
		var settings := DEFAULT_SETTINGS.duplicate()
		if block.get("settings") is Dictionary:
			for key in settings:
				var value: Variant = block.settings.get(key)
				if (value is int or value is float) and is_finite(value):
					if key == "seed":
						settings.seed = int(value)
					elif value >= 0.0 and (key != "path_width" or value > 0.0):
						settings[key] = float(value)
		if not _valid_networks(block.networks):
			continue
		result.blocks[id] = {"id": id, "boundary": block.boundary, "settings": settings, "networks": block.networks.duplicate(true)}
		result.next_id = maxi(result.next_id, id + 1)
	for id in data.buildings:
		var row: Variant = data.buildings[id]
		if not id is int or id <= 0 or not row is Dictionary or not row.get("footprint") is PackedVector2Array:
			continue
		if not row.get("entrance") is Vector2 or not row.entrance.is_finite() or not Layout.validate_boundary(row.footprint).is_empty():
			continue
		if not row.get("block_id", -1) is int or not row.get("network", -1) is int:
			continue
		var owner: int = row.get("block_id", -1)
		var index: int = row.get("network", -1)
		if owner >= 0 and (not result.blocks.has(owner) or index < 0 or index >= result.blocks[owner].networks.size()):
			continue
		var record := _record(id, owner, row.footprint, row.entrance, index)
		record.merge(row.duplicate(true), true)
		record.id = id
		record.floors = clampi(record.floors, 1, 30) if record.floors is int else 2
		if not (record.floor_height is float or record.floor_height is int) or not is_finite(record.floor_height) or record.floor_height < 1.0:
			record.floor_height = 3.2
		if not record.overrides is Dictionary:
			record.overrides = {}
		result.buildings[id] = record
		result.next_id = maxi(result.next_id, id + 1)
	return result


static func _valid_networks(networks: Array) -> bool:
	for network in networks:
		if not network is Array:
			return false
		for line in network:
			if not line is PackedVector2Array or line.size() < 2:
				return false
			for point in line:
				if not point.is_finite():
					return false
	return true


static func _record(id: int, block_id: int, footprint: PackedVector2Array, entrance: Vector2, network: int) -> Dictionary:
	return {
		"id": id, "block_id": block_id, "network": network,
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
	var record := _record(id, -1, footprint, footprint[0].lerp(footprint[1], 0.5), -1)
	record.template = "house"
	record.parameters = {"size": TEMPLATE_SIZE, "angle": angle}
	next.buildings[id] = record
	next.next_id += 1
	return {"state": next, "selected": id, "block_id": -1, "count": 1, "outside": 0}


static func generate(data: Dictionary, boundary: PackedVector2Array, seed_value: int, roads: Dictionary, links: Array, block_id := -1) -> Dictionary:
	var error := Layout.validate_boundary(boundary)
	if not error.is_empty():
		return {"error": error}
	var next := data.duplicate(true)
	var outside := 0
	var settings := DEFAULT_SETTINGS.duplicate()
	if block_id >= 0:
		var block: Dictionary = next.blocks[block_id]
		settings = block.settings
		var removed: Array = []
		for record: Dictionary in next.buildings.values():
			if record.block_id != block_id:
				continue
			if record.preserved:
				if not Geometry2D.clip_polygons(record.footprint, boundary).is_empty():
					outside += 1
			else:
				removed.append(record.id)
		_remove_rows(next, block, removed)
		block.boundary = boundary.duplicate()
	else:
		block_id = next.next_id
		next.next_id += 1
		next.blocks[block_id] = {"id": block_id, "boundary": boundary.duplicate(), "settings": settings, "networks": []}
	settings.seed = seed_value
	var obstacles := _obstacles(next, roads, links)
	var layout := Layout.generate(boundary, settings, obstacles, Roads.street_axis(boundary, roads))
	if not layout.error.is_empty():
		return {"error": layout.error}
	if layout.buildings.is_empty():
		return {"error": "退距后没有足够空间容纳建筑及入口步道，试试扩大区块"}
	var networks: Array = next.blocks[block_id].networks
	var first := networks.size()
	networks.append_array(layout.networks)
	for candidate: Dictionary in layout.buildings:
		var id: int = next.next_id
		next.next_id += 1
		var record := _record(id, block_id, candidate.footprint, candidate.entrance, first + candidate.network)
		record.floors = candidate.floors
		record.facade = "cool" if hash(candidate.entrance) % 3 == 0 else "warm"
		next.buildings[id] = record
	return {"state": next, "selected": -1, "block_id": block_id, "count": layout.buildings.size(), "outside": outside}


static func remove(data: Dictionary, building_id: int, block_id: int) -> Dictionary:
	var next := data.duplicate(true)
	if building_id >= 0:
		if block_id < 0:
			next.buildings.erase(building_id)
		else:
			_remove_rows(next, next.blocks[block_id], [building_id])
	elif block_id >= 0:
		for record: Dictionary in next.buildings.values():
			if record.block_id == block_id:
				next.buildings.erase(record.id)
		next.blocks.erase(block_id)
	return next


# Keep the shared trunk while any retained building still needs it.
static func _remove_rows(data: Dictionary, block: Dictionary, removed: Array) -> void:
	var entrances := {}
	for id in removed:
		entrances[data.buildings[id].entrance] = true
		data.buildings.erase(id)
	var remap := {}
	var kept: Array = []
	for row: Dictionary in data.buildings.values():
		if row.block_id != block.id:
			continue
		if not remap.has(row.network):
			var network: Array = block.networks[row.network]
			remap[row.network] = kept.size()
			kept.append(network.filter(func(line: PackedVector2Array) -> bool: return not entrances.has(line[0])))
		row.network = remap[row.network]
	block.networks = kept


static func _obstacles(data: Dictionary, roads: Dictionary, links: Array) -> Array:
	var polygons: Array = roads.obstacles.duplicate()
	for row: Dictionary in data.buildings.values():
		polygons.append(row.footprint)
	for block: Dictionary in data.blocks.values():
		for network in block.networks:
			for line in network:
				polygons.append_array(corridor(line, block.settings.path_width))
	for link: Dictionary in links:
		# Ignore access corridors whose entire group is being regenerated.
		if not link.users.any(func(id: int) -> bool: return data.buildings.has(id)):
			continue
		polygons.append(link.corridor)
	return polygons


static func corridor(line: PackedVector2Array, width: float) -> Array:
	return Geometry2D.offset_polyline(line, width * 0.5, Geometry2D.JOIN_MITER, Geometry2D.END_BUTT)
