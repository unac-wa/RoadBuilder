class_name SectorLod
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_sector_lod|deps=none|callers=road_mesh_builder.gd|risk=3
#@ai:tags=sector,lod,tier,distance,hysteresis,layer.mask
# @AI:INVARIANT tier 0 < 300m draws every layer at 128m, tier 1 < 1000m at 256m, tier 2 beyond at 512m
# @AI:INVARIANT distance is the flat camera-to-AABB distance; y is ignored
# @AI:CONSTRAINT shared by trees, vehicles and pedestrians later: keep the table pure data
# @AI:SYNC road_mesh_builder.gd:LAYER_ASPHALT ; the layer names here must match the builder constants

# @AI:VAR tier table: near/mid boundaries in metres, cell edge per tier, metres
const TIER_NEAR := 300.0
const TIER_MID := 1000.0
const CELL_NEAR := 128.0
const CELL_MID := 256.0
const CELL_FAR := 512.0

# @AI:VAR hysteresis: upgrade inside threshold * ENTER, downgrade outside threshold * EXIT
const ENTER_SCALE := 0.9
const EXIT_SCALE := 1.1

# @AI:VAR layer masks per tier; tier 0 keeps the full nine-layer parity with LOD0 today
# @AI:WHY mid keeps bus/bike/median: dropping the medians at 300m read as too close, only the far tier sheds detail
const LAYER_FULL: PackedStringArray = ["asphalt", "sidewalk", "white", "yellow", "orange", "bus", "bike", "median_green", "median_rail"]
const LAYER_MID: PackedStringArray = ["asphalt", "sidewalk", "white", "yellow", "orange", "bus", "bike", "median_green", "median_rail"]
const LAYER_FAR: PackedStringArray = ["asphalt"]

# @AI:VAR tier memory per base cell: sticky until the hysteresis band is crossed
var _tier: Dictionary[Vector2i, int] = {}


# @AI:FN <=tier_for_cell, road_mesh_builder._rebuild_visible_plan ; raw threshold read
func tier_for_distance(distance: float) -> int:
	if distance < TIER_NEAR:
		return 0
	if distance < TIER_MID:
		return 1
	return 2


# @AI:FN <=road_mesh_builder._rebuild_visible_plan ; sticky tier, one cell at a time
# @AI:WHY camera jitter: entering at 0.9x and leaving at 1.1x keeps a cell from flickering
func tier_for_cell(base_key: Vector2i, distance: float) -> int:
	if not _tier.has(base_key):
		var fresh := tier_for_distance(distance)
		_tier[base_key] = fresh
		return fresh
	var tier := int(_tier[base_key])
	while tier > 0 and distance < _enter_limit(tier):
		tier -= 1
	while tier < 2 and distance > _exit_limit(tier):
		tier += 1
	_tier[base_key] = tier
	return tier


# @AI:FN <=road_mesh_builder._chunk_size_for ; chunk edge for one tier, metres
func cell_size_for_tier(tier: int) -> float:
	if tier <= 0:
		return CELL_NEAR
	if tier == 1:
		return CELL_MID
	return CELL_FAR


# @AI:FN <=road_mesh_builder._tier_mask ; layers a tier keeps drawing
# @AI:WHY duplicate(): callers build masks, the constant table must stay frozen
func layers_for_tier(tier: int) -> PackedStringArray:
	if tier <= 0:
		return LAYER_FULL.duplicate()
	if tier == 1:
		return LAYER_MID.duplicate()
	return LAYER_FAR.duplicate()


# @AI:FN <=upload/mesh_sector_publisher.gd:clear ; forget every sticky tier
func clear() -> void:
	_tier.clear()


# @AI:FN <=tier_for_cell ; distance below which a cell upgrades into this tier
func _enter_limit(tier: int) -> float:
	if tier <= 1:
		return TIER_NEAR * ENTER_SCALE
	return TIER_MID * ENTER_SCALE


# @AI:FN <=tier_for_cell ; distance above which a cell drops below this tier
func _exit_limit(tier: int) -> float:
	if tier == 0:
		return TIER_NEAR * EXIT_SCALE
	return TIER_MID * EXIT_SCALE
