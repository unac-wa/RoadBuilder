class_name SelectionPresenter
extends RoadBuilderBase

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=scene_part3_view|extends=main_base.gd|deps=main_base.gd,gizmo/marker_factory.gd,model/junction_arm_entry.gd,model/junction_marking_entry.gd,model/crosswalk_entry.gd,model/median_pair_entry.gd,marking_catalog.gd,paint_mark.gd,lane.gd|callers=view/marking_popup.gd,main_ui.gd,main_input.gd,main.gd|risk=4
#@ai:split=part3/7|prev=main_base.gd|next=view/marking_popup.gd
#@ai:tags=view,markers,info,gizmo.refresh,junction.rows,hud.stats,mileage,median,node.dot,multimesh,junction.design,preview.arms,guide.edit,lane.link,hint.wire,member.handle,junction.rep,junction.center
# @AI:INVARIANT presentation only: this part never writes the graph except through inherited helpers
# @AI:INVARIANT marker nodes and their consts live in marker_factory.gd, never here
# @AI:INVARIANT the selected node of a junction is the group rep: every row, design and stat reads the rep

# @AI:VAR junction member handles: one numbered orange button per member node while the REP is selected
const MEMBER_HANDLE_LIFT := 1.75
const MEMBER_HANDLE_PICK_PIXELS := 22.0
const MEMBER_LAYOUT_MIN_SPACING := 2.6
const MEMBER_LAYOUT_OFFSET := 4.2
const MEMBER_LAYOUT_OFFSET_STEP := 2.4
const MEMBER_LAYOUT_ELEVATION_STEP := 2.2
# @AI:WHY same 22 m spoke reach as marker_factory._make_member_button: a reused badge redraws it here
const MEMBER_SPOKE_REACH := 22.0

# @AI:VAR node dots: one batched MultiMeshInstance3D, transforms refilled per sync
var _node_dot_batch: MultiMeshInstance3D

# @AI:VAR junction member handles: rebuilt with the arm handles, ids run parallel to the spheres
var _member_handles: Array[Node3D] = []
var _member_handle_ids: PackedInt32Array = PackedInt32Array()

# @AI:VAR lane link edit: armed by the HUD toggle, one sphere per lane endpoint of the node
# @AI:SCHEMA _guide_handle_data: edge:int ; lane:int ; pos:Vector3 ; dir:Vector3 ; in:bool
var _guide_edit := false
var _guide_handles: Array[Node3D] = []
var _guide_handle_data: Array[Dictionary] = []

# @AI:VAR lane link hints: thin ImmediateMesh wires, visible only while lane link edit is armed
# @AI:SCHEMA _guide_click_row: edge:int ; lane:int ; pos:Vector3 ; dir:Vector3 ; in:bool ; empty = no source picked
# @AI:SYNC main_ui.gd:_guide_pick_click: one click-source state, alive only while guide edit is armed
var _guide_link_mesh: MeshInstance3D
var _guide_click_row: Dictionary = {}
var _guide_hover_pos := Vector3.ZERO
var _guide_hover_valid := false

# @AI:VAR network stats cache: graph totals recomputed only after _on_graph_changed marks dirty
var _stats_dirty := true
var _stats_prefix := ""
var _stats_text := ""



# @AI:FN <=hud.junction_guide_edit_toggled ; arms or drops the guide endpoint gizmos at once
# @AI:SIG connect=builder.mesh_rebuilt -> _rebuild_guide_handles ; emit=road_mesh_builder.gd:_finish_rebuild
func set_guide_edit(on: bool) -> void:
	_guide_edit = on
	# @AI:WHY 退出编辑即清空点击源: 提示线与高亮只在编辑模式存在
	if not on:
		_guide_click_row = {}
		_guide_hover_valid = false
	# @AI:WHY 端点行由网格重建才写入: 接上 mesh_rebuilt, 重建完成后小球立即补齐
	if on and builder != null and not builder.mesh_rebuilt.is_connected(_rebuild_guide_handles):
		builder.mesh_rebuilt.connect(_rebuild_guide_handles)
	_update_markers()


# @AI:BLOCK tags=markers,gizmo,refresh,node.dot,multimesh,guide.edit
# @AI:FN selection visual sync; also pushes edge selection to builder (ribbon rebuild)
func _update_markers() -> void:
	_node_marker.visible = false
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		_node_marker.visible = true
		# @AI:WHY group centre: a junction is one logical node, its members are spread around it
		var anchor := graph.junction_center(_selected_node) if graph.is_junction_member(_selected_node) else graph.nodes[_selected_node]
		# @AI:WHY 叠加节点高程: 高架上的选中环必须停在路面上, 不能埋在地面
		_node_marker.position = anchor + Vector3(0.0, graph.get_node_height(_selected_node) + NODE_MARKER_LIFT, 0.0)
	if builder != null:
		builder.set_selected_edge(_selected_edge if graph.edges.has(_selected_edge) else -1)
	_sync_road_overlay()
	_update_curve_markers()
	_rebuild_arm_handles()
	_rebuild_member_handles()
	_rebuild_guide_handles()
	_sync_node_dots()


func _set_handles_visible(on: bool) -> void:
	_handles_visible = on
	_hover_dirty = true
	_sync_road_overlay()
	_update_curve_markers()
	_rebuild_arm_handles()
	_rebuild_member_handles()


# @AI:FN <=_update_markers ; every node gets a dot while split, merge or node merge is active
# @AI:WHY these tools act on a node the user must see: no hidden pick target
# @AI:WHY one MultiMesh batch: a per-node MeshInstance3D costs one draw call per node
func _sync_node_dots() -> void:
	var wanted := _tool == RoadHUD.Tool.SPLIT or _tool == RoadHUD.Tool.MERGE or _tool == RoadHUD.Tool.NODE_MERGE
	if not wanted or _node_dot_mesh == null:
		_hide_node_dots()
		return
	var ids: Array[int] = []
	for nid in graph.nodes:
		# @AI:WHY rep only: member dots would stack on the group centre and hide the pick target
		if graph.is_junction_member(int(nid)) and graph.junction_rep(int(nid)) != int(nid):
			# @AI:WHY merged members: they sit on their own road ends, a hidden dot would be a blind pick
			var group := graph.junction_group(graph.junction_of(int(nid)))
			if group == null or not group.merged:
				continue
		ids.append(int(nid))
	ids.sort()
	var batch := _ensure_node_dot_batch()
	var multimesh := batch.multimesh
	# @AI:WHY instance_count before transforms: the buffer must exist before instance writes
	if multimesh.instance_count != ids.size():
		multimesh.instance_count = ids.size()
	for i in ids.size():
		var nid := int(ids[i])
		# @AI:WHY 抬到节点高程: 增/删节点圆点落在各自路面上
		var pos: Vector3 = graph.nodes[nid] + Vector3(0.0, graph.get_node_height(nid) + NODE_DOT_LIFT, 0.0)
		multimesh.set_instance_transform(i, Transform3D(Basis.IDENTITY, pos))
	batch.visible = true


