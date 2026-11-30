class_name RoadHUDBase
extends CanvasLayer

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part1_style|deps=lane.gd,road_edge.gd,junction_arm.gd,junction_arm_row.gd,hud_card.gd,save_slot.gd,save_confirm_button.gd,median_pair_entry.gd,sidewalk_prop_settings.gd,prop_side_settings.gd|next=hud_editor.gd|risk=2
#@ai:split=part1/3|next=hud_editor.gd
#@ai:tags=hud,theme,layout,widget,slider,arm.row,drag.panel,responsive,ui.scale,content.scale,resolution,hide,lane.preset,save.slot,card.header,collapse,status.bar,undo,redo,history,measure,stats,network,mileage,signal,radial.wheel,props,tree,scope
# @AI:INVARIANT lane editor hidden unless an edge is selected (has_lane)
# @AI:INVARIANT _is_syncing guards echo loops: programmatic set_* never re-emits user signals
# @AI:INVARIANT cards float freely: drag a card background to move it, position persists
# @AI:HAZARD ui strings are Chinese by design; only comments are english

# @AI:BLOCK tags=hud.signals,emit,connect
# @AI:WHY every signal here is consumed one-to-one by main.gd:_connect_hud: a rename is a two-file edit
signal tool_changed(tool: int)  # @AI:SIG emit=_emit_tool ; connect=main.gd:_connect_hud
signal width_changed(value: float)  # @AI:SIG emit=hud.gd:_on_width_slider ; connect=main.gd:_connect_hud
signal sidewalk_left_changed(value: float)  # @AI:SIG emit=_on_sidewalk_left_slider ; connect=main.gd:_connect_hud
signal sidewalk_right_changed(value: float)  # @AI:SIG emit=_on_sidewalk_right_slider ; connect=main.gd:_connect_hud
signal stop_solid_changed(value: float)  # @AI:SIG emit=_on_stop_solid_slider ; connect=main.gd:_connect_hud
signal node_height_changed(at_b: bool, value: float)  # @AI:SIG emit=hud.gd:_on_height_a_changed,_on_height_b_changed ; connect=main.gd:_connect_hud
signal vertical_curve_changed(at_b: bool, value: float)  # @AI:SIG emit=hud.gd:_on_ramp_a_changed,_on_ramp_b_changed ; connect=main.gd:_connect_hud
signal junction_arm_offset_changed(edge_id: int, at_b: bool, lateral: float, slide: float)  # @AI:SIG emit=_on_arm_spin ; connect=main.gd:_connect_hud
signal junction_arm_selection_changed(edges: PackedInt32Array)  # @AI:SIG emit=hud.gd:set_junction_arms,_on_arm_select_all,_on_arm_toggled ; connect=main.gd:_connect_hud
signal crosswalks_toggled(on: bool)  # @AI:SIG emit=_on_crosswalks_toggled ; connect=main.gd:_connect_hud
# @AI:VAR crosswalk rows: key = "x:edge:slot"
signal crosswalk_length_changed(key: String, value: float)  # @AI:SIG emit=hud_editor.gd:_on_crosswalk_length_field_changed ; connect=main.gd:_connect_hud
signal crosswalk_color_changed(key: String, value: int)  # @AI:SIG emit=hud_editor.gd:_on_crosswalk_color_selected ; connect=main.gd:_connect_hud
signal lights_toggled(on: bool)  # @AI:SIG emit=_on_lights_toggled ; connect=main.gd:_connect_hud
signal transition_median_toggled(on: bool)  # @AI:SIG emit=_on_transition_median_toggled ; connect=main.gd:_connect_hud
signal transition_median_pair_changed(edge: int, lane: int, mode: int, peer_edge: int, peer_lane: int)  # @AI:SIG emit=_on_transition_pair_selected ; connect=main.gd:_connect_hud
signal auto_junction_toggled(on: bool)  # @AI:SIG emit=_on_auto_junction_toggled ; connect=main.gd:_connect_hud
signal clear_requested  # @AI:SIG emit=hud.gd:_ready ; connect=main.gd:_connect_hud
signal curve_reset_requested  # @AI:SIG emit=hud.gd:_ready ; connect=main.gd:_connect_hud
signal lane_selected(index: int)  # @AI:SIG emit=hud_editor.gd:_on_lane_button_pressed ; connect=main.gd:_connect_hud
signal lane_forward_changed(index: int, forward: bool)  # @AI:SIG emit=hud.gd:_on_lane_dir_selected ; connect=main.gd:_connect_hud
signal lane_width_changed(index: int, width: float)  # @AI:SIG emit=hud.gd:_on_lane_width_changed ; connect=main.gd:_connect_hud
signal lane_kind_changed(index: int, kind: int)  # @AI:SIG emit=hud.gd:_on_lane_kind_selected ; connect=main.gd:_connect_hud
signal lane_speed_changed(index: int, speed: int)  # @AI:SIG emit=hud.gd:_on_lane_speed_changed ; connect=main.gd:_connect_hud
signal lane_speeds_changed(speeds: PackedInt32Array)  # @AI:SIG emit=hud.gd:_apply_group_speed ; connect=main.gd:_connect_hud
signal lane_add_requested  # @AI:SIG emit=hud.gd:_ready ; connect=main.gd:_connect_hud
signal median_add_requested  # @AI:SIG emit=hud.gd:_ready ; connect=main.gd:_connect_hud
signal lane_remove_requested  # @AI:SIG emit=hud_editor.gd:_on_lane_row_remove_pressed ; connect=main.gd:_connect_hud
signal lane_offset_changed(value: float)  # @AI:SIG emit=_on_lane_offset_slider ; connect=main.gd:_connect_hud
signal lane_setback_changed(index: int, value: float)  # @AI:SIG emit=hud.gd:_on_lane_setback_changed ; connect=main.gd:_connect_hud
signal lane_arrow_changed(index: int, arrow: int)  # @AI:SIG emit=hud.gd:_on_lane_arrow_selected ; connect=main.gd:_connect_hud
signal lane_arrow_size_changed(index: int, size: int)  # @AI:SIG emit=hud.gd:_on_lane_arrow_size_selected ; connect=main.gd:_connect_hud
signal bike_setback_changed(left: bool, value: float)  # @AI:SIG emit=hud.gd:_on_bike_setback_changed ; connect=main.gd:_connect_hud
signal lane_group_reverse_requested  # @AI:SIG emit=hud.gd:_ready ; connect=main.gd:_connect_hud
signal lane_preset_apply_requested(preset: LanePreset)  # @AI:SIG emit=hud_editor.gd:_on_preset_apply_pressed ; connect=main.gd:_connect_hud
signal marking_form_changed(slot: int, form: int)  # @AI:SIG emit=_on_marking_form_selected ; connect=main.gd:_connect_hud
signal marking_pattern_changed(slot: int, pattern: int)  # @AI:SIG emit=_on_marking_pattern_selected ; connect=main.gd:_connect_hud
signal marking_color_changed(slot: int, color: int)  # @AI:SIG emit=_on_marking_color_selected ; connect=main.gd:_connect_hud
signal lane_hovered(index: int)  # @AI:SIG emit=hud_editor.gd:_rebuild_lane_buttons,_on_lane_hover,_on_lane_unhover ; connect=main.gd:_connect_hud
signal marking_hovered(slot: int)  # @AI:SIG emit=hud_editor.gd:_on_marking_hover,_drop_marking_hover,_rebuild_marking_rows ; connect=main.gd:_connect_hud
signal line_form_changed(form: int)  # @AI:SIG emit=_on_line_form_selected ; connect=main.gd:_connect_hud
signal line_pattern_changed(pattern: int)  # @AI:SIG emit=_on_line_pattern_selected ; connect=main.gd:_connect_hud
signal line_color_changed(color: int)  # @AI:SIG emit=_on_line_color_selected ; connect=main.gd:_connect_hud
signal line_curve_changed(percent: float)  # @AI:SIG emit=_on_line_curve_slider ; connect=main.gd:_connect_hud
signal marking_popup_form_changed(form: int)  # @AI:SIG emit=hud_editor.gd:_on_popup_form_selected ; connect=main.gd:_connect_hud
signal marking_popup_pattern_changed(pattern: int)  # @AI:SIG emit=hud_editor.gd:_on_popup_pattern_selected ; connect=main.gd:_connect_hud
signal marking_popup_color_changed(color: int)  # @AI:SIG emit=hud_editor.gd:_on_popup_color_selected ; connect=main.gd:_connect_hud
signal marking_popup_curve_changed(percent: float)  # @AI:SIG emit=hud_editor.gd:_on_popup_curve_slider ; connect=main.gd:_connect_hud
signal marking_popup_length_changed(value: float)  # @AI:SIG emit=hud_editor.gd:_on_popup_length_changed ; connect=main.gd:_connect_hud
signal marking_popup_delete_requested  # @AI:SIG emit=hud_editor.gd:_on_popup_delete_pressed ; connect=main.gd:_connect_hud
signal junction_marking_form_changed(key: String, form: int)  # @AI:SIG emit=hud_editor.gd:_on_junction_marking_form_selected ; connect=main.gd:_connect_hud
signal junction_marking_pattern_changed(key: String, pattern: int)  # @AI:SIG emit=hud_editor.gd:_on_junction_marking_pattern_selected ; connect=main.gd:_connect_hud
signal junction_marking_color_changed(key: String, color: int)  # @AI:SIG emit=hud_editor.gd:_on_junction_marking_color_selected ; connect=main.gd:_connect_hud
signal junction_marking_hovered(key: String)  # @AI:SIG emit=hud_editor.gd:_on_junction_marking_hover,_drop_junction_marking_hover ; connect=main.gd:_connect_hud
signal junction_marking_remove_requested(key: String)  # @AI:SIG emit=hud_editor.gd:_on_junction_marking_remove_pressed ; connect=main.gd:_connect_hud
signal junction_markings_clear_requested  # @AI:SIG emit=hud.gd:_ready(clear-all confirm) ; connect=main.gd:_connect_hud
signal save_requested(slot: int, slot_name: String)  # @AI:SIG emit=hud_editor.gd:_on_save_pressed ; connect=main.gd:_connect_hud
signal load_requested(slot: int)  # @AI:SIG emit=hud_editor.gd:_on_load_pressed ; connect=main.gd:_connect_hud
signal slot_delete_requested(slot: int)  # @AI:SIG emit=hud_editor.gd:_on_slot_delete_pressed ; connect=main.gd:_connect_hud
# @AI:VAR history buttons: part3 main.gd owns the stacks, the HUD only asks for a step
signal undo_requested  # @AI:SIG emit=hud.gd:_ready ; connect=main.gd:_connect_hud
signal redo_requested  # @AI:SIG emit=hud.gd:_ready ; connect=main.gd:_connect_hud

