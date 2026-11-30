class_name EdgePaintContext
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=edge_paint_context|deps=road_edge.gd:MarkingColor,curve_sample.gd,surface_builder.gd|callers=paint/road_mesh_edge_paint.gd|risk=2
#@ai:tags=paint,marking,edge,context,builder

# @AI:INVARIANT s0/s1 are arc metres inside the marking span; builders are shared layers
var edge: RoadEdge
var curve: CurveSample
var white: SurfaceBuilder
var yellow: SurfaceBuilder
var orange: SurfaceBuilder
var s0 := 0.0
var s1 := 0.0
var a_deg := 0
var b_deg := 0
var solid_len := 0.0
var seam_a := false
var seam_b := false


# @AI:FN <=paint/road_mesh_edge_paint.gd:_paint_marking, _build_stop_lines ; unknown colour falls back to white
func builder_for(color: int) -> SurfaceBuilder:
	match color:
		RoadEdge.MarkingColor.YELLOW:
			return yellow
		RoadEdge.MarkingColor.ORANGE:
			return orange
		_:
			return white
