extends RefCounted

# Profiles are (relative height, relative radius). The poles close the ends.
const TRUNK := [Vector2(0.0, 1.0), Vector2(1.0, 0.62)]
const BOUGHS := [
	[Vector2(0.12, 1.0), Vector2(0.3, 0.81), Vector2(0.62, 0.47)],
	[Vector2(0.12, 1.0), Vector2(0.52, 0.56)],
	[Vector2(0.12, 1.0)],
	[Vector2(0.12, 1.0)],
]
const CLUSTERS := [
	[Vector2(0.18, 0.71), Vector2(0.46, 1.0), Vector2(0.75, 0.85), Vector2(0.92, 0.48)],
	[Vector2(0.24, 0.82), Vector2(0.53, 1.0), Vector2(0.84, 0.72)],
	[Vector2(0.29, 0.94), Vector2(0.74, 0.89)],
	[Vector2(0.27, 0.94), Vector2(0.76, 0.88)],
]
const BARK := Color(0.39, 0.29, 0.19)
const NEEDLES := Color(0.22, 0.39, 0.24)
const SHRUB := Color(0.36, 0.52, 0.20)
const BROADLEAF := Color(0.26, 0.425, 0.17)


static func build(species: int, lod: int) -> Geometry:
	var geometry := Geometry.new()
	geometry.rng.seed = 13571 + species
	var level := clampi(lod, 0, 3)
	match species:
		PropSideSettings.Species.CONIFER:
			_conifer(geometry, level)
		PropSideSettings.Species.SHRUB:
			_round_crown(geometry, level, 1.2, 0.55, 0.06, 0.075, SHRUB)
		_:
			_broadleaf(geometry, level)
	return geometry


# Ring positions and branch endpoints are shared by every LOD. Even the
# coarsest level has a closed crown and visible forks from above and below.
static func _broadleaf(geometry: Geometry, level: int) -> void:
	var trunk_sides: int = [10, 7, 5, 4][level]
	var branch_sides: int = [6, 4, 3, 3][level]
	var fork := Vector3(0.08, 2.65, -0.07)
	var leader := Vector3(-0.22, 5.2, 0.15)
	geometry.limb(Vector3.ZERO, fork, 0.18, 0.13, trunk_sides, true)
	geometry.limb(fork, leader, 0.13, 0.07, trunk_sides, true)
	var centers: Array[Vector3] = []
	# Golden-angle branching keeps the crown irregular without changing its profile on a rebuild.
	for i in 10:
		var angle := i * 2.39996
		var radial := Vector3(cos(angle), 0, sin(angle))
		var reach := (1.72 if i < 6 else 1.05) + 0.18 * sin(i * 4.5)
		var center := radial * reach + Vector3.UP * (4.55 + i * 0.255 + 0.22 * sin(i * 1.9))
		centers.append(center)
		var start := fork.lerp(leader, float(i) * 0.095)
		if level >= 3 and i >= 4:
			continue
		if level >= 2:
			geometry.limb(start, center, 0.083, 0.045, branch_sides)
			continue
		var elbow := start.lerp(center, 0.57) + radial * 0.22 + Vector3.UP * 0.08
		geometry.limb(start, elbow, 0.085, 0.056, branch_sides)
		geometry.limb(elbow, center, 0.057, 0.024, branch_sides)
		var twig := center + radial.cross(Vector3.UP) * 0.72 - Vector3.UP * 0.23
		geometry.limb(elbow, twig, 0.043, 0.017, branch_sides)
	centers.append(Vector3(-0.28, 7.04, 0.14))
	var first := geometry.vertices.size()
	var sides: int = [11, 9, 7, 4][level]
	for i in centers.size():
		var color := BROADLEAF.lightened(0.035 * sin(5.0 * i) + 0.007 * i)
		var radius: float = 1.19 + 0.12 * cos(i * 2.33) + [0.0, 0.08, 0.21, 0.28][level]
		var height := 2.76 + 0.26 * sin(i * 4.12) + 0.1 * level
		var base := centers[i] - Vector3.UP * height * 0.5
		var profile: Array = CLUSTERS[1 if level == 2 else level]
		geometry.solid(base, height, radius, profile, sides, color, i * 1.93, 0.21, true)
		if level == 0:
			for j in 3:
				var a := i * 1.93 + j * TAU / 3.0
				var offset := Vector3(cos(a), 0.45 * sin(a * 3.8), sin(a)) * radius * 0.8
				geometry.solid(centers[i] + offset - Vector3.UP * 0.68, 1.36, 0.64, CLUSTERS[1], 6, color, a, 0.22, true)
	geometry.leaves(first, level)


