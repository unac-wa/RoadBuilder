class_name TreePropGenerator
extends PropGenerator

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=tree_prop_generator|deps=prop_generator.gd,prop_context.gd,sidewalk_prop.gd,sidewalk_prop_settings.gd,prop_side_settings.gd,prop_mesh_factory.gd,curve_sample.gd,road_geometry.gd|callers=sidewalk_prop_builder.gd|risk=4
#@ai:tags=prop,tree,sidewalk,scatter,rng,deterministic,spacing,node.band,junction.prop,elevation,at_height,gltf.model,trunk.foot
# @AI:INVARIANT lateral runs from the curb inward: origin + lateral * (offset_at(s) + (half_width + t) * sign)
# @AI:INVARIANT left side uses sign=+1, right side sign=-1, matching road_mesh_edge_paint._build_sidewalk_side
# @AI:INVARIANT y keeps the sampled road elevation plus SIDEWALK_TOP_Y: trees stand on the sidewalk top, never on the asphalt
# @AI:INVARIANT broadleaf lod level is chosen at upload time: generation always emits the same placements
# @AI:INVARIANT every random value comes from a per-side seeded RNG: a rebuild reproduces the forest
# @AI:INVARIANT transition bands are left-pair-then-right-pair: each side keeps its own species
# @AI:INVARIANT junction corner bands carry no side: left species wins, right is the fallback
# @AI:SYNC road_mesh_base.gd:CURB_HEIGHT
# @AI:CONSTRAINT never read global randomness: a drag would shuffle the trees on every frame

# @AI:VAR trunk footprint radius used for the curb/outer clearance test, metres
const TREE_RADIUS := 0.00
# @AI:VAR keep the trunk clear of the curb and of the outer sidewalk edge, metres
const MIN_CLEARANCE := 0.15
# @AI:VAR hard cap per edge and side: a 1cm spacing must not explode the instance count
const MAX_TREES_PER_EDGE := 400
# @AI:VAR per-tree heading noise, radians
const TREE_YAW_JITTER := 0.35
# @AI:VAR sidewalk top surface, mirrors road_mesh_base.CURB_HEIGHT
const SIDEWALK_TOP_Y := 0.16
# @AI:VAR sampling: central difference probe distance and the shortest usable sidewalk span
const DIR_PROBE := 0.5
const MIN_SPAN := 0.5
# @AI:VAR floor on the station step: a near-zero spacing would spin the sampling loop
const MIN_SPACING := 0.1
# @AI:VAR seed layout: edge id * SEED_STRIDE + side bit + SEED_SALT keeps sides independent
const SEED_STRIDE := 2
const SEED_SALT := 9176
const LEFT_BIT := 1

# @AI:VAR node band seeds: node id, band index and station index derive one independent stream
const NODE_SEED_SALT := 51731
const NODE_SEED_NODE_STRIDE := 7919
const NODE_SEED_BAND_STRIDE := 131
# @AI:VAR transition cache always holds two pairs, left first, matching _append_transition_band_pairs
const TRANSITION_BAND_PAIRS := 2

# @AI:VAR per instance variety: scale and tint derive from the tree origin, so a rebuild keeps them
const INSTANCE_SCALE_MIN := 1.2
const INSTANCE_SCALE_MAX := 1.32
const INSTANCE_TINT_MIN := 0.88
const INSTANCE_TINT_MAX := 1.05
const TINT_SALT_SCALE := 17.0
const TINT_SALT_COLOR := 53.0


