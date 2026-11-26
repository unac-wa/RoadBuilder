class_name EdgePaintContext
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=edge_paint_context|callers=road_mesh_markings.gd|risk=2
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


func builder_for(color: int) -> SurfaceBuilder:
	match color:
		RoadEdge.MarkingColor.YELLOW:
			return yellow
		RoadEdge.MarkingColor.ORANGE:
			return orange
		_:
			return white
