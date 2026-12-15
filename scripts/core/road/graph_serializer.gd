class_name GraphSerializer
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=graph_serializer|deps=none|callers=road_state.gd,custom_marking_store.gd|risk=2
#@ai:tags=save,encode,rows,roundtrip,transitions,custom.line,serialize
# @AI:INVARIANT every map becomes array pairs: ConfigFile cannot round-trip a non-string key
# @AI:INVARIANT runtime keys stay int, string keys exist only inside the payload rows
# @AI:INVARIANT a decode never trusts the file: bad rows are skipped, empty inner maps dropped
# @AI:WHY here and not in road_state.gd: the payload codec is pure, the snapshot owns nodes/edges
# @AI:SYNC road_state.gd:to_dict,from_dict ; SessionSnapshot owns the version stamp, not this file

# @AI:BLOCK tags=custom.line,roundtrip
# @AI:FN <=road_state.gd:to_dict ; shallow array copy, the link dicts stay shared
static func custom_rows(links: Array[Dictionary]) -> Array:
	return Array(links)


# @AI:FN <=road_state.gd:from_dict ; deep copies, malformed rows skipped
static func custom_from(raw: Variant) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if not raw is Array:
		return result
	for link in raw:
		if link is Dictionary:
			result.append(link.duplicate(true))
	return result


# @AI:BLOCK tags=transitions,seam.key,roundtrip
# @AI:FN <=road_state.gd:capture,apply_to ; one-level duplicate keeps every node map isolated
static func seam_copy(source: Dictionary[int, Dictionary]) -> Dictionary[int, Dictionary]:
	var result: Dictionary[int, Dictionary] = {}
	for nid in source:
		result[int(nid)] = source[nid].duplicate()
	return result


# @AI:FN <=road_state.gd:to_dict ; nid -> [[seam_key, value], ...]
static func seam_rows(source: Dictionary[int, Dictionary]) -> Array[Array]:
	var rows: Array[Array] = []
	for nid in source:
		var inner: Dictionary = source[nid]
		var pairs: Array[Array] = []
		for key in inner:
			pairs.append([String(key), int(inner[key])])
		rows.append([int(nid), pairs])
	return rows


# @AI:FN <=road_state.gd:from_dict ; bad rows skipped, empty inner maps dropped
static func seam_from(raw: Variant) -> Dictionary[int, Dictionary]:
	var result: Dictionary[int, Dictionary] = {}
	if not raw is Array:
		return result
	for row in raw:
		if not row is Array or row.size() != 2 or not row[1] is Array:
			continue
		var inner: Dictionary = {}
		for pair in row[1]:
			if pair is Array and pair.size() == 2:
				inner[String(pair[0])] = int(pair[1])
		if not inner.is_empty():
			result[int(row[0])] = inner
	return result


# @AI:FN <=road_state.gd:capture,apply_to ; flag maps are value types, a plain copy is enough
static func flag_copy(source: Dictionary[int, bool]) -> Dictionary[int, bool]:
	var result: Dictionary[int, bool] = {}
	for nid in source:
		result[int(nid)] = bool(source[nid])
	return result


# @AI:FN <=road_state.gd:to_dict ; nid -> [nid, bool] pairs so ConfigFile round-trips
static func flag_rows(source: Dictionary[int, bool]) -> Array[Array]:
	var rows: Array[Array] = []
	for nid in source:
		rows.append([int(nid), bool(source[nid])])
	return rows


# @AI:FN <=road_state.gd:from_dict ; bad rows skipped, a missing field yields an empty map (= auto default)
static func flag_from(raw: Variant) -> Dictionary[int, bool]:
	var result: Dictionary[int, bool] = {}
	if not raw is Array:
		return result
	for row in raw:
		if not row is Array or row.size() != 2:
			continue
		if not (row[1] is bool or row[1] is int):
			continue
		result[int(row[0])] = bool(row[1])
	return result


# @AI:BLOCK tags=median,pairs,roundtrip
# @AI:FN <=road_state.gd:capture,apply_to ; link rows are arrays of small int arrays, duplicate two levels
static func link_copy(source: Dictionary[int, Array]) -> Dictionary[int, Array]:
	var result: Dictionary[int, Array] = {}
	for nid in source:
		var rows: Array = []
		for row in source[nid]:
			rows.append(PackedInt32Array(row))
		result[int(nid)] = rows
	return result


# @AI:FN <=road_state.gd:to_dict ; nid -> [nid, [[edge_a, lane_a, edge_b, lane_b], ...]]
static func link_rows(source: Dictionary[int, Array]) -> Array[Array]:
	var rows: Array[Array] = []
	for nid in source:
		var pairs: Array[Array] = []
		for row in source[nid]:
			pairs.append(Array(row))
		rows.append([int(nid), pairs])
	return rows


# @AI:FN <=road_state.gd:from_dict ; bad rows skipped, missing field yields an empty map (= all auto)
static func link_from(raw: Variant) -> Dictionary[int, Array]:
	var result: Dictionary[int, Array] = {}
	if not raw is Array:
		return result
	for row in raw:
		if not row is Array or row.size() != 2 or not row[1] is Array:
			continue
		var pairs: Array = []
		for pair in row[1]:
			if not (pair is Array or pair is PackedInt32Array) or pair.size() != 4:
				continue
			pairs.append(PackedInt32Array(pair))
		if not pairs.is_empty():
			result[int(row[0])] = pairs
	return result
