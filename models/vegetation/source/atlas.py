"""Build the cutout atlas in Blender's linear image buffer."""
import bpy
import numpy as np
from random import Random


def create_atlas(directory):
    rng = Random(324)
    image = bpy.data.images.new("Shoots", width=1024, height=512, alpha=True)
    pixels = np.ones((512,1024,4), dtype=np.float32)
    pixels[:,:,3] = 0

    def blade(a,b,r,tone,stem=False):
        x,y = a
        dx,dy = b[0]-x,b[1]-y
        u,v = max(0,int(min(x,b[0])-r-1)),max(0,int(min(y,b[1])-r-1))
        block = pixels[v:int(max(y,b[1])+r+2),u:int(max(x,b[0])+r+2)]
        j,i = np.indices(block.shape[:2])
        i,j = i+u-x,j+v-y
        dist = max(1,dx*dx+dy*dy)
        t = (i*dx+j*dy)/dist
        cross = (j*dx-i*dy)/(dist**0.5*r)
        width = 1 if stem else np.maximum(0,4*t*(1-t))**0.72
        mask = (t>=0)&(t<=1)&(abs(cross)<width)
        value = tone*(0.72+0.22*t+0.09*(cross>0)+0.14*(abs(cross)<0.046))
        block[mask,:3] = np.minimum(1,value[mask,None])
        block[mask,3] = 1

    for pine in (False,True):
        cx = 768 if pine else 256
        blade((cx,12),(cx,477),3,0.54,True)
        for sign in (-1,1):
            for row in range(9):
                y = 35+row*47+rng.uniform(-10,10)
                reach = (175-1.65*row**2)*rng.uniform(0.85,1.05)
                top = min(472,y+rng.uniform(78,135))
                blade((cx,y),(cx+sign*reach,top),2.2,0.63,True)
                count = 32 if pine else 5
                for i in range(count):
                    t = (i+1)/count
                    for side in (-1,1):
                        x = cx+sign*reach*t
                        z = y+(top-y)*t
                        length = rng.uniform(27,53) if pine else rng.uniform(39,65)
                        angle = rng.uniform(0.2,0.55) + side*rng.uniform(0.6,1.25)
                        end = (x+sign*length*np.cos(angle),min(503,z+length*np.sin(angle)))
                        blade((x,z),end,rng.uniform(1.5,3.7) if pine else rng.uniform(9,17),rng.uniform(0.48,1.08))
        blade((cx,436),(cx,504),8 if pine else 20,0.92)
    # Reserve a solid, striated bark swatch along the bottom edge.
    pixels[:9,:,:3] = np.random.default_rng(6).uniform(.35,.96,(1,1024,1))
    pixels[:9,:,3] = 1
    image.pixels.foreach_set(pixels.ravel())
    image.filepath_raw = str(directory/"shoots.png")
    image.file_format = 'PNG'
    image.save()
    image.pack()
    return image