# @AI:FN <=_sync_node_dots ; lazy single batch node, mesh and material come from marker_factory
# @AI:CONSTRAINT material shared with the old per-node dots: the look must not change
func _ensure_node_dot_batch() -> MultiMeshInstance3D:
	if _node_dot_batch != null:
		return _node_dot_batch
	var multimesh := MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.mesh = _node_dot_mesh
	_node_dot_batch = MultiMeshInstance3D.new()
	_node_dot_batch.name = "NodeDotBatch"
	_node_dot_batch.multimesh = multimesh
	_node_dot_batch.material_override = _node_dot_mat
	_node_dot_batch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_node_dot_batch.visible = false
	add_child(_node_dot_batch)
	return _node_dot_batch


# @AI:FN <=_sync_node_dots early-outs ; hidden root and zero instances keep the batch out of draws
func _hide_node_dots() -> void:
	if _node_dot_batch == null:
		return
	_node_dot_batch.visible = false
	if _node_dot_batch.multimesh.instance_count != 0:
		_node_dot_batch.multimesh.instance_count = 0


# @AI:FN <=_update_markers ; shows 4 Bezier markers only in select mode on a valid edge
# @AI:WHY every early-out hides all four: stale handles would show for another edge
func _update_curve_markers() -> void:
	var show := _handles_visible and _tool == RoadHUD.Tool.SELECT and graph.edges.has(_selected_edge) and builder != null
	if not show:
		_hide_curve_markers()
		return
	var controls := builder.get_edge_control_points(_selected_edge)
	if controls == null:
		_hide_curve_markers()
		return
	# @AI:VAR ends lifted 0.45m, handles 0.55m: handles must never hide behind endpoints
	# @AI:WHY 端点与控制柄用曲线采样高程: 曲线控制点本身仍是平面坐标, 直接使用会掉回地面
	var last := controls.points.size() - 1
	var height_a := controls.points[0].y if last >= 0 else 0.0
	var height_b := controls.points[last].y if last >= 0 else 0.0
	_ctrl_end_a.position = controls.p0 + Vector3(0.0, height_a + CONTROL_END_LIFT, 0.0)
	_ctrl_end_b.position = controls.p3 + Vector3(0.0, height_b + CONTROL_END_LIFT, 0.0)
	_ctrl_handle_a.position = controls.ctrl_a + Vector3(0.0, height_a + CONTROL_HANDLE_LIFT, 0.0)
	_ctrl_handle_b.position = controls.ctrl_b + Vector3(0.0, height_b + CONTROL_HANDLE_LIFT, 0.0)
	# Endpoint and curve controls are drawn by the screen-space overlay.
	_ctrl_end_a.visible = false
	_ctrl_end_b.visible = false
	_ctrl_handle_a.visible = false
	_ctrl_handle_b.visible = false
	_aim_link(_ctrl_link_a, controls.p0, controls.ctrl_a, height_a)
	_aim_link(_ctrl_link_b, controls.p3, controls.ctrl_b, height_b)


# @AI:FN <=_update_curve_markers ; unit rod stretched along the tangent, drawn flat on the deck
# @AI:WHY ground projection: the guide must not cut through the lifted core or the road mesh
func _aim_link(link: MeshInstance3D, from: Vector3, to: Vector3, height := 0.0) -> void:
	var delta := to - from
	var length := delta.length()
	link.visible = length > 0.05
	if not link.visible:
		return
	var axis := delta / length
	var side := Vector3.UP.cross(axis).normalized()
	var up := side.cross(axis)
	var mid := (from + to) * 0.5 + Vector3(0.0, height + LINK_LIFT, 0.0)
	link.transform = Transform3D(Basis(side, axis * length, up), mid)


# @AI:FN <=_update_curve_markers early-outs ; one place hides the Bezier marker set
func _hide_curve_markers() -> void:
	_ctrl_end_a.visible = false
	_ctrl_end_b.visible = false
	_ctrl_handle_a.visible = false
	_ctrl_handle_b.visible = false
	_ctrl_link_a.visible = false
	_ctrl_link_b.visible = false


# @AI:BLOCK tags=gizmo.refresh,arm.handle,handle.reuse
# @AI:FN <=_update_markers ; one slide gizmo per checked arm
# @AI:INVARIANT handle centres derive from get_arm_face: they always sit on the drawn face
# @AI:WHY reuse live gizmos: a node or arm drag refreshes every frame, freeing N nodes per frame stutters
func _rebuild_arm_handles() -> void:
	# @AI:WHY free() not queue_free(): stale gizmos must not linger one frame at old spots
	_clear_hover_gizmo()
	var entries: Array[ArmHandleData] = []
	if _handles_visible and _tool == RoadHUD.Tool.SELECT and _selected_node != -1 and builder != null and graph.nodes.has(_selected_node):
		for edge_id in _selected_arms:
			if not graph.edges.has(edge_id):
				continue
			var face := builder.get_arm_face(_selected_node, edge_id)
			if face == null:
				continue
			var at_b := _arm_at_b(_selected_node, edge_id)
			# @AI:WHY anchor strips slide so the gizmo does not drift while slide changes
			var anchor := face.center - face.left * face.lateral - face.outward * face.slide
			var slide_pos := anchor + face.outward * (face.slide + ARM_SLIDE_GAP) + Vector3(0.0, ARM_HANDLE_LIFT, 0.0)
			entries.append(ArmHandleData.new(edge_id, at_b, slide_pos, face))
	if _can_reuse_arm_handles(entries):
		for i in entries.size():
			var data := entries[i]
			var handle := _arm_handles[i]
			handle.position = data.position
			handle.rotation.y = atan2(data.face.outward.x, data.face.outward.z)
			_arm_handle_data[i].position = data.position
			_arm_handle_data[i].face = data.face
		return
	for handle in _arm_handles:
		handle.free()
	_arm_handles.clear()
	_arm_handle_data.clear()
	for data in entries:
		_arm_handles.append(_make_arm_handle("ArmSlide", _arm_mat_slide, data.position, data.face.outward))
		_arm_handle_data.append(data)


# @AI:FN <=_rebuild_arm_handles ; same arm list and at_b flags keep the live gizmo nodes
func _can_reuse_arm_handles(entries: Array[ArmHandleData]) -> bool:
	if entries.size() != _arm_handles.size() or entries.size() != _arm_handle_data.size():
		return false
	for i in entries.size():
		var existing := _arm_handle_data[i]
		if existing.edge_id != entries[i].edge_id or existing.at_b != entries[i].at_b:
			return false
	return true


