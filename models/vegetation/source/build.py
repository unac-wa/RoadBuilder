"""Run with blender -b --factory-startup --python-exit-code 1 -P build.py"""
from pathlib import Path
import bpy, sys, math
from mathutils import Vector, Quaternion
from random import Random

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from atlas import create_atlas
from export_mesh import export_mesh
from evergreen import evergreen, shrub
Z = Vector((0,0,1))


class Tree:
    def __init__(self):
        self.points, self.faces, self.uv, self.colors = [], [], [], []

    def quad(self, points, uv, color):
        n = len(self.points)
        self.points.extend(points)
        self.faces.append((n,n+1,n+2,n+3))
        self.uv.extend(uv)
        self.colors.extend([tuple(color[:3])]*4)

    def limb(self,a,b,r0,r1,sides,color):
        a,b = Vector(a),Vector(b)
        axis = (b-a).normalized()
        if a.z == 0:
            axis = Z
        u = axis.orthogonal().normalized()
        v = axis.cross(u)
        ring = [u*math.cos(math.tau*i/sides)+v*math.sin(math.tau*i/sides) for i in range(sides)]
        for i,p in enumerate(ring):
            q = ring[(i+1)%sides]
            self.quad([a+p*r0,a+q*r0,b+q*r1,b+p*r1],[(.1,.008),(.102,.008),(.102,.009),(.1,.009)],
                      tuple(c*(.91+.12*math.sin(i*3.8)) for c in color))

    def card(self,base,tip,width,roll,color,kind):
        base,tip = Vector(base),Vector(tip)
        d = (tip-base).normalized()
        right = Z.cross(d).normalized() if abs(d.z)<.999 else Vector((1,0,0))
        v = Quaternion(d,roll) @ right * (width*.5)
        start = .5 if kind=='pine' else 0
        self.quad([base-v,base+v,tip+v,tip-v],[(start,.023),(start+.5,.023),(start+.5,1),(start,1)],color)

    def save(self,name,material,position):
        mesh = bpy.data.meshes.new(name)
        mesh.from_pydata(self.points,[],self.faces)
        mesh.update()
        obj = bpy.data.objects.new(name,mesh)
        bpy.context.collection.objects.link(obj)
        obj.location = position
        mesh.materials.append(material)
        uv = mesh.uv_layers.new()
        colors = mesh.color_attributes.new('Tint','FLOAT_COLOR','POINT')
        for i,c in enumerate(self.colors):
            colors.data[i].color_srgb = (*c,1)
            uv.data[i].uv = self.uv[i]
        export_mesh(obj)


def broadleaf(m,level):
    rng = Random(493)
    bark = (.38,.29,.21)
    fork = Vector((.08,.07,2.65))
    leader = Vector((-.22,-.15,5.2))
    # A short basal flare and a slight bend beneath the first fork.
    foot = Vector((-.014,.006,.32))
    bend = Vector((-.085,.018,1.52))
    sides = 10-level*4
    m.limb(Vector(),foot,.222,.173,sides,bark)
    m.limb(foot-Z*.025,bend,.174,.15,sides,bark)
    m.limb(bend-Z*.023,fork,.151,.135,sides,bark)
    m.limb(fork-Z*.025,leader,.14,.07,9-level*4,bark)
    for i in range(11):
        a = i*2.39996
        radial = Vector((math.cos(a),-math.sin(a),0))
        center = radial*((1.72 if i<6 else 1.05)+.18*math.sin(i*4.5))+Z*(4.55+i*.255+.22*math.sin(i*1.9))
        if i == 10:
            center = Vector((-.28,-.14,7.04))
        start = fork.lerp(leader,i*.095)
        elbow = start.lerp(center,.57)+radial*.22+Z*.08
        m.limb(start,elbow,.088,.06,6-level*3,bark)
        m.limb(elbow,center,.061,.032,5-level*2,bark)
        for j in range(13 if not level else 8):
            angle = j*2.39996+i
            height = rng.uniform(-.84,1)
            offset = Vector((math.cos(angle),math.sin(angle),height*1.3)).normalized()
            end = center+offset*rng.uniform(.48,.89)
            m.limb(center,end,.032,.01,4 if not level else 3,bark)
            for k in range(9 if not level else 5):
                d = (offset*.38+Vector((rng.uniform(-1,1),rng.uniform(-1,1),rng.uniform(-.81,1)))).normalized()
                length = rng.uniform(.57,.92) * (1.28 if level else 1)
                base = end.lerp(center,rng.uniform(0,.48))
                tint = rng.uniform(.78,1.15)*(.90+.05*(end.z-4))
                m.card(base,base+d*length,length*.88,rng.uniform(-1.5,1.5),
                       (.365*tint,.54*tint,.216*tint),'leaf')


bpy.ops.wm.read_factory_settings(use_empty=True)
mat = bpy.data.materials.new('Twigs and foliage')
mat.use_nodes = True
nodes = mat.node_tree.nodes
links = mat.node_tree.links
bsdf = nodes.get('Principled BSDF')
tex = nodes.new('ShaderNodeTexImage')
tex.image = create_atlas(HERE)
tint = nodes.new('ShaderNodeVertexColor')
tint.layer_name = 'Tint'
mix = nodes.new('ShaderNodeMixRGB')
mix.blend_type = 'MULTIPLY'
mix.inputs[0].default_value = 1
links.new(tex.outputs['Color'],mix.inputs[1])
links.new(tint.outputs['Color'],mix.inputs[2])
links.new(mix.outputs[0],bsdf.inputs['Base Color'])
links.new(tex.outputs['Alpha'],bsdf.inputs['Alpha'])
tex.location=(-800,300)
tint.location=(-800,-80)
mix.location=(-480,250)
for index, build in enumerate((broadleaf, evergreen, shrub)):
    for level in range(2):
        tree = Tree()
        build(tree,level)
        tree.save(f'tree_{index+1}_{level}',mat,(index*7,level*10,0))
bpy.context.preferences.filepaths.save_version = 0
bpy.ops.wm.save_as_mainfile(filepath=str(HERE/'Roadside.blend'),compress=True)
