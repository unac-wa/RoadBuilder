class_name HudTreeUtil
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_tree_util|extends=RefCounted|deps=none|callers=junction_page.gd,junction_markings.gd|risk=1
#@ai:tags=hud,tree,children,clear,key.order,row.pool,match
# @AI:INVARIANT stateless helpers only: no HUD state, no scene access


# @AI:BLOCK tags=children,key.order,row.pool
# @AI:FN <=junction_page.gd, junction_markings.gd ; drop every child so a row pool can rebuild it
static func clear_children(box: Node) -> void:
	for child in box.get_children():
		box.remove_child(child)
		child.queue_free()


# @AI:FN <=junction_markings.gd ; row identity is the key order
static func has_same_keys(keys: PackedStringArray, previous: PackedStringArray) -> bool:
	if keys.size() != previous.size():
		return false
	for i in keys.size():
		if keys[i] != previous[i]:
			return false
	return true
