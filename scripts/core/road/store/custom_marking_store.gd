class_name CustomMarkingStore
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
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
func add(a: Dictionary, b: Dictionary, form: int, color: int, pattern: int, curve: float) -> int:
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
	var index := index_of(id)
	if index == -1:
		return RoadEdge.MarkingForm.AUTO
	return int(links[index]["form"])


# @AI:FN <=road_graph.gd:get_custom_marking_color ; colour index, AUTO when absent
func color_of(id: int) -> int:
	var index := index_of(id)
	if index == -1:
		return RoadEdge.MarkingColor.AUTO
	return int(links[index].get("color", RoadEdge.MarkingColor.AUTO))


# @AI:FN <=road_graph.gd:get_custom_marking_pattern ; pattern index, AUTO when absent
func pattern_of(id: int) -> int:
	var index := index_of(id)
	if index == -1:
		return RoadEdge.MarkingPattern.AUTO
	return int(links[index].get("pattern", RoadEdge.MarkingPattern.AUTO))


# @AI:FN <=road_graph.gd:get_custom_marking_curve ; curve percent, fallback when absent
func curve_of(id: int, fallback: float) -> float:
	var index := index_of(id)
	if index == -1:
		return fallback
	return float(links[index].get("curve", fallback))


# @AI:FN <=road_graph.gd:set_custom_marking_form ; false when unknown or unchanged
func set_form(id: int, form: int) -> bool:
	var index := index_of(id)
	if index == -1 or int(links[index]["form"]) == form:
		return false
	links[index]["form"] = int(form)
	return true


# @AI:FN <=road_graph.gd:set_custom_marking_color ; false when unknown or unchanged
func set_color(id: int, color: int) -> bool:
	var index := index_of(id)
	if index == -1 or int(links[index].get("color", RoadEdge.MarkingColor.AUTO)) == color:
		return false
	links[index]["color"] = int(color)
	return true


# @AI:FN <=road_graph.gd:set_custom_marking_pattern ; false when unknown or unchanged
func set_pattern(id: int, pattern: int) -> bool:
	var index := index_of(id)
	if index == -1 or int(links[index].get("pattern", RoadEdge.MarkingPattern.AUTO)) == pattern:
		return false
	links[index]["pattern"] = int(pattern)
	return true


# @AI:FN <=road_graph.gd:set_custom_marking_curve ; writes this link only, siblings untouched
func set_curve(id: int, curve: float, fallback: float) -> bool:
	var index := index_of(id)
	if index == -1 or is_equal_approx(float(links[index].get("curve", fallback)), curve):
		return false
	links[index]["curve"] = float(curve)
	return true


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


# @AI:FN <=add ; keep only the stable vertex identity, not the position
# @AI:SCHEMA anchor_ref: node:int ; group:int ; index:int
func _anchor_ref(anchor: Dictionary) -> Dictionary:
	return {"node": int(anchor["node"]), "group": int(anchor["group"]), "index": int(anchor["index"])}


# @AI:FN <=find ; node + group + index identity compare
func _anchor_matches(ref: Dictionary, anchor: Dictionary) -> bool:
	return (
		int(ref["node"]) == int(anchor["node"])
		and int(ref["group"]) == int(anchor["group"])
		and int(ref["index"]) == int(anchor["index"])
	)


# @AI:FN <=every link getter/setter ; index of a link id in links, -1 when absent
func index_of(id: int) -> int:
	for i in links.size():
		if int(links[i]["id"]) == id:
			return i
	return -1
