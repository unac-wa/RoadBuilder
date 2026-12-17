class_name Lane
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=lane_model|deps=none|callers=road_edge.gd,road_graph.gd,hud.gd,road_mesh_builder.gd|risk=2
#@ai:tags=lane,kind,width,direction
# @AI:INVARIANT kind order is the HUD OptionButton order: MOTOR, BUS, BIKE then every median kind
# @AI:INVARIANT median kinds append after the road kinds: stored kind ints stay valid
# @AI:INVARIANT width is per-lane only; lane group layout and road width are independent
# @AI:INVARIANT arrow order is the HUD arrow OptionButton order: AUTO, NONE, single shapes, then combos

enum Kind {
	MOTOR,
	BUS,
	BIKE,
	MEDIAN_GREEN,
	MEDIAN_RAIL,
}

# @AI:VAR lane guidance arrows per GB 5768.3-2025 line 30: left/right branch share one stem
enum Arrow {
	AUTO,
	NONE,
	STRAIGHT,
	LEFT,
	RIGHT,
	LEFT_RIGHT,
	U_TURN,
	LEFT_STRAIGHT,
	RIGHT_STRAIGHT,
	LEFT_U_TURN,
	RIGHT_U_TURN,
	STRAIGHT_U_TURN,
	SLIGHT_LEFT,
	SLIGHT_RIGHT,
}

# @AI:VAR arrow size class: AUTO derives 3 m / 6 m / 9 m from the lane speed limit
enum ArrowSize {
	AUTO,
	S3,
	S4_5,
	S6,
	S9,
}

const KIND_COUNT := 5
const ARROW_COUNT := 14
const ARROW_SIZE_COUNT := 5
const ARROW_BASE_LENGTH := 3.0
const ARROW_LENGTH_SMALL := 3.0
const ARROW_LENGTH_URBAN := 4.5
const ARROW_LENGTH_WIDE := 6.0
const ARROW_LENGTH_HIGH := 9.0
const ARROW_SPEED_URBAN := 40
const ARROW_SPEED_HIGH := 100
const DEFAULT_WIDTH := 3.5
const DEFAULT_MEDIAN_WIDTH := 1.5
const SETBACK_MAX := 15.0
# @AI:VAR median width limits: a rail is always RAIL_WIDTH wide, green spans MIN..MAX
# @AI:INVARIANT HUD field, lane.from_row and RoadGraph.set_lane_kind share these three values
const ROAD_WIDTH_MIN := 2.0
const ROAD_WIDTH_MAX := 5.0
const MEDIAN_WIDTH_MIN := 0.25
const MEDIAN_WIDTH_MAX := 20.0
const RAIL_WIDTH := 0.25

# @AI:VAR kind stays int: enum assignment from stored ints must never fail
var width := DEFAULT_WIDTH
var kind: int = Kind.MOTOR
var forward := true
# @AI:VAR junction setback: manual stop-line retreat in metres, 0 = flush with the crosswalk
var setback := 0.0
# @AI:VAR guidance arrow + size override: AUTO resolves in resolve_arrow / arrow_length
var arrow: int = Arrow.AUTO
var arrow_size: int = ArrowSize.AUTO


# @AI:FN <=Lane.new call sites
func _init(p_width: float = DEFAULT_WIDTH, p_kind: int = Kind.MOTOR, p_forward: bool = true) -> void:
	width = p_width
	kind = p_kind
	forward = p_forward


# @AI:FN <=RoadGraph.add_edge, HUD lane mirror ; deep copy keeps per-edge lanes isolated
func copy() -> Lane:
	var result := Lane.new(width, kind, forward)
	result.setback = setback
	result.arrow = arrow
	result.arrow_size = arrow_size
	return result


# @AI:FN <=HUD lane buttons/option labels ; match keeps types static, labels are Chinese
static func kind_label(kind_id: int) -> String:
	match kind_id:
		Kind.BUS:
			return "公交专用道"
		Kind.BIKE:
			return "非机动车道"
		Kind.MEDIAN_GREEN:
			return "绿化带"
		Kind.MEDIAN_RAIL:
			return "护栏"
	return "机动车道"


# @AI:FN <=HUD, mesh, graph ; true for every median kind
static func is_median(kind_id: int) -> bool:
	return kind_id >= Kind.MEDIAN_GREEN and kind_id < KIND_COUNT


# @AI:FN <=HUD, graph ; clamp raw indices to a valid kind
static func clamp_kind(kind_id: int) -> int:
	return clampi(kind_id, 0, KIND_COUNT - 1)


# @AI:FN <=HUD lane width field, Lane.from_row, RoadGraph.set_lane_kind ; legal width span
# @AI:INVARIANT rail is fixed: both bounds are RAIL_WIDTH so the field reads 0.25 and locks
static func width_range(kind_id: int) -> Vector2:
	if kind_id == Kind.MEDIAN_RAIL:
		return Vector2(RAIL_WIDTH, RAIL_WIDTH)
	return Vector2(MEDIAN_WIDTH_MIN, MEDIAN_WIDTH_MAX)


