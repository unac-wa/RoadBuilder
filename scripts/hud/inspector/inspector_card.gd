class_name HudInspectorCard
extends PanelContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_inspector_card|extends=PanelContainer|deps=hud_chrome_style.gd,hud_inspector_tabs.gd,session_bus.gd,lane_bus.gd,junction_bus.gd|callers=hud.gd,hud_inspector_card.tscn|risk=2
#@ai:tags=hud,inspector,card,header,title,subtitle,footer,cta,tab,icon,view
# @AI:INVARIANT header title, subtitle and footer CTA follow the active view and selection mode only
# @AI:INVARIANT footer presses leave through footer_pressed, the shell owns the routing
# @AI:WHY own script: the mockup header, icon tab row and fixed CTA footer belong to one card shell

signal footer_pressed(view: int)  # @AI:SIG emit=_on_footer_pressed ; connect=hud.gd:_on_inspector_footer_pressed

# @AI:VAR view chrome table: icon per RoadHUD.Tab view
const VIEW_ICONS: Dictionary = {
	RoadHUD.Tab.SURFACE: "road",
	RoadHUD.Tab.MARKINGS: "mark",
	RoadHUD.Tab.PROPS: "lamp",
	RoadHUD.Tab.PRESETS: "grid",
	RoadHUD.Tab.JUNCTION: "cross",
	RoadHUD.Tab.SIGNAL: "light",
	RoadHUD.Tab.ELEVATION: "curve",
}

# @AI:VAR footer CTA per view: label + icon, pressed routed by hud.gd
const FOOTER_LABELS: Dictionary = {
	RoadHUD.Tab.SURFACE: "保存为道路预设",
	RoadHUD.Tab.MARKINGS: "应用标线",
	RoadHUD.Tab.PROPS: "应用设施",
	RoadHUD.Tab.PRESETS: "应用所选预设",
	RoadHUD.Tab.ELEVATION: "返回路面设置",
	RoadHUD.Tab.JUNCTION: "应用路口设置",
	RoadHUD.Tab.SIGNAL: "应用信号方案",
}
const FOOTER_ICONS: Dictionary = {
	RoadHUD.Tab.SURFACE: "plus",
	RoadHUD.Tab.MARKINGS: "check",
	RoadHUD.Tab.PROPS: "check",
	RoadHUD.Tab.PRESETS: "check",
	RoadHUD.Tab.ELEVATION: "back",
	RoadHUD.Tab.JUNCTION: "check",
	RoadHUD.Tab.SIGNAL: "check",
}

# @AI:VAR header + footer metrics in 1920x1080 design units
const HEADER_ICON_SIZE := 26
const CLOSE_ICON_SIZE := 19
const FOOTER_ICON_SIZE := 19
const TITLE_FONT_SIZE := 21
const SUBTITLE_FONT_SIZE := 13
const FOOTER_FONT_SIZE := 16
const SUBTITLE_COLOR := Color("#aab2be")
const ICON_TILE_BG := Color("#423026")

# @AI:VAR numerals: lane count title uses Chinese numerals like the sample card
const DIGITS: PackedStringArray = ["零", "一", "两", "三", "四", "五", "六", "七", "八", "九", "十"]

# @AI:VAR scene chrome: header, tabs and footer widgets owned by hud_inspector_card.tscn
@onready var _icon_tile: PanelContainer = %IconTile
@onready var _icon: TextureRect = %Icon
@onready var _title: Label = %TitleLabel
@onready var _subtitle: Label = %SubtitleLabel
@onready var _collapse: Button = %CollapseButton
@onready var _tabs: HudInspectorTabs = %TabRow
@onready var _footer: PanelContainer = %Footer
@onready var _footer_button: Button = %FooterButton
@onready var _footer_icon: TextureRect = %FooterIcon
@onready var _footer_label: Label = %FooterLabel

# @AI:VAR shell handle: set by attach(), kept for page routing and persistence calls
var hud: Node

# @AI:VAR mirrored selection: mode, lane title and junction title drive the header text
var _mode := RoadHUD.SelectionMode.NONE
var _lane_title := "路段"
var _junction_title := "路口"
var _view := RoadHUD.Tab.SURFACE


