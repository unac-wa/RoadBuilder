class_name SampledCubic
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sampled_cubic_bundle|deps=road_sampler.gd|callers=road_mesh_builder.gd,tests/test_mesh_kernel.gd|risk=2
#@ai:tags=curve,sample,bezier.param,polyline,arclength
# @AI:WHY a bundle: the bezier parameter per sample must survive the adaptive walk, the caller cannot
# @AI:WHY rebuild it: an adaptive walk is uniform neither in t nor in arc length
# @AI:INVARIANT params[i] is the bezier t of points[i]; both arrays share one length
# @AI:INVARIANT params ascends strictly from 0.0 at the head to 1.0 at the tail

var points := PackedVector3Array()
var params := PackedFloat32Array()