# @AI:FN <=_update_markers ; one grab sphere per member node while a junction rep is selected
# @AI:WHY free() not queue_free(): same rule as the arm handles, no one-frame ghost sphere
# @AI:SYNC main.gd member drag: screen hit -> graph.move_node(member, ...), no drag state here
# @AI:WHY reuse live badges: a junction drag refreshes every frame, rebuilding every badge per frame stutters
func _rebuild_member_handles() -> void:
	_clear_hover_gizmo()
	var wanted := _handles_visible and _tool == RoadHUD.Tool.SELECT and graph.nodes.has(_selected_node) and graph.is_junction_member(_selected_node)
	if not wanted:
		for handle in _member_handles:
			handle.free()
		_member_handles.clear()
		_member_handle_ids.clear()
		return
	var members := graph.junction_members(_selected_node)
	members.sort()
	var layout := _member_handle_layout(members)
	var junction_center := graph.junction_center(_selected_node)
	junction_center.y += graph.get_node_height(_selected_node) + NODE_MARKER_LIFT + 0.12
	# @AI:WHY collect first: an identical member list keeps the live nodes, only their spots move
	var ids := PackedInt32Array()
	var ordinals := PackedInt32Array()
	var positions := PackedVector3Array()
	var directions := PackedVector3Array()
	for index in members.size():
		var nid: int = members[index]
		if not graph.nodes.has(nid):
			continue
		var road_direction := layout[nid] - graph.nodes[nid]
		road_direction.y = 0.0
		ids.append(nid)
		ordinals.append(index)
		positions.append(layout[nid])
		directions.append(road_direction.normalized())
	var reuse := ids == _member_handle_ids and _member_handles.size() == ids.size()
	if not reuse:
		for handle in _member_handles:
			handle.free()
		_member_handles.clear()
		_member_handle_ids.clear()
	for index in ids.size():
		if reuse:
			_move_member_button(_member_handles[index], positions[index], directions[index], junction_center, int(ordinals[index]))
			continue
		var dot := _make_member_button("MemberHandle", int(ordinals[index]), positions[index], directions[index], junction_center)
		_member_handles.append(dot)
		_member_handle_ids.append(int(ids[index]))


# @AI:FN <=_rebuild_member_handles ; in-place move of a reused badge, spoke geometry follows the new frame
# @AI:INVARIANT spoke vertices mirror marker_factory._make_member_button, relative to handle.position
func _move_member_button(handle: Node3D, pos: Vector3, road_direction: Vector3, junction_center: Vector3, ordinal: int) -> void:
	handle.position = pos
	var index_label := handle.get_node_or_null("Index") as Label3D
	if index_label != null:
		var text := str(ordinal + 1)
		if index_label.text != text:
			index_label.text = text
	var spoke := handle.get_node_or_null("JunctionSpoke") as MeshInstance3D
	if spoke == null:
		return
	var mesh := spoke.mesh as ImmediateMesh
	if mesh == null:
		return
	var button_anchor := Vector3(0, 0.25, 0)
	var road_start := pos + road_direction.normalized() * MEMBER_SPOKE_REACH
	mesh.clear_surfaces()
	mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	mesh.surface_add_vertex(junction_center - pos)
	mesh.surface_add_vertex(button_anchor)
	mesh.surface_add_vertex(road_start - pos)
	mesh.surface_add_vertex(button_anchor)
	mesh.surface_end()


func _member_handle_layout(members: PackedInt32Array) -> Dictionary[int, Vector3]:
	var layout: Dictionary[int, Vector3] = {}
	if members.is_empty():
		return layout
	var center := graph.junction_center(_selected_node)
	for index in members.size():
		var member := members[index]
		if not graph.nodes.has(member):
			continue
		var edges := graph.incident_edges(member)
		edges.sort()
		var outward := Vector3.ZERO
		var first_outward := Vector3.ZERO
		for edge in edges:
			var other := graph.other_node(edge, member)
			if graph.nodes.has(other):
				var direction := graph.nodes[other] - graph.nodes[member]
				direction.y = 0.0
				if direction.length_squared() > 0.0001:
					direction = direction.normalized()
					if first_outward.is_zero_approx():
						first_outward = direction
					outward += direction
		if outward.length_squared() < 0.0001:
			outward = first_outward
		if outward.length_squared() < 0.0001:
			outward = graph.nodes[member] - center
			outward.y = 0.0
		if outward.length_squared() < 0.0001:
			var angle := TAU * float(index) / float(members.size())
			outward = Vector3(cos(angle), 0.0, sin(angle))
		outward = outward.normalized()
		var offset := MEMBER_LAYOUT_OFFSET
		var candidate := graph.nodes[member] + outward * offset
		var ring := 0
		while _member_handle_too_close(candidate, layout.values()):
			offset += MEMBER_LAYOUT_OFFSET_STEP
			ring += 1
			candidate = graph.nodes[member] + outward * offset
		candidate.y = graph.get_node_height(member) + MEMBER_HANDLE_LIFT + ring * MEMBER_LAYOUT_ELEVATION_STEP
		layout[member] = candidate
	return layout


func _member_handle_too_close(candidate: Vector3, existing: Array) -> bool:
	for point: Vector3 in existing:
		var separation := candidate - point
		separation.y = 0.0
		if separation.length() < MEMBER_LAYOUT_MIN_SPACING:
			return true
	return false


# @AI:FN <=main.gd member drag press ; member node id near the point, -1 when nothing is grabbed
# @AI:INVARIANT only the visible grips are pickable: the id list is empty outside select mode
func pick_member_handle_at(camera: Camera3D, screen: Vector2) -> int:
	if camera == null:
		return -1
	var best := -1
	var best_distance := MEMBER_HANDLE_PICK_PIXELS * MEMBER_HANDLE_PICK_PIXELS
	for index in _member_handle_ids.size():
		if index >= _member_handles.size() or not is_instance_valid(_member_handles[index]):
			continue
		var handle := _member_handles[index]
		if camera.is_position_behind(handle.global_position):
			continue
		var projected := camera.unproject_position(handle.global_position)
		var distance := projected.distance_squared_to(screen)
		if distance <= best_distance:
			best_distance = distance
			best = _member_handle_ids[index]
	return best