# @AI:FN <=hud.gd:_ensure_inspector ; shell hands itself in once the card scene is live
func attach(owner_hud: Node) -> void:
	hud = owner_hud
	build()


# @AI:FN <=scene ready ; own rounded skin, header, tabs wrapper and footer styles
func _ready() -> void:
	set_meta(&"custom_skin", true)
	add_theme_stylebox_override(&"panel", HudChromeStyle.panel_box(18))
	_style_header()
	_style_footer()
	_apply_view(_view)


# @AI:FN <=_ready ; icon tile, title/subtitle faces and the × collapse icon
func _style_header() -> void:
	_icon_tile.add_theme_stylebox_override(&"panel", HudChromeStyle.flat_box(ICON_TILE_BG, Color(0.0, 0.0, 0.0, 0.0), 12, 0))
	HudChromeStyle.set_icon(_icon, "road", HEADER_ICON_SIZE, HudChromeStyle.COLOR_ACCENT)
	_title.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.5))
	_title.add_theme_font_size_override(&"font_size", TITLE_FONT_SIZE)
	_title.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT)
	_subtitle.add_theme_font_size_override(&"font_size", SUBTITLE_FONT_SIZE)
	_subtitle.add_theme_color_override(&"font_color", SUBTITLE_COLOR)
	HudChromeStyle.style_ghost(_collapse, HudChromeStyle.RADIUS_SMALL, 6.0, 6.0)
	# @AI:WHY white texture: icon colour overrides modulate it per state, tinting twice would darken
	HudChromeStyle.set_button_icon(_collapse, "close", CLOSE_ICON_SIZE, Color.WHITE)
	_collapse.add_theme_color_override(&"icon_normal_color", HudChromeStyle.COLOR_MUTED)
	_collapse.add_theme_color_override(&"icon_hover_color", HudChromeStyle.COLOR_TEXT)
	_collapse.add_theme_color_override(&"icon_pressed_color", HudChromeStyle.COLOR_ACCENT)
	_collapse.add_theme_color_override(&"icon_hover_pressed_color", HudChromeStyle.COLOR_ACCENT_HOVER)
	_collapse.add_theme_color_override(&"icon_focus_color", HudChromeStyle.COLOR_MUTED)


# @AI:FN <=_ready ; footer rule, orange CTA button and its bold label
func _style_footer() -> void:
	var rule := StyleBoxFlat.new()
	rule.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	rule.border_color = HudChromeStyle.COLOR_BORDER
	rule.border_width_top = 1
	rule.content_margin_left = 22.0
	rule.content_margin_right = 22.0
	rule.content_margin_top = 16.0
	rule.content_margin_bottom = 19.0
	_footer.add_theme_stylebox_override(&"panel", rule)
	HudChromeStyle.style_primary(_footer_button, HudChromeStyle.RADIUS_TILE, 12.0, 8.0)
	_footer_button.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.4))
	_footer_label.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.45))
	_footer_label.add_theme_font_size_override(&"font_size", FOOTER_FONT_SIZE)
	_footer_label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_ON_ACCENT)


# @AI:FN <=hud.gd:_attach_blocks ; wire tabs, footer and selection mirrors once the shell is set
func build() -> void:
	_tabs.view_changed.connect(_on_view_changed)
	_footer_button.pressed.connect(_on_footer_pressed)
	HudSessionBus.selection_mode_changed.connect(_on_selection_mode_changed)
	HudLaneBus.lanes_changed.connect(_on_lanes_changed)
	HudLaneBus.lanes_cleared.connect(_on_lanes_cleared)
	HudJunctionBus.junction_arms_changed.connect(_on_junction_arms_changed)
	_on_selection_mode_changed(RoadHUD.SelectionMode.NONE)
	_apply_view(_tabs.current_view())


# @AI:FN <=_tabs.view_changed ; swap header icon and footer CTA for the active page
func _on_view_changed(view: int) -> void:
	_apply_view(view)


# @AI:FN <=FooterButton.pressed ; the shell routes the press to the active page action
func _on_footer_pressed() -> void:
	footer_pressed.emit(_view)


