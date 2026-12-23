extends "res://scripts/game/app/main.gd"


# A deterministic empty map, even when the player's last session contains buildings.
func _try_load_default_slot() -> bool:
	return false


# Both idle autosave and window close use this path.
func _write_autosave() -> void:
	pass