# @AI:FN <=sidewalk_prop_builder._collect_props ; both sidewalk sides, empty when unusable
# @AI:FN <=sidewalk_prop_builder._collect_node_props ; node band path when node_id >= 0
func generate(context: PropContext) -> Array[SidewalkProp]:
	var result: Array[SidewalkProp] = []
	if context == null or context.settings == null:
		return result
	var settings := context.settings
	if not settings.is_active():
		return result
	if context.node_id >= 0:
		if not context.bands.is_empty():
			_collect_node_bands(context, result)
		return result
	if context.edge == null or context.curve == null:
		return result
	if context.curve.points.size() < 2:
		return result
	_collect(context, result, 1.0, context.edge.sidewalk_left, settings.left.species)
	_collect(context, result, -1.0, context.edge.sidewalk_right, settings.right.species)
	return result


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; one imported lod mesh per level, box species ignore the level
func mesh_for(species: int, lod: int) -> ArrayMesh:
	return PropMeshFactory.tree_mesh(species, lod)


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; vertex-colour material for box species, null keeps gltf materials
func material_for(species: int) -> Material:
	return PropMeshFactory.tree_material(species)


# @AI:FN <=sidewalk_prop_builder._upload_cell ; broadleaf has four lod meshes, box species only one
func supports_lod(species: int) -> bool:
	return PropMeshFactory.tree_material(species) == null


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; per level trunk foot correction, box species stay at zero
func mesh_offset(species: int, lod: int) -> Vector3:
	return PropMeshFactory.mesh_offset(species, lod)


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; broadleaf model scale with a per tree size jitter
func instance_scale(species: int, _lod: int, origin: Vector3) -> float:
	if PropMeshFactory.resolve_species(species) != PropSideSettings.Species.BROADLEAF:
		return 1.0
	var variety := lerpf(INSTANCE_SCALE_MIN, INSTANCE_SCALE_MAX, _hash01(origin, TINT_SALT_SCALE))
	return PropMeshFactory.model_scale() * variety


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; brightness and a slight hue shift per tree
func instance_tint(_species: int, origin: Vector3) -> Color:
	var brightness := lerpf(INSTANCE_TINT_MIN, INSTANCE_TINT_MAX, _hash01(origin, TINT_SALT_COLOR))
	return Color(brightness * 0.98, brightness, brightness * 0.96)


# @AI:FN <=instance_scale, instance_tint ; stable pseudo random in [0,1) from the world position
func _hash01(origin: Vector3, salt: float) -> float:
	var value := sin(origin.x * 12.9898 + origin.z * 78.233 + salt) * 43758.5453
	return value - floorf(value)


# @AI:BLOCK tags=scatter,sampling,seeded.rng
# @AI:FN <=generate node branch ; flat band pairs: inner = curb line, outer = sidewalk rim
# @AI:INVARIANT species per band: transition sides keep their own, corners fall back to the other side
func _collect_node_bands(context: PropContext, result: Array[SidewalkProp]) -> void:
	var settings := context.settings
	var spacing := settings.spacing_m
	# @AI:BOUNDARY NaN, inf and near-zero spacing must not reach the station loop
	if not is_finite(spacing) or spacing < MIN_SPACING:
		return
	var band_count := context.bands.size() / 2
	# @AI:INVARIANT transition cache always holds two pairs: left first, right second
	for band_index in band_count:
		var species := _band_species(settings, band_index, band_count)
		if species == PropSideSettings.Species.NONE:
			continue
		var inner: PackedVector3Array = context.bands[band_index * 2]
		var outer: PackedVector3Array = context.bands[band_index * 2 + 1]
		_collect_band(context, result, inner, outer, band_index, species)


# @AI:FN <=_collect_node_bands ; per-band species, transition bands follow their own side
# @AI:WHY paired order: both transition sides used to share the left species, editing left recoloured right
func _band_species(settings: SidewalkPropSettings, band_index: int, band_count: int) -> int:
	var primary := settings.left.species
	var fallback := settings.right.species
	if band_count == TRANSITION_BAND_PAIRS and band_index == 1:
		primary = settings.right.species
		fallback = settings.left.species
	if primary == PropSideSettings.Species.NONE:
		return fallback
	return primary