# @AI:VAR build bar: modes, constraints, presets; every row leaves as one signal
signal build_mode_changed(mode: int)  # @AI:SIG emit=hud_build_bar.gd:mode_changed ; connect=main.gd:_connect_hud
signal build_constraint_toggled(kind: int, on: bool)  # @AI:SIG emit=hud_build_bar.gd:constraint_toggled ; connect=main.gd:_connect_hud
signal build_constraint_value_changed(kind: int, value: float)  # @AI:SIG emit=hud_build_bar.gd:constraint_value_changed ; connect=main.gd:_connect_hud
signal road_preset_selected(preset_id: String)  # @AI:SIG emit=hud_build_bar.gd:preset_selected ; connect=main.gd:_connect_hud
signal road_preset_save_requested  # @AI:SIG emit=hud_build_bar.gd:preset_save_requested ; connect=main.gd:_connect_hud
signal preserve_curves_toggled(on: bool)  # @AI:SIG emit=hud_build_bar.gd:preserve_curves_toggled ; connect=main.gd:_connect_hud

# @AI:VAR sidewalk props: one broadcast per user edit, scope routes it to global or one edge
signal prop_settings_changed  # @AI:SIG emit=hud.gd:_commit_prop_change ; connect=main.gd:_connect_hud
signal prop_override_clear_requested  # @AI:SIG emit=hud.gd:_on_prop_clear_pressed ; connect=main.gd:_connect_hud

# @AI:VAR line tool replace sub-mode: configure once, then click or box select roads
signal replace_mode_toggled(on: bool)  # @AI:SIG emit=_on_replace_toggled ; connect=main.gd:_connect_hud
signal replace_preset_selected(preset_id: String)  # @AI:SIG emit=_on_replace_preset_selected ; connect=main.gd:_connect_hud
signal replace_keep_width_toggled(on: bool)  # @AI:SIG emit=_on_replace_keep_width_toggled ; connect=main.gd:_connect_hud

# @AI:VAR shared tool ids; main.gd compares against RoadHUD.Tool
enum Tool {
	BUILD,
	SELECT,
	DELETE,
	SPLIT,
	CROSS,
	LINE,
	MERGE,
	# @AI:VAR appended last so stored tool ids stay valid
	EYEDROPPER,
}

# @AI:VAR card visibility modes; main.gd passes RoadHUD.SelectionMode
enum SelectionMode {
	NONE,
	ROAD,
	JUNCTION,
}

# @AI:VAR add lane / median insertion spot relative to the selected lane
enum InsertPos {
	HEAD,
	ABOVE,
	BELOW,
	TAIL,
}

# @AI:VAR inspector tabs: road 路面/标线/摆件/预设, junction + transition 交口/标线/摆件 (props shared by both)
enum Tab {
	SURFACE,
	MARKINGS,
	PROPS,
	PRESETS,
	JUNCTION,
}

# @AI:VAR panel chrome: size, spacing, ZBrush black/orange palette
const STACK_OFFSET := Vector2(18.0, 18.0)
const PANEL_COLUMN_GAP := 12.0
const DRAG_KEEP_VISIBLE := Vector2(80.0, 40.0)
const PANEL_WIDTH := 460.0
const CARD_SEPARATION := 10
const CARD_MARGIN := 16
const CARD_RADIUS := 8
const CARD_BORDER_WIDTH := 1
const CARD_HEADER_HEIGHT := 30.0
const CARD_CLICK_SLOP := 4.0
const COLOR_CARD_BG := Color(0.09, 0.09, 0.098, 0.95)
const COLOR_CARD_BORDER := Color(0.28, 0.28, 0.3, 0.9)
const COLOR_CARD_SHADOW := Color(0.0, 0.0, 0.0, 0.5)
const COLOR_TITLE := Color(0.95, 0.95, 0.95)
const COLOR_SUBTITLE := Color(0.95, 0.55, 0.18)
const COLOR_BODY := Color(0.8, 0.8, 0.82)
const COLOR_MUTED := Color(0.52, 0.52, 0.55, 1.0)
const COLOR_VALUE := Color(1.0, 0.64, 0.25)
const COLOR_ROW_LABEL := Color(0.88, 0.88, 0.9)
const COLOR_TOTAL := Color(0.74, 0.74, 0.76)
const COLOR_TOTAL_WARN := Color(1.0, 0.38, 0.3)
const COLOR_HINT := Color(0.46, 0.46, 0.5)
const COLOR_ROW_ACTIVE := Color(1.0, 0.6, 0.2)
const COLOR_ROW_ACTIVE_TINT := Color(1.0, 0.85, 0.72)
const COLOR_ACCENT := Color(0.945, 0.49, 0.125)
const COLOR_ACCENT_HOVER := Color(1.0, 0.62, 0.26)

const COLOR_LOCK := Color(0.52, 0.52, 0.55, 1.0)
const COLOR_LOCK_ACTIVE := Color(0.626, 0.626, 0.654, 1.0)

# @AI:VAR font sizes: tuned for the 1080p design space, see _update_hud_scale
const FONT_TITLE_SMALL := 18
const FONT_SUBTITLE := 14
const FONT_SECTION := 14
const FONT_ROW := 16
const FONT_VALUE := 15
const FONT_SMALL := 13
const FONT_BUTTON := 14

# @AI:VAR widget metrics
const CONTROL_HEIGHT := 38.0
const CLEAR_BUTTON_HEIGHT := 34.0
const CURVE_RESET_HEIGHT := 32.0
const SLIDER_HEIGHT := 20.0
const NUMBER_FIELD_WIDTH := 108.0
const SIDEWALK_FIELD_WIDTH := 88.0
const LANE_SCROLL_HEIGHT := 140.0
const LANE_BUTTON_HEIGHT := 32.0
const LANE_ROW_SEPARATION := 8
const LANE_FIELD_SEPARATION := 5
const LANE_BUTTON_SEPARATION := 6
const LANE_DIRECTION_WIDTH := 74.0
const LANE_WIDTH_FIELD_WIDTH := 80.0
const LANE_SPEED_WIDTH := 56.0
const LANE_SPEED_MODE_WIDTH := 22.0
# @AI:VAR arrow dropdown widths: four-char combo labels (左转直行) must not clip
const LANE_ARROW_WIDTH := 108.0
const LANE_ARROW_SIZE_WIDTH := 72.0
# @AI:VAR per-row arrow dropdown: lane rows carry their own arrow selector
const LANE_ROW_ARROW_WIDTH := 100.0
const LANE_KIND_WIDTH := 102.0
const LANE_DELETE_WIDTH := 26.0
const ARM_CHECK_WIDTH := 26.0
const ARM_SPIN_WIDTH := 84.0

# @AI:VAR slider ranges: road defaults land at 14 / 3 / 3 / 20
const WIDTH_MIN := 6.0
const WIDTH_MAX := 30.0
const WIDTH_STEP := 0.25
const SIDEWALK_MIN := 0.0
const SIDEWALK_MAX := 8.0
const SIDEWALK_STEP := 0.25
const STOP_SOLID_MIN := 0.0
const STOP_SOLID_MAX := 60.0
const STOP_SOLID_STEP := 0.25
# @AI:VAR elevation rows: node height window mirrors RoadGraph, ramp 0 = follow the auto grade
const HEIGHT_MIN := RoadGraph.HEIGHT_MIN
const HEIGHT_MAX := RoadGraph.HEIGHT_MAX
const HEIGHT_STEP := 0.25
const RAMP_MIN := 0.0
const RAMP_MAX := 120.0
const RAMP_STEP := 1.0
const LANE_WIDTH_MIN := 2.0
const LANE_WIDTH_MAX := 5.0
const LANE_WIDTH_STEP := 0.25
# @AI:VAR median kinds are narrower than a motor lane: Lane owns the legal span, HUD reuses it
const LANE_MEDIAN_WIDTH_MIN := Lane.MEDIAN_WIDTH_MIN
const LANE_MEDIAN_WIDTH_MAX := Lane.MEDIAN_WIDTH_MAX
# @AI:VAR insert position buttons, display order maps 1:1 onto InsertPos
const INSERT_POS_LABELS: Array[String] = ["头部", "上方", "下方", "尾部"]
const LANE_OFFSET_MIN := -4.0
const LANE_OFFSET_MAX := 4.0
const LANE_OFFSET_STEP := 0.25
const ARM_LATERAL_LIMIT := 7.0
const ARM_SLIDE_LIMIT := 12.0
const ARM_SPIN_STEP := 0.5
const LINE_CURVE_MIN := 0.0
const LINE_CURVE_MAX := 100.0
const LINE_CURVE_STEP := 5.0
const LINE_CURVE_DEFAULT := 50.0
const POPUP_WIDTH := 176.0
const POPUP_MARGIN := 7
const POPUP_ROW_HEIGHT := 30.0
const POPUP_SLIDER_HEIGHT := 14.0
const POPUP_SEPARATION := 6
const TOTAL_WARN_MARGIN := 0.01