# @AI:FN <=HUD lane width handler, Lane.from_row, RoadGraph.set_lane_kind ; clamp to width_range
# @AI:WHY one clamp site for HUD, graph and loader: the three must never disagree
static func edit_width(kind_id: int, value: float) -> float:
	if is_median(kind_id):
		return fit_width(kind_id, value)
	return clampf(value, ROAD_WIDTH_MIN, ROAD_WIDTH_MAX)


static func fit_width(kind_id: int, width: float) -> float:
	var limits := width_range(kind_id)
	return clampf(width, limits.x, limits.y)


# @AI:FN <=HUD lane width tooltip and clamp hint ; short legal range text
static func width_hint(kind_id: int) -> String:
	if kind_id == Kind.MEDIAN_RAIL:
		return "护栏宽度固定 %.2f m" % RAIL_WIDTH
	return "绿化带宽度范围 %.2f ~ %.2f m" % [MEDIAN_WIDTH_MIN, MEDIAN_WIDTH_MAX]


# @AI:FN <=HUD arrow dropdown ; display label per Arrow enum id
static func arrow_label(arrow_id: int) -> String:
	match arrow_id:
		Arrow.NONE:
			return "无"
		Arrow.STRAIGHT:
			return "直行"
		Arrow.LEFT:
			return "左转"
		Arrow.RIGHT:
			return "右转"
		Arrow.LEFT_RIGHT:
			return "左右转"
		Arrow.U_TURN:
			return "掉头"
		Arrow.LEFT_STRAIGHT:
			return "左转直行"
		Arrow.RIGHT_STRAIGHT:
			return "右转直行"
		Arrow.LEFT_U_TURN:
			return "左转掉头"
		Arrow.RIGHT_U_TURN:
			return "右转掉头"
		Arrow.STRAIGHT_U_TURN:
			return "直行掉头"
		Arrow.SLIGHT_LEFT:
			return "左前方"
		Arrow.SLIGHT_RIGHT:
			return "右前方"
	return "自动"


# @AI:FN <=HUD arrow size dropdown ; display label per ArrowSize enum id
static func arrow_size_label(size_id: int) -> String:
	match size_id:
		ArrowSize.S3:
			return "3m"
		ArrowSize.S4_5:
			return "4.5m"
		ArrowSize.S6:
			return "6m"
		ArrowSize.S9:
			return "9m"
	return "自动"


# @AI:FN <=HUD arrow dropdown, Lane.from_row ; clamp a raw index to a legal arrow
static func clamp_arrow(arrow_id: int) -> int:
	return clampi(arrow_id, 0, ARROW_COUNT - 1)


# @AI:FN <=HUD size dropdown, Lane.from_row ; clamp a raw index to a legal size class
static func clamp_arrow_size(size_id: int) -> int:
	return clampi(size_id, 0, ARROW_SIZE_COUNT - 1)


# @AI:FN <=mesh direction arrows ; AUTO = straight for travel lanes, NONE for medians
static func resolve_arrow(lane: Lane) -> int:
	if is_median(lane.kind):
		return Arrow.NONE
	if lane.arrow == Arrow.AUTO:
		return Arrow.STRAIGHT
	return clamp_arrow(lane.arrow)


# @AI:FN <=mesh direction arrows ; GB 5768.3-2025 figure 42~44 by design speed, manual class wins
# @AI:WHY speed 0 = unset: default to the 6 m class (sticker xx2) per project convention
static func arrow_length(size_id: int, speed_limit: int) -> float:
	match size_id:
		ArrowSize.S3:
			return ARROW_LENGTH_SMALL
		ArrowSize.S4_5:
			return ARROW_LENGTH_URBAN
		ArrowSize.S6:
			return ARROW_LENGTH_WIDE
		ArrowSize.S9:
			return ARROW_LENGTH_HIGH
	if speed_limit <= 0:
		return ARROW_LENGTH_WIDE
	if speed_limit >= ARROW_SPEED_HIGH:
		return ARROW_LENGTH_HIGH
	if speed_limit > ARROW_SPEED_URBAN:
		return ARROW_LENGTH_WIDE
	return ARROW_LENGTH_SMALL


# @AI:FN <=LaneGroup.from_dict, LanePreset.from_dict ; one stored row -> clamped Lane
# @AI:WHY single decode site: group and preset must clamp identically or a saved file drifts
static func from_row(row: Dictionary) -> Lane:
	var kind := clamp_kind(int(row.get("kind", Kind.MOTOR)))
	# @AI:WHY per kind fallback: a median row without width must not inflate to 3.5 m
	var fallback := DEFAULT_MEDIAN_WIDTH if is_median(kind) else DEFAULT_WIDTH
	var raw_width := float(row.get("width", fallback))
	# @AI:WHY median only: a road lane keeps its historical 0.2~20 clamp, medians use their span
	var width := fit_width(kind, raw_width) if is_median(kind) else clampf(raw_width, 0.2, 20.0)
	var lane := Lane.new(width, kind, bool(row.get("forward", true)))
	lane.setback = clampf(float(row.get("setback", 0.0)), 0.0, SETBACK_MAX)
	lane.arrow = clamp_arrow(int(row.get("arrow", Arrow.AUTO)))
	lane.arrow_size = clamp_arrow_size(int(row.get("arrow_size", ArrowSize.AUTO)))
	return lane