# @AI:FN <=_update_markers ; one small sphere per lane endpoint while lane link edit is armed
# @AI:INVARIANT rows come from the last mesh rebuild: every lane of this node has a dot
# @AI:WHY 重建不能丢源: 连续连线时源球要在重建后继续高亮, 只按 (edge, lane) 迁移到新行
# @AI:WHY reuse live dots: an identical (edge, lane) list only moves them, no node churn per refresh
func _rebuild_guide_handles() -> void:
	var previous := _guide_click_row
	var wanted := _guide_edit and _tool == RoadHUD.Tool.SELECT and _selected_node != -1 and builder != null and graph.nodes.has(_selected_node)
	# @AI:WHY 端点全清时点击源一起清: 悬空的源会高亮不存在的球
	if not wanted:
		for handle in _guide_handles:
			handle.free()
		_guide_handles.clear()
		_guide_handle_data.clear()
		_guide_click_row = {}
		_guide_hover_valid = false
		# @AI:WHY 源清空也要重建: 旧连线与预览线必须先被抹掉
		_clear_guide_links()
		return
	var rows: Array[Dictionary] = []
	for row in builder.get_junction_guide_points(_selected_node):
		var base: Vector3 = row.get("pos", Vector3.ZERO) as Vector3
		rows.append({
			"edge": int(row.get("edge", -1)),
			"lane": int(row.get("lane", -1)),
			"pos": base + Vector3(0.0, GUIDE_HANDLE_LIFT, 0.0),
			"dir": row.get("dir", Vector3.FORWARD) as Vector3,
			"in": bool(row.get("in", true)),
		})
	var reuse := rows.size() == _guide_handles.size() and rows.size() == _guide_handle_data.size()
	if reuse:
		for i in rows.size():
			if _guide_endpoint_key(_guide_handle_data[i]) != _guide_endpoint_key(rows[i]):
				reuse = false
				break
	if reuse:
		for i in rows.size():
			_guide_handles[i].position = rows[i]["pos"] as Vector3
			_guide_handle_data[i] = rows[i]
	else:
		# @AI:WHY free() not queue_free(): same rule as the arm handles, no one-frame ghost dot
		for handle in _guide_handles:
			handle.free()
		_guide_handles.clear()
		_guide_handle_data.clear()
		for row in rows:
			_guide_handles.append(_make_guide_handle(row["pos"] as Vector3))
			_guide_handle_data.append(row)
	_guide_click_row = {}
	# @AI:WHY 端点还在就沿用: 新行带着重建后的 pos/dir/in
	if not previous.is_empty():
		var key := _guide_endpoint_key(previous)
		for row in _guide_handle_data:
			if _guide_endpoint_key(row) == key:
				_guide_click_row = row.duplicate()
				break
	_apply_guide_materials()
	_rebuild_guide_links()


# @AI:FN <=_rebuild_guide_handles ; drops the hint wires when guide edit is off or no node is selected
# @AI:WHY lazy mesh: a hidden batch never needs to exist before the first visible wire
func _clear_guide_links() -> void:
	if _guide_link_mesh == null:
		return
	var mesh := _guide_link_mesh.mesh as ImmediateMesh
	if mesh != null:
		mesh.clear_surfaces()
	_guide_link_mesh.visible = false


# @AI:FN <=_rebuild_guide_handles, set_guide_click_source ; 源蓝, 已连接橙, 可连接绿, 其余暗灰
func _apply_guide_materials() -> void:
	for i in _guide_handle_data.size():
		if i >= _guide_handles.size():
			return
		var dot := _guide_handles[i] as MeshInstance3D
		if dot == null:
			continue
		dot.material_override = _guide_state_material(_guide_handle_data[i])


# @AI:FN <=_apply_guide_materials ; one material per endpoint state
# @AI:INVARIANT 已连接用橙色: 再次点击该球会删除对接, 颜色必须先说明这一后果
func _guide_state_material(row: Dictionary) -> Material:
	if _guide_click_row.is_empty():
		return _guide_mat
	if _guide_endpoint_key(row) == _guide_endpoint_key(_guide_click_row):
		return _guide_mat_source
	var pair := _guide_pair(_guide_click_row, row)
	if pair.x < 0:
		return _guide_mat_bad
	return _guide_mat_linked if _has_guide_link(pair) else _guide_mat_ok


# @AI:FN <=_guide_state_material ; 端点身份 = (edge, lane)
func _guide_endpoint_key(row: Dictionary) -> Vector2i:
	return Vector2i(int(row.get("edge", -1)), int(row.get("lane", -1)))


# @AI:FN <=_guide_state_material, main_ui.gd:_guide_pick_click ; 归一为 (in_edge, in_lane, out_edge, out_lane)
# @AI:INVARIANT 目标必须方向相反且不同手臂: 进口只连出口, 出口只连进口; 不合法返回 (-1,-1,-1,-1)
func _guide_pair(source: Dictionary, target: Dictionary) -> Vector4i:
	var source_edge := int(source.get("edge", -1))
	var source_lane := int(source.get("lane", -1))
	var target_edge := int(target.get("edge", -1))
	var target_lane := int(target.get("lane", -1))
	if source_edge < 0 or source_lane < 0 or target_edge < 0 or target_lane < 0:
		return Vector4i(-1, -1, -1, -1)
	if source_edge == target_edge:
		return Vector4i(-1, -1, -1, -1)
	if bool(source.get("in", true)) == bool(target.get("in", true)):
		return Vector4i(-1, -1, -1, -1)
	if bool(source.get("in", true)):
		return Vector4i(source_edge, source_lane, target_edge, target_lane)
	return Vector4i(target_edge, target_lane, source_edge, source_lane)


# @AI:FN <=_guide_state_material ; 对接表里是否已有这一对
func _has_guide_link(pair: Vector4i) -> bool:
	if _selected_node == -1:
		return false
	var design: JunctionDesign = graph.get_junction_design(_selected_node)
	if design == null:
		return false
	return design.has_guide_override(pair.x, pair.y, pair.z, pair.w)


# @AI:FN <=input_select.gd:_select_click, main_ui.gd:_cancel_guide_click ; nearest lane endpoint, {} on a miss
func pick_guide_point(point: Vector3, max_dist: float) -> Dictionary:
	var best: Dictionary = {}
	var best_dist := max_dist
	for row in _guide_handle_data:
		var dist := RoadGeometry.flat_distance(point, row.get("pos", Vector3.ZERO) as Vector3)
		if dist <= best_dist:
			best_dist = dist
			best = row
	if best.is_empty():
		return {}
	return best.duplicate()


# @AI:FN <=main_ui.gd:_guide_pick_click, main_ui.gd:_cancel_guide_click ; 空字典 = 取消源, 非空 = 高亮可连/已连目标
func set_guide_click_source(row: Dictionary) -> void:
	_guide_click_row = row.duplicate()
	if _guide_click_row.is_empty():
		_guide_hover_valid = false
	_apply_guide_materials()
	_rebuild_guide_links()


# @AI:FN <=main_input.gd:_unhandled_input motion ; 源非空时更新黄色预览曲线, 命中合法目标则吸附
# @AI:WHY 命中非法目标就不画: 黄线必须承诺一次可以真正建立的对接
func set_guide_hover_point(point: Vector3) -> void:
	_guide_hover_valid = false
	if not _guide_click_row.is_empty():
		var target := pick_guide_point(point, guide_pick)
		if target.is_empty():
			_guide_hover_pos = point + Vector3(0.0, GUIDE_HANDLE_LIFT, 0.0)
			_guide_hover_valid = true
		elif _guide_pair(_guide_click_row, target).x >= 0:
			_guide_hover_pos = target.get("pos", Vector3.ZERO) as Vector3
			_guide_hover_valid = true
	_rebuild_guide_links()


