class_name PropSideSettings
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=prop_side_settings|deps=none|callers=sidewalk_prop_settings.gd,road_edge.gd,hud|risk=2
#@ai:tags=prop,tree,species,sidewalk,settings
# @AI:INVARIANT species is one PropSideSettings.Species value; NONE spawns nothing on this side
# @AI:INVARIANT one instance per sidewalk side: left and right never share state

# @AI:VAR species ids: 0 none, 1 broadleaf, 2 conifer, 3 shrub
enum Species {
	NONE,
	BROADLEAF,
	CONIFER,
	SHRUB,
}

const SPECIES_COUNT := 4
const DEFAULT_SPECIES := Species.BROADLEAF

# @AI:VAR resolved species of one sidewalk side
var species: int = DEFAULT_SPECIES


# @AI:FN <=SidewalkPropSettings.copy ; independent duplicate, never shares with the source
func copy() -> PropSideSettings:
	var result := PropSideSettings.new()
	result.species = species
	return result


# @AI:FN <=SidewalkPropSettings.to_dict, <=RoadEdge.to_dict
# @AI:SCHEMA prop_side: species:int
func to_dict() -> Dictionary:
	return {"species": species}


# @AI:FN <=RoadEdge.from_dict, <=SidewalkPropSettings.from_dict ; unknown values fall back to default
# @AI:BOUNDARY species out of [0, SPECIES_COUNT) and non-numeric data clamp to DEFAULT_SPECIES
static func from_dict(data: Dictionary) -> PropSideSettings:
	var result := PropSideSettings.new()
	var raw: Variant = data.get("species", DEFAULT_SPECIES)
	if raw is int or raw is float:
		result.species = clampi(int(raw), 0, SPECIES_COUNT - 1)
	return result