# @AI:VAR responsive layout: HUD lives in a fixed 1920x1080 design space
# @AI:WHY canvas-level content scale instead of node scale: scaling the CanvasLayer transform
# magnifies already rasterized glyphs and blurs text, content_scale_factor re-rasterizes fonts
const HUD_REF_SIZE := Vector2(1920.0, 1080.0)
# @AI:VAR 2560x1440 is the reference look: wider screens keep this size instead of growing
const HUD_BASE_RESOLUTION := Vector2(2560.0, 1440.0)
const HUD_SCALE_MIN := 0.5
const HUD_SCALE_MAX := 3.0
# @AI:VAR user zoom on top of the auto fit: 100% == the 2560x1440 look
const UI_SCALE_OPTIONS: Array[float] = [50.0, 75.0, 90.0, 100.0, 110.0, 125.0, 150.0, 200.0]
const UI_SCALE_PERCENT_DEFAULT := 100.0
const LAYOUT_DISPLAY_SECTION := "display"
# @AI:VAR top inset keeps the always-visible hide toggle above the first card
const HUD_TOP_INSET := 42.0
const HIDE_BUTTON_SIZE := Vector2(76.0, 30.0)
const HIDE_STRIP_SIZE := Vector2(30.0, 108.0)
const HIDE_STRIP_POSITION := Vector2(0.0, 220.0)
const PRESET_BUTTON_WIDTH := 64.0
# @AI:VAR eyedropper entry: round floating button, bottom left inside margin
const EYEDROPPER_SIZE := 48.0
const EYEDROPPER_MARGIN := 24.0

# @AI:VAR status pill: compact width, top centred in the free strip above the cards
# @AI:WHY top: the bottom is owned by the build bar and the status text was hidden behind it
const STATUS_TEXT_WIDTH := 360.0
const STATUS_RESERVE := 24.0
const STATUS_FLASH_TIME := 0.4

# @AI:VAR build bar: bottom docked above the status pill, never over the eyedropper
const BUILD_BAR_BOTTOM := 58.0
const BUILD_BAR_MIN_WIDTH := 520.0

# @AI:VAR layout persistence: one ConfigFile section per card id
const LAYOUT_PATH := "user://ui_layout.cfg"
const CARD_MAIN := "main"
const CARD_ROAD := "road"

# @AI:VAR inspector tab bar: labels indexed by Tab, props sits next to surface and markings
const TAB_LABELS: Array[String] = ["路面", "标线", "摆件", "预设", "交口"]
const TAB_HEIGHT := 30.0
const TAB_SEPARATION := 4

# @AI:VAR option labels: index == RoadEdge.MarkingForm; dashed forms carry their GB scenario
const MARKING_FORM_LABELS: Array[String] = ["自动", "无", "实线", "4-6线(对向可变)", "6-9线(同向可跨)", "3-9线(同向可跨)", "2-4线(同向可跨)", ".6-.3线(路侧开口)", ".5-.5线(待转区)", "1-1线(换道)", "2-2线(导向)"]
const MARKING_FORM_HINTS: Array[String] = [
	"按车道方向自动选择线型\n对向分界 4-6线,同向分界 2-4线",
	"不绘制该标线",
	"实线,线宽 15 cm",
	"虚线:线段 4 m,间隔 6 m\n可跨越对向车道/潮汐车道",
	"虚线:线段 6 m,间隔 9 m\n可跨越同向车道",
	"虚线:线段 3 m,间隔 9 m\n可跨越同向车道",
	"虚线:线段 2 m,间隔 4 m\n可跨越同向车道",
	"虚线:线段 0.6 m,间隔 0.3 m\n路侧开口,允许进出",
	"虚线:线段 0.5 m,间隔 0.5 m\n左弯待转区",
	"虚线:线段 1 m,间隔 1 m\n换道线",
	"虚线:线段 2 m,间隔 2 m\n路口导向线",
]
# @AI:VAR strand pattern: combined with every form, so doubles reuse all dash specs
const MARKING_PATTERN_LABELS: Array[String] = ["自动", "单线", "双线", "虚实线"]
const MARKING_PATTERN_HINTS: Array[String] = [
	"自动:单线",
	"单线:一条线",
	"双线:两条平行线,净距 15 cm\n如双实线/双虚线",
	"虚实线:一条实线 + 一条虚线",
]
const MARKING_COLOR_LABELS: Array[String] = ["自动", "白色", "黄色", "橙红"]
# @AI:VAR short names appended to AUTO items: 自动(.5-.5) etc, index == enum value
const MARKING_FORM_SHORT: Array[String] = ["自动", "无", "实线", "4-6", "6-9", "3-9", "2-4", ".6-.3", ".5-.5", "1-1", "2-2"]
const MARKING_PATTERN_SHORT: Array[String] = ["自动", "单线", "双线", "虚实"]
const MARKING_COLOR_SHORT: Array[String] = ["自动", "白", "黄", "橙红"]
const MARKING_COLOR_WIDTH := 70.0
const MARKING_PATTERN_WIDTH := 70.0
const CROSSWALK_COLOR_WIDTH := 62.0
const MARKING_FORM_MIN_WIDTH := 150.0
const MARKING_SCROLL_HEIGHT := 168.0
const MARKING_REMOVE_WIDTH := 30.0

# @AI:VAR props card option labels: item index == PropSideSettings.Species
const PROP_SPECIES_LABELS: Array[String] = ["无", "阔叶树", "针叶树", "灌木"]

const PROP_SPECIES_WIDTH := 120.0

# @AI:VAR OptionButton order: 0 forward, 1 reverse; lane kind order == Lane.Kind
const LANE_DIRECTION_FORWARD := 0
const LANE_DIRECTION_REVERSE := 1

# @AI:VAR re-entry guard for programmatic widget writes (see INVARIANT)
var _is_syncing := false

# @AI:VAR active card drag; null when no card is being moved
var _drag_panel: Control

# @AI:VAR header click session: press pos decides collapse vs drag on release
var _header_card: HudCard
var _header_press := Vector2.ZERO
var _header_moved := false

# @AI:VAR responsive shell: canvas content scale, scrollable cards, collapsed strip
var _ui_scale_percent := UI_SCALE_PERCENT_DEFAULT
var _ui_scale_option: OptionButton
# @AI:VAR effective canvas scale: window pixels per design unit, kept here so layout never
# has to wait for the viewport to report the new visible rect after a content scale change
var _hud_canvas_scale := 1.0
var _hud_hidden := false
var _hide_button: Button
var _stack: Control
var _cards: Array[HudCard] = []
var _last_content_size := Vector2.ZERO

# @AI:VAR radial wheel: screen overlay above every card, driven by main.gd right drag
var radial_menu: RoadRadialMenu

# @AI:VAR status pill: top centred hint, optionally hidden from the main card
var _status_panel: PanelContainer
var _status_tween: Tween
var _status_last := ""
var _status_visible := true
var _status_check: CheckBox

# @AI:VAR lane preset editor: storage lives in LanePreset, the HUD keeps the list, item 0 = new preset
var _presets: Array[LanePreset] = []
var _preset_name: LineEdit
var _preset_option: OptionButton
var _preset_save: SaveConfirmButton
var _preset_apply: Button
var _preset_delete: SaveConfirmButton

# @AI:VAR save/load editor: slots mirror SaveSlot.list_all, option item 0 = new slot
var _slots: Array[SaveSlot] = []
var _save_name: LineEdit
var _save_option: OptionButton
var _save_action: SaveConfirmButton
var _save_load_button: Button
var _save_delete: SaveConfirmButton

# @AI:VAR toolbar widgets
var _build_button: Button
var _select_button: Button
var _delete_button: Button
var _split_button: Button
var _cross_button: Button
var _line_button: Button
var _merge_button: Button
# @AI:VAR history buttons: disabled while the matching stack is empty
var _undo_button: Button
var _redo_button: Button
# @AI:VAR live build readout: length + bearing, hidden while no leg is previewed
var _measure_label: Label

# @AI:VAR network stats: segment count, total mileage and junction count
var _stats_label: Label

# @AI:VAR eyedropper entry: anchored bottom left, stays visible while the HUD hides
var _eyedropper_button: EyedropperButton

# @AI:VAR last hovered lane/marking slot: -1 / 0 mean "nothing hovered"
var _hover_lane := -1
var _hover_marking := 0

# @AI:VAR build card options: auto junction gates every split made while drawing
var _auto_junction_check: CheckBox

# @AI:VAR line tool options: one compact block, only visible while the line tool is active
var _line_options_box: VBoxContainer
var _line_form_option: OptionButton
var _line_pattern_option: OptionButton
var _line_color_option: OptionButton
var _line_curve_slider: HSlider
var _line_curve_value: Label

# @AI:VAR line replace sub-mode: target preset + width policy, rebuilt from the build bar
var _replace_check: CheckBox
var _replace_option: OptionButton
var _replace_keep_check: CheckBox
var _replace_ids: PackedStringArray = []

# @AI:VAR bottom build bar: mounted once, visible only while the build tool is active
var _build_bar: RoadBuildBar

