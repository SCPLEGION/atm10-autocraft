"""walls.py OUT: wallpapers for desktop.lua, 1536x1024"""
import sys,numpy as np
from PIL import Image,ImageFilter
W,H=1536,1024
def noise(rng,n,octaves=5):
    x=np.linspace(0,1,W); y=np.zeros(W)
    for o in range(octaves):
        k=n*2**o+2; y+=np.interp(x,np.linspace(0,1,k),rng.random(k))/2**o
    return (y-y.min())/(y.max()-y.min())
def make(name,seed,top,low,glow,hill,near,sun,stars):
    rng=np.random.default_rng(seed); yy,xx=np.mgrid[0:H,0:W]; t=(yy/H)[...,None]**.8
    im=np.array(top,float)*(1-t)+np.array(low,float)*t
    d=np.hypot(xx-sun[0]*W,yy-sun[1]*H); im+=np.exp(-(d/330)**1.3)[...,None]*np.array(glow,float)*.75
    disc=np.clip((sun[2]-d)/2+.5,0,1)[...,None]; im=im*(1-disc)+np.array([255,244,225.])*disc*.95+im*disc*.05
    if stars:
        s=np.zeros((H,W)); n=900; s[(rng.random(n)**1.6*H*.75).astype(int),rng.integers(0,W,n)]=rng.random(n)**2*255
        s=s+np.asarray(Image.fromarray(np.clip(s*4,0,255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(1.1)),float); im+=s[...,None]
    for i in range(6):
        a=i/5; base=H*(.52+.09*i); line=base-noise(rng,3+i*2)*H*(.20-.018*i); m=np.clip(yy-line[None]+.5,0,1)[...,None]
        c=np.array(hill,float)*(1-a)+np.array(near,float)*a; fade=np.clip((yy-line[None])/260,0,1)[...,None]
        im=im*(1-m)+m*(c+(np.array(low,float)-c)*fade*(.38-.07*i))
    im+=rng.normal(0,1.4,im.shape); Image.fromarray(np.clip(im,0,255).astype(np.uint8)).save(f"{sys.argv[1]}/{name}.jpg",quality=90)
make("noc",3,(8,12,34),(52,66,120),(70,90,150),(44,56,104),(7,10,22),(.74,.24,34),True)
make("zachod",11,(38,22,66),(246,132,92),(255,170,90),(128,58,100),(18,10,28),(.5,.50,52),False)
make("las",21,(16,52,64),(150,206,182),(190,230,190),(58,122,116),(6,24,28),(.28,.30,40),False)
make("czerwony",35,(14,6,12),(120,24,34),(190,40,40),(78,16,28),(8,4,8),(.66,.36,60),True)