static func _conifer(geometry: Geometry, level: int) -> void:
	var tiers: int = [6, 5, 4, 3][level]
	var sides: int = [16, 10, 7, 5][level]
	geometry.solid(Vector3.ZERO, 2.1, 0.13, TRUNK, maxi(4, sides >> 1), BARK)
	var first := geometry.vertices.size()
	# Adjacent whorls overlap, keeping the same crown height as tiers disappear.
	var step := 3.0 / (tiers + 1.0)
	for i in tiers:
		var t := float(i) / (tiers - 1)
		var base := Vector3.UP * (1.4 + i * step)
		var radius := lerpf(0.55 + 0.05 * level, 0.24 + 0.04 * level, t)
		var color := NEEDLES.lightened(0.045 * t)
		geometry.solid(base, 2.0 * step, radius, BOUGHS[level], sides, color, i * 2.4, 0.24)
	geometry.sprays(first, level, true)


static func _round_crown(geometry: Geometry, level: int, height: float, radius: float,
		base: float, stem: float, color: Color) -> void:
	var sides: int = [10, 8, 6, 5][level]
	var lobes: int = [7, 5, 3, 0][level]
	var depth := height - base
	geometry.solid(Vector3.ZERO, base + depth * 0.4, stem, TRUNK, maxi(4, sides - 2), BARK)
	var first := geometry.vertices.size()
	var core: float = radius * [0.73, 0.76, 0.85, 1.0][level]
	geometry.solid(Vector3.UP * base, depth, core, CLUSTERS[level], sides, color, 0.4, 0.09)
	for i in lobes:
		var angle := TAU * i / lobes
		var center := Vector3(cos(angle), 0.0, sin(angle)) * radius * 0.50
		center.y = base + depth * (0.11 + 0.10 * sin(2.0 * angle))
		var size := depth * (0.65 + 0.12 * cos(3.0 * angle + 0.5))
		var foliage := color.darkened(0.09 + 0.08 * sin(4.0 * angle))
		geometry.solid(center, size, radius * 0.50, CLUSTERS[level], sides, foliage, angle, 0.17)
	geometry.sprays(first, level, false)