# @AI:VAR paint quick editor: floats beside the cursor after a paint click
var _popup: PanelContainer
var _popup_form: OptionButton
var _popup_pattern: OptionButton
var _popup_color: OptionButton
var _popup_curve: HSlider
var _popup_curve_value: Label
var _popup_curve_head: HBoxContainer
var _popup_length_row: HBoxContainer
var _popup_length: DragNumber
var _popup_delete: Button
# @AI:VAR popup drag: press on its blank area moves the window anywhere on the stack
var _popup_drag := false
var _popup_drag_offset := Vector2.ZERO

# @AI:VAR road param fields: drag-number inputs, the unit is a separate label
var _width_field: DragNumber
var _sidewalk_left_field: DragNumber
var _sidewalk_right_field: DragNumber
var _stop_solid_field: DragNumber
var _lane_offset_field: DragNumber
# @AI:VAR elevation rows: node heights + per-end transition lengths
var _height_a_field: DragNumber
var _height_b_field: DragNumber
var _ramp_a_field: DragNumber
var _ramp_b_field: DragNumber

# @AI:VAR width lock: pressed = road width follows lane total deltas, field read-only
var _lane_width_lock: LockButton
var _lane_width_locked := false

# @AI:VAR props tab: prop_settings = read-only defaults, _prop_edge_settings = selected road draft
var prop_settings := SidewalkPropSettings.new()
var _prop_edge_settings: SidewalkPropSettings = null
var _prop_edge_clear_button: Button
var _prop_enabled_check: CheckBox
var _prop_species_left: OptionButton
var _prop_species_right: OptionButton
var _prop_spacing_field: DragNumber
var _prop_offset_field: DragNumber
var _prop_range_field: DragNumber
var _prop_margin_start_field: DragNumber
var _prop_margin_end_field: DragNumber

# @AI:VAR props re-entry guard: programmatic set_value/select must not reach prop_settings_changed
var _prop_sync := false

# @AI:VAR true while the selected edge carries its own override: drives the restore button
var _prop_edge_has_override := false

# @AI:VAR single inspector card: one tab set swaps road/junction pages
var _prop_card: HudCard
var _selection_mode := SelectionMode.NONE
var _tab_buttons: Dictionary[int, Button] = {}
var _tab_pages: Dictionary[int, VBoxContainer] = {}
var _tab_current := -1
# @AI:VAR marking page wraps both lists: road slots follow a road, junction rows a node
var _road_marking_section: VBoxContainer
var _junction_marking_section: VBoxContainer
var _arm_all_button: Button
var _arm_none_button: Button
var _junction_arms_box: VBoxContainer
var _junction_hint: Label
var _curve_reset: Button
var _crosswalk_check: CheckBox
var _lights_check: CheckBox
var _transition_median_check: CheckBox
# @AI:VAR manual median pairing rows: one dropdown per median run of a transition node
var _transition_pair_box: VBoxContainer
var _transition_pair_rows: Array[OptionButton] = []
var _transition_pair_entries: Array[MedianPairEntry] = []
var _info: Label

# @AI:VAR arm rows mirror the selected junction; checked edge ids drive 3D gizmos
var _arm_rows: Dictionary[int, JunctionArmRow] = {}
var _arm_edges: PackedInt32Array = []
var _arm_checked: PackedInt32Array = []

# @AI:VAR lane mirror of the selected edge; owned copy so UI edits are local until emitted
var _lanes: Array[Lane] = []
var _lane_speeds: PackedInt32Array = []
var _selected_lane := -1
var _road_width := RoadEdge.DEFAULT_WIDTH
var _lane_buttons_box: VBoxContainer
var _lane_buttons: Array[Button] = []
# @AI:VAR per-row arrow dropdown: parallel to _lane_buttons, one entry per lane
var _lane_row_arrow_buttons: Array[OptionButton] = []
# @AI:VAR per-row delete x buttons, parallel to _lane_buttons
var _lane_row_remove_buttons: Array[Button] = []
var _lane_scroll: ScrollContainer
var _lane_props: VBoxContainer
var _lane_hint: Label
var _lane_total: Label
# @AI:VAR fixed top row: derived bike-lane width + travel direction per side
var _bike_left_label: Label
var _bike_right_label: Label
# @AI:VAR bike strip stop-line retreat per side: derived lanes, so the value lives on the edge
var _bike_setback_left: DragNumber
var _bike_setback_right: DragNumber
var _bike_setback_l := 0.0
var _bike_setback_r := 0.0
var _lane_dir: OptionButton
var _lane_width: DragNumber
var _lane_kind: OptionButton
var _lane_speed: DragNumber
var _lane_setback: DragNumber
# @AI:VAR guidance arrow shape + size override per lane, AUTO resolves by speed
var _lane_arrow: OptionButton
var _lane_arrow_size: OptionButton
var _lane_speed_single_button: LockButton
var _lane_speed_single := false
var _lane_add: Button
var _lane_add_median: Button
# @AI:VAR full-row mirror button: flips the lane order and every travel direction
var _lane_reverse: Button
# @AI:VAR insert position toggle group: default 下方
var _lane_insert_buttons: Array[Button] = []
var _lane_insert_pos := InsertPos.BELOW

# @AI:VAR marking editor: slots depend on lane count, rows rebuilt when it changes
var _marking_box: VBoxContainer
var _marking_rows: Dictionary[int, OptionButton] = {}
var _marking_pattern_rows: Dictionary[int, OptionButton] = {}
var _marking_color_rows: Dictionary[int, OptionButton] = {}
# @AI:VAR grow-only row pool: slot -> container, hidden instead of freed on shape changes
var _marking_row_pool: Dictionary[int, HBoxContainer] = {}
var _marking_forms: Dictionary[int, int] = {}
var _marking_patterns: Dictionary[int, int] = {}
var _marking_colors: Dictionary[int, int] = {}
var _marking_lane_count := 0
var _marking_crosswalk_a := false
var _marking_crosswalk_b := false

# @AI:VAR line tool style, AUTO colour = white, yields to the yellow anchor tint
var _line_color := RoadEdge.MarkingColor.AUTO
var _line_pattern := RoadEdge.MarkingPattern.AUTO

# @AI:VAR junction marking editor: one row per connected-edge slot, key = "edge:slot"
var _junction_marking_box: VBoxContainer
var _junction_marking_rows: Dictionary[String, OptionButton] = {}
var _junction_marking_pattern_rows: Dictionary[String, OptionButton] = {}
var _junction_marking_color_rows: Dictionary[String, OptionButton] = {}
var _junction_marking_keys: Array[String] = []
var _hover_junction_marking := ""

# @AI:VAR clear-all row: countdown confirm, visible only while the node has clearable rows
var _junction_markings_clear: SaveConfirmButton

# @AI:VAR crosswalk editor: one row per junction arm, key = "x:edge:slot"
var _crosswalk_section: VBoxContainer
var _crosswalk_box: GridContainer
var _crosswalk_length_rows: Dictionary[String, DragNumber] = {}
var _crosswalk_color_rows: Dictionary[String, OptionButton] = {}
var _crosswalk_rows: Dictionary[String, Control] = {}
var _crosswalk_keys: Array[String] = []

# @AI:VAR junction auto spec: key -> resolved AUTO spec, x=form y=color z=pattern
var _junction_auto_specs: Dictionary[String, Vector3i] = {}


