extends Node

const Join = preload("res://scripts/game/app/build/sidewalk_join.gd")
const Frontage = preload("res://scripts/mesh/road/sidewalk_frontage.gd")


func _ready() -> void:
	var flat := _spans(PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.RIGHT * 3.0]))
	var bent := _spans(PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3(3.0, 0.0, 0.4)]))
	var slope := _spans(PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3(3.0, 0.15, 0.0)]))
	var center := Vector3(0.9, 0.0, 0.0)
	var fits_flat := Join._fits_end_face(flat, 0, center, Vector2.RIGHT, 0.9, 0.8)
	var rejects_bend := not Join._fits_end_face(bent, 0, center, Vector2.RIGHT, 0.9, 0.8)
	var rejects_slope := not Join._fits_end_face(slope, 0, center, Vector2.RIGHT, 0.9, 0.8)
	var rejects_end := not Join._fits_end_face(flat, 0, center, Vector2.RIGHT, 0.9, 1.0)
	var a := Join.FootprintTriangle.new(Vector3.ZERO, Vector3.RIGHT, Vector3.BACK)
	var b := Join.FootprintTriangle.new(Vector3(0.0, 1.0, 0.0), Vector3(1.0, 1.0, 0.0), Vector3(0.0, 1.0, 1.0))
	var c := Join.FootprintTriangle.new(Vector3(0.0, 3.0, 0.0), Vector3(1.0, 3.0, 0.0), Vector3(0.0, 3.0, 1.0))
	var checks_height := Join._intersects(a, b) and not Join._intersects(a, c)
	var passed := fits_flat and rejects_bend and rejects_slope and rejects_end and checks_height
	print("sidewalk join: ", "PASS" if passed else "FAIL")
	get_tree().quit(0 if passed else 1)


func _spans(rim: PackedVector3Array) -> Array[Frontage.SidewalkSpan]:
	var run: Array[Frontage.SidewalkSpan] = []
	var spans: Array[Frontage.SidewalkSpan] = []
	for i in range(1, rim.size()):
		var a := rim[i - 1]
		var b := rim[i]
		run.append(Frontage.SidewalkSpan.new(a + Vector3.BACK, b + Vector3.BACK, b, a))
	Frontage._index_run(run, spans)
	return spans