# @AI:BLOCK tags=guide.edit,lane.link,hint.wire
# @AI:FN <=_rebuild_guide_handles, set_guide_click_source, set_guide_hover_point ; 仅在编辑模式可见
# @AI:WHY 顶点抬升 0.35 m: 细线与路面同高会被深度裁切
# @AI:WHY 三次贝塞尔: 直线会在路口中央穿过渠化岛, 曲线贴住实际行驶轨迹
func _rebuild_guide_links() -> void:
	var link := _ensure_guide_link()
	var mesh := link.mesh as ImmediateMesh
	mesh.clear_surfaces()
	link.visible = false
	if not _guide_edit or _tool != RoadHUD.Tool.SELECT or _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	var curves: Array[Array] = []
	var design: JunctionDesign = graph.get_junction_design(_selected_node)
	if design != null:
		for row in design.guide_overrides:
			var from_row := _guide_handle_row(int(row.x), int(row.y))
			var to_row := _guide_handle_row(int(row.z), int(row.w))
			if from_row.is_empty() or to_row.is_empty():
				continue
			curves.append([from_row, to_row, COLOR_GUIDE_LINK])
	if not _guide_click_row.is_empty() and _guide_hover_valid:
		curves.append([_guide_click_row, _guide_hover_row(), COLOR_GUIDE_WIRE])
	# @AI:WHY 无数据时直接返回: 空 surface 会留下一次多余的绘制
	if curves.is_empty():
		return
	mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	for curve in curves:
		_add_guide_curve(mesh, curve[0] as Dictionary, curve[1] as Dictionary, curve[2] as Color)
	mesh.surface_end()
	link.visible = true


# @AI:FN <=_rebuild_guide_links ; 三次贝塞尔, 控制柄沿两端行驶方向各拉 chord * 0.35
# @AI:INVARIANT 固定 16 段采样: 线宽与顶点预算和标线风格一致
func _add_guide_curve(mesh: ImmediateMesh, from_row: Dictionary, to_row: Dictionary, color: Color) -> void:
	var from := from_row.get("pos", Vector3.ZERO) as Vector3
	var to := to_row.get("pos", Vector3.ZERO) as Vector3
	var chord := from.distance_to(to)
	if chord <= RoadGeometry.MIN_LENGTH:
		return
	var handle := chord * GUIDE_CURVE_HANDLE
	var ctrl_a := from + _guide_travel_dir(from_row) * handle
	var ctrl_b := to - _guide_travel_dir(to_row) * handle
	var previous := from
	for i in range(1, GUIDE_CURVE_STEPS + 1):
		var t := float(i) / float(GUIDE_CURVE_STEPS)
		var point := from.bezier_interpolate(ctrl_a, ctrl_b, to, t)
		_add_guide_segment(mesh, previous, point, color)
		previous = point


# @AI:FN <=_add_guide_curve ; 端点行里的 dir 是指向节点的轴, 出口车道取反才是行驶方向
func _guide_travel_dir(row: Dictionary) -> Vector3:
	var dir := row.get("dir", Vector3.FORWARD) as Vector3
	if dir.length() < 0.001:
		return Vector3.FORWARD
	return dir.normalized() if bool(row.get("in", true)) else -dir.normalized()


# @AI:FN <=_rebuild_guide_links ; 悬停行的真实端点, 没有命中就按源方向合成一行
func _guide_hover_row() -> Dictionary:
	var matched := _guide_row_at(_guide_hover_pos)
	if not matched.is_empty():
		return matched
	return {
		"edge": -1,
		"lane": -1,
		"pos": _guide_hover_pos,
		"dir": _guide_click_row.get("dir", Vector3.FORWARD) as Vector3,
		"in": bool(_guide_click_row.get("in", true)),
	}


# @AI:FN <=_guide_hover_row ; 与端点行同一坐标的行, 空字典 = 悬停点不在小球上
func _guide_row_at(pos: Vector3) -> Dictionary:
	for row in _guide_handle_data:
		if (row.get("pos", Vector3.ZERO) as Vector3).distance_to(pos) < 0.01:
			return row
	return {}


# @AI:FN <=_rebuild_guide_links ; the dot row of one lane, 空字典 = this node owns no dot for the lane
func _guide_handle_row(edge: int, lane: int) -> Dictionary:
	for row in _guide_handle_data:
		if int(row.get("edge", -1)) == edge and int(row.get("lane", -1)) == lane:
			return row
	return {}


# @AI:FN <=_rebuild_guide_links ; one vertex-coloured line pair, the batch material is unshaded
func _add_guide_segment(mesh: ImmediateMesh, from: Vector3, to: Vector3, color: Color) -> void:
	mesh.surface_set_color(color)
	mesh.surface_add_vertex(from)
	mesh.surface_set_color(color)
	mesh.surface_add_vertex(to)


# @AI:FN <=_rebuild_guide_links ; lazy single batch node, mesh and material come from marker_factory
func _ensure_guide_link() -> MeshInstance3D:
	if _guide_link_mesh == null:
		_guide_link_mesh = _make_guide_link()
	return _guide_link_mesh


# @AI:FN <=main.gd:_process ; one gizmo lights up under the cursor, same radii as _select_click
# @AI:WHY select tool only: no other tool acts on a handle, a highlight would promise a drag
func _update_gizmo_hover(hit: PointHit, blocked: bool) -> void:
	if not _handles_visible or blocked or not hit.is_hit() or _tool != RoadHUD.Tool.SELECT:
		_clear_hover_gizmo()
		return
	if _dragging_arm.is_active() or _dragging_handle != HandleId.NONE:
		_clear_hover_gizmo()
		return
	var member_id := pick_member_handle_at(camera_rig.get_camera(), get_viewport().get_mouse_position())
	if member_id >= 0:
		var member_index := _member_handle_ids.find(member_id)
		if member_index >= 0 and member_index < _member_handles.size():
			_set_hover_gizmo(_member_handles[member_index], COLOR_NODE)
			return
	var point := hit.point
	var arm := _try_pick_arm_handle(point)
	if arm != null:
		var index := _arm_handle_data.find(arm)
		if index != -1:
			_set_hover_gizmo(_arm_handles[index], COLOR_ARM_SLIDE)
			return
	_clear_hover_gizmo()


# @AI:FN <=_update_info ; one line naming what the next staged click places
func _curve_step_label(step: int, need: int) -> String:
	if step <= 1:
		return "点击曲线起点"
	if step >= need:
		return "移动鼠标调整形状,再点击确定终点"
	if need == 3:
		return "点击二阶控制点"
	if step == 2:
		return "点击第一个三阶控制点"
	return "点击第二个三阶控制点"


func _sync_ramp_settings() -> void:
	var edge: RoadEdge = graph.edges.get(_selected_edge)
	for at_b: bool in [false, true]:
		var group: JunctionGroup
		if edge != null and _batch.ids.size() <= 1:
			group = graph.ramp_at_branch(edge.b if at_b else edge.a)
		if group == null:
			HudSurfaceBus.ramp_settings_changed.emit(at_b, -1.0, 0.0, 0.0, 0, 0)
			continue
		HudSurfaceBus.ramp_settings_changed.emit(at_b, group.ramp_run_m, group.ramp_gore_m, group.ramp_parallel_percent, group.kind, group.ramp_mode)
	_sync_ramp_results()


