class_name MarkingRowKey
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=marking.row.key|deps=none|callers=main_base.gd,road_graph.gd,transition_override_store.gd|risk=2
#@ai:tags=junction,marking,key,parse
# @AI:INVARIANT row keys are HUD facing: crosswalk "x:<edge>:<slot>", custom "c:<id>", transition "t:<node>:<ea>:<sa>:<eb>:<sb>"
# @AI:INVARIANT seam keys are store facing and order independent: "<ea>:<sa>|<eb>:<sb>", smaller pair first
# @AI:CONSTRAINT malformed parse -> empty PackedInt32Array ; callers skip the write

const CROSSWALK_PREFIX := "x:"
const CUSTOM_PREFIX := "c:"
const TRANSITION_PREFIX := "t:"


# @AI:FN <=main_base._junction_crosswalk_key ; row key of one edge crosswalk slot
static func crosswalk(edge_id: int, slot: int) -> String:
	return "%s%d:%d" % [CROSSWALK_PREFIX, edge_id, slot]


# @AI:FN <=main_base._junction_custom_key ; row key of one custom paint link
static func custom(id: int) -> String:
	return "%s%d" % [CUSTOM_PREFIX, id]


# @AI:FN <=main_base._junction_transition_key ; row key of one transition seam
static func transition(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> String:
	return "%s%d:%d:%d:%d:%d" % [TRANSITION_PREFIX, nid, edge_a, slot_a, edge_b, slot_b]


# @AI:FN =>transition_override_store.gd ; seam key joins both slot ends, order-independent
static func seam(edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> String:
	var key_a := "%d:%d" % [edge_a, slot_a]
	var key_b := "%d:%d" % [edge_b, slot_b]
	if key_a <= key_b:
		return "%s|%s" % [key_a, key_b]
	return "%s|%s" % [key_b, key_a]


# @AI:FN <=main_base._parse_crosswalk_key, main_base._parse_transition_key ; "<prefix>i:i.." field parser
# @AI:INVARIANT empty array on prefix mismatch or wrong field count
static func parse(key: String, prefix: String, field_count: int) -> PackedInt32Array:
	var ids := PackedInt32Array()
	if not key.begins_with(prefix):
		return ids
	var parts := key.substr(prefix.length()).split(":")
	if parts.size() != field_count:
		return ids
	for part in parts:
		ids.append(int(part))
	return ids