# @AI:BLOCK tags=widget,factory
# @AI:FN widget factory: labels never eat mouse so clicks pass to 3D viewport
func _label(text: String, size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


# @AI:FN option factories ; one source for labels + spec tooltips, index == MarkingForm
func _fill_marking_form_option(option: OptionButton) -> void:
	for form in RoadEdge.MARKING_FORM_COUNT:
		option.add_item(MARKING_FORM_LABELS[form])
		option.set_item_tooltip(form, MARKING_FORM_HINTS[form])


# @AI:FN option factories ; index == MarkingColor
func _fill_marking_color_option(option: OptionButton) -> void:
	for color in RoadEdge.MARKING_COLOR_COUNT:
		option.add_item(MARKING_COLOR_LABELS[color])


# @AI:FN option factories ; index == MarkingPattern, single/double/mixed over every form
func _fill_marking_pattern_option(option: OptionButton) -> void:
	for pattern in RoadEdge.MARKING_PATTERN_COUNT:
		option.add_item(MARKING_PATTERN_LABELS[pattern])
		option.set_item_tooltip(pattern, MARKING_PATTERN_HINTS[pattern])


# @AI:FN factory for the tool buttons; toggle+grow so they split width evenly
# @AI:WHY shortcut lives in the tooltip: the 448px toolbar cannot fit two-line labels
func _tool_button(parent: Container, text: String, group: ButtonGroup, tip: String) -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = tip
	button.toggle_mode = true
	button.button_group = group
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.custom_minimum_size = Vector2(0.0, CONTROL_HEIGHT)
	parent.add_child(button)
	return button


# @AI:FN <=hud.gd:_ready ; full-width tool strip, two rows total instead of one row per group
func _tool_strip(parent: VBoxContainer) -> HBoxContainer:
	var strip := HBoxContainer.new()
	strip.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	parent.add_child(strip)
	return strip


# @AI:FN <=_section_header, _card_header ; 3px accent bar marking a card or section title
func _accent_bar(height: float) -> ColorRect:
	var bar := ColorRect.new()
	bar.color = COLOR_ACCENT
	bar.custom_minimum_size = Vector2(3.0, height)
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return bar


# @AI:FN <=_ready ; accent bar + title row shared by every card section
func _section_header(title: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	row.add_child(_accent_bar(12.0))
	row.add_child(_label(title, FONT_SECTION, COLOR_SUBTITLE))
	return row


# @AI:FN <=_section_header ; adds the header row to a card body
func _section(parent: VBoxContainer, title: String) -> void:
	parent.add_child(_section_header(title))


# @AI:FN <=hud.gd road/junction sections ; header toggles its own body, expanded by default
# @AI:WHY extra: the lane section shows the lane total inside its header
func _collapsible_section(parent: VBoxContainer, title: String, extra: Label = null, expanded := true) -> VBoxContainer:
	var header := _section_header(title)
	for child in header.get_children():
		(child as Control).mouse_filter = Control.MOUSE_FILTER_IGNORE
	if extra != null:
		extra.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		extra.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		extra.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		extra.mouse_filter = Control.MOUSE_FILTER_IGNORE
		header.add_child(extra)
	else:
		var spacer := Control.new()
		spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		header.add_child(spacer)
	var arrow := CollapseArrow.new()
	arrow.tint = COLOR_MUTED
	header.add_child(arrow)
	header.mouse_filter = Control.MOUSE_FILTER_STOP
	header.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	parent.add_child(header)
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	body.visible = expanded
	parent.add_child(body)
	arrow.set_expanded(expanded)
	header.gui_input.connect(_on_collapsible_header_input.bind(body, arrow))
	return body


# @AI:FN <=collapsible header gui_input ; left press folds or unfolds the body
func _on_collapsible_header_input(event: InputEvent, body: VBoxContainer, arrow: CollapseArrow) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index == MOUSE_BUTTON_LEFT and button.pressed:
		body.visible = not body.visible
		arrow.set_expanded(body.visible)



# @AI:BLOCK tags=card,header,drag,collapse,persist
# @AI:FN <=hud.gd:_ready ; shared card chrome, returns the inner content VBox
func _card(stack: Control, style: StyleBoxFlat, id: String, title: String) -> VBoxContainer:
	return _card_panel(stack, style, id, title).content


# @AI:FN <=_ready ; card = header + scrollable body, position seeded from its column
# @AI:WHY column index seeds the offset: card 1 left, card 2 middle, card 3 right
# @AI:WHY wrapped in a ScrollContainer: a tall card scrolls instead of leaving the screen
func _card_panel(stack: Control, style: StyleBoxFlat, id: String, title: String) -> HudCard:
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(PANEL_WIDTH, 0.0)
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.add_theme_stylebox_override("panel", style)
	stack.add_child(panel)
	var column := stack.get_child_count() - 1
	var origin := STACK_OFFSET + Vector2(0.0, HUD_TOP_INSET)
	panel.position = origin + Vector2(PANEL_WIDTH + PANEL_COLUMN_GAP, 0.0) * float(column)

	var card := HudCard.new()
	card.id = id
	card.panel = panel
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", CARD_SEPARATION)
	panel.add_child(body)

	card.header = _card_header(title)
	body.add_child(card.header)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scroll.follow_focus = true
	scroll.mouse_filter = Control.MOUSE_FILTER_PASS
	body.add_child(scroll)
	card.scroll = scroll
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", CARD_SEPARATION)
	scroll.add_child(box)
	card.content = box

	var collapse := Button.new()
	collapse.flat = true
	collapse.focus_mode = Control.FOCUS_NONE
	collapse.theme_type_variation = &"GhostButton"
	collapse.custom_minimum_size = Vector2(22.0, 22.0)
	collapse.tooltip_text = "折叠 / 展开"
	collapse.add_theme_font_size_override("font_size", FONT_SMALL)
	collapse.pressed.connect(_toggle_card_collapsed.bind(card))
	card.header.add_child(collapse)
	card.collapse_button = collapse

	_cards.append(card)
	_make_draggable(panel)
	card.header.gui_input.connect(_on_card_header_input.bind(card))
	_set_card_collapsed(card, false)
	return card


# @AI:FN <=_card_panel ; accent bar + title, header doubles as the drag strip
func _card_header(title: String) -> HBoxContainer:
	var header := HBoxContainer.new()
	header.custom_minimum_size = Vector2(0.0, CARD_HEADER_HEIGHT)
	header.mouse_filter = Control.MOUSE_FILTER_PASS
	header.add_theme_constant_override("separation", 8)
	header.add_child(_accent_bar(14.0))
	var title_label := _label(title, FONT_TITLE_SMALL, COLOR_TITLE)
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title_label)
	return header


# @AI:FN <=card header gui_input ; a short press folds the card, a drag moves it
func _on_card_header_input(event: InputEvent, card: HudCard) -> void:
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index != MOUSE_BUTTON_LEFT:
			return
		if button.pressed:
			_header_card = card
			_header_press = button.global_position
			_header_moved = false
			return
		if _header_card == card:
			var clicked := not _header_moved and button.global_position.distance_to(_header_press) <= CARD_CLICK_SLOP
			_header_card = null
			if clicked:
				_toggle_card_collapsed(card)
		return
	if event is InputEventMouseMotion and _header_card == card:
		var motion := event as InputEventMouseMotion
		if (motion.button_mask & MOUSE_BUTTON_MASK_LEFT) == 0:
			return
		if motion.global_position.distance_to(_header_press) > CARD_CLICK_SLOP:
			_header_moved = true


# @AI:FN <=header click, collapse arrow ; fold + persist
func _toggle_card_collapsed(card: HudCard) -> void:
	_set_card_collapsed(card, not card.collapsed)
	_save_layout()


# @AI:FN <=_toggle_card_collapsed, _load_layout, reset_layout ; arrow + body visibility
func _set_card_collapsed(card: HudCard, folded: bool) -> void:
	card.collapsed = folded
	card.scroll.visible = not folded
	if card.collapse_button != null:
		card.collapse_button.text = "▸" if folded else "▾"
	_update_card_scrolls()


# @AI:BLOCK tags=tab,inspector
# @AI:FN <=hud.gd inspector card ; horizontal tab bar, one toggle per Tab id
func _make_tabs(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", TAB_SEPARATION)
	parent.add_child(row)
	var group := ButtonGroup.new()
	for tab_id in TAB_LABELS.size():
		var button := Button.new()
		button.text = TAB_LABELS[tab_id]
		button.toggle_mode = true
		button.button_group = group
		button.focus_mode = Control.FOCUS_NONE
		button.theme_type_variation = &"TabButton"
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.custom_minimum_size = Vector2(0.0, TAB_HEIGHT)
		button.add_theme_font_size_override("font_size", FONT_SMALL)
		row.add_child(button)
		button.pressed.connect(_switch_tab.bind(tab_id))
		_tab_buttons[tab_id] = button


# @AI:FN <=hud.gd inspector card ; page body for one tab, hidden until switched in
func _tab_page(parent: VBoxContainer, tab_id: int) -> VBoxContainer:
	var page := VBoxContainer.new()
	page.add_theme_constant_override("separation", CARD_SEPARATION)
	page.visible = false
	parent.add_child(page)
	_tab_pages[tab_id] = page
	return page


# @AI:FN <=tab press, set_selection_mode, open_marking_popup ; swap the visible page
func _switch_tab(tab_id: int) -> void:
	if not _tab_pages.has(tab_id):
		return
	_tab_current = tab_id
	for id in _tab_pages:
		_tab_pages[id].visible = id == tab_id
	for id in _tab_buttons:
		_tab_buttons[id].set_pressed_no_signal(id == tab_id)
	_update_card_scrolls()


# @AI:FN <=set_selection_mode ; tabs follow the selection type, marking and props pages are shared
# @AI:WHY props on junction: transition seams and junction sidewalks carry their own prop override
func _rebuild_tabs(mode: int) -> void:
	if mode == SelectionMode.NONE:
		return
	var wanted: Array[int] = []
	if mode == SelectionMode.ROAD:
		wanted = [Tab.SURFACE, Tab.MARKINGS, Tab.PROPS, Tab.PRESETS]
	elif mode == SelectionMode.JUNCTION:
		wanted = [Tab.JUNCTION, Tab.MARKINGS, Tab.PROPS]
	for id in _tab_buttons:
		_tab_buttons[id].visible = wanted.has(id)
	if _road_marking_section != null:
		_road_marking_section.visible = mode == SelectionMode.ROAD
	if _junction_marking_section != null:
		_junction_marking_section.visible = mode == SelectionMode.JUNCTION
	if not wanted.has(_tab_current):
		_switch_tab(Tab.SURFACE if mode == SelectionMode.ROAD else Tab.JUNCTION)


# @AI:FN <=arm 全选/清空 buttons ; one emit for the whole arm set
func _on_arm_select_all(on: bool) -> void:
	if _is_syncing:
		return
	_arm_checked.clear()
	for edge_id in _arm_edges:
		var row: JunctionArmRow = _arm_rows.get(edge_id)
		if row == null:
			continue
		row.check.set_pressed_no_signal(on)
		if on:
			_arm_checked.append(edge_id)
	junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=_update_card_scrolls end, reset button ; restore saved drag positions + folded states
func _load_layout() -> void:
	var config := ConfigFile.new()
	if config.load(LAYOUT_PATH) != OK:
		return
	for card in _cards:
		if not config.has_section(card.id):
			continue
		card.panel.position = Vector2(
			float(config.get_value(card.id, "x", card.panel.position.x)),
			float(config.get_value(card.id, "y", card.panel.position.y)))
		_set_card_collapsed(card, bool(config.get_value(card.id, "collapsed", false)))
		_clamp_panel(card.panel)
	# @AI:WHY no rescale here: _ready calls _update_hud_scale right after, avoiding a double layout
	_set_ui_scale_percent(float(config.get_value(LAYOUT_DISPLAY_SECTION, "ui_scale", UI_SCALE_PERCENT_DEFAULT)))
	set_status_visible(bool(config.get_value(LAYOUT_DISPLAY_SECTION, "status_visible", true)))


# @AI:FN <=drag release, collapse toggle, ui scale drag end ; write positions + folded flags
func _save_layout() -> void:
	var config := ConfigFile.new()
	for card in _cards:
		config.set_value(card.id, "x", card.panel.position.x)
		config.set_value(card.id, "y", card.panel.position.y)
		config.set_value(card.id, "collapsed", card.collapsed)
	config.set_value(LAYOUT_DISPLAY_SECTION, "ui_scale", _ui_scale_percent)
	config.set_value(LAYOUT_DISPLAY_SECTION, "status_visible", _status_visible)
	config.save(LAYOUT_PATH)


# @AI:FN <=hud.gd reset button ; back to default columns, everything expanded
func reset_layout() -> void:
	_header_card = null
	_drag_panel = null
	_header_moved = false
	var origin := STACK_OFFSET + Vector2(0.0, HUD_TOP_INSET)
	for i in _cards.size():
		var card := _cards[i]
		card.panel.position = origin + Vector2(PANEL_WIDTH + PANEL_COLUMN_GAP, 0.0) * float(i)
		_set_card_collapsed(card, false)
	_save_layout()


# @AI:BLOCK tags=props,tree,settings
# @AI:FN <=main_ui.gd:_on_prop_settings_changed ; selected edge/node draft copy, null when nothing is bound
func get_prop_edge_settings() -> SidewalkPropSettings:
	if _prop_edge_settings == null:
		return null
	return _prop_edge_settings.copy()


# @AI:FN <=main_ui.gd:_update_info,_on_prop_override_clear_requested ; rebind the props tab
# @AI:WHY no global scope: the inspector edits one edge or node, defaults only seed a fresh draft
func set_prop_context(override: SidewalkPropSettings, has_edge: bool) -> void:
	if not has_edge:
		_prop_edge_settings = null
		_prop_edge_has_override = false
	elif override != null:
		_prop_edge_settings = override.copy()
		_prop_edge_has_override = true
	else:
		_prop_edge_settings = prop_settings.copy()
		_prop_edge_has_override = false
	_refresh_prop_controls()


# @AI:FN <=props handlers ; the selected edge/node draft, defaults when nothing is bound
func _prop_target() -> SidewalkPropSettings:
	if _prop_edge_settings != null:
		return _prop_edge_settings
	return prop_settings


# @AI:FN <=set_prop_context ; silent widget mirror
# @AI:INVARIANT runs under _prop_sync: no widget write may reach prop_settings_changed
func _refresh_prop_controls() -> void:
	if _prop_enabled_check == null:
		return
	var settings := _prop_target()
	_prop_sync = true
	_prop_enabled_check.set_pressed_no_signal(settings.enabled)
	_prop_species_left.select(settings.left.species)
	_prop_species_right.select(settings.right.species)
	_prop_spacing_field.set_value(settings.spacing_m)
	_prop_offset_field.set_value(settings.lateral_offset_m)
	_prop_range_field.set_value(settings.lateral_range_m)
	_prop_margin_start_field.set_value(settings.margin_start_m)
	_prop_margin_end_field.set_value(settings.margin_end_m)
	if _prop_edge_clear_button != null:
		_prop_edge_clear_button.visible = _prop_edge_has_override
	_prop_sync = false


# @AI:FN <=_card_panel ; drag a card by its own background
# @AI:WHY children stop their own input: sliders, buttons and scroll never start a drag
func _make_draggable(panel: Control) -> void:
	panel.gui_input.connect(_on_panel_gui_input.bind(panel))


# @AI:FN <=panel gui_input ; relative motion moves the card, release saves layout
# @AI:HAZARD PASS children forward their press: a stale drag made the card follow the mouse
func _on_panel_gui_input(event: InputEvent, panel: Control) -> void:
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index != MOUSE_BUTTON_LEFT:
			return
		if button.pressed:
			var hovered := get_viewport().gui_get_hovered_control()
			# @AI:WHY interactive child owns the click: dragging from it would hijack dropdowns
			if hovered != null and hovered != panel and panel.is_ancestor_of(hovered) and _is_interactive(hovered):
				return
			_release_input_focus()
			_drag_panel = panel
		else:
			var dragged := _drag_panel == panel
			_drag_panel = null
			_header_card = null
			if dragged:
				_save_layout()
		get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseMotion and _drag_panel == panel:
		var motion := event as InputEventMouseMotion
		# @AI:WHY release may land outside the card (dropdown popup): lost button releases the drag
		if (motion.button_mask & MOUSE_BUTTON_MASK_LEFT) == 0:
			_drag_panel = null
			return
		# @AI:WHY fast header drags leave the strip: distance is tracked here too
		if _header_card != null and motion.global_position.distance_to(_header_press) > CARD_CLICK_SLOP:
			_header_moved = true
		# @AI:WHY relative is already layer-local: the CanvasLayer transform scales input too
		panel.position += motion.relative
		_clamp_panel(panel)
		get_viewport().set_input_as_handled()


# @AI:FN <=_on_panel_gui_input ; widgets keep their clicks, every other area drags the card
func _is_interactive(control: Control) -> bool:
	return control is BaseButton or control is Range or control is LineEdit or control is TextEdit


# @AI:FN <=_on_panel_gui_input ; keep a grab strip on screen after a drag
func _clamp_panel(panel: Control) -> void:
	var view := _hud_view_size()
	var min_pos := DRAG_KEEP_VISIBLE - Vector2(PANEL_WIDTH, panel.size.y)
	var max_pos := view - DRAG_KEEP_VISIBLE
	panel.position = panel.position.clamp(min_pos, max_pos)


# @AI:FN <=_clamp_panel, _update_hud_scale ; visible canvas area in HUD design units
# @AI:WHY computed from window pixels: content scale changes report the new visible rect late
func _hud_view_size() -> Vector2:
	return Vector2(get_window().size) / maxf(_hud_canvas_scale, 0.01)


# @AI:BLOCK tags=status.bar,hud.footer
# @AI:FN <=hud.gd:_ready ; compact top centred pill, mouse transparent so 3D stays clickable
func _make_status_bar(stack: Control) -> void:
	var panel := PanelContainer.new()
	panel.name = "StatusBar"
	panel.theme_type_variation = &"StatusPanel"
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stack.add_child(panel)
	var label := _label("", FONT_SMALL, COLOR_BODY)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size = Vector2(STATUS_TEXT_WIDTH, 0.0)
	panel.add_child(label)
	_info = label
	_status_panel = panel


# @AI:FN <=set_info, _update_hud_scale, _update_card_scrolls ; top centred, never under the build bar
func _layout_status() -> void:
	if _status_panel == null or not _status_panel.visible:
		return
	_status_panel.size = _status_panel.get_combined_minimum_size()
	var view := _hud_view_size()
	_status_panel.position = Vector2(
		(view.x - _status_panel.size.x) * 0.5,
		STACK_OFFSET.y)


# @AI:FN <=status check ; hide or show the hint pill, text updates keep flowing
func set_status_visible(on: bool) -> void:
	_status_visible = on
	if _status_panel != null:
		_status_panel.visible = on
	if _status_check != null:
		_status_check.set_pressed_no_signal(on)
	if on:
		_layout_status()


# @AI:BLOCK tags=radial.wheel,api
# @AI:FN <=main.gd right press ; centre the wheel on the press point
func radial_open(view_pos: Vector2) -> void:
	if radial_menu != null:
		radial_menu.open(view_pos)


# @AI:FN <=main.gd right motion ; highlight the slot under the cursor
func radial_move(view_pos: Vector2) -> void:
	if radial_menu != null:
		radial_menu.set_cursor(view_pos)


# @AI:FN <=main.gd right release ; hide the wheel
func radial_close() -> void:
	if radial_menu != null:
		radial_menu.close()


# @AI:FN <=main.gd right release ; action id of the current ring state, NONE when nothing armed
func radial_action() -> int:
	if radial_menu == null:
		return RoadRadialMenu.Action.NONE
	return radial_menu.current_action()



# @AI:BLOCK tags=hud.pick,float.button
# @AI:FN <=hud.gd:_ready ; round eyedropper entry, bottom left, mouse opaque
# @AI:WHY parent is root not stack: the entry must survive the Tab hide
# @AI:WHY position not anchors: the layer is scaled, only design space positions stay correct
func _make_eyedropper_button(root: Control) -> void:
	var button := EyedropperButton.new()
	button.name = "EyedropperButton"
	button.tooltip_text = "吸管 · 吸取道路参数\n吸取后自动进入建造模式"
	button.custom_minimum_size = Vector2(EYEDROPPER_SIZE, EYEDROPPER_SIZE)
	button.size = Vector2(EYEDROPPER_SIZE, EYEDROPPER_SIZE)
	root.add_child(button)
	button.toggled.connect(_on_eyedropper_toggled)
	_eyedropper_button = button
	_layout_eyedropper()


# @AI:FN <=_make_eyedropper_button, _update_hud_scale ; anchor the button to the design bottom left
func _layout_eyedropper() -> void:
	if _eyedropper_button == null:
		return
	var view := _hud_view_size()
	_eyedropper_button.position = Vector2(
		EYEDROPPER_MARGIN,
		view.y - EYEDROPPER_MARGIN - EYEDROPPER_SIZE)


# @AI:FN <=eyedropper_button.toggled ; on = absorb mode, off = back to select
func _on_eyedropper_toggled(on: bool) -> void:
	_emit_tool(Tool.EYEDROPPER if on else Tool.SELECT)


# @AI:BLOCK tags=build.bar,mount,layout
# @AI:FN <=hud.gd:_ready ; bottom docked bar, hidden until the build tool is picked
# @AI:WHY own class: mode/constraint/preset rows must not crowd the inspector card
func _make_build_bar(parent: Control) -> void:
	if parent == null:
		return
	_build_bar = RoadBuildBar.new()
	parent.add_child(_build_bar)
	_build_bar.mode_changed.connect(func(mode: int): build_mode_changed.emit(mode))
	_build_bar.constraint_toggled.connect(func(kind: int, on: bool):
		build_constraint_toggled.emit(kind, on)
		# @AI:WHY deferred: the field row appears after this signal, the bar height changes
		call_deferred("_layout_build_bar"))
	_build_bar.constraint_value_changed.connect(func(kind: int, value: float): build_constraint_value_changed.emit(kind, value))
	_build_bar.preset_selected.connect(func(preset_id: String): road_preset_selected.emit(preset_id))
	_build_bar.preset_save_requested.connect(func(): road_preset_save_requested.emit())
	_build_bar.preserve_curves_toggled.connect(func(on: bool): preserve_curves_toggled.emit(on))
	_build_bar.visible = false
	_layout_build_bar()


# @AI:FN <=_update_hud_scale, _make_build_bar ; keep the bar centred above the status pill
func _layout_build_bar() -> void:
	if _build_bar == null:
		return
	var view := _hud_view_size()
	_build_bar.fit_width(view.x)
	_build_bar.size = _build_bar.get_combined_minimum_size()
	_build_bar.position = Vector2(
		(view.x - _build_bar.size.x) * 0.5,
		view.y - _build_bar.size.y - BUILD_BAR_BOTTOM)


# @AI:FN <=main_ui.gd:_update_info ; mirror the active mode without echoing the signal
func set_build_mode(mode: int) -> void:
	if _build_bar != null:
		_build_bar.set_mode(mode)


# @AI:FN <=main_ui.gd:_update_info ; mirror constraint switches and field visibility
func set_build_constraints(constraint: BuildConstraint) -> void:
	if _build_bar != null:
		_build_bar.set_constraints(constraint)


# @AI:FN <=main.gd:_on_preserve_curves_toggled ; mirror the curve protection switch
func set_preserve_curves(on: bool) -> void:
	if _build_bar != null:
		_build_bar.set_preserve_curves(on)


# @AI:FN <=main.gd:_find_preset ; live preset list owned by the bar
func build_presets() -> Array[RoadPreset]:
	if _build_bar == null:
		return []
	return _build_bar.presets()


# @AI:FN <=main.gd:_on_road_preset_save_requested ; persist a new card and refresh the replace list
func add_build_preset(preset: RoadPreset) -> void:
	if _build_bar == null:
		return
	_build_bar.add_preset(preset)
	_fill_replace_presets()


# @AI:FN <=hud.gd:_ready, add_build_preset ; replace dropdown mirrors the same preset rows
func _fill_replace_presets() -> void:
	if _replace_option == null or _build_bar == null:
		return
	_replace_option.clear()
	_replace_ids.clear()
	for preset in _build_bar.presets():
		_replace_option.add_item(preset.name)
		_replace_ids.append(preset.id)


# @AI:FN <=replace check ; arms the click/box replacement flow
func _on_replace_toggled(on: bool) -> void:
	if _is_syncing:
		return
	replace_mode_toggled.emit(on)


# @AI:FN <=replace dropdown ; index -> stable preset id
func _on_replace_preset_selected(index: int) -> void:
	if _is_syncing or index < 0 or index >= _replace_ids.size():
		return
	replace_preset_selected.emit(_replace_ids[index])


# @AI:FN <=keep width check
func _on_replace_keep_width_toggled(on: bool) -> void:
	if _is_syncing:
		return
	replace_keep_width_toggled.emit(on)


# @AI:FN <=main.gd:_on_replace_mode_toggled ; mirror the check without an echo
func set_replace_mode(on: bool) -> void:
	if _replace_check == null:
		return
	_replace_check.set_pressed_no_signal(on)


# @AI:FN <=hud.gd:set_info ; brief accent flash so status changes are noticed
func _pulse_status() -> void:
	if _status_panel == null or not _status_panel.visible:
		return
	if _status_tween != null and _status_tween.is_valid():
		_status_tween.kill()
	_status_panel.modulate = COLOR_ACCENT_HOVER
	_status_tween = create_tween()
	_status_tween.tween_property(_status_panel, "modulate", Color.WHITE, STATUS_FLASH_TIME)


# @AI:BLOCK tags=responsive,scale,hide
# @AI:FN <=window size_changed, _ready, _on_ui_scale_changed ; canvas scale = fit x user percent
# @AI:WHY content scale: node scale blurs fonts and icons, the window content transform keeps
# every glyph rasterized at its final pixel size; the 2560x1440 fit is the ceiling
func _update_hud_scale() -> void:
	var window := get_window()
	var pixels := Vector2(window.size)
	var fit := minf(pixels.x / HUD_REF_SIZE.x, pixels.y / HUD_REF_SIZE.y)
	var ceiling := minf(HUD_BASE_RESOLUTION.x / HUD_REF_SIZE.x, HUD_BASE_RESOLUTION.y / HUD_REF_SIZE.y)
	var target := clampf(minf(fit, ceiling) * (_ui_scale_percent / 100.0), HUD_SCALE_MIN, HUD_SCALE_MAX)
	var factor := clampf(target / maxf(fit, 0.001), 0.05, 8.0)
	_hud_canvas_scale = fit * factor
	# @AI:WHY guard: writing an equal value still re-emits size_changed and would loop
	if window.content_scale_size != Vector2i(HUD_REF_SIZE):
		window.content_scale_size = Vector2i(HUD_REF_SIZE)
	if not is_equal_approx(window.content_scale_factor, factor):
		window.content_scale_factor = factor
	_update_card_scrolls()
	for card in _cards:
		_clamp_panel(card.panel)
	_layout_status()
	_layout_eyedropper()
	_layout_build_bar()


# @AI:FN <=_load_layout, ui scale dropdown ; clamp + mirror the percent into the dropdown
func _set_ui_scale_percent(percent: float) -> void:
	_ui_scale_percent = clampf(percent, UI_SCALE_OPTIONS[0], UI_SCALE_OPTIONS[UI_SCALE_OPTIONS.size() - 1])
	var best := 0
	for i in UI_SCALE_OPTIONS.size():
		if absf(UI_SCALE_OPTIONS[i] - _ui_scale_percent) < absf(UI_SCALE_OPTIONS[best] - _ui_scale_percent):
			best = i
	_ui_scale_percent = UI_SCALE_OPTIONS[best]
	if _ui_scale_option != null:
		_ui_scale_option.select(best)


# @AI:FN <=ui scale dropdown ; keep every card on its physical spot while the canvas grows
# @AI:WHY ratio: card offsets are design units, a zoom step shrinks the design space by the same ratio
func _scale_card_positions(ratio: float) -> void:
	for card in _cards:
		card.panel.position *= ratio


# @AI:FN engine loop ; re-fit cards only when their content minimum actually changed
func _process(_delta: float) -> void:
	var total := Vector2.ZERO
	for card in _cards:
		total += card.content.get_combined_minimum_size()
	if total == _last_content_size:
		return
	_last_content_size = total
	_update_card_scrolls()


# @AI:FN <=_update_hud_scale, _process ; card height = content, capped above the status bar
func _update_card_scrolls() -> void:
	var limit := maxf(_hud_view_size().y - STACK_OFFSET.y * 2.0 - HUD_TOP_INSET - STATUS_RESERVE, 160.0)
	for card in _cards:
		var height := card.content.get_combined_minimum_size().y
		card.scroll.custom_minimum_size.y = 0.0 if card.collapsed else minf(height, limit)
		card.panel.size = card.panel.get_combined_minimum_size()
	_layout_status()


# @AI:FN <=_hide_button ; collapse every card into the edge strip and back
func _toggle_hud_hidden() -> void:
	_set_hud_hidden(not _hud_hidden)


# @AI:FN <=_toggle_hud_hidden, Tab ; hidden state keeps one slim restore button at the left edge
func _set_hud_hidden(hidden: bool) -> void:
	_hud_hidden = hidden
	if _stack != null:
		_stack.visible = not hidden
	if _popup != null:
		_popup.visible = false
	if _hide_button == null:
		return
	_hide_button.text = "显" if hidden else "隐藏"
	_hide_button.custom_minimum_size = HIDE_STRIP_SIZE if hidden else HIDE_BUTTON_SIZE
	_hide_button.size = HIDE_STRIP_SIZE if hidden else HIDE_BUTTON_SIZE
	_hide_button.position = HIDE_STRIP_POSITION if hidden else STACK_OFFSET
	_hide_button.modulate = Color(1.0, 1.0, 1.0, 0.55) if hidden else Color.WHITE


# @AI:FN <=width row lock button ; locked disables typing and dragging the width field
func _on_lane_width_lock_toggled(pressed: bool) -> void:
	_lane_width_locked = pressed
	if pressed:
		_release_input_focus()
	_width_field.editable = not pressed


# @AI:FN <=main_base.gd lane ops ; true = road width follows lane total deltas
func is_lane_width_locked() -> bool:
	return _lane_width_locked


# @AI:FN engine key filter ; Tab toggles the whole HUD without touching 3D tools
func _unhandled_key_input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if key.pressed and not key.echo and key.keycode == KEY_TAB:
		_toggle_hud_hidden()
		get_viewport().set_input_as_handled()


# @AI:FN <=panel press, 3D click ; leave text edit mode when clicking HUD blank space
func _release_input_focus() -> void:
	var focused := get_viewport().gui_get_focus_owner()
	if focused is LineEdit:
		focused.release_focus()


# @AI:FN engine ; clicks that miss every HUD control also commit an active input field
func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index == MOUSE_BUTTON_LEFT and button.pressed:
		_release_input_focus()


# @AI:FN <=_number_row, sidewalk row ; configured drag-number field, no parent row
func _make_number_field(min_v: float, max_v: float, step_v: float, value: float, decimals: int, show_plus := false, clamp_range := true) -> DragNumber:
	var field := DragNumber.new()
	field.min_value = min_v
	field.max_value = max_v
	field.step = step_v
	field.decimals = decimals
	field.show_plus = show_plus
	field.clamp_enabled = clamp_range
	field.custom_minimum_size = Vector2(NUMBER_FIELD_WIDTH, CONTROL_HEIGHT - 8.0)
	field.tooltip_text = "直接输入数值\n按住左键左右拖动可调整"
	field.set_value(value)
	return field


# @AI:FN <=_ready x5 ; label + drag-number field + unit, replaces the old slider row
func _number_row(parent: VBoxContainer, title: String, min_v: float, max_v: float, step_v: float, value: float, decimals: int, show_plus := false, clamp_range := true) -> DragNumber:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", CARD_SEPARATION)
	parent.add_child(row)
	var title_label := _label(title, FONT_ROW, COLOR_ROW_LABEL)
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(title_label)
	var field := _make_number_field(min_v, max_v, step_v, value, decimals, show_plus, clamp_range)
	row.add_child(field)
	var unit := _label("m", FONT_SMALL, COLOR_MUTED)
	unit.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(unit)
	return field


# @AI:FN <=line curve sliders ; double click on a slider track restores its default value
func _bind_slider_reset(slider: HSlider, default_value: float) -> void:
	slider.gui_input.connect(_on_slider_gui_input.bind(slider, default_value))


# @AI:FN <=slider gui_input ; reset is silent beyond value_changed, callers already react
func _on_slider_gui_input(event: InputEvent, slider: HSlider, default_value: float) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index == MOUSE_BUTTON_LEFT and button.pressed and button.double_click:
		slider.value = default_value
		get_viewport().set_input_as_handled()


# @AI:FN <=_make_arm_row ; compact spinbox for arm lateral/slide edits
func _mini_spin(parent: HBoxContainer, min_v: float, max_v: float, value: float) -> SpinBox:
	var spin := SpinBox.new()
	spin.min_value = min_v
	spin.max_value = max_v
	spin.step = ARM_SPIN_STEP
	spin.value = value
	spin.suffix = "m"
	spin.custom_minimum_size = Vector2(ARM_SPIN_WIDTH, 0.0)
	parent.add_child(spin)
	return spin



# @AI:BLOCK tags=arm.row,slider,arm.check
# @AI:FN <=set_junction_arms ; one row per incident edge: check + name + lateral/slide
func _make_arm_row(arm: JunctionArm) -> JunctionArmRow:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	_junction_arms_box.add_child(row)
	var check := CheckBox.new()
	check.custom_minimum_size = Vector2(ARM_CHECK_WIDTH, 0.0)
	check.button_pressed = _arm_checked.has(arm.edge_id)
	row.add_child(check)
	var title := _label(arm.label, FONT_SECTION, COLOR_ROW_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	row.add_child(title)
	row.add_child(_label("横", FONT_SMALL, COLOR_MUTED))
	var lateral := _mini_spin(row, -ARM_LATERAL_LIMIT, ARM_LATERAL_LIMIT, arm.lateral)
	row.add_child(_label("退", FONT_SMALL, COLOR_MUTED))
	var slide := _mini_spin(row, 0.0, ARM_SLIDE_LIMIT, arm.slide)
	check.toggled.connect(_on_arm_toggled.bind(arm.edge_id))
	lateral.value_changed.connect(_on_arm_spin.bind(arm.edge_id))
	slide.value_changed.connect(_on_arm_spin.bind(arm.edge_id))
	return JunctionArmRow.new(check, lateral, slide, arm.at_b)



# @AI:BLOCK tags=tool,toolbar
# @AI:FN <=_emit_tool, set_tool ; single writer of button/checkbox state
func _sync_tool_visuals(tool: int) -> void:
	_build_button.button_pressed = tool == Tool.BUILD
	_select_button.button_pressed = tool == Tool.SELECT
	_delete_button.button_pressed = tool == Tool.DELETE
	_split_button.button_pressed = tool == Tool.SPLIT
	_cross_button.button_pressed = tool == Tool.CROSS
	_line_button.button_pressed = tool == Tool.LINE
	_merge_button.button_pressed = tool == Tool.MERGE
	if _eyedropper_button != null:
		_eyedropper_button.set_pressed_no_signal(tool == Tool.EYEDROPPER)
	_auto_junction_check.visible = tool == Tool.BUILD
	_line_options_box.visible = tool == Tool.LINE
	if _build_bar != null:
		_build_bar.visible = tool == Tool.BUILD


# @AI:FN tool button callback -> main.gd:_on_tool_changed ; suppressed while syncing
func _emit_tool(tool: int) -> void:
	if _is_syncing:
		return
	_sync_tool_visuals(tool)
	tool_changed.emit(tool)



# @AI:BLOCK tags=signal,handlers
# @AI:FN <=left sidewalk field ; emit gated, the field already shows the value
func _on_sidewalk_left_slider(value: float) -> void:
	if _is_syncing:
		return
	sidewalk_left_changed.emit(value)


# @AI:FN <=right sidewalk field ; emit gated, the field already shows the value
func _on_sidewalk_right_slider(value: float) -> void:
	if _is_syncing:
		return
	sidewalk_right_changed.emit(value)


# @AI:FN <=stop solid field ; emit gated, the field already shows the value
func _on_stop_solid_slider(value: float) -> void:
	if _is_syncing:
		return
	stop_solid_changed.emit(value)


# @AI:FN <=lane offset field ; emit gated, the field already shows the value
func _on_lane_offset_slider(value: float) -> void:
	if _is_syncing:
		return
	lane_offset_changed.emit(value)


# @AI:FN <=marking OptionButton ; main.gd writes the override into RoadEdge
func _on_marking_form_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_marking_forms[slot] = index
	marking_form_changed.emit(slot, index)


# @AI:FN <=marking pattern OptionButton ; index == RoadEdge.MarkingPattern
func _on_marking_pattern_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_marking_patterns[slot] = index
	marking_pattern_changed.emit(slot, index)


# @AI:FN <=marking colour OptionButton ; index == RoadEdge.MarkingColor
func _on_marking_color_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_marking_colors[slot] = index
	marking_color_changed.emit(slot, index)


# @AI:FN <=line form OptionButton ; index == RoadEdge.MarkingForm
func _on_line_form_selected(index: int) -> void:
	if _is_syncing:
		return
	line_form_changed.emit(index)


# @AI:FN <=line pattern OptionButton ; index == RoadEdge.MarkingPattern
func _on_line_pattern_selected(index: int) -> void:
	if _is_syncing:
		return
	_line_pattern = index
	line_pattern_changed.emit(index)


# @AI:FN <=line colour OptionButton ; index == RoadEdge.MarkingColor
func _on_line_color_selected(index: int) -> void:
	if _is_syncing:
		return
	_line_color = index
	line_color_changed.emit(index)


# @AI:FN <=line curve slider ; percent of the chord used by the bezier handles
func _on_line_curve_slider(value: float) -> void:
	_line_curve_value.text = "%d %%" % int(value)
	if _is_syncing:
		return
	line_curve_changed.emit(value)


# @AI:FN <=arm CheckBox toggled ; multi-select drives which arms own a 3D gizmo
func _on_arm_toggled(on: bool, edge_id: int) -> void:
	if _is_syncing:
		return
	if on:
		if not _arm_checked.has(edge_id):
			_arm_checked.append(edge_id)
	else:
		_arm_checked.erase(edge_id)
	junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=arm SpinBox value_changed ; emits the row pair so main writes one edge end
func _on_arm_spin(_value: float, edge_id: int) -> void:
	if _is_syncing or not _arm_rows.has(edge_id):
		return
	var row := _arm_rows[edge_id]
	junction_arm_offset_changed.emit(edge_id, row.at_b, row.lateral.value, row.slide.value)


# @AI:FN <=crosswalk checkbox ; gated emit
func _on_crosswalks_toggled(on: bool) -> void:
	if _is_syncing:
		return
	crosswalks_toggled.emit(on)


# @AI:FN <=lights checkbox ; gated emit
func _on_lights_toggled(on: bool) -> void:
	if _is_syncing:
		return
	lights_toggled.emit(on)


# @AI:FN <=transition median checkbox ; gated emit
func _on_transition_median_toggled(on: bool) -> void:
	if _is_syncing:
		return
	transition_median_toggled.emit(on)


# @AI:FN <=median pairing dropdowns ; gated emit, mode values follow RoadGraph.MedianLink
func _on_transition_pair_selected(index: int, row: int) -> void:
	if _is_syncing or row < 0 or row >= _transition_pair_entries.size():
		return
	var entry := _transition_pair_entries[row]
	if index == 0:
		transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.AUTO, -1, -1)
		return
	if index == 1:
		transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.NONE, -1, -1)
		return
	var peer_index := index - 2
	if peer_index < 0 or peer_index >= entry.peers.size():
		return
	var peer := entry.peers[peer_index]
	transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.PAIR, peer.x, peer.y)


# @AI:FN <=auto junction checkbox ; gated emit
func _on_auto_junction_toggled(on: bool) -> void:
	if _is_syncing:
		return
	auto_junction_toggled.emit(on)