func _sync_ramp_results() -> void:
	var edge: RoadEdge = graph.edges.get(_selected_edge)
	if edge == null or _batch.ids.size() > 1 or builder == null:
		return
	for at_b: bool in [false, true]:
		var group := graph.ramp_at_branch(edge.b if at_b else edge.a)
		if group == null:
			continue
		var plan := builder.get_ramp_plan(group.rep)
		var summary := ""
		if plan != null and plan.branch_edge == _selected_edge:
			summary = "实际 %.1f m · %.1f m" % [plan.port_single.trim, plan.gore_fraction * plan.length_double]
			if plan.linear_fallback:
				summary += " · 直线降级"
			else:
				summary += " · %.0f%%" % (100.0 * plan.parallel_share)
			if group.ramp_speed_lane:
				summary = "目标 %.1f m · 可用 %.1f m" % [plan.target_m, plan.actual_m]
		HudSurfaceBus.ramp_result_changed.emit(at_b, summary)


# @AI:BLOCK tags=info,inspector
# @AI:FN <= nearly every handler ; single writer of HUD values/lanes/info
# @AI:WHY reload_lanes=false keeps lane-button focus during width/height edits
func _sync_bridge_settings() -> void:
	var eid := _selected_edge if _batch.ids.size() <= 1 else -1
	var plan: RoadBridgePlan = builder.bridges.plans.get(eid) if builder != null else null
	var status := ""
	if plan != null:
		if not plan.unsupported_spans.is_empty():
			status = builder.bridges.support_error(plan)
		elif not plan.invalid_manual_stations.is_empty():
			status = "原墩位失效，已自动重排"
	HudSurfaceBus.bridge_changed.emit(eid, graph.clearance_target, plan.stations if plan != null else PackedFloat32Array(), plan.min_clearance if plan != null else INF, status)


func _update_info(reload_lanes: bool = true) -> void:
	var walk_mode := _tool == RoadHUD.Tool.BUILD and _build_kind() == RoadEdge.Kind.SIDEWALK
	if graph.edges.has(_selected_edge):
		walk_mode = graph.edges[_selected_edge].is_sidewalk()
	elif graph.nodes.has(_selected_node):
		walk_mode = not graph.node_accepts_kind(_selected_node, RoadEdge.Kind.ROAD)
	hud.set_sidewalk_mode(walk_mode, _build_kind() == RoadEdge.Kind.SIDEWALK)
	# @AI:WHY clear_junction_design pops the HUD toggle: the 3D edit mode must follow it
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		_guide_edit = false
	# @AI:WHY every refresh mirrors the bar: mode and constraints have no other writer
	hud.set_build_mode(_build_mode)
	hud.set_build_constraints(_build_constraints)
	hud.set_preserve_curves(preserve_curves)
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		var edge := graph.edges[_selected_edge]
		# @AI:WHY one chord read: the info line below reports the same distance
		var edge_chord := graph.edge_length(_selected_edge)
		_selected_arms.clear()
		hud.set_selection_mode(RoadHUD.SelectionMode.ROAD)
		hud.clear_junction_arms()
		hud.clear_junction_design()
		hud.set_values(edge.width, edge.sidewalk_left, edge.sidewalk_right)
		hud.set_stop_solid_length(edge.stop_solid)
		hud.set_elevation(graph.get_node_height(edge.a), graph.get_node_height(edge.b), edge.vertical_curve_a, edge.vertical_curve_b)
		hud.set_edge_metrics(edge_chord)
		hud.set_prop_context(edge.get_prop_override(), true)
		hud.set_lane_offset(edge.lane_group.offset)
		hud.set_markings(edge.marking_forms.duplicate(), edge.marking_patterns.duplicate(), edge.marking_colors.duplicate(), edge.lane_group.lane_count(), graph.junction_degree(edge.a) >= 3, graph.junction_degree(edge.b) >= 3)
		hud.set_curve_reset_enabled(true)
		hud.clear_junction_markings()
		hud.set_transition_median_pairs([])
		if builder != null and _popup_mark == null:
			builder.set_hover_paint(null)
		if reload_lanes:
			_selected_lane = edge.lane_group.clamp_index(_selected_lane) if not edge.lane_group.lanes.is_empty() else -1
			hud.set_lanes(edge.lane_group.copy(), _selected_lane)
			_sync_lane_highlight()
			hud.set_bike_setbacks(edge.bike_setback_left, edge.bike_setback_right)
		if edge.is_sidewalk():
			hud.set_info("人行道 #%d · 宽 %.1f m\n起终点距离约 %.1f m" % [_selected_edge, edge.width, edge_chord])
		else:
			hud.set_info("已选中路段 #%d\n起终点距离约 %.1f m,共 %d 条车道" % [
				_selected_edge, edge_chord, edge.lane_group.lane_count(),
			])
	elif _selected_node != -1 and graph.nodes.has(_selected_node):
		hud.set_selection_mode(RoadHUD.SelectionMode.JUNCTION)
		hud.set_prop_context(graph.get_node_prop_override(_selected_node), true)
		_push_default_params()
		# @AI:WHY both fields: a junction has one elevation, both ends read the same node
		var node_height := graph.get_node_height(_selected_node)
		hud.set_elevation(node_height, node_height, 0.0, 0.0)
		hud.set_edge_metrics(0.0)
		hud.set_curve_reset_enabled(false)
		if reload_lanes:
			_selected_lane = -1
			hud.clear_lanes()
			_sync_lane_highlight()
		hud.set_junction_arms(_build_junction_arms(_selected_node))
		var design := graph.get_junction_design(_selected_node)
		hud.set_junction_design(design.copy() if design != null else null)
		hud.set_junction_markings(_build_junction_markings(_selected_node))
		hud.set_crosswalk_rows(_build_crosswalk_rows(_selected_node))
		hud.set_transition_median(graph.get_transition_median(_selected_node))
		hud.set_crosswalks(graph.get_junction_crosswalk(_selected_node))
		hud.set_lights(graph.get_junction_lights(_selected_node))
		hud.set_transition_median_pairs(_build_median_pair_entries(_selected_node))
		hud.set_info("已选中路口 #%d\n连接 %d 条道路,拖动节点可变形" % [_selected_node, graph.junction_degree(_selected_node)])
	else:
		_selected_arms.clear()
		hud.set_selection_mode(RoadHUD.SelectionMode.NONE)
		hud.set_prop_context(null, false)
		hud.clear_junction_arms()
		hud.clear_junction_design()
		hud.clear_junction_markings()
		hud.clear_crosswalk_rows()
		hud.set_transition_median_pairs([])
		if builder != null and _popup_mark == null:
			builder.set_hover_paint(null)
		_push_default_params()
		hud.set_elevation(0.0, 0.0, 0.0, 0.0)
		hud.set_edge_metrics(0.0)
		hud.set_curve_reset_enabled(false)
		if reload_lanes:
			_selected_lane = -1
			hud.clear_lanes()
			_sync_lane_highlight()
		if _tool == RoadHUD.Tool.BUILD:
			var build_hint := "%s · %s" % [BuildMode.LABELS[_build_mode], BuildMode.TIPS[_build_mode]]
			if walk_mode:
				build_hint = "人行道 · 宽 %.1f m\n可连接其他人行道或垂直接入道路侧边" % _build_width()
			if _is_curve_mode():
				var need: int = BuildMode.CLICKS[_build_mode]
				var step := mini(_curve_points.size() + 1, need)
				build_hint += "\n第 %d/%d 步: %s" % [step, need, _curve_step_label(step, need)]
			elif _build_mode == BuildMode.Kind.TRANSITION and not _transition_first.is_empty():
				build_hint += "\n已选第一条道路端点,再点击另一条道路的端点"
			var constraint_hint := _build_constraints.hint()
			if not constraint_hint.is_empty():
				build_hint += "\n" + constraint_hint
			if _build_mode == BuildMode.Kind.STRAIGHT:
				build_hint += "\n点击起点和终点，连续模式会沿用上一段终点"
			build_hint += "\n右键退一步，Esc 取消当前建造"
			hud.set_info(build_hint)
		elif _tool == RoadHUD.Tool.SELECT:
			hud.set_info("点击路段后再点车道。按住 Shift 或 Ctrl 追加选择或拖动框选")
		elif _tool == RoadHUD.Tool.BUILDING:
			hud.set_info("建筑 · 左键落点或选择，右键退一步，Esc 取消")
		elif _tool == RoadHUD.Tool.SPLIT:
			hud.set_info("增节点: 点击道路在点击处插入节点")
		elif _tool == RoadHUD.Tool.LINE:
			if _replace_active:
				hud.set_info("单击替换一条路，拖框批量替换。松开左键应用，右键或 Esc 取消拖框")
			elif _line_first.is_empty():
				hud.set_info("手动画线: 点击青色顶点选起点,再点另一个顶点连线\n顶点涵盖过渡段与路口端面,类型与弧度在顶部可选\n悬停标线高亮,点击可快捷改类型\n右键或 Esc 取消")
			else:
				hud.set_info("已选起点顶点,再点击另一个顶点完成连线\n右键或 Esc 取消")
		elif _tool == RoadHUD.Tool.MERGE:
			hud.set_info("删节点: 点击两段道路之间的节点,合为一段并删除该节点")
		elif _tool == RoadHUD.Tool.EYEDROPPER:
			if _eyedropper != null and _eyedropper.has_snapshot():
				hud.set_info("%s\n点击任意道路重新吸取" % _eyedropper.snapshot_label())
			else:
				hud.set_info("吸管: 点击一条道路吸取其全部参数\n吸取后自动进入建造模式,新道路与原道路完全一致")
		else:
			hud.set_info("点击节点或路段将其删除")
	if _tool == RoadHUD.Tool.BUILD and (_selected_edge != -1 or _selected_node != -1):
		hud.set_info("%s · %s" % [BuildMode.LABELS[_build_mode], BuildMode.TIPS[_build_mode]])
	# @AI:WHY merge hint wins: the staged node pick must stay readable over the junction panel text
	if _tool == RoadHUD.Tool.NODE_MERGE:
		if _node_merge_first == -1:
			hud.set_info("合并节点: 先后点击两个节点,合并为一个路口\n只登记路口,不改变道路与任何网格")
		else:
			hud.set_info("已选节点 #%d,再点击另一个节点\n两个节点将合并为一个统一的路口" % _node_merge_first)
	if _batch.ids.size() > 1 and _batch.ids.has(_selected_edge):
		hud.set_info("已选 %d 条道路 · 批量调整路面、纵断面、车道宽度与类型" % _batch.ids.size())
	# 首次选择道路时 set_selection_mode 才会实例化检查器。
	_sync_bridge_settings()
	_sync_ramp_settings()
	HudSurfaceBus.mixed_fields_changed.emit(_batch.mixed_fields(graph, _selected_edge))
	_refresh_network_stats()


