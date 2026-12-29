import numpy as np; from PIL import Image
s={}; im={}
def blit(t,x,y,i):
    x-=1;y-=1; i=i[max(0,-y):,max(0,-x):]; x=max(0,x);y=max(0,y); H,W=t.shape[:2]; i=i[:max(0,H-y),:max(0,W-x)]
    if i.size: v=t[y:y+i.shape[0],x:x+i.shape[1]]; a=i[...,3:]/255 if i.shape[2]==4 else 1; v[:]=i[...,:3]*a+v*(1-a)
for l in open('out/stream'):
    a=l.split(); k=a[0]
    if k=='N': s[a[1]]=np.zeros((int(a[3]),int(a[2]),3),np.float32)
    elif k=='X': s.pop(a[1])
    elif k=='F': c=int(a[2]); s[a[1]][:]=(c>>16,c>>8&255,c&255)
    elif k=='R': x,y,w,h,c=map(int,a[2:]); s[a[1]][max(0,y-1):max(0,y-1+h),max(0,x-1):max(0,x-1+w)]=(c>>16,c>>8&255,c&255)
    elif k=='I':
        if a[2][:4]=='file': im[a[1]]=np.asarray(Image.open(a[2][5:]).convert('RGBA'),np.float32)
        else: _,w,h=a[2].split(':'); im[a[1]]=np.frombuffer(bytes.fromhex(h),np.uint8).reshape(-1,int(w),4)[...,[1,2,3,0]].astype(np.float32)
    elif k=='D': blit(s[a[1]],int(a[2]),int(a[3]),im[a[4]])
    elif k=='B': blit(s['0'],int(a[2]),int(a[3]),s[a[1]])
    elif k=='P': Image.fromarray(s['0'].round().astype(np.uint8)).save(f'out/{a[1]}.png')
