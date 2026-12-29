"""Tests server/server.py against fake.py. Run in this folder, after run.sh."""
import json,os,struct,subprocess,sys,tempfile,time,urllib.request,urllib.error,urllib.parse,io
from PIL import Image
if not os.path.exists("film.mkv"): sys.exit("run.sh makes film.mkv, start it once first")
d=tempfile.mkdtemp(); json.dump({"jellyfin":"http://127.0.0.1:28096","port":28280,"token":"t"},open(d+"/config.json","w"))
ps=[subprocess.Popen([sys.executable,"fake.py","28096"]),subprocess.Popen([sys.executable,"../../server/server.py"],env={**os.environ,"DESK_DIR":d,"PYTHONDONTWRITEBYTECODE":"1"})]; time.sleep(.8); bad=0
def get(p,tok="t",**q):
    try: r=urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:28280"+p+"?"+urllib.parse.urlencode(q),headers={"X-Token":tok}),timeout=30); b=r.read(); return json.loads(b) if r.headers["Content-Type"]=="application/json" else b
    except urllib.error.HTTPError as e: return {"code":e.code,**json.loads(e.read())}
def eq(w,a,b):
    global bad
    if a!=b: bad+=1; print("FAIL",w,repr(a)[:200],"want",repr(b)[:100])
    else: print("ok  ",w)
def cut(b):
    n,s=struct.unpack(">BH",b[:3]); at=3+s; f=[]
    for _ in range(n): l=struct.unpack(">I",b[at:at+4])[0]; f.append(b[at+4:at+4+l]); at+=4+l
    assert at==len(b); return s,f
try:
    eq("wrong token",get("/status","x")["code"],401); eq("not linked",get("/browse")["error"],"login")
    eq("code",get("/link"),{"linked":False,"code":"123456"}); eq("still waiting",get("/link")["linked"],False); eq("linked",get("/link"),{"linked":True,"user":"Test"})
    eq("login file is private",oct(os.stat(d+"/login.json").st_mode)[-3:],"600")
    r=get("/browse",type="movies",start=48); eq("last page",(len(r["items"]),r["total"]),(2,50)); eq("resume",get("/browse",type="resume")["items"][0]["at"],12)
    eq("episode",get("/browse",type="episodes",parent="b"*32,start=9)["items"][0]["name"],"S1E10 Odcinek 10"); eq("bad id",get("/browse",type="episodes",parent="../x")["code"],409)
    eq("picture",Image.open(io.BytesIO(get("/picture",id="a"*32,w=160,h=240))).size,(160,240))
    o=get("/open",id="a"*32,at=30,sub=3); eq("open",(o["w"],o["sound"],o["sub"],o["seconds"]),(640,1,3,40))
    t=time.time(); n=0; frames=0; snd=0
    while True:
        s,f=cut(get("/chunk",key=o["key"],n=n)); 
        if n==0: print("     first chunk after %.2f s, frame %d bytes"%(time.time()-t,len(f[0]))); open("f0.jpg","wb").write(f[0]); eq("frame size",Image.open(io.BytesIO(f[0])).size,(640,360))
        if not f: break
        frames+=len(f); snd+=s; n+=1
    eq("10 s left",(frames,abs(snd-60000)<900),(200,True)); eq("old chunk",get("/chunk",key=o["key"],n=0)["code"],409)
    o=get("/open",id="a"*32,at=0,hd=1,audio=2); time.sleep(3); s,f=cut(get("/chunk",key=o["key"],n=5)); eq("skip ahead, HD",(len(f),Image.open(io.BytesIO(f[0])).size,o["sound"]),(20,(1280,720),2)); print("     HD frame",len(f[0]))
    get("/progress",key=o["key"],at=7); get("/stop",key=o["key"],at=9); eq("closed",get("/chunk",key=o["key"],n=6)["error"],"film zamkniety"); eq("nothing left running",subprocess.run(["pgrep","-f","[m]edia/.*source=a"+"a"*31],capture_output=True).stdout,b"")
    log=json.loads(urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:28096/log",headers={"Authorization":'Token="tok"'})).read()); eq("reported to Jellyfin",log,[["/Sessions/Playing",30],["/Sessions/Playing",0],["/Sessions/Playing/Progress",7],["/Sessions/Playing/Stopped",9]])
finally:
    for p in ps: p.kill()
print("ALL OK" if not bad else f"{bad} failed")