# @AI:FN <=_collect_node_bands ; one band: arc length stations, lateral offset toward the rim
# @AI:INVARIANT width = inner[i].distance_to(outer[i]); a band below 2*MIN_CLEARANCE is unusable
func _collect_band(context: PropContext, result: Array[SidewalkProp], inner: PackedVector3Array, outer: PackedVector3Array, band_index: int, species: int) -> void:
	var count := mini(inner.size(), outer.size())
	if count < 2:
		return
	if _band_width(inner, outer) < MIN_CLEARANCE * 2.0:
		return
	# @AI:VAR cumulative arc length of the curb polyline, one entry per inner vertex
	var stations := PackedFloat32Array()
	stations.resize(count)
	stations[0] = 0.0
	for i in range(1, count):
		var step := inner[i - 1].distance_to(inner[i])
		if not is_finite(step):
			step = 0.0
		stations[i] = stations[i - 1] + step
	var total := stations[count - 1]
	if total < MIN_SPAN:
		return
	var settings := context.settings
	var spacing := settings.spacing_m
	var start := settings.margin_start_m
	var end := total - settings.margin_end_m
	if end - start < MIN_SPAN:
		return
	var s := start + spacing * 0.5
	var station := 0
	var cursor := 0
	# @AI:WHY count stations, not accepted props: a non-finite band point must still advance the cap
	while s <= end and station < MAX_TREES_PER_EDGE:
		station += 1
		while cursor + 2 < count and stations[cursor + 1] < s:
			cursor += 1
		var span := stations[cursor + 1] - stations[cursor]
		var u := 0.0
		if span > 0.0 and is_finite(span):
			u = clampf((s - stations[cursor]) / span, 0.0, 1.0)
		var curb := inner[cursor].lerp(inner[cursor + 1], u)
		var rim := outer[cursor].lerp(outer[cursor + 1], u)
		var width := curb.distance_to(rim)
		if width >= MIN_CLEARANCE * 2.0:
			var across := rim - curb
			var rng := _band_rng(context.node_id, band_index, station)
			var t := clampf(settings.lateral_offset_m + rng.randf_range(-settings.lateral_range_m, settings.lateral_range_m), MIN_CLEARANCE, width - MIN_CLEARANCE)
			var pos := curb + across.normalized() * t
			pos = RoadGeometry.at_height(pos, SIDEWALK_TOP_Y)
			var tangent := _band_tangent(inner, outer, cursor)
			var yaw := atan2(tangent.x, tangent.z)
			# @AI:BOUNDARY a NaN station or a degenerate band heading skips the tree; the loop advances
			if pos.is_finite() and is_finite(yaw) and tangent != Vector3.ZERO:
				yaw += rng.randf_range(-TREE_YAW_JITTER, TREE_YAW_JITTER)
				var basis := Basis(Vector3.UP, yaw)
				var prop := SidewalkProp.new()
				prop.kind = SidewalkProp.Kind.TREE
				prop.species = species
				prop.transform = Transform3D(basis, pos)
				result.append(prop)
		s += spacing


# @AI:FN <=_collect_band ; widest cross section, rejects a band whose rim collapsed onto the curb
func _band_width(inner: PackedVector3Array, outer: PackedVector3Array) -> float:
	var widest := 0.0
	for i in mini(inner.size(), outer.size()):
		var width := inner[i].distance_to(outer[i])
		if is_finite(width):
			widest = maxf(widest, width)
	return widest


# @AI:FN <=_collect_band ; local heading from the inner polyline, the outer rim as fallback
func _band_tangent(inner: PackedVector3Array, outer: PackedVector3Array, index: int) -> Vector3:
	var next := mini(index + 1, inner.size() - 1)
	if next >= outer.size() or next <= index:
		return Vector3.ZERO
	var dir := inner[next] - inner[index]
	if _usable_dir(dir):
		return dir.normalized()
	dir = outer[next] - outer[index]
	if _usable_dir(dir):
		return dir.normalized()
	return Vector3.ZERO


# @AI:FN <=_band_tangent ; a direction must be finite and longer than the geometry epsilon
func _usable_dir(dir: Vector3) -> bool:
	return dir.is_finite() and dir.length() >= RoadGeometry.MIN_LENGTH


