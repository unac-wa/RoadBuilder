class_name TreeBatchLayer
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh.tree_batch_layer|deps=none|callers=road_mesh_builder.gd|risk=2
#@ai:tags=mesh,tree,batch,chunk,buffer
# @AI:SKELETON empty implementation, signature change must sync docs/05_planning/P0-P2细化执行单.md 4.3
# @AI:INVARIANT buffers only: this class never creates a Node3D or a MultiMeshInstance3D
# @AI:INVARIANT layout matches RenderingServer: 3 columns of 4 floats, basis_x + origin.x first
# @AI:CONSTRAINT at most MAX_TREES_PER_CHUNK trees per chunk, extra rows are truncated

# @AI:VAR 12 floats = one Transform3D; 512 * 12 floats per chunk
const MAX_TREES_PER_CHUNK := 512
const FLOATS_PER_TRANSFORM := 12

# @AI:VAR cell -> flat transform run; cell is the tree chunk coordinate on the ground plane
var _chunks: Dictionary[Vector2i, PackedFloat32Array] = {}


# @AI:FN =>RoadMeshBuilder chunk rebuild ; overwrite one chunk, extra rows truncated
func rebuild_chunk(cell: Vector2i, transforms: PackedFloat32Array) -> void:
	var limit := MAX_TREES_PER_CHUNK * FLOATS_PER_TRANSFORM
	if transforms.size() > limit:
		transforms = transforms.slice(0, limit)
	_chunks[cell] = transforms


# @AI:FN =>main.gd teardown ; drops every chunk buffer
func clear() -> void:
	_chunks.clear()


# @AI:FN =>metrics,HUD ; buffered chunk count
func chunk_count() -> int:
	return _chunks.size()


# @AI:FN =>metrics,HUD ; buffered tree count across every chunk
func tree_count() -> int:
	var total := 0
	for cell in _chunks:
		total += _chunks[cell].size() / FLOATS_PER_TRANSFORM
	return total


# @AI:FN =>mesh builder dirty pass ; cells in ascending x then y order
func chunk_cells() -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	for cell in _chunks:
		cells.append(cell)
	cells.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		if a.x == b.x:
			return a.y < b.y
		return a.x < b.x)
	return cells
