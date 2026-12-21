extends PanelContainer

signal action(command: String)

var seed_value: int:
	get:
		return int(_seed.value) if is_instance_valid(_seed) else _pending_seed
	set(value):
		_pending_seed = value
		if is_instance_valid(_seed):
			_seed.value = value

var _pending_seed := 1
var _seed: SpinBox
var _message: Label
var _selection: Label
var _buttons: Dictionary = {}
var _seed_row: HBoxContainer
var _body: VBoxContainer


func _ready() -> void:
	position = Vector2(126, 160)
	custom_minimum_size = Vector2(382, 0)
	var panel := HudChromeStyle.panel_box(15)
	panel.set_content_margin_all(16.0)
	add_theme_stylebox_override(&"panel", panel)
	_body = VBoxContainer.new()
	_body.add_theme_constant_override(&"separation", 12)
	add_child(_body)
	# Wrapped labels settle after the container assigns their final width.
	minimum_size_changed.connect(reset_size, CONNECT_DEFERRED)
	_add_row([["draw", "绘制区块"], ["template", "放置模板"], ["select", "选择编辑"]])
	_selection = Label.new()
	_selection.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_selection.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_ACCENT_HOVER)
	_body.add_child(_selection)
	_message = Label.new()
	_message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_message.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	_body.add_child(_message)
	_seed_row = HBoxContainer.new()
	var seed_label := Label.new()
	seed_label.text = "布局种子"
	seed_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_seed_row.add_child(seed_label)
	_seed = SpinBox.new()
	_seed.min_value = -2147483648
	_seed.max_value = 2147483647
	_seed.step = 1
	_seed.value = _pending_seed
	_seed.custom_minimum_size.x = 160
	_seed_row.add_child(_seed)
	_body.add_child(_seed_row)
	_add_row([["preview", "生成预览"], ["rotate", "旋转模板"], ["confirm", "确认生成"], ["back", "返回"], ["cancel", "取消"]])
	_add_row([["floors_down", "层数 −"], ["floors_up", "层数 +"], ["roof", "换屋顶"], ["facade", "换立面"]])
	_add_row([["previous_wall", "上一面"], ["next_wall", "下一面"], ["wall", "切换窗 / 实墙"]])
	_add_row([["regenerate", "重新生成"], ["redraw", "重绘区块"], ["remove", "删除"]])
	HudSessionBus.tool_state_changed.connect(_on_tool_state_changed)
	visible = false
	show_state("draw", "", {}, -1, 0)


func _add_row(definitions: Array) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 6)
	_body.add_child(row)
	for item in definitions:
		var button := Button.new()
		button.text = item[1]
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.toggle_mode = item[0] in ["draw", "template", "select"]
		HudChromeStyle.style_tile(button, HudChromeStyle.RADIUS_SMALL, 6.0, 8.0)
		button.add_theme_color_override(&"font_pressed_color", HudChromeStyle.COLOR_ACCENT_HOVER)
		button.add_theme_color_override(&"font_hover_pressed_color", HudChromeStyle.COLOR_TEXT)
		if item[0] == "remove":
			button.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_DANGER)
		if item[0] in ["confirm", "preview"]:
			button.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_ACCENT_HOVER)
		button.pressed.connect(_emit_action.bind(str(item[0])))
		row.add_child(button)
		_buttons[item[0]] = button


func _emit_action(command: String) -> void:
	action.emit(command)


func _on_tool_state_changed(tool: int) -> void:
	visible = tool == RoadHUD.Tool.BUILDING


func show_state(mode: String, message: String, record: Dictionary, block_id: int, wall_index: int) -> void:
	if not is_node_ready():
		return
	_message.text = message
	var has_building := not record.is_empty()
	var has_block := block_id >= 0
	_selection.text = ""
	if has_building:
		var roof := "女儿墙" if record.roof == "parapet" else "平屋顶"
		var facade := "暖色" if record.facade == "warm" else "冷色"
		_selection.text = "建筑 %d · %d 层 · %s · %s · 第 %d 面墙" % [record.id, record.floors, roof, facade, wall_index + 1]
	elif has_block:
		_selection.text = "区块 %d" % block_id
	_selection.visible = not _selection.text.is_empty()
	_buttons.remove.text = "删除单栋" if has_building else "删除区块"
	_buttons.back.text = "退一点" if mode == "draw" else "返回"
	_seed_row.visible = mode == "draw" or (mode == "select" and has_block)
	for command in _buttons:
		var show := false
		match mode:
			"preview":
				show = command in ["confirm", "back", "cancel"]
			"draw":
				show = command in ["draw", "template", "select", "preview", "back", "cancel"]
			"template":
				show = command in ["draw", "template", "select", "rotate", "cancel"]
			"select":
				show = command in ["draw", "template", "select"]
				if has_block and command in ["regenerate", "redraw", "remove"]:
					show = true
				if has_building and command in ["remove", "floors_down", "floors_up", "roof", "facade", "previous_wall", "next_wall", "wall"]:
					show = true
		_buttons[command].visible = show
		if _buttons[command].toggle_mode:
			_buttons[command].set_pressed_no_signal(command == mode)
	for child in _body.get_children():
		if child is HBoxContainer and child != _seed_row:
			child.visible = child.get_children().any(func(button: Button) -> bool: return button.visible)
