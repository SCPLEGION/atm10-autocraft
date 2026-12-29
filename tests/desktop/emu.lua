-- emu.lua COLS ROWS SCRIPT: runs desktop.lua on the PC; pictures go to out/stream, raster.py draws them
local BW, BH, SCRIPT = tonumber(arg[1]), tonumber(arg[2]), arg[3]
local ROOT, S = "root", 256
local stream = io.open("out/stream", "w")
local function op(f, ...) stream:write(f:format(...), "\n") end
unpack = table.unpack
local now, seq, timers, queue = 1000, 0, {}, {}
package.path = ""
local expectm = assert(loadfile("rom/expect.lua"))()
local realRequire = {}
function require(n) if n == "cc.expect" then return expectm elseif n == "cc.audio.dfpwm" then realRequire[n] = realRequire[n] or assert(loadfile("rom/dfpwm.lua"))() return realRequire[n] end error("require " .. n) end
_HOST = "ComputerCraft 1.120.2 (emu)"
bit32 = setmetatable({}, { __index = function(_, k) return ({ band = function(a, b) return a & b end, bor = function(a, b) return a | b end, lshift = function(a, b) return a << b end, rshift = function(a, b) return a >> b end, arshift = function(a, b) return a >> b end, bxor = function(a, b) return a ~ b end })[k] end })
local function api(file) local env = setmetatable({}, { __index = _G }) assert(loadfile("rom/" .. file, "t", env))() local t = {} for k, v in pairs(env) do t[k] = v end return t end
dofile_ = dofile
function dofile(p) if p:find("expect") then return expectm end return dofile_(p) end
local real_os = os
local osx = setmetatable({}, { __index = real_os })
function osx.clock() return now / 1000 end
function osx.epoch() return math.floor(now) + 1.7e12 // 1 end
function osx.date(f) return "18:04" end
function osx.getComputerID() return 3 end
function osx.startTimer(t) seq = seq + 1 timers[#timers + 1] = { at = math.max(now + 50, math.ceil((now + t * 1000) / 50) * 50), id = seq } return seq end
function osx.queueEvent(...) queue[#queue + 1] = table.pack(...) end
function osx.pullEventRaw(f) return coroutine.yield(f) end
function osx.pullEvent(f) local e = table.pack(coroutine.yield(f)) if e[1] == "terminate" then error("Terminated", 0) end return table.unpack(e, 1, e.n) end
function osx.reboot() print("REBOOT") end
function osx.run(env, path) print("term: shell") print("Legion OS terminal") term.setTextColour(colours.yellow) term.write("> ") term.setTextColour(colours.white) term.setCursorBlink(true) while true do local e, c = osx.pullEvent() if e == "char" then term.write(c) elseif e == "key" and c == keys.enter then print() term.setBackgroundColour(colours.blue) term.write(" ok \143\131\140 ") term.setBackgroundColour(colours.black) print() term.write("> ") end end end
os = osx
function sleep(t) local id = os.startTimer(t) repeat local _, i = os.pullEvent("timer") until i == id end
colours = api("colors.lua") colors = colours colours.lightGrey, colours.grey = colours.lightGray, colours.gray
textutils = setmetatable({}, { __index = function(_, k) return nil end })
colours.packRGB = function(r, g, b) return (r * 255 // 1 << 16) + (g * 255 // 1 << 8) + (b * 255 // 1) end
colours.unpackRGB = function(c) return (c >> 16 & 255) / 255, (c >> 8 & 255) / 255, (c & 255) / 255 end
keys = api("keys.lua")
-- terminal of the PC, cut down
local cur = {}
local PAL = { 0xF0F0F0, 0xF2B233, 0xE57FD8, 0x99B2F2, 0xDEDE6C, 0x7FCC19, 0xF2B2CC, 0x4C4C4C, 0x999999, 0x4C99B2, 0xB266E5, 0x3366CC, 0x7F664C, 0x57A64E, 0xCC4C4C, 0x111111 }
local current = { write = function(s) end, setCursorPos = function() end, getSize = function() return 51, 19 end }
term = setmetatable({ redirect = function(t) local o = current current = t return o end, current = function() return current end, nativePaletteColour = function(c) return colours.unpackRGB(PAL[math.floor(math.log(c, 2) + 0.5) + 1]) end }, { __index = function(_, k) return function(...) return current[k](...) end end })
local say = print
function print(...) if current.getCursorPos then current.write(table.concat({ ... }, " ")) local _, y = current.getCursorPos() current.setCursorPos(1, y + 1) else say(...) end end
window = api("window.lua")
-- textutils: only what desktop uses, checked against JSON from the real server
textutils = { urlEncode = function(s) return (s:gsub("[^%w%-_%.~]", function(c) return ("%%%02X"):format(c:byte()) end)) end }
textutils.unserialise = function(s) local f = load("return " .. s, "=", "t", {}) return f and f() end
function textutils.serialise(t) local l = {} for k, v in pairs(t) do l[#l + 1] = ("[%q]=%q"):format(k, v) end return "{" .. table.concat(l, ",") .. "}" end
function textutils.unserialiseJSON(s)
  local i = 1
  local function ws() i = s:find("%S", i) or #s + 1 end
  local value
  local function str() local out = {} i = i + 1 while true do local c = s:sub(i, i) if c == '"' then i = i + 1 return table.concat(out) elseif c == "\\" then local n = s:sub(i + 1, i + 1) if n == "u" then out[#out + 1] = utf8.char(tonumber(s:sub(i + 2, i + 5), 16)) i = i + 6 else out[#out + 1] = ({ n = "\n", t = "\t", r = "\r" })[n] or n i = i + 2 end else out[#out + 1] = c i = i + 1 end end end
  function value() ws() local c = s:sub(i, i)
    if c == "{" then local t = {} i = i + 1 ws() if s:sub(i, i) == "}" then i = i + 1 return t end while true do ws() local k = str() ws() i = i + 1 t[k] = value() ws() local d = s:sub(i, i) i = i + 1 if d == "}" then return t end end
    elseif c == "[" then local t = {} i = i + 1 ws() if s:sub(i, i) == "]" then i = i + 1 return t end while true do t[#t + 1] = value() ws() local d = s:sub(i, i) i = i + 1 if d == "]" then return t end end
    elseif c == '"' then return str() elseif s:find("^true", i) then i = i + 4 return true elseif s:find("^false", i) then i = i + 5 return false elseif s:find("^null", i) then i = i + 4 return nil end
    local n = s:match("^[%-%d%.eE%+]+", i) i = i + #n return tonumber(n) end
  return value()
end
local function path(p) return ROOT .. "/" .. p:gsub("^/", "") end
local function q(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
fs = { combine = function(a, b) return ((a .. "/" .. b):gsub("//+", "/"):gsub("^/", "")) end, isDir = function(p) return real_os.execute("test -d " .. q(path(p))) == true end, exists = function(p) return real_os.execute("test -e " .. q(path(p))) == true end,
  getDir = function(p) return p:match("^(.*)/[^/]*$") or "" end, isReadOnly = function(p) return p:find("^/?rom") ~= nil end, getFreeSpace = function() return 9e8 end, delete = function(p) real_os.remove(path(p)) end, move = function(a, b) real_os.rename(path(a), path(b)) end }
function fs.list(p) local l = {} for n in io.popen("command ls " .. q(path(p))):lines() do l[#l + 1] = n end return l end
function fs.getSize(p) local f = io.open(path(p), "rb") local n = f:seek("end") f:close() return n end
function fs.open(p, m) local f, e = io.open(path(p), m) if not f then return nil, e end return { readAll = function() return f:read("a") end, read = function(n) return f:read(n) end, seek = function(...) return f:seek(...) end, write = function(s) f:write(s) end, close = function() f:close() end } end
-- GPU
local ids, images, memory, made = 1, {}, 0, 0
local function int(...) for _, v in ipairs({ ... }) do assert(math.type(v) == "integer" or v % 1 == 0, "not whole: " .. tostring(v)) end end
local function image(w, h, def) made = made + 1 local ref = "i" .. made memory = memory + w * h * 4 images[ref] = { w = w, h = h, def = def } local gone return { ref = function() return ref end, getWidth = function() return w end, getHeight = function() return h end,
  free = function() assert(not gone, "freed twice") gone = true if images[ref] then memory = memory - w * h * 4 images[ref] = nil end end, getAsBuffer = function() local t = {} for v in io.popen("python3 px.py " .. def):read("a"):gmatch("%d+") do t[#t + 1] = tonumber(v) end return table.unpack(t) end } end
local sent = {}
local function surface(id, w, h, parent, x, y)
  local gone
  local t = { fill = function(c) op("F %d %d", id, (c or 0) & 0xFFFFFF) end,
    filledRectangle = function(a, b, c, d, col) assert(not gone) int(a, b, c, d, col) op("R %d %d %d %d %d %d", id, a, b, c, d, col & 0xFFFFFF) end,
    drawImage = function(a, b, ref) assert(not gone) int(a, b) local im = assert(images[ref], "Invalid reference") if not sent[ref] then sent[ref] = true op("I %s %s", ref, im.def) end op("D %d %d %d %s", id, a, b, ref) end,
    getSize = function() return w, h, BW, BH, S end }
  if parent then t.sync = function() assert(not gone, "used after free") op("B %d %d %d", id, x, y) end t.free = function() gone = true memory = memory - w * h * 4 op("X %d", id) end end
  return t
end
local gpu = surface(0, BW * S, BH * S)
op("N 0 %d %d", BW * S, BH * S)
local syncs = 0
function gpu.sync() syncs = syncs + 1 end
function gpu.createWindow(x, y, w, h) int(x, y, w, h) assert(w > 0 and h > 0) ids = ids + 1 memory = memory + w * h * 4 op("N %d %d %d", ids, w, h) return surface(ids, w, h, gpu, x, y) end
function gpu.imageFromBuffer(w, d) local hex = {} for i, v in ipairs(d) do hex[i] = ("%08x"):format(v & 0xFFFFFFFF) end return image(w, #d // w, ("hex:%d:%s"):format(w, table.concat(hex))) end
local files = {}
function gpu.decodeImage(...) local a = ... local s = type(a) == "table" and string.char(table.unpack(a)) or type(a) == "string" and files[a] or string.char(...)
  local h = 7 for i = 1, #s, 1 + #s // 3000 do h = (h * 31 + s:byte(i)) % 2 ^ 40 // 1 end local name = ("png/%d_%d"):format(#s, h) local f = io.open(name, "wb") f:write(s) f:close()
  if s:sub(2, 4) == "PNG" then return image(string.unpack(">I4", s, 17), string.unpack(">I4", s, 21), "file:" .. name) end
  assert(s:sub(1, 2) == "\255\216", "Could not load image") local i = 3 while true do local m, l = s:byte(i + 1), string.unpack(">I2", s, i + 2) if m >= 0xC0 and m <= 0xC2 then return image(string.unpack(">I2", s, i + 7), string.unpack(">I2", s, i + 5), "file:" .. name) end i = i + 2 + l end end
function gpu.newBuffer() local p = {} local r = "b" .. #files + math.random(1e9) return { write = function(...) p[#p + 1] = string.char(...) files[r] = table.concat(p) end, ref = function() return r end, free = function() files[r] = nil end } end
WIPES = 0 function gpu.clearVRAM() WIPES = WIPES + 1 for k in pairs(images) do images[k] = nil end memory = 0 end function gpu.refreshSize() end function gpu.setSize(s) assert(s <= 256) S = s op("N 0 %d %d", BW * S, BH * S) end
function gpu.getSize() return BW * S, BH * S, BW, BH, S end
function gpu.getUsedMemory() return memory end function gpu.getMaxMemory() return 67108864 end
local played, plays, speakerFull = {}, 0, 0
local speaker = { playAudio = function(t, v) if speakerFull > now then return false end assert(#t > 0 and #t <= 131072) plays = plays + #t speakerFull = now + #t / 48 - 500 seq = seq + 1 timers[#timers + 1] = { at = speakerFull, ev = { "speaker_audio_empty", "left" } } return true end, stop = function() speakerFull = 0 end }
peripheral = { find = function(t) if t == "tm_gpu" then return gpu elseif t == "speaker" and not NOSPEAKER then return speaker end end, getName = function() return "tm_gpu_1" end, isPresent = function() return true end }
http = { request = function(o) local f = io.popen(("curl -s -m 20 -w '%%{http_code}' -H 'X-Token: %s' '%s'"):format(o.headers["X-Token"], o.url)) local s = f:read("a") f:close() local code = tonumber(s:sub(-3)) s = s:sub(1, -4)
  local h = { readAll = function() return s end, close = function() end }
  if code == 200 then os.queueEvent("http_success", o.url, h) elseif code == 0 then os.queueEvent("http_failure", o.url, "Could not connect") else os.queueEvent("http_failure", o.url, "Conflict", h) end end }
parallel = { waitForAny = function(...) local co, filt = {}, {} for i, f in ipairs({ ... }) do co[i] = coroutine.create(f) end local ev = { n = 0 } while true do for i, c in ipairs(co) do if not filt[i] or filt[i] == ev[1] then local ok, w = coroutine.resume(c, table.unpack(ev, 1, ev.n)) if not ok then error(w, 0) end filt[i] = w if coroutine.status(c) == "dead" then return i end end end ev = table.pack(coroutine.yield()) end end }
shell = {}
local luaLoad = loadfile
function loadfile(p, mode, env) return luaLoad(p:sub(1, 1) == "/" and path(p) or p, "t", env or _G) end
local start = assert(loadfile("../../computer/desktop.lua"))
if os.getenv("PANEL") then
  local desktop = start
  colours_ = colours
  local app = assert(loadfile("app.lua"))()
  start = function() parallel.waitForAny(desktop, function() sleep(0.3) assert(loadfile("../../computer/panel.lua"))(app) end) end
end
local main = coroutine.create(start)
local bad = 0
local function give(...) local ok, e = coroutine.resume(main, ...) if not ok then say("CRASH", debug.traceback(main, e)) real_os.exit(1) end if coroutine.status(main) == "dead" then say("desktop ended") real_os.exit(1) end end
give()
local E = {}
function E.run(ms) local till = now + ms while true do
    while #queue > 0 do local e = table.remove(queue, 1) give(table.unpack(e, 1, e.n)) end
    table.sort(timers, function(a, b) return a.at < b.at end)
    if not timers[1] or timers[1].at > till then now = till return end
    local t = table.remove(timers, 1) now = math.max(now, t.at) if t.ev then give(table.unpack(t.ev)) else give("timer", t.id) end end end
local rawRun, seenToast = E.run, {}
function E.run(ms) rawRun(ms) for _, t in ipairs(_G.legionDesk and _G.legionDesk.test and _G.legionDesk.test.toasts or {}) do if not seenToast[t] then seenToast[t] = true say("     toast: " .. t.s) end end end
function E.touch(x, y) os.queueEvent("tm_monitor_touch", "tm_gpu_1", math.floor(x), math.floor(y), false) E.run(100) end
function E.type(s) for c in s:gmatch(".") do os.queueEvent("tm_keyboard_char", "right", c) end E.run(50) end
function E.key(k) os.queueEvent("tm_keyboard_key", "right", keys[k], false) os.queueEvent("tm_keyboard_key_up", "right", keys[k]) E.run(100) end
local shots = 0
function E.shot(n) shots = shots + 1 op("P %02d_%s_%dx%d", shots, n, BW, BH) end
function E.eq(what, a, b) if a ~= b then bad = bad + 1 say("FAIL " .. what, a, "want", b) else say("ok   " .. what) end end
function E.stats() return { memory = memory, plays = plays, syncs = syncs, now = now, W = BW * S, H = BH * S } end
E.desk = function() return _G.legionDesk end
E.say = say
E.toasts = function() for _, t in ipairs(E.desk().test.toasts) do say("     toast: " .. t.s) end end
E.jump = function(ms) now = now + ms end
assert(loadfile(SCRIPT))(E)
stream:close()
say(bad == 0 and "ALL OK" or bad .. " failed")