# @AI:FN <=_collect_band ; per station stream: node, band and station index stay independent
func _band_rng(node_id: int, band_index: int, station: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = NODE_SEED_SALT + node_id * NODE_SEED_NODE_STRIDE + band_index * NODE_SEED_BAND_STRIDE + station
	return rng


# @AI:FN <=generate ; one side: resolved span, seeded stations, lateral jitter per tree
# @AI:INVARIANT sidewalk span = trims + per-side insets + margins, same rule as the mesh ribbon
func _collect(context: PropContext, result: Array[SidewalkProp], sign: float, sw: float, species: int) -> void:
	if species == PropSideSettings.Species.NONE:
		return
	if sw < TREE_RADIUS * 2.0 + MIN_CLEARANCE:
		return
	var curve := context.curve
	var settings := context.settings
	var spacing := settings.spacing_m
	# @AI:BOUNDARY NaN, inf and near-zero spacing must not reach the station loop
	if not is_finite(spacing) or spacing < MIN_SPACING:
		return
	var total := curve.total
	# @AI:WHY locals: a property lookup per station dominated the scatter on a long edge
	var lateral_offset := settings.lateral_offset_m
	var lateral_range := settings.lateral_range_m
	var start := curve.trim_a + settings.margin_start_m
	var end := total - curve.trim_b - settings.margin_end_m
	if sign > 0.0:
		start += curve.inset_left_a
		end -= curve.inset_left_b
	else:
		start += curve.inset_right_a
		end -= curve.inset_right_b
	if end - start < MIN_SPAN:
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = context.edge_id * SEED_STRIDE + (LEFT_BIT if sign > 0.0 else 0) + SEED_SALT
	var s := start + spacing * 0.5
	# @AI:WHY count stations, not accepted props: a non-finite curve point must still advance the cap
	var station := 0
	# @AI:WHY hint: s never decreases, so the previous segment index is the answer or one step behind
	var seg_hint := 0
	while s <= end and station < MAX_TREES_PER_EDGE:
		station += 1
		var dir := _direction_at(curve, s)
		var lat := RoadGeometry.lateral(dir)
		var t := clampf(lateral_offset + rng.randf_range(-lateral_range, lateral_range), MIN_CLEARANCE, sw - MIN_CLEARANCE)
		seg_hint = RoadGeometry.station_index_from(curve.cum, s, seg_hint)
		var pos := RoadGeometry.point_at_station_from(curve, s, seg_hint) + lat * (curve.offset_at(s) + (curve.half_width + t) * sign)
		pos = RoadGeometry.at_height(pos, SIDEWALK_TOP_Y)
		var yaw := atan2(dir.x, dir.z)
		# @AI:BOUNDARY a NaN station or heading skips the tree; the loop still advances
		if pos.is_finite() and is_finite(yaw):
			yaw += rng.randf_range(-TREE_YAW_JITTER, TREE_YAW_JITTER)
			var basis := Basis(Vector3.UP, yaw)
			var prop := SidewalkProp.new()
			prop.kind = SidewalkProp.Kind.TREE
			prop.species = species
			prop.transform = Transform3D(basis, pos)
			result.append(prop)
		s += spacing


# @AI:FN <=_collect ; central difference on the curve, endpoint frames then FORWARD as fallbacks
# @AI:BOUNDARY a NaN sample or a zero-length probe falls back to the stored end dirs, then FORWARD
func _direction_at(curve: CurveSample, s: float) -> Vector3:
	var dir := RoadGeometry.point_at_station(curve, s + DIR_PROBE) - RoadGeometry.point_at_station(curve, s - DIR_PROBE)
	if not dir.is_finite():
		dir = Vector3.ZERO
	if dir.length() < RoadGeometry.MIN_LENGTH:
		dir = curve.start_dir if s < curve.total * 0.5 else curve.end_dir
	if not dir.is_finite() or dir.length() < RoadGeometry.MIN_LENGTH:
		dir = Vector3.FORWARD
	return dir.normalized()
