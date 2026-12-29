"""A tiny stand-in for Jellyfin: one film, one series with 30 episodes. fake.py PORT"""
import json,sys,re,urllib.parse
from http.server import *
data=open('film.mkv','rb').read(); T=10_000_000; state={"ok":False,"log":[]}
F="a"*32; S="b"*32
def film(i,n,t="Movie",**k): return {"Id":i,"Name":n,"Type":t,"RunTimeTicks":40*T,"ProductionYear":2020,"Overview":"Opis filmu. "*20,"ImageTags":{"Primary":"x"},"UserData":{"PlaybackPositionTicks":0},**k}
class H(BaseHTTPRequestHandler):
    def log_message(s,*a): pass
    def out(s,b,code=200,h={}):
        b=b if isinstance(b,bytes) else json.dumps(b).encode(); s.send_response(code)
        for k,v in h.items(): s.send_header(k,v)
        s.send_header("Content-Length",str(len(b))); s.end_headers(); s.wfile.write(b)
    def go(s):
        u=urllib.parse.urlsplit(s.path); q=dict(urllib.parse.parse_qsl(u.query)); p=u.path; n=int(s.headers.get("Content-Length") or 0); body=s.rfile.read(n)
        logged='Token="tok"' in s.headers.get("Authorization","")
        if p=="/QuickConnect/Initiate": return s.out({"Secret":"sec","Code":"123456"})
        if p=="/QuickConnect/Connect": state["ok"],was=True,state["ok"]; return s.out({"Authenticated":was})
        if p=="/Users/AuthenticateWithQuickConnect": return s.out({"AccessToken":"tok","User":{"Id":"c"*32,"Name":"Test"}})
        if not logged: return s.out({},401)
        if p.startswith("/Sessions/"): state["log"].append((p,json.loads(body)["PositionTicks"]//T)); return s.out(b"",204)
        if p=="/log": return s.out(state["log"])
        if "/Images/" in p: import subprocess; return s.out(subprocess.run(["ffmpeg","-v","error","-f","lavfi","-i","mandelbrot=size=301x450","-frames:v","1","-f","mjpeg","-"],capture_output=True).stdout)
        if p.endswith("/Stream.srt"): return s.out("".join(f"{i+1}\n00:00:{i:02d},000 --> 00:00:{i:02d},900\nNapis {i} ąęż\n\n" for i in range(40)).encode())
        if p.endswith("/stream"):
            m=re.match(r"bytes=(\d+)-(\d*)",s.headers.get("Range") or ""); a=int(m[1]) if m else 0; b=int(m[2]) if m and m[2] else len(data)-1
            return s.out(data[a:b+1],206 if m else 200,{"Content-Range":f"bytes {a}-{b}/{len(data)}","Accept-Ranges":"bytes","Content-Type":"video/x-matroska"})
        if p=="/Items" and "ids" in q: return s.out({"Items":[film(F,"Test",MediaSources=[{"Id":F,"RunTimeTicks":40*T,"MediaStreams":[{"Type":"Video","Index":0},{"Type":"Audio","Index":1,"Language":"eng","IsDefault":True,"DisplayTitle":"English"},{"Type":"Audio","Index":2,"Language":"jpn","DisplayTitle":"Japanese"},{"Type":"Subtitle","Index":3,"Language":"pol","IsTextSubtitleStream":True,"DisplayTitle":"Polski","IsExternal":True}]}])]})
        if p.startswith("/Shows/"): l=[film(F,f"Odcinek {i}","Episode",IndexNumber=i,ParentIndexNumber=1,SeriesName="Serial") for i in range(1,31)]
        elif p=="/UserItems/Resume": l=[film(F,"Zaczety film",UserData={"PlaybackPositionTicks":12*T})]
        elif q.get("includeItemTypes")=="Series": l=[film(S,"Serial testowy","Series")]
        else: l=[film(F,f"Film numer {i} z dość długim tytułem") for i in range(1,51)]
        a=int(q.get("startIndex",0)); s.out({"Items":l[a:a+int(q.get("limit",24))],"TotalRecordCount":len(l)})
    do_GET=do_POST=go
ThreadingHTTPServer.handle_error=lambda *a: None # ffmpeg hangs up when it has enough
ThreadingHTTPServer(("127.0.0.1",int(sys.argv[1])),H).serve_forever()
