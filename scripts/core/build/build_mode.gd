class_name BuildMode
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=build_mode_catalog|deps=curve_math.gd|callers=main_base.gd,main.gd,hud_build_bar.gd|risk=2
#@ai:tags=build,mode,arc,complex,transition,bezier,g2,curve.math
# @AI:INVARIANT this file owns mode metadata only: every curve formula lives in curve_math.gd
# @AI:SYNC curve_math.gd:Shape  enum values must stay identical, the plan dict carries a raw int

# @AI:VAR the four independent build modes; index == BuildMode.Kind
enum Kind {
	STRAIGHT,
	ARC,
	COMPLEX,
	TRANSITION,
}

const COUNT := 4
const LABELS := ["直线", "标准曲线", "复杂曲线", "过渡曲线"]
const TIPS := [
	"两次点击成一条直路",
	"三次点击: 起点、二阶控制点、终点,生成二阶贝塞尔曲线",
	"四次点击: 起点、两个三阶控制点、终点,生成三阶贝塞尔曲线",
	"先后点击两条道路的端点,按 G2 条件生成 C 型或 S 型过渡曲线",
]
# @AI:VAR click budget per mode: 0 means the mode owns its own picking flow
const CLICKS := [2, 3, 4, 2]

# @AI:VAR public sample count: callers size their preview buffers with it
const TRANSITION_SAMPLE := CurveMath.TRANSITION_SAMPLE

# @AI:VAR transition shape from the doc: C keeps one curvature extremum, S crosses zero
enum Shape {
	C,
	S,
}


# @AI:BLOCK tags=bezier,arc,complex
# @AI:FN =>CurveMath.quadratic_to_cubic ; <=main_input.gd:_curve_click ; public alias kept for callers
static func quadratic_to_cubic(p0: Vector3, ctrl: Vector3, p3: Vector3) -> PackedVector3Array:
	return CurveMath.quadratic_to_cubic(p0, ctrl, p3)


# @AI:FN =>CurveMath.cubic_offsets ; public alias kept for callers
static func cubic_offsets(p0: Vector3, ctrl_a: Vector3, ctrl_b: Vector3, p3: Vector3) -> PackedVector3Array:
	return CurveMath.cubic_offsets(p0, ctrl_a, ctrl_b, p3)


# @AI:FN =>CurveMath.sample_curve ; sampled cubic in world space
static func sample_curve(p0: Vector3, ctrl_a: Vector3, ctrl_b: Vector3, p3: Vector3, count: int = TRANSITION_SAMPLE) -> PackedVector3Array:
	return CurveMath.sample_curve(p0, ctrl_a, ctrl_b, p3, count)


# @AI:BLOCK tags=transition,g2,plan
# @AI:FN =>CurveMath.transition_g2 ; G2 connector plan, shape is a CurveMath.Shape int
static func transition_g2(p0: Vector3, p3: Vector3, out_a: Vector3, out_b: Vector3, kappa_a: float, kappa_b: float) -> Dictionary:
	return CurveMath.transition_g2(p0, p3, out_a, out_b, kappa_a, kappa_b)
