extends SceneTree

# Run after build.py. Binary records contain XYZ, UV and sRGB vertex colour.
const DEST := "res://models/vegetation/"
const SOURCE := DEST + "source/"


func _initialize() -> void:
	var image := Image.load_from_file(SOURCE + "shoots.png")
	image.generate_mipmaps()
	if not _save(ImageTexture.create_from_image(image), "shoots"):
		return
	for species in range(1, 4):
		for level in 2:
			var stem := "tree_%d_%d" % [species, level]
			var data := FileAccess.get_file_as_bytes(SOURCE + stem + ".bin").to_float32_array()
			if data.is_empty() or data.size() % 24 != 0:
				push_error("Invalid Blender mesh " + stem)
				quit(1)
				return
			var mesh := _mesh(data)
			print(stem, " ", mesh.get_aabb())
			if not _save(mesh, stem):
				return
	quit()


func _save(resource: Resource, stem: String) -> bool:
	var error := ResourceSaver.save(resource, DEST + stem + ".res", ResourceSaver.FLAG_COMPRESS)
	if error != OK:
		push_error(error_string(error))
		quit(1)
	return error == OK


func _mesh(data: PackedFloat32Array) -> ArrayMesh:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var uv := PackedVector2Array()
	for i in range(0, data.size(), 8):
		vertices.append(Vector3(data[i], data[i+1], data[i+2]))
		uv.append(Vector2(data[i+3], data[i+4]))
		colors.append(Color(data[i+5], data[i+6], data[i+7]))
	for i in range(0, vertices.size(), 3):
		var normal := (vertices[i+2] - vertices[i]).cross(vertices[i+1] - vertices[i]).normalized()
		for k in 3:
			normals.append(normal)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_TEX_UV] = uv
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh
