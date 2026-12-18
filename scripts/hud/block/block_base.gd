class_name HudBlock
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_block_base|deps=none|callers=all hud blocks|risk=1
#@ai:tags=hud,block,base,attach,sync.guard,emit
# @AI:INVARIANT a block owns only its own widgets and never reaches into another block
# @AI:INVARIANT cross block traffic goes through the region buses owned by the shell
# @AI:WHY separate base: bars and pages share the attach contract without a class chain

# @AI:VAR shell services: buses, notify, tab switch, card style and layout refresh
var hud: Node

# @AI:VAR re-entry guard: programmatic widget writes never echo back as user intent
var _is_syncing := false


# @AI:FN <=hud.gd:_attach_blocks ; shell hands its services in once the node is ready
func attach(owner_hud: Node) -> void:
	hud = owner_hud
	build()


# @AI:FN <=attach ; block builds its widgets here, @onready nodes are already resolved
func build() -> void:
	pass


# @AI:FN <=hud.gd:_layout_floats ; floating blocks reposition themselves in design units
func layout(_view: Vector2) -> void:
	pass


# @AI:FN <=surface_page.gd:build ; forward one field edit to its bus unless mirroring is active
# @AI:WHY bind order: the field value arrives first, the bound bus signal follows
func _emit_value(value: float, bus_signal: Signal) -> void:
	if _is_syncing:
		return
	bus_signal.emit(value)


# @AI:FN <=surface_page.gd:build ; forward a two-argument field edit (at_b, value) unless mirroring
func _emit_pair(value: float, at_b: bool, bus_signal: Signal) -> void:
	if _is_syncing:
		return
	bus_signal.emit(at_b, value)
