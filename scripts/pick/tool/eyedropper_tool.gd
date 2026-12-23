class_name EyedropperTool
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=eyedropper_tool|deps=pick_registry.gd,pick_context.gd,pick_snapshot.gd,road_pick_snapshot.gd,road_pick_target.gd|callers=main.gd,main_base.gd|risk=3
#@ai:tags=pick,eyedropper,tool,snapshot,template,signal
# @AI:INVARIANT the tool never mutates the graph: it only probes and deep-copies
# @AI:INVARIANT clear drops the snapshot: no reference to the source road survives
# @AI:INVARIANT registry wiring is the only extension point for new object types

signal picked(snapshot)  # @AI:SIG emit=_capture ; connect=none
signal cleared  # @AI:SIG emit=clear ; connect=none

# @AI:VAR pluggable target table + shared filter, see PickRegistry
var registry := PickRegistry.new()

# @AI:VAR last absorbed object, null = nothing captured yet
var snapshot: PickSnapshot = null

# @AI:VAR scene view handed to every probe
var _ctx: PickContext = null


# @AI:FN <=main.gd:_ready
func setup(graph: RoadGraph, builder: RoadMeshBuilder) -> void:
	_ctx = PickContext.new(graph, builder)


# @AI:FN <=main.gd:_process hover, pick_at ; closest eligible target, null on miss
func probe_at(point: Vector3) -> PickTarget:
	if _ctx == null:
		return null
	return registry.probe(point, _ctx)


# @AI:FN <=main.gd hover highlight ; edge id under the cursor for the ribbon preview
func probe_edge(point: Vector3) -> int:
	var road := probe_at(point) as RoadPickTarget
	return road.hit_edge() if road != null else -1


# @AI:FN <=main_input.gd:_eyedropper_click ; absorbs one object, true when a snapshot landed
func pick_at(point: Vector3) -> bool:
	if _ctx == null:
		return false
	return _capture(probe_at(point))


# The inspector already knows the exact road, even at a stacked crossing.
func pick_road(edge_id: int) -> bool:
	if _ctx == null or not _ctx.graph.edges.has(edge_id):
		return false
	var edge: RoadEdge = _ctx.graph.edges[edge_id]
	snapshot = RoadPickSnapshot.from_edge(edge_id, edge, _ctx.graph.nodes[edge.a], _ctx.graph.nodes[edge.b])
	picked.emit(snapshot)
	return true


# @AI:FN <=main_base.gd:_push_default_params
func has_snapshot() -> bool:
	return snapshot != null and snapshot.is_valid()


# @AI:FN <=main_ui.gd:_on_clear_requested, _reset_before_load
func clear() -> void:
	if snapshot == null:
		return
	snapshot = null
	cleared.emit()


# @AI:FN <=main_base.gd:_add_edge ; fresh road copy for build mode, null without snapshot
func road_template() -> RoadEdge:
	var road := snapshot as RoadPickSnapshot
	return road.template() if road != null else null


# @AI:FN <=main_input.gd:_eyedropper_click, HUD hint
func snapshot_label() -> String:
	return snapshot.status_text() if snapshot != null else "未吸取"


# @AI:FN <=pick_at ; one deep copy per pick, signals the new snapshot
func _capture(target: PickTarget) -> bool:
	if target == null:
		return false
	var fresh := target.capture()
	if fresh == null or not fresh.is_valid():
		return false
	snapshot = fresh
	picked.emit(fresh)
	return true
