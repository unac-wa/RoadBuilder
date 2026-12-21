"""Export the six edited Blender meshes without regenerating the source scene."""
from pathlib import Path
import bpy
import struct

HERE = Path(__file__).resolve().parent


def export_mesh(obj):
    # Object locations are display offsets. Keep the local origin at the trunk foot.
    mesh = obj.data
    mesh.calc_loop_triangles()
    uv = mesh.uv_layers.active.data
    colors = mesh.color_attributes['Tint']
    assert colors.domain == 'POINT'
    with (HERE/(obj.name+'.bin')).open('wb') as out:
        for tri in mesh.loop_triangles:
            # Godot's front faces wind clockwise.
            for loop in reversed(tri.loops):
                k = mesh.loops[loop].vertex_index
                x,y,z = mesh.vertices[k].co
                u,v = uv[loop].uv
                out.write(struct.pack('<8f',x,z,-y,u,1-v,*colors.data[k].color_srgb[:3]))
    print(obj.name,len(mesh.loop_triangles))


if __name__ == '__main__':
    for species in range(1,4):
        for level in range(2):
            export_mesh(bpy.data.objects[f'tree_{species}_{level}'])