# @AI:BLOCK tags=stats,network,mileage,stats.cache
# @AI:FN <=_on_graph_changed, _update_info ; segments + mileage + junctions, selected leg appended
# @AI:WHY cached totals: every edit refreshes stats twice (graph.changed then _update_info), the graph pass is O(E+N)
# @AI:WHY identical text skips the HUD push: a selection or tool switch must not re-emit the same label
func _refresh_network_stats() -> void:
	if hud == null:
		return
	# @AI:WHY skip mid-drag: the curve cache is cold while geometry moves, a per-frame resample would stutter
	if _dragging or _dragging_member >= 0 or _dragging_handle != HandleId.NONE or _dragging_arm.is_active():
		return
	if _stats_dirty:
		_stats_dirty = false
		_stats_prefix = _network_stats_prefix()
	var text := _stats_prefix
	if not _buildings.is_empty():
		text += " · 建筑 %d 栋" % _buildings.data.buildings.size()
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		var selected := 0.0
		var selected_curve: CurveSample = builder.get_edge_curve(_selected_edge) if builder != null else null
		if selected_curve != null:
			selected = selected_curve.drawn_length()
		else:
			selected = graph.edge_length(_selected_edge)
		text += "  |  选中 %.1f m" % selected
	if _has_unsaved:
		text += "  ·  未保存"
	if not _autosave_stamp.is_empty():
		text += "  ·  自动保存 %s" % _autosave_stamp
	if text == _stats_text:
		return
	_stats_text = text
	hud.set_network_stats(text, _has_unsaved)


# @AI:FN <=_refresh_network_stats ; whole-network totals, rebuilt only after _stats_dirty is set
# @AI:WHY curve arclength: straight node distance under-reports curved roads
func _network_stats_prefix() -> String:
	var total_length := 0.0
	for eid in graph.edges:
		var curve: CurveSample = builder.get_edge_curve(int(eid)) if builder != null else null
		if curve != null:
			total_length += curve.drawn_length()
		else:
			total_length += graph.edge_length(int(eid))
	# @AI:WHY group members have physical degree 1: count the group once and skip every member
	var junctions := graph.junctions.size()
	for nid in graph.nodes:
		if graph.is_junction_member(int(nid)):
			continue
		if graph.degree(int(nid)) >= 3:
			junctions += 1
	return "路网 %d 段 · %.2f km · 路口 %d" % [graph.edges.size(), total_length / 1000.0, junctions]


# @AI:BLOCK tags=junction.rows,junction.rep
# @AI:FN <=_build_junction_arms, _build_crosswalk_rows, _rebuild_arm_handles ; true when the arm leaves at b
# @AI:WHY group compare: a member owns one arm end, so edge.b == nid alone never matches its other arms
func _arm_at_b(nid: int, eid: int) -> bool:
	var edge := graph.edges[eid]
	var jid := graph.junction_of(nid)
	if jid == -1:
		return edge.b == nid
	return graph.junction_of(edge.b) == jid


# @AI:FN <=_update_info, _apply_arm_drag ; arm rows shown in the junction card
func _build_junction_arms(nid: int) -> Array[JunctionArmEntry]:
	var arms: Array[JunctionArmEntry] = []
	if builder == null or not graph.nodes.has(nid):
		return arms
	var incidents := graph.junction_incident_edges(nid)
	incidents.sort()
	for eid in incidents:
		var face := builder.get_arm_face(nid, eid)
		if face == null:
			continue
		var arm := JunctionArmEntry.new(eid, _arm_at_b(nid, eid))
		arm.label = "道路 #%d · %s端" % [eid, "B" if arm.at_b else "A"]
		arm.lateral = face.lateral
		arm.slide = face.slide
		arms.append(arm)
	return arms


