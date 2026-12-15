class_name CustomMarkingStore
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=custom_marking_store|deps=road_edge.gd,graph_serializer.gd|callers=road_graph.gd|risk=2
#@ai:tags=marking.store,custom.line,anchor,id.alloc,serialize,link.crud
# @AI:SCHEMA links[]: id:int ; form:int ; pattern:int ; color:int ; curve:float(percent) ; a:anchor ; b:anchor ; anchor=node,group,index
# @AI:INVARIANT next_id only grows: a removed link id is never reused
# @AI:INVARIANT the store never emits: road_graph owns the changed signal and the dirty set

# @AI:VAR every stored link, append order is the paint order
var links: Array[Dictionary] = []

# @AI:VAR id source of add(), reset to 1 by clear()
var next_id := 1


# @AI:BLOCK tags=link.crud,anchor.identity
# @AI:FN <=road_graph.gd:add_custom_marking ; returns the new link id
# @AI:WHY anchor only: the stable vertex identity survives a node drag, a position would not
# @AI:WHY 同对已存在时返回旧 id: 重复追加会让"再次点击即删除"只删掉一行
func add(a: Dictionary, b: Dictionary, form: int, color: int, pattern: int, curve: float) -> int:
	var existing := find(a, b)
	if existing != -1:
		return existing
	var id := next_id
	next_id += 1
	links.append({
		"id": id,
		"a": _anchor_ref(a),
		"b": _anchor_ref(b),
		"form": int(form),
		"color": int(color),
		"pattern": int(pattern),
		"curve": float(curve),
	})
	return id


# @AI:FN <=road_graph.gd:remove_custom_marking ; false when the id is unknown
func remove(id: int) -> bool:
	var index := index_of(id)
	if index == -1:
		return false
	links.remove_at(index)
	return true


# @AI:FN <=road_graph.gd:find_custom_marking ; undirected endpoint match, -1 = not linked
func find(a: Dictionary, b: Dictionary) -> int:
	for link in links:
		var same := _anchor_matches(link["a"], a) and _anchor_matches(link["b"], b)
		var flipped := _anchor_matches(link["a"], b) and _anchor_matches(link["b"], a)
		if same or flipped:
			return int(link["id"])
	return -1


# @AI:FN <=road_graph.gd:has_custom_marking ; true while a link id still exists
func has_link(id: int) -> bool:
	return index_of(id) != -1


# @AI:FN <=road_graph.gd:get_custom_marking_form ; form index, AUTO when absent
func form_of(id: int) -> int:
	return _field_int(id, "form", RoadEdge.MarkingForm.AUTO)


# @AI:FN <=road_graph.gd:get_custom_marking_color ; colour index, AUTO when absent
func color_of(id: int) -> int:
	return _field_int(id, "color", RoadEdge.MarkingColor.AUTO)


# @AI:FN <=road_graph.gd:get_custom_marking_pattern ; pattern index, AUTO when absent
func pattern_of(id: int) -> int:
	return _field_int(id, "pattern", RoadEdge.MarkingPattern.AUTO)


# @AI:FN <=road_graph.gd:get_custom_marking_curve ; curve percent, fallback when absent
func curve_of(id: int, fallback: float) -> float:
	return _field_float(id, "curve", fallback)


# @AI:FN <=road_graph.gd:set_custom_marking_form ; false when unknown or unchanged
func set_form(id: int, form: int) -> bool:
	return _write_int(id, "form", form, RoadEdge.MarkingForm.AUTO)


# @AI:FN <=road_graph.gd:set_custom_marking_color ; false when unknown or unchanged
func set_color(id: int, color: int) -> bool:
	return _write_int(id, "color", color, RoadEdge.MarkingColor.AUTO)


# @AI:FN <=road_graph.gd:set_custom_marking_pattern ; false when unknown or unchanged
func set_pattern(id: int, pattern: int) -> bool:
	return _write_int(id, "pattern", pattern, RoadEdge.MarkingPattern.AUTO)


