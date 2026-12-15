class_name RoadBuilderInputPaint
extends RoadBuilderInputGuide

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=input_paint|extends=input/input_guide.gd|deps=road_replace.gd,road_preset.gd|next=input/input_select.gd|risk=4
#@ai:tags=replace,replace.rect,box.pick,road.preset


# @AI:FN <=_line_click replace branch ; one click swaps the road under the cursor
func _replace_click(point: Vector3) -> void:
	var edge_id := builder.pick_edge_at(point, edge_pick, point.y)
	if edge_id == -1:
		hud.set_info("道路替换: 点击道路直接替换,或按住左键拖出选框批量替换")
		return
	_apply_replace(PackedInt32Array([edge_id]))


# @AI:FN <=_replace_click, box release ; belongs to the caller mouse transaction
func _apply_replace(edge_ids: PackedInt32Array) -> void:
	if _replace_preset == null:
		hud.set_info("道路替换: 先在顶部选择目标道路类型")
		return
	if edge_ids.is_empty():
		hud.set_info("道路替换: 这个范围内没有道路")
		return
	var applied := RoadReplace.apply_many(graph, edge_ids, _replace_preset, _replace_keep_width)
	_update_info()
	hud.set_info("已替换 %d 条道路为 %s,走向与曲线保持不变" % [applied, _replace_preset.name])
