extends RefCounted

# 补片含导流区和宽度渐变。沿已发布的车行道、人行道三角形生成底板，
# 两个面共用的内部边不生成侧壁。
const Plan := preload("res://scripts/mesh/road/bridge/bridge_plan.gd")


static func build(parts: Dictionary, concrete: Material) -> MeshInstance3D:
	var asphalt: SurfaceBuilder = parts.get(MeshContext.LAYER_ASPHALT)
	if asphalt == null or asphalt.bounds().end.y < Plan.START_HEIGHT + MeshContext.ROAD_Y:
		return null
	var shell := SurfaceBuilder.new()
	var rim := {}
	for layer in [MeshContext.LAYER_ASPHALT, MeshContext.LAYER_SIDEWALK]:
		var part: SurfaceBuilder = parts.get(layer)
		if part == null:
			continue
		var lift := MeshContext.ROAD_Y if layer == MeshContext.LAYER_ASPHALT else MeshContext.CURB_HEIGHT
		var points := part.triangles()
		for i in range(0, points.size(), 3):
			var a := points[i]
			var b := points[i + 1]
			var c := points[i + 2]
			if (b - a).cross(c - a).y >= -0.000001:
				continue
			var base := Vector3.UP * (lift + Plan.DECK_DEPTH - MeshContext.ROAD_Y)
			var face := _clip([a - base, b - base, c - base])
			for j in range(2, face.size()):
				var normal := (face[j - 1] - face[0]).cross(face[j] - face[0])
				if normal.length_squared() > 0.0000000001:
					shell.add_tri(face[0], face[j - 1], face[j], normal.normalized())
			for j in face.size():
				var left := face[j - 1]
				var right := face[j]
				var key := [left.snapped(Vector3.ONE * 0.0001), right.snapped(Vector3.ONE * 0.0001)]
				if key[0] != key[1] and not rim.erase([key[1], key[0]]):
					rim[key] = [left, right]
	if shell.is_empty():
		return null
	for pair: Array in rim.values():
		var delta: Vector3 = pair[1] - pair[0]
		shell.add_wall(pair[0], pair[1], Plan.DECK_DEPTH - 0.006, Vector3.UP.cross(delta).normalized())
	var result := MeshInstance3D.new()
	result.mesh = shell.build(concrete)
	return result


static func _clip(points: PackedVector3Array) -> PackedVector3Array:
	var limit := Plan.START_HEIGHT - Plan.DECK_DEPTH + MeshContext.ROAD_Y
	var result := PackedVector3Array()
	for i in points.size():
		var a := points[i - 1]
		var b := points[i]
		if (a.y < limit and b.y > limit) or (b.y < limit and a.y > limit):
			result.append(a.lerp(b, inverse_lerp(a.y, b.y, limit)))
		if b.y >= limit:
			result.append(b)
	return result
