class_name MeshNodeInfoCache
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_node_info_cache|deps=node_info.gd|callers=context/mesh_job.gd,paint/mesh_node_paint.gd,job/mesh_dispatch.gd,job/mesh_pipeline.gd,road_mesh_builder.gd|risk=4
#@ai:tags=mesh,node.info,curve.cache,curve.planar,guide.row,sample
# @AI:INVARIANT pure data: no chain file, no RoadMeshBuilder reference
# @AI:INVARIANT main thread only: the worker path passes use_cache = false and never touches edge_geo

# @AI:SCHEMA CurveGeo: p0:Vector3 ; ctrl_a:Vector3 ; ctrl_b:Vector3 ; p3:Vector3 ; h_a:float ; h_b:float ; m_a:float ; m_b:float ; planar:PackedVector3Array ; params:PackedFloat32Array ; points:PackedVector3Array ; cum:PackedFloat32Array ; total:float
# @AI:WHY two signatures: a ramp edit moves y only, the planar polyline stays reusable
class CurveGeo:
	var p0 := Vector3.ZERO
	var ctrl_a := Vector3.ZERO
	var ctrl_b := Vector3.ZERO
	var p3 := Vector3.ZERO
	var sweep_radius := 0.0
	var effective_a := Vector3.ZERO
	var effective_b := Vector3.ZERO

	var h_a := 0.0
	var h_b := 0.0
	var m_a := 0.0
	var m_b := 0.0

	var planar := PackedVector3Array()
	# @AI:VAR bezier t per planar sample: topology needs it, an index fraction is not a parameter
	var params := PackedFloat32Array()
	var points := PackedVector3Array()
	var cum := PackedFloat32Array()
	var total := 0.0


	# @AI:FN <=paint/mesh_node_paint.gd:_sample_edge ; identical cubic inputs mean an identical polyline
	func matches_planar(point_a: Vector3, control_a: Vector3, control_b: Vector3, point_b: Vector3, required_radius: float) -> bool:
		return p0 == point_a and ctrl_a == control_a and ctrl_b == control_b and p3 == point_b and sweep_radius == required_radius


# @AI:VAR node info reuse: pick/gizmo paths must not recompute the whole graph per call
# @AI:SCHEMA info: nid:int -> NodeInfo ; a group panel replaces the entry of its rep
var info: Dictionary[int, NodeInfo] = {}
var dirty := true

# @AI:VAR per-edge sample cache: points/cum/total reused while the cubic inputs stay identical
# @AI:WHY a drag moves 2..4 edges, yet every drag frame used to resample the whole network
# @AI:INVARIANT main thread only: the worker path passes use_cache = false
var edge_geo: Dictionary[int, CurveGeo] = {}


# @AI:VAR junction lane link endpoints: nid -> Array[Dictionary{edge, lane, pos, dir, in}]
# @AI:INVARIANT filled by job/mesh_dispatch.gd:_merge_sink on the main thread, read only by pick/presenter code
var guide_points: Dictionary[int, Array] = {}