# @AI:FN <=_update_info junction branch ; rows = transition seams + custom links
# @AI:INVARIANT crosswalks live in their own HUD section: they carry a length field
func _build_junction_markings(nid: int) -> Array[JunctionMarkingEntry]:
	var entries: Array[JunctionMarkingEntry] = []
	if not graph.nodes.has(nid):
		return entries
	if builder != null:
		for seam in builder.get_transition_seams(nid):
			var ea := int(seam["edge_a"])
			var sa := int(seam["slot_a"])
			var eb := int(seam["edge_b"])
			var sb := int(seam["slot_b"])
			var seam_form := graph.get_transition_form(nid, ea, sa, eb, sb)
			# @AI:WHY AUTO text: the seam inherits the a-side road slot, so resolve against that edge
			var auto_spec := Vector3i(-1, -1, -1)
			if graph.edges.has(ea):
				auto_spec = MarkingCatalog.auto_slot(graph.edges[ea].lane_group.lanes, sa)
			entries.append(JunctionMarkingEntry.new(
				_junction_transition_key(nid, ea, sa, eb, sb),
				seam_form,
				graph.get_transition_pattern(nid, ea, sa, eb, sb),
				graph.get_transition_color(nid, ea, sa, eb, sb),
				auto_spec))
	for link in graph.custom_markings:
		if not _link_touches_node(link, nid):
			continue
		var id := int(link["id"])
		var link_form := int(link["form"])
		var link_pattern := int(link.get("pattern", RoadEdge.MarkingPattern.AUTO))
		var link_color := int(link.get("color", RoadEdge.MarkingColor.AUTO))
		# @AI:WHY custom link AUTO mirrors the mesh: solid form, single strand, anchor colour
		var link_auto := Vector3i(-1, -1, -1)
		if link_form == RoadEdge.MarkingForm.AUTO or link_pattern == RoadEdge.MarkingPattern.AUTO or link_color == RoadEdge.MarkingColor.AUTO:
			var yellow := false
			if builder != null:
				yellow = builder.anchor_is_yellow(link.get("a", {}) as Dictionary) or builder.anchor_is_yellow(link.get("b", {}) as Dictionary)
			link_auto = Vector3i(
				RoadEdge.MarkingForm.SOLID if link_form == RoadEdge.MarkingForm.AUTO else link_form,
				RoadEdge.MarkingColor.YELLOW if yellow else RoadEdge.MarkingColor.WHITE,
				RoadEdge.MarkingPattern.SINGLE if link_pattern == RoadEdge.MarkingPattern.AUTO else link_pattern)
		entries.append(JunctionMarkingEntry.new(
			_junction_custom_key(id),
			link_form,
			link_pattern,
			link_color,
			link_auto))
	return entries


# @AI:FN <=_update_info junction branch ; one crosswalk row per arm of a real junction
# @AI:INVARIANT length is the arm-end value: the same edge can differ at a and b
func _build_crosswalk_rows(nid: int) -> Array[CrosswalkEntry]:
	var entries: Array[CrosswalkEntry] = []
	if graph.junction_degree(nid) < 3:
		return entries
	var incidents := graph.junction_incident_edges(nid)
	incidents.sort()
	for eid in incidents:
		var edge := graph.edges[eid]
		var at_b := _arm_at_b(nid, eid)
		var slot := RoadEdge.SLOT_CROSSWALK_B if at_b else RoadEdge.SLOT_CROSSWALK_A
		entries.append(CrosswalkEntry.new(
			_junction_crosswalk_key(eid, slot),
			edge.get_crosswalk_length(at_b),
			edge.get_marking_color(slot)))
	return entries


# @AI:FN <=_update_info junction branch ; one row per median lane of both transition arms
# @AI:WHY deg-2 only: a real junction has no single seam to bridge
func _build_median_pair_entries(nid: int) -> Array[MedianPairEntry]:
	var entries: Array[MedianPairEntry] = []
	if not graph.nodes.has(nid) or graph.junction_degree(nid) != 2 or not graph.get_transition_median(nid):
		return entries
	var incidents := graph.junction_incident_edges(nid)
	incidents.sort()
	if incidents.size() != 2:
		return entries
	var runs: Array[MedianPairEntry] = []
	for eid in incidents:
		var lanes := graph.edges[eid].lane_group.lanes
		for lane_index in lanes.size():
			var lane := lanes[lane_index]
			if not Lane.is_median(lane.kind):
				continue
			runs.append(MedianPairEntry.new(eid, lane_index, lane.kind,
				"道路 #%d · %s %.2fm" % [eid, Lane.kind_label(lane.kind), lane.width]))
	for entry in runs:
		var current := _manual_median_link(nid, entry.edge, entry.lane)
		entry.mode = current.x
		entry.peer_edge = current.y
		entry.peer_lane = current.z
		# @AI:WHY same kind only: joining green to rail would rebuild the old mismatched band
		for other in runs:
			if other.edge == entry.edge or other.kind != entry.kind:
				continue
			entry.peers.append(Vector2i(other.edge, other.lane))
			entry.peer_labels.append("→ 道路 #%d · %s" % [other.edge, Lane.kind_label(other.kind)])
		entries.append(entry)
	return entries


# @AI:FN <=_build_median_pair_entries ; read back one run's manual state, x = RoadGraph.MedianLink
func _manual_median_link(nid: int, edge: int, lane: int) -> Vector3i:
	for row in graph.get_transition_median_pairs(nid):
		if int(row[0]) == edge and int(row[1]) == lane:
			if int(row[2]) < 0:
				return Vector3i(RoadGraph.MedianLink.NONE, -1, -1)
			return Vector3i(RoadGraph.MedianLink.PAIR, int(row[2]), int(row[3]))
		if int(row[2]) == edge and int(row[3]) == lane:
			return Vector3i(RoadGraph.MedianLink.PAIR, int(row[0]), int(row[1]))
	return Vector3i(RoadGraph.MedianLink.AUTO, -1, -1)

func _sync_road_overlay() -> void:
	if _road_overlay.previewing or builder == null:
		return
	if _tool == RoadHUD.Tool.SELECT and graph.edges.has(_selected_edge):
		if _handles_visible and _batch.ids.size() < 2:
			_road_overlay.sync(builder.get_edge_curve(_selected_edge), graph.edges[_selected_edge], _lock_width)
		else:
			_road_overlay.sync(null, null)
		_road_overlay.show_batch(_batch.ids, builder)
	else:
		_road_overlay.clear()


func _lane_at(point: Vector3) -> int:
	if not graph.edges.has(_selected_edge) or builder == null:
		return -1
	if builder.pick_edge_at(point, edge_pick, point.y) != _selected_edge:
		return -1
	return _batch.lane_at(point, builder.get_edge_curve(_selected_edge), graph.edges[_selected_edge].lane_group)
