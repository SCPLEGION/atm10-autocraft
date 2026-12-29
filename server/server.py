#!/usr/bin/env python3
"""Films from Jellyfin for desktop.lua on a ComputerCraft computer.

Logs in with Quick Connect (the user types a code in Jellyfin, no password here), lists films and
series, and lets ffmpeg turn one into chunks of one second: 20 JPEG frames + mono DFPWM sound.
Python standard library + ffmpeg. Settings in config.json next to this file:
  jellyfin  address of the server
  host      address to listen on; only this computer itself may connect
  port      token (made on the first start, goes into /desktop.cfg on the computer)
"""
import http.client, json, os, re, secrets, struct, subprocess, sys, tempfile, threading, time
import urllib.error, urllib.parse, urllib.request
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(os.environ.get("DESK_DIR", Path(__file__).parent))
CONFIG, LOGIN = HERE / "config.json", HERE / "login.json"
FPS, ABYTES, AHEAD = 20, 6000, 12          # frames and sound bytes per second, seconds kept ready
TICKS = 10_000_000


def private(path, data):
    tmp = path.with_suffix(".new")
    with open(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        json.dump(data, f, indent=1)
    tmp.replace(path)


def load(path):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return {}


cfg = {"jellyfin": "http://127.0.0.1:8096", "host": "127.0.0.1", "port": 20280, **load(CONFIG)}
if "token" not in cfg or "device" not in cfg:
    cfg.setdefault("token", secrets.token_hex(16))
    cfg.setdefault("device", secrets.token_hex(8))
    private(CONFIG, cfg)
login = load(LOGIN)
quick = {}
BASE = cfg["jellyfin"].rstrip("/")
MEDIA_KEY = secrets.token_hex(16)          # ffmpeg gets this instead of the Jellyfin token


class Problem(Exception):
    pass


# Jellyfin ---------------------------------------------------------------------------------
def auth():
    head = f'MediaBrowser Client="ATM10 Desktop", Device="Monitor w Minecrafcie", DeviceId="{cfg["device"]}", Version="1.0"'
    return head + (f', Token="{login["token"]}"' if login.get("token") else "")


def call(path, query=None, body=None, raw=False, method=None):
    url = BASE + path + ("?" + urllib.parse.urlencode(query) if query else "")
    data = json.dumps(body).encode() if body is not None else (b"" if method == "POST" else None)
    req = urllib.request.Request(url, data=data, method=method, headers={"Authorization": auth(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            out = r.read()
    except urllib.error.HTTPError as e:
        if e.code == 401:
            login.clear()
            LOGIN.unlink(missing_ok=True)
            raise Problem("login") from None
        raise Problem(f"Jellyfin: blad {e.code}") from None
    except (urllib.error.URLError, OSError, TimeoutError):
        raise Problem("Jellyfin nie odpowiada") from None
    return out if raw else json.loads(out) if out else {}


def link():
    if login.get("token"):
        return {"linked": True, "user": login.get("name")}
    if quick.get("secret"):
        try:
            if call("/QuickConnect/Connect", {"secret": quick["secret"]}).get("Authenticated"):
                r = call("/Users/AuthenticateWithQuickConnect", body={"Secret": quick["secret"]})
                login.update(token=r["AccessToken"], user=r["User"]["Id"], name=r["User"]["Name"])
                private(LOGIN, login)
                quick.clear()
                return {"linked": True, "user": login["name"]}
        except Problem as e:
            if "nie odpowiada" in str(e):
                raise
            quick.clear()                  # the code has expired
    if not quick:
        r = call("/QuickConnect/Initiate", method="POST")
        quick.update(secret=r["Secret"], code=r["Code"])
    return {"linked": False, "code": quick["code"]}


def item(i):
    d = i.get("UserData") or {}
    name = i.get("Name") or "?"
    if i.get("Type") == "Episode":
        name = f'S{i.get("ParentIndexNumber") or 0}E{i.get("IndexNumber") or 0} {name}'
    return {"id": i["Id"], "name": name, "type": i.get("Type"), "series": i.get("SeriesName"), "year": i.get("ProductionYear"),
            "seconds": int((i.get("RunTimeTicks") or 0) / TICKS), "at": int((d.get("PlaybackPositionTicks") or 0) / TICKS),
            "seen": bool(d.get("Played")), "about": (i.get("Overview") or "")[:900],
            "picture": bool((i.get("ImageTags") or {}).get("Primary")), "rating": i.get("CommunityRating")}


def browse(q):
    if not login.get("token"):
        raise Problem("login")
    kind, common = q.get("type", "movies"), {"userId": login["user"], "fields": "Overview", "enableImageTypes": "Primary"}
    page = {"startIndex": int(q.get("start", 0)), "limit": min(60, int(q.get("limit", 24)))}
    if kind == "resume":
        r = call("/UserItems/Resume", {**common, **page, "mediaTypes": "Video"})
    elif kind == "episodes":
        r = call(f'/Shows/{ident(q["parent"])}/Episodes', {**common, **page})
    else:
        types = {"movies": "Movie", "series": "Series", "search": "Movie,Series"}[kind]
        more = {"searchTerm": q["q"]} if kind == "search" else {"sortBy": "SortName", "sortOrder": "Ascending"}
        r = call("/Items", {**common, **page, **more, "recursive": "true", "includeItemTypes": types})
    return {"items": [item(i) for i in r.get("Items", [])], "total": r.get("TotalRecordCount", 0)}


def ident(s):
    if not re.fullmatch(r"[0-9a-fA-F-]{8,40}", s or ""):
        raise Problem("zly numer filmu")
    return s


# playing ----------------------------------------------------------------------------------
class Film:
    """One ffmpeg, its output cut into chunks of a second."""
    def __init__(self, q):
        self.id, self.at = ident(q["id"]), max(0, int(float(q.get("at", 0))))
        info = call("/Items", {"userId": login["user"], "ids": self.id, "fields": "MediaSources"})["Items"]
        if not info or not info[0].get("MediaSources"):
            raise Problem("nie ma takiego filmu")
        source = info[0]["MediaSources"][0]
        self.source, streams = source["Id"], source.get("MediaStreams") or []
        self.seconds = int((source.get("RunTimeTicks") or info[0].get("RunTimeTicks") or 0) / TICKS)
        videos = [s for s in streams if s["Type"] == "Video"]
        if not videos:
            raise Problem("ten plik nie ma obrazu")
        name = lambda s: (s.get("DisplayTitle") or s.get("Title") or s.get("Language") or "?")[:40]
        sounds = [s for s in streams if s["Type"] == "Audio" and not s.get("IsExternal")]
        subs = [s for s in streams if s["Type"] == "Subtitle" and s.get("IsTextSubtitleStream")]
        self.sounds, self.subs = [{"id": s["Index"], "name": name(s)} for s in sounds], [{"id": s["Index"], "name": name(s)} for s in subs]
        polish = lambda l: next((s["Index"] for s in l if (s.get("Language") or "").lower()[:2] == "pl" or (s.get("Language") or "").lower() == "pol"), None)
        def choose(key, known, default):
            if key not in q:
                return default
            v = int(q[key])
            return v if any(s["Index"] == v for s in known) else None
        first = next((s["Index"] for s in sounds if s.get("IsDefault")), sounds[0]["Index"] if sounds else None)
        self.sound = choose("audio", sounds, polish(sounds) if polish(sounds) is not None else first)
        self.sub = choose("sub", subs, None if polish(sounds) is not None else polish(subs))
        self.w, self.h = (1280, 720) if q.get("hd") == "1" else (640, 360)
        self.key, self.used = secrets.token_hex(6), time.time()
        self.frames, self.audio = deque(), bytearray()
        self.first, self.cut, self.ended, self.error = 0, 0, False, None   # first: chunk at the left end of frames
        self.cond, self.dead = threading.Condition(), False
        self.dir = tempfile.TemporaryDirectory(prefix="atm10film")
        self.start(videos[0])

    def start(self, video):
        w, h = self.w, self.h
        chain = [f"fps={FPS}", f"scale={w}:{h}:force_original_aspect_ratio=decrease:flags=bilinear"]
        if (video.get("ColorTransfer") or "") in ("smpte2084", "arib-std-b67"):
            chain += ["zscale=t=linear:npl=100", "format=gbrpf32le", "zscale=p=bt709", "tonemap=hable:desat=0", "zscale=t=bt709:m=bt709:r=tv"]
        chain += ["format=yuv420p", f"pad={w}:{h}:(ow-iw)/2:(oh-ih)/2"]
        if self.sub is not None:
            path = Path(self.dir.name) / "s.srt"
            path.write_bytes(call(f"/Videos/{self.id}/{self.source}/Subtitles/{self.sub}/0/Stream.srt", raw=True))
            chain += [f"setpts=PTS+{self.at}/TB", f"subtitles={path}:force_style='FontName=Inter,FontSize=22,Outline=1.5,MarginV=16'", f"setpts=PTS-{self.at}/TB"]
        chain += ["setsar=1", "format=yuvj420p"]
        r, wr = os.pipe()
        url = f'http://{cfg["host"]}:{cfg["port"]}/media/{MEDIA_KEY}/{self.id}?source={self.source}'
        cmd = ["nice", "-n", "5", "ffmpeg", "-nostdin", "-loglevel", "error", "-threads", "6", "-ss", str(self.at), "-i", url,
               "-map", "0:V:0",
               "-vf", ",".join(chain), "-c:v", "mjpeg", "-q:v", "6" if w > 640 else "5", "-f", "image2pipe", "pipe:1"]
        if self.sound is not None:
            place = [s["id"] for s in self.sounds].index(self.sound)
            cmd += ["-map", f"0:a:{place}", "-af", "aresample=48000:async=1:first_pts=0,dynaudnorm=f=300:g=15:m=6", "-ac", "1", "-ar", "48000",
                    "-c:a", "dfpwm", "-f", "dfpwm", f"pipe:{wr}"]
        self.log = tempfile.TemporaryFile()
        self.proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=self.log, pass_fds=(wr,))
        os.close(wr)
        self.sound_done = self.sound is None
        threading.Thread(target=self.read_sound, args=(r,), daemon=True).start()
        threading.Thread(target=self.read_frames, daemon=True).start()

    def read_sound(self, fd):
        with os.fdopen(fd, "rb", buffering=0) as f:
            while data := f.read(65536):
                with self.cond:
                    self.audio += data
                    self.cond.notify_all()
        with self.cond:
            self.sound_done = True
            self.cond.notify_all()

    def read_frames(self):
        buf = bytearray()
        out = self.proc.stdout
        while data := out.read1(262144):
            buf += data
            while (end := buf.find(b"\xff\xd9")) >= 0:   # inside a JPEG ff is always followed by 00 or a restart mark
                frame = bytes(buf[:end + 2])
                del buf[:end + 2]
                with self.cond:
                    while len(self.frames) >= AHEAD * FPS and not self.dead:
                        self.cond.wait(1)
                    if self.dead:
                        return
                    self.frames.append(frame)
                    self.cond.notify_all()
        self.proc.wait()
        with self.cond:
            self.ended = True
            if not self.frames and self.first == 0:
                self.log.seek(0)
                why = self.log.read().decode("utf8", "replace").strip().splitlines()
                print("ffmpeg:", *why[-3:], sep="\n  ", file=sys.stderr, flush=True)
                self.error = "ffmpeg nie umie odtworzyc tego pliku"
            self.cond.notify_all()

    def chunk(self, n):
        """20 frames (fewer at the end, none after it) and their sound; n may only go up."""
        self.used, until = time.time(), time.time() + 20
        with self.cond:
            if n < self.first:
                raise Problem("ten kawalek juz byl")
            while self.first < n and not self.dead:      # skipped ones
                while len(self.frames) < FPS and not self.ended and time.time() < until:
                    self.cond.wait(1)
                for _ in range(min(FPS, len(self.frames))):
                    self.frames.popleft()
                self.drop()
                if self.ended and not self.frames:
                    break
            while not self.dead and time.time() < until and not ((len(self.frames) >= FPS or self.ended)
                                                                 and (len(self.audio) >= ABYTES or self.sound_done)):
                self.cond.wait(1)
            if self.dead:
                raise Problem("film zamkniety")
            if self.error:
                raise Problem(self.error)
            if len(self.frames) < FPS and not self.ended:
                raise Problem("wait")
            frames = [self.frames.popleft() for _ in range(min(FPS, len(self.frames)))]
            sound = bytes(self.audio[:ABYTES])
            self.drop()
            self.cond.notify_all()
        return struct.pack(">BH", len(frames), len(sound)) + sound + b"".join(struct.pack(">I", len(f)) + f for f in frames)

    def drop(self):
        del self.audio[:ABYTES]
        self.first += 1
        self.cond.notify_all()

    def close(self):
        with self.cond:
            self.dead = True
            self.cond.notify_all()
        self.proc.kill()
        self.proc.wait()
        self.dir.cleanup()

    def about(self):
        return {"key": self.key, "at": self.at, "seconds": self.seconds, "w": self.w, "h": self.h, "fps": FPS,
                "sounds": self.sounds, "subs": self.subs, "sound": self.sound, "sub": self.sub}


film, film_lock = None, threading.Lock()


def report(what, at):
    try:
        call("/Sessions/Playing" + what, body={"ItemId": film.id, "MediaSourceId": film.source, "PositionTicks": int(at) * TICKS,
                                               "CanSeek": True, "PlayMethod": "DirectStream", "PlaySessionId": film.key}, raw=True)
    except Problem as e:
        print("report:", e, file=sys.stderr, flush=True)


def close_film():
    global film
    if film:
        film.close()
        film = None


def janitor():
    while True:
        time.sleep(30)
        with film_lock:
            if film and time.time() - film.used > 900:
                close_film()


def answer(path, q):
    global film
    if path == "/status":
        return {"linked": bool(login.get("token")), "user": login.get("name"), "playing": bool(film)}
    if path == "/link":
        return link()
    if path == "/browse":
        return browse(q)
    if path == "/picture":
        w, h = min(1280, int(q.get("w", 160))), min(720, int(q.get("h", 240)))
        data = call(f'/Items/{ident(q["id"])}/Images/Primary', {"fillWidth": w, "fillHeight": h, "quality": 82, "format": "Jpg"}, raw=True)
        fit = f"scale={w}:{h}:force_original_aspect_ratio=increase,crop={w}:{h}"   # Jellyfin only makes it about this big
        r = subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-i", "pipe:0", "-frames:v", "1", "-vf", fit, "-pix_fmt", "yuvj420p", "-q:v", "4", "-f", "mjpeg", "pipe:1"],
                           input=data, capture_output=True, timeout=15)
        if not r.stdout:
            raise Problem("zly obrazek")
        return r.stdout
    if path == "/open":
        if not login.get("token"):
            raise Problem("login")
        with film_lock:
            close_film()
            film = Film(q)
            if q.get("quiet") != "1":
                report("", film.at)
            return film.about()
    if path == "/chunk":
        f = film
        if not f or q.get("key") != f.key:
            raise Problem("film zamkniety")
        return f.chunk(int(q["n"]))
    if path in ("/progress", "/stop"):
        with film_lock:
            if film and q.get("key") == film.key:
                report("/Stopped" if path == "/stop" else "/Progress", float(q.get("at", 0)))
                film.used = time.time()
                if path == "/stop":
                    close_film()
        return {}
    raise Problem("nie ma takiej strony")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def send(self, code, body):
        kind = "application/octet-stream" if isinstance(body, bytes) else "application/json"
        body = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def media(self, film_id, q):
        """The original file for ffmpeg; the Jellyfin token stays out of its command line."""
        at = urllib.parse.urlsplit(BASE)
        kind = http.client.HTTPSConnection if at.scheme == "https" else http.client.HTTPConnection
        c = kind(at.hostname, at.port, timeout=30)
        head = {"Authorization": auth(), **({"Range": self.headers["Range"]} if self.headers["Range"] else {})}
        c.request("GET", f'{at.path}/Videos/{ident(film_id)}/stream?' + urllib.parse.urlencode({"static": "true", "mediaSourceId": q["source"]}), headers=head)
        r = c.getresponse()
        self.send_response(r.status)
        for k in ("Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"):
            if r.getheader(k):
                self.send_header(k, r.getheader(k))
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        try:
            while data := r.read(262144):
                self.wfile.write(data)
        finally:
            c.close()

    def do_GET(self):
        try:
            if self.client_address[0] not in (cfg["host"], "127.0.0.1"):
                return self.send(403, {"error": "tylko ten komputer"})
            url = urllib.parse.urlsplit(self.path)
            q = dict(urllib.parse.parse_qsl(url.query))
            part = url.path.split("/")
            if len(part) == 4 and part[1] == "media" and secrets.compare_digest(part[2], MEDIA_KEY):
                return self.media(part[3], q)
            if not secrets.compare_digest(self.headers.get("X-Token") or "", cfg["token"]):
                return self.send(401, {"error": "zly token"})
            try:
                self.send(200, answer(url.path, q))
            except Problem as e:
                self.send(409, {"error": str(e)})
            except (KeyError, ValueError) as e:
                self.send(400, {"error": f"zle pytanie: {e}"})
        except (BrokenPipeError, ConnectionResetError):
            pass


if __name__ == "__main__":
    threading.Thread(target=janitor, daemon=True).start()
    server = ThreadingHTTPServer((cfg["host"], cfg["port"]), Handler)
    server.daemon_threads = True
    print(f'http://{cfg["host"]}:{cfg["port"]} -> {BASE}', flush=True)
    server.serve_forever()