# @AI:FN <=road_graph.gd:set_custom_marking_curve ; writes this link only, siblings untouched
func set_curve(id: int, curve: float, fallback: float) -> bool:
	return _write_float(id, "curve", curve, fallback)


# @AI:FN <=road_graph.gd:clear ; drops every link and resets the id allocation
func clear() -> void:
	links.clear()
	next_id = 1


# @AI:BLOCK tags=node.clear,serialize,id.alloc
# @AI:FN <=road_graph.gd:clear_junction_markings ; true when at least one link was dropped
func drop_for_node(node_id: int) -> bool:
	var kept: Array[Dictionary] = []
	for link in links:
		if int(link["a"].get("node", -1)) == node_id or int(link["b"].get("node", -1)) == node_id:
			continue
		kept.append(link)
	if kept.size() == links.size():
		return false
	links = kept
	return true


# @AI:FN <=road_graph.gd:restore_ids ; highest link id, 0 when none
func max_id() -> int:
	var result := 0
	for link in links:
		result = maxi(result, int(link.get("id", 0)))
	return result


# @AI:FN <=road_state.gd:to_dict ; shallow array copy, the link dicts stay shared
func serialize() -> Array:
	return GraphSerializer.custom_rows(links)


# @AI:FN <=road_state.gd:from_dict ; deep copies, malformed rows skipped
func load(raw: Variant) -> void:
	links = GraphSerializer.custom_from(raw)


# @AI:FN <=add ; stable vertex identity plus a position snapshot for the drift fallback
# @AI:SCHEMA anchor_ref: node:int ; group:int ; index:int ; pos:Vector3
func _anchor_ref(anchor: Dictionary) -> Dictionary:
	return {
		"node": int(anchor["node"]),
		"group": int(anchor["group"]),
		"index": int(anchor["index"]),
		"pos": anchor.get("pos", Vector3.INF) as Vector3,
	}


# @AI:FN <=find ; node + group + index identity compare, 5 cm position fallback on drift
# @AI:WHY 顶点索引漂移兜底: 两端位置都在 0.05 m 内即视为同一顶点; 旧存档没有 pos 时只比身份
func _anchor_matches(ref: Dictionary, anchor: Dictionary) -> bool:
	if (
		int(ref.get("node", -2)) == int(anchor.get("node", -1))
		and int(ref.get("group", -2)) == int(anchor.get("group", -1))
		and int(ref.get("index", -2)) == int(anchor.get("index", -1))
	):
		return true
	var ref_pos: Vector3 = ref.get("pos", Vector3.INF) as Vector3
	var anchor_pos: Vector3 = anchor.get("pos", Vector3.INF) as Vector3
	if not ref_pos.is_finite() or not anchor_pos.is_finite():
		return false
	return ref_pos.distance_to(anchor_pos) < 0.05


# @AI:FN <=every link getter/setter ; index of a link id in links, -1 when absent
func index_of(id: int) -> int:
	for i in links.size():
		if int(links[i]["id"]) == id:
			return i
	return -1


# @AI:FN <=form_of, color_of, pattern_of ; stored int field, fallback when the link or key is absent
func _field_int(id: int, field: String, fallback: int) -> int:
	var index := index_of(id)
	if index == -1:
		return fallback
	return int(links[index].get(field, fallback))


# @AI:FN <=curve_of ; stored float field, fallback when the link or key is absent
func _field_float(id: int, field: String, fallback: float) -> float:
	var index := index_of(id)
	if index == -1:
		return fallback
	return float(links[index].get(field, fallback))


# @AI:FN <=set_form, set_color, set_pattern ; false when unknown or unchanged
func _write_int(id: int, field: String, value: int, fallback: int) -> bool:
	var index := index_of(id)
	if index == -1 or int(links[index].get(field, fallback)) == value:
		return false
	links[index][field] = value
	return true


# @AI:FN <=set_curve ; false when unknown or approximately unchanged
func _write_float(id: int, field: String, value: float, fallback: float) -> bool:
	var index := index_of(id)
	if index == -1 or is_equal_approx(float(links[index].get(field, fallback)), value):
		return false
	links[index][field] = value
	return true
