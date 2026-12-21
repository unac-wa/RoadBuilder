extends Node3D

signal committed(before: Dictionary, after: Dictionary)

const Plan = preload("res://scripts/building/building_plan.gd")
const Access = preload("res://scripts/building/building_access.gd")
const Roads = preload("res://scripts/building/building_roads.gd")
const View = preload("res://scripts/building/building_view.gd")
const PanelUI = preload("res://scripts/hud/panel/building_panel.gd")

var data := Plan.empty()
var access := Access.solve(data, Roads.capture(null))
var mode := "draw"
var active := false
var _view := View.new()
var _panel: PanelUI
var _builder: RoadMeshBuilder
var _roads := Roads.capture(null)
var _published := true
var _boundary := PackedVector2Array()
var _preview := {}
var _return_mode := "draw"
var _selected := -1
var _block := -1
var _wall := 0
var _angle := 0.0
var _cursor := Vector2.INF


func setup(panel: PanelUI, builder: RoadMeshBuilder) -> void:
	add_child(_view)
	_panel = panel
	_builder = builder
	_panel.action.connect(command)
	_builder.mesh_rebuilt.connect(_on_published)


func _on_published() -> void:
	_published = true


# Called after input/drag handling. A final drag frame may already have been
# published before mouse release, so retain the notification until it settles.
func refresh_roads() -> void:
	if not _published or (not active and is_empty()) or not _builder.geometry_settled():
		return
	_published = false
	_roads = Roads.capture(_builder)
	if not _preview.is_empty():
		_back()
	_sync()
	if active:
		_status()


func is_empty() -> bool:
	return data.buildings.is_empty() and data.blocks.is_empty()


func has_draft() -> bool:
	return not _preview.is_empty() or not _boundary.is_empty()


func activate(enabled: bool) -> void:
	active = enabled
	_reset("draw" if is_empty() else "select")
	if active:
		refresh_roads()
		_status()
	else:
		_view.hide_guides()


func restore(snapshot: Dictionary, loading := false) -> void:
	_preview.clear()
	data = Plan.from_save(snapshot)
	if loading:
		_roads = Roads.capture(null)
		_published = true
	_reset("draw" if is_empty() else "select")
	_sync()
	if active:
		_status()


func _sync() -> void:
	access = Access.solve(data, _roads)
	_view.sync(data, access)


func _reset(next_mode: String) -> void:
	if not _preview.is_empty():
		_preview.clear()
		_view.sync(data, access)
	_mode_and_cursor(next_mode)
	_boundary.clear()
	_selected = -1
	_block = -1
	_wall = 0
	_angle = 0.0


func _mode_and_cursor(next_mode: String) -> void:
	mode = next_mode
	_cursor = Vector2.INF
	_view.draft(PackedVector2Array(), _cursor, false)


func hover(point: Vector2) -> void:
	if _cursor == point or mode not in ["draw", "template"]:
		return
	_cursor = point
	_draft()


func _draft() -> void:
	if mode == "template" and _cursor.is_finite():
		_view.draft(Plan.template_outline(_cursor, _template_angle(_cursor)), _cursor, true)
	else:
		_view.draft(_boundary, _cursor, false)


func _template_angle(point: Vector2) -> float:
	return Roads.template_angle(point, _roads, Plan.DEFAULT_SETTINGS.path_width) + _angle


func click(point: Vector2, camera: Camera3D, screen: Vector2) -> void:
	match mode:
		"draw":
			if _boundary.size() >= 3 and point.distance_to(_boundary[0]) <= 1.5:
				command("preview")
				return
			if _boundary.is_empty() or _boundary[-1].distance_to(point) > 0.05:
				_boundary.append(point)
				_draft()
				_status()
		"template":
			if _ready_to_plan():
				_stage(Plan.place(data, point, _template_angle(point), _roads, access.links))
		"select":
			_selected = _view.pick(camera.project_ray_origin(screen), camera.project_ray_normal(screen))
			_wall = 0
			_block = -1
			if _selected >= 0:
				_block = data.buildings[_selected].block_id
			else:
				for block: Dictionary in data.blocks.values():
					if Geometry2D.is_point_in_polygon(point, block.boundary):
						_block = block.id
			if _block >= 0:
				_panel.seed_value = data.blocks[_block].settings.seed
			_status()


func _ready_to_plan() -> bool:
	if not _builder.geometry_settled():
		_status("道路正在更新，请稍后再预览")
		return false
	refresh_roads()
	return true


