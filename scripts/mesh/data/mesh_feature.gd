class_name MeshFeature
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_feature_record|deps=road_edge.gd,lane.gd,node_info.gd|callers=road_mesh_builder.gd,tests/test_mesh_feature.gd|risk=2
#@ai:tags=mesh,feature,attribute,topology,export,json,trace,lane,user.data
# @AI:INVARIANT one record per rebuilt part: edge, junction panel, seam band or crosswalk
# @AI:INVARIANT every source field is copied, never recomputed from the mesh: the record is the provenance
# @AI:WHY a plain record: a save file, a pick query and an exporter all read the same typed object
# @AI:CONSTRAINT user_data is exported verbatim: no key is renamed, dropped or reordered

# @AI:VAR part kinds mirror RoadMeshBuilder.PART_* handles
enum Kind {
	EDGE,
	JUNCTION,
	TRANSITION,
	CROSSWALK,
}

# @AI:VAR identity: kind plus the id the builder used, so a handle is always recoverable
var kind := Kind.EDGE
var part_id := 0
var handle := 0

# @AI:VAR topology: incident nodes and edges of this part, empty when not applicable
var node_ids := PackedInt32Array()
var edge_ids := PackedInt32Array()
# @AI:VAR junction group key, -1 for a plain node or an edge
var group_id := -1

# @AI:VAR road attributes copied from the source edge and lane group
var road_width := 0.0
var sidewalk_left := 0.0
var sidewalk_right := 0.0
var lane_widths := PackedFloat32Array()
var lane_kinds := PackedInt32Array()
var lane_forwards := PackedInt32Array()
# @AI:SCHEMA marking_forms: slot:int -> MarkingForm:int, sparse like RoadEdge
var marking_forms: Dictionary[int, int] = {}

# @AI:VAR geometry summary of the emitted part, metres and square metres
var height_min := 0.0
var height_max := 0.0
var surface_area := 0.0
var triangle_count := 0

# @AI:VAR free form payload owned by the caller: road class, district, simulation links
var user_data := {}


# @AI:FN <=road_mesh_builder._feature_for_edge, _feature_for_node ; copy the edge and lane source
func from_edge(edge: RoadEdge, eid: int) -> void:
	kind = Kind.EDGE
	part_id = eid
	edge_ids = PackedInt32Array([eid])
	node_ids = PackedInt32Array([edge.a, edge.b])
	road_width = edge.width
	sidewalk_left = edge.sidewalk_left
	sidewalk_right = edge.sidewalk_right
	lane_widths.clear()
	lane_kinds.clear()
	lane_forwards.clear()
	for lane: Lane in edge.lane_group.lanes:
		lane_widths.append(lane.width)
		lane_kinds.append(lane.kind)
		lane_forwards.append(1 if lane.forward else 0)
	marking_forms = edge.marking_forms.duplicate()


# @AI:FN <=road_mesh_builder._feature_for_node ; copy the panel or seam identity and its arms
# @AI:WHY transition vs junction: a seam band has no panel loop, the exporter must tell them apart
func from_node(node: NodeInfo, nid: int) -> void:
	kind = Kind.TRANSITION if node.transition_length > 0.0 else Kind.JUNCTION
	part_id = nid
	group_id = node.group
	node_ids = PackedInt32Array([nid])
	edge_ids.clear()
	lane_widths.clear()
	lane_kinds.clear()
	lane_forwards.clear()
	marking_forms.clear()
	road_width = 0.0
	for arm: ArmInfo in node.arms:
		if arm.edge_id >= 0:
			edge_ids.append(arm.edge_id)
		road_width = maxf(road_width, arm.half_width * 2.0)
		sidewalk_left = maxf(sidewalk_left, arm.sidewalk_left)
		sidewalk_right = maxf(sidewalk_right, arm.sidewalk_right)


# @AI:FN <=road_mesh_builder._validate_parts, _measure_feature ; geometry summary of one surface
# @AI:WHY measured, not authored: the record must describe what the mesh actually contains
func measure(surface: SurfaceBuilder) -> void:
	triangle_count = surface.vertices().size() / 3
	height_min = 0.0
	height_max = 0.0
	surface_area = 0.0
	if triangle_count <= 0:
		return
	var verts := surface.vertices()
	var first := true
	for i in range(0, verts.size(), 3):
		var a := verts[i]
		var b := verts[i + 1]
		var c := verts[i + 2]
		surface_area += (b - a).cross(c - a).length() * 0.5
		for point: Vector3 in [a, b, c]:
			if first:
				height_min = point.y
				height_max = point.y
				first = false
				continue
			height_min = minf(height_min, point.y)
			height_max = maxf(height_max, point.y)


# @AI:FN <=road_mesh_builder.export_features ; JSON ready record, arrays stay arrays
# @AI:SCHEMA dict: kind:int ; id:int ; handle:int ; nodes:Array ; edges:Array ; group:int ;
# @AI:SCHEMA       width:float ; sidewalk:[l,r] ; lanes:{width:[],kind:[],forward:[]} ;
# @AI:SCHEMA       markings:Array ; height:[min,max] ; area:float ; tris:int ; user:Dictionary
func to_dict() -> Dictionary:
	return {
		"kind": kind,
		"id": part_id,
		"handle": handle,
		"nodes": Array(node_ids),
		"edges": Array(edge_ids),
		"group": group_id,
		"width": road_width,
		"sidewalk": [sidewalk_left, sidewalk_right],
		"lanes": {
			"width": Array(lane_widths),
			"kind": Array(lane_kinds),
			"forward": Array(lane_forwards),
		},
		"markings": _flat_forms(),
		"height": [height_min, height_max],
		"area": surface_area,
		"tris": triangle_count,
		"user": user_data.duplicate(true),
	}


# @AI:FN <=to_dict ; sparse slot table flattened to [slot, form, slot, form, ...]
# @AI:WHY flat pairs: the project save format already reads forms this way
func _flat_forms() -> Array:
	var flat: Array = []
	for slot: int in marking_forms:
		flat.append(slot)
		flat.append(marking_forms[slot])
	return flat