# One unindexed surface per species and LOD. Every face is clockwise from outside.
class Geometry:
	var rng := RandomNumberGenerator.new()
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()

	func limb(start: Vector3, end: Vector3, r0: float, r1: float, sides: int, trunk := false) -> void:
		# Both trunk rings stay horizontal at the fork and the root.
		var axis := Vector3.UP if trunk else (end - start).normalized()
		var u := axis.cross(Vector3.FORWARD).normalized()
		var v := u.cross(axis)
		for i in sides:
			var a := TAU * i / sides
			var b := TAU * (i + 1) / sides
			var from := u * cos(a) + v * sin(a)
			var to := u * cos(b) + v * sin(b)
			var color := BARK.darkened(0.17 + 0.12 * sin(17.0 * i))
			_face(start + from * r0, start + to * r0, end + to * r1, color)
			_face(start + from * r0, end + to * r1, end + from * r1, color)

	# Folded leaves soften the edges up close. The opaque inner volumes keep
	# their projected area at distance, with no alpha texture or mip threshold.
	func leaves(first: int, level: int) -> void:
		if level >= 2:
			return
		var count := 3 if level == 0 else 2
		for i in range(first, vertices.size(), 3):
			var n := (normals[i] + normals[i + 1] + normals[i + 2]).normalized()
			var side := n.cross(Vector3.RIGHT if absf(n.z) > 0.95 else Vector3.FORWARD).normalized()
			var up := side.cross(n)
			for j in count:
				var base := vertices[i].lerp(vertices[i + 1], rng.randf())
				base = base.lerp(vertices[i + 2], rng.randf_range(0.05, 0.8))
				var angle := rng.randf() * TAU
				var length := rng.randf_range(0.13, 0.32) * (1.0 if level == 0 else 1.25)
				var tip := base + (n * 0.68 + up * sin(angle) + side * cos(angle)) * length
				var wing := (side * sin(angle) - up * cos(angle)) * length * 0.47
				var middle := base.lerp(tip, 0.48) + n * length * 0.24
				var color := colors[i].lightened(rng.randf_range(0.015, 0.135))
				_face(base, middle + wing, tip, color)
				_face(base, tip, middle - wing, color.darkened(0.11))

	func solid(base: Vector3, height: float, radius: float, profile: Array, sides: int,
			color: Color, phase := 0.0, roughness := 0.0, rounded := false) -> void:
		var first := vertices.size()
		var previous := PackedVector3Array()
		for section: Vector2 in profile:
			var ring := PackedVector3Array()
			if rounded:
				phase -= PI / sides
			for i in sides:
				var angle := phase + TAU * i / sides
				var ripple := sin(3.0 * angle + section.x) * 0.4 + cos(7.0 * angle) * 0.6
				var width := radius * section.y * (1.0 + ripple * roughness)
				var rise := height * (section.x - 0.45 * ripple * roughness)
				ring.append(base + Vector3(width * cos(angle), rise, width * sin(angle)))
			var shade := color.darkened((1.0 - section.x) * 0.22)
			for i in sides:
				var j := (i + 1) % sides
				if previous.is_empty():
					_face(base, ring[j], ring[i], shade)
				else:
					_face(previous[i], previous[j], ring[j], shade)
					_face(previous[i], ring[j], ring[i], shade)
			previous = ring
		var tip := base + Vector3.UP * height
		for i in sides:
			_face(tip, previous[i], previous[(i + 1) % sides], color)
		if rounded:
			# Keep distant crowns round under grazing light as the rings lose sides.
			var center := base.lerp(tip, 0.5)
			for i in range(first, vertices.size()):
				var radial := (vertices[i] - center).normalized()
				normals[i] = normals[i].lerp(radial, 0.82).normalized()

	# Short, tapered sprays break up the near silhouette. They share the opaque
	# crown surface, so they need neither alpha sorting nor another draw call.
	func sprays(first: int, level: int, conifer: bool) -> void:
		if level >= 2:
			return
		var count: int = [3, 2][level]
		var length := 0.23 if conifer else 0.075
		for i in range(first, vertices.size(), 3):
			var n := normals[i]
			if n.y < -0.35:
				continue
			var outward := Vector3(n.x, 0, n.z).normalized()
			var side := outward.cross(Vector3.UP)
			if side.is_zero_approx():
				continue
			for j in count:
				var base := vertices[i].lerp(vertices[i + 1], rng.randf())
				base = base.lerp(vertices[i + 2], rng.randf() * 0.8)
				var direction := outward - Vector3.UP * 0.55 if conifer else n + Vector3.UP * 0.35
				var size := length * rng.randf_range(0.65, 1.35)
				var tip := base + (direction + side * rng.randf_range(-0.55, 0.55)) * size
				var wing := -side * size * (0.32 if conifer else 0.52)
				var ridge := base + side.cross(direction).normalized() * size * 0.38
				var shade := colors[i].lightened(rng.randf_range(0.0, 0.10))
				_face(base - wing, ridge, tip, shade)
				_face(ridge, base + wing, tip, shade)
				_face(base + wing, base - wing, tip, shade.darkened(0.28))
				_face(base - wing, base + wing, ridge, shade.darkened(0.28))

	func _face(a: Vector3, b: Vector3, c: Vector3, color: Color) -> void:
		var normal := (c - a).cross(b - a).normalized()
		for point: Vector3 in [a, b, c]:
			vertices.append(point)
			normals.append(normal)
			colors.append(color)

	func mesh() -> ArrayMesh:
		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_COLOR] = colors
		var result := ArrayMesh.new()
		result.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		return result