func command(action: String) -> void:
	if not active:
		return
	match action:
		"draw", "template", "select":
			_reset(action)
		"rotate":
			_angle = fposmod(_angle + PI * 0.5, TAU)
			_draft()
		"cancel":
			_reset("draw" if is_empty() else "select")
		"back":
			_back()
		"redraw":
			if _block < 0:
				return
			_selected = -1
			_mode_and_cursor("draw")
			_boundary.clear()
		"preview", "regenerate":
			if not _ready_to_plan():
				return
			var boundary: PackedVector2Array = data.blocks[_block].boundary if action == "regenerate" else _boundary
			_stage(Plan.generate(data, boundary, _panel.seed_value, _roads, access.links, _block))
			return
		"confirm":
			if not _ready_to_plan() or _preview.is_empty():
				return
			var next: Dictionary = _preview.state
			_selected = _preview.selected
			_block = _preview.block_id
			_wall = 0
			_preview.clear()
			_boundary.clear()
			_mode_and_cursor("select")
			_commit(next)
		"remove":
			if _selected < 0 and _block < 0:
				return
			var next := Plan.remove(data, _selected, _block)
			_reset("select")
			_commit(next)
		"previous_wall", "next_wall":
			if _selected < 0:
				return
			_wall = posmod(_wall + (1 if action == "next_wall" else -1), data.buildings[_selected].footprint.size())
		"floors_up", "floors_down", "roof", "facade", "wall":
			if _selected >= 0:
				_edit(action)
	_status()


func _back() -> void:
	if not _preview.is_empty():
		_preview.clear()
		_view.sync(data, access)
		_mode_and_cursor(_return_mode)
	elif not _boundary.is_empty():
		_boundary.resize(_boundary.size() - 1)
	else:
		_reset("select")
	_draft()


func _stage(result: Dictionary) -> void:
	if result.has("error"):
		_status(result.error)
		return
	_return_mode = mode
	_mode_and_cursor("preview")
	_preview = result
	var matches := Access.solve(result.state, _roads)
	_view.sync(result.state, matches)
	_view.guides(result.state, matches, -1, result.block_id, 0, data.next_id)
	var offline: int = result.state.buildings.size() - matches.connected.size()
	var message := "新增 %d 栋 · 全场未接入 %d 栋\n橙色标记表示未接入。Enter 确认，右键返回。" % [result.count, offline]
	if result.outside > 0:
		message += "\n有 %d 栋已编辑建筑落在新边界外，将原位保留。" % result.outside
	_panel.show_state(mode, message, {}, result.block_id, 0)


func _edit(action: String) -> void:
	var next := data.duplicate(true)
	var row: Dictionary = next.buildings[_selected]
	match action:
		"floors_up", "floors_down":
			row.floors = clampi(row.floors + (1 if action == "floors_up" else -1), 1, 30)
		"roof":
			row.roof = "parapet" if row.roof == "flat" else "flat"
		"facade":
			row.facade = "cool" if row.facade == "warm" else "warm"
		"wall":
			var key := "%d:0" % _wall
			row.overrides[key] = "window" if row.overrides.get(key) == "solid" else "solid"
	row.preserved = true
	_commit(next, false)


func _commit(next: Dictionary, spatial := true) -> void:
	var before := data
	data = next
	if spatial:
		_sync()
	else:
		_view.sync(data, access, false)
	committed.emit(before, data)


func _status(message := "") -> void:
	if not active or mode == "preview":
		return
	var row: Dictionary = data.buildings.get(_selected, {})
	if message.is_empty():
		match mode:
			"draw":
				message = "左键逐点绘制 · 已放置 %d 点\n点回起点或按 Enter 预览，右键退一步。" % _boundary.size()
			"template":
				message = "单击预览 12 × 9 m 住宅。入口朝向附近人行道，按 R 旋转 90°。"
			"select":
				if not row.is_empty():
					message = "已接入人行道" if access.connected.has(_selected) else "未接入人行道"
					message += " · 重生成时保留" if row.preserved else " · 编辑后将保留"
					message += "\n橙色边标示当前墙，切换影响首层。"
					var invalid := View.Components.invalid_overrides(row)
					if not invalid.is_empty():
						message += "\n已保留失效墙段设置 " + ", ".join(invalid)
				elif _block >= 0:
					message = "重生成保留模板和已编辑建筑。删除区块将移除区块内的自动建筑。"
				else:
					message = "点击建筑编辑，点击区块空地重生成。\n橙色标记表示未接入人行道。"
	_panel.show_state(mode, message, row, _block, _wall)
	_view.guides(data, access, _selected, _block, _wall)