# @AI:FN <=HudSessionBus.selection_mode_changed ; road vs junction switches the header wording
func _on_selection_mode_changed(mode: int) -> void:
	_mode = mode
	_refresh_header()


# @AI:FN <=HudLaneBus.lanes_changed ; lane composition names the road, e.g. 双向四车道
func _on_lanes_changed(group: LaneGroup, _selected: int) -> void:
	_lane_title = _describe_lanes(group)
	_refresh_header()


# @AI:FN <=HudLaneBus.lanes_cleared ; no road bound falls back to a neutral title
func _on_lanes_cleared() -> void:
	_lane_title = "路段"
	_refresh_header()


# @AI:FN <=HudJunctionBus.junction_arms_changed ; arm count names the junction type
func _on_junction_arms_changed(arms: Array) -> void:
	var degree := arms.size()
	if degree >= 4:
		_junction_title = "十字路口"
	elif degree == 3:
		_junction_title = "丁字路口"
	else:
		_junction_title = "路口"
	_refresh_header()


# @AI:FN <=_on_view_changed, build ; apply header icon, title, subtitle and footer CTA of one view
func _apply_view(view: int) -> void:
	_view = view
	var icon_name := String(VIEW_ICONS.get(view, "road"))
	HudChromeStyle.set_icon(_icon, icon_name, HEADER_ICON_SIZE, HudChromeStyle.COLOR_ACCENT)
	var label := String(FOOTER_LABELS.get(view, ""))
	_footer_button.visible = not label.is_empty()
	_footer_label.text = label
	var footer_icon := String(FOOTER_ICONS.get(view, "check"))
	HudChromeStyle.set_icon(_footer_icon, footer_icon, FOOTER_ICON_SIZE, HudChromeStyle.COLOR_ON_ACCENT)
	_refresh_header()


# @AI:FN <=_apply_view, selection mirrors ; title and subtitle text for the current view
func _refresh_header() -> void:
	var is_road := _mode == RoadHUD.SelectionMode.ROAD
	var title := _lane_title if is_road else _junction_title
	match _view:
		RoadHUD.Tab.PRESETS:
			title = "道路预设"
		RoadHUD.Tab.ELEVATION:
			title = "曲线与高程"
		RoadHUD.Tab.JUNCTION, RoadHUD.Tab.SIGNAL:
			title = _junction_title
	_title.text = title
	_subtitle.text = _subtitle_text(is_road)


# @AI:FN <=_refresh_header ; breadcrumb line under the title, mirrors the sample wording
func _subtitle_text(is_road: bool) -> String:
	match _view:
		RoadHUD.Tab.SURFACE:
			return "城市道路 / 已选中 1 条路段" if is_road else "城市道路 / 已选中 1 个路口"
		RoadHUD.Tab.MARKINGS:
			return "城市道路 / 标线编辑"
		RoadHUD.Tab.PROPS:
			return "城市道路 / 沿线设施"
		RoadHUD.Tab.PRESETS:
			if is_road:
				return "当前路段 / %s" % _lane_title
			return "当前路口 / %s" % _junction_title
		RoadHUD.Tab.ELEVATION:
			return "%s / 路段编辑" % _lane_title
		RoadHUD.Tab.JUNCTION:
			return "城市道路 / 已选中 1 个路口"
		RoadHUD.Tab.SIGNAL:
			return "城市道路 / 信号灯控制"
	return ""


# @AI:FN <=_on_lanes_changed ; forward/backward motor lane counts -> 双向四车道 style title
func _describe_lanes(group: LaneGroup) -> String:
	if group == null or group.lanes.is_empty():
		return "路段"
	var forward := 0
	var backward := 0
	for lane in group.lanes:
		if Lane.is_median(lane.kind):
			continue
		if lane.forward:
			forward += 1
		else:
			backward += 1
	var total := forward + backward
	if total <= 0:
		return "路段"
	var numeral := DIGITS[total] if total < DIGITS.size() else str(total)
	if forward == 0 or backward == 0:
		return "单向%s车道" % numeral
	return "双向%s车道" % numeral
