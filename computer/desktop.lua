-- desktop: windows, a task bar and programs on a high resolution GPU monitor (Legion Peripherals).
-- Programs are files in /desktop/apps. Each returns { id, name, icon, order, w, h, create = function(win, arg) },
-- create fills in win.draw(win, w, h) and, when needed, char, key, keyup, event, tick, close.
-- autocraft's panel runs in a window too, it finds this program through _G.legionDesk.
-- Needs /fonts and /icons (fonts.py, icons.py) and pictures in /desktop. Input: touch, keyboard block, its mouse.
local CFG = "/desktop.cfg"
local cfg = { wall = "noc", volume = 1, delay = 0, size = 1, backend = "http://127.0.0.1:20280", token = "" }
do
  local f = fs.open(CFG, "r")
  if f then
    for k, v in pairs(textutils.unserialise(f.readAll() or "") or {}) do cfg[k] = v end
    f.close()
  end
end
local function save()
  local f = fs.open(CFG .. ".new", "w")
  f.write(textutils.serialise(cfg))
  f.close()
  fs.delete(CFG)
  fs.move(CFG .. ".new", CFG)
end

local C = {
  bg = 0x0F151D, side = 0x141C26, card = 0x1B2531, cardHi = 0x263445, key = 0x2A394B, keyHi = 0x3A4D64,
  line = 0x30415A, dark = 0x080B10, white = 0xF1F5F9, dim = 0x8FA1B8, blue = 0x4C9DFF, green = 0x3FD68B,
  yellow = 0xFFC857, red = 0xFF6464, orange = 0xFF9A4D, cyan = 0x3CCFDD, violet = 0xA78BFA,
}
local real, realName, W, H     -- the GPU and its size
local g, gw, gh, hits          -- where drawing goes now
local ui = 1
local function U(n) return math.floor(n * ui + 0.5) end
local function onto(gpu, w, h) g, gw, gh, hits = gpu, w, h, {} return hits end

local function mix(a, b, part)
  local out = 0
  for _, unit in ipairs({ 65536, 256, 1 }) do
    local x, y = math.floor(a / unit) % 256, math.floor(b / unit) % 256
    out = out + math.floor(x + (y - x) * part + 0.5) * unit
  end
  return out
end

local FONT_SIZES = { 12, 13, 14, 16, 18, 20, 22, 24, 28, 32, 36, 44, 56 }
local STYLES = { t = { "r", 14 }, s = { "r", 16 }, sb = { "b", 16 }, m = { "r", 20 }, mb = { "b", 20 }, l = { "b", 28 }, xl = { "b", 44 } }
local fontFiles, fonts = {}, {}

local function loadFont(key)
  local f = fs.open("/fonts/" .. key .. ".fnt", "rb")
  if not f then error("brak pliku /fonts/" .. key .. ".fnt", 0) end
  local data = f.readAll()
  f.close()
  local height, ascent, hi, lo = data:byte(1, 4)
  local font, at = { height = height, ascent = ascent, data = data, glyphs = {}, images = {} }, 5
  for _ = 1, hi * 256 + lo do
    local a, b, w, h, x, y, advance = data:byte(at, at + 6)
    font.glyphs[a * 256 + b] = { w = w, h = h, x = x - 64, y = y, advance = advance, at = at + 6 }
    at = at + 7 + w * h
  end
  return font
end
local function fontOf(style)
  local font = fonts[style]
  if not font then
    local face, size = STYLES[style][1], STYLES[style][2] * ui
    local best = FONT_SIZES[1]
    for _, n in ipairs(FONT_SIZES) do if n <= size * 1.05 then best = n end end
    local key = face .. best
    fontFiles[key] = fontFiles[key] or loadFont(key)
    font = fontFiles[key]
    fonts[style] = font
  end
  return font
end

-- UTF-8 or, for names from the game, Latin-1 -> list of code points
local decoded, decodedCount = {}, 0
local function codes(s)
  local list = decoded[s]
  if list then return list end
  list = {}
  local i, n = 1, #s
  while i <= n do
    local a, b, c = s:byte(i, i + 2)
    if a >= 0xC2 and a < 0xE0 and b and b >= 0x80 and b < 0xC0 then
      list[#list + 1] = (a - 0xC0) * 64 + b - 0x80
      i = i + 2
    elseif a >= 0xE0 and a < 0xF0 and c and b >= 0x80 and b < 0xC0 and c >= 0x80 and c < 0xC0 then
      list[#list + 1] = (a - 0xE0) * 4096 + (b - 0x80) * 64 + c - 0x80
      i = i + 3
    else
      list[#list + 1] = a
      i = i + 1
    end
  end
  if decodedCount > 3000 then decoded, decodedCount = {}, 0 end
  decoded[s], decodedCount = list, decodedCount + 1
  return list
end
local function width(s, style)
  local font, n = fontOf(style), 0
  local missing = font.glyphs[63]
  for _, code in ipairs(codes(s)) do n = n + (font.glyphs[code] or missing).advance end
  return n
end
local function glyphImage(font, code, glyph, colour)
  local images = font.images[colour]
  if not images then images = {} font.images[colour] = images end
  local image = images[code]
  if not image then
    local pixels, data, at = {}, font.data, glyph.at
    for i = 1, glyph.w * glyph.h do pixels[i] = data:byte(at + i) * 0x1000000 + colour end
    local picture = real.imageFromBuffer(glyph.w, pixels)
    image = { picture, picture.ref() }
    images[code] = image
  end
  return image[2]
end
-- y is the middle of the capital letters. align: nil left, "r" right edge at x, "c" centred on x.
-- max: cut with dots when wider. Returns the width drawn.
local function text(x, y, s, colour, style, align, max)
  s, style, colour = tostring(s), style or "m", colour or C.white
  local font = fontOf(style)
  local list, w = codes(s), width(s, style)
  local missing = font.glyphs[63]
  local count, dots = #list, false
  if max and w > max then
    dots = true
    local room = max - font.glyphs[0x2026].advance
    count, w = 0, 0
    for i, code in ipairs(list) do
      local advance = (font.glyphs[code] or missing).advance
      if w + advance > room then break end
      count, w = i, w + advance
    end
    if count == 0 then return 0 end
    w = w + font.glyphs[0x2026].advance
  end
  if align == "r" then x = x - w elseif align == "c" then x = x - w / 2 end
  local at, top = math.floor(x), math.floor(y + font.glyphs[72].h / 2 - font.ascent)
  local function put(code)
    local glyph = font.glyphs[code]
    if not glyph then code, glyph = 63, missing end
    if glyph.w > 0 then g.drawImage(at + glyph.x, top + glyph.y, glyphImage(font, code, glyph, colour), true) end
    at = at + glyph.advance
  end
  for i = 1, count do put(list[i]) end
  if dots then put(0x2026) end
  return w
end
local function wrap(s, w, style, most)
  local lines, line = {}, ""
  for word in s:gmatch("%S+") do
    local try = line == "" and word or line .. " " .. word
    if line == "" or width(try, style) <= w then line = try else lines[#lines + 1], line = line, word end
  end
  if line ~= "" then lines[#lines + 1] = line end
  if most and #lines > most then
    lines[most] = table.concat(lines, " ", most)
    for i = #lines, most + 1, -1 do lines[i] = nil end
  end
  return lines
end

-- shapes ---------------------------------------------------------------------------------
local function rect(x, y, w, h, c)
  x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
  if x < 1 then x, w = 1, w + x - 1 end
  if y < 1 then y, h = 1, h + y - 1 end
  w, h = math.min(w, gw - x + 1), math.min(h, gh - y + 1)
  if w > 0 and h > 0 then g.filledRectangle(x, y, w, h, c - 0x1000000) end
end
local corners = {}
local function corner(r, c) -- four smooth quarters of a circle
  local key = r * 0x1000000 + c
  local set = corners[key]
  if not set then
    set = {}
    for i = 1, 4 do
      local pixels = {}
      for y = 1, r do
        for x = 1, r do
          local dx = (i == 1 or i == 3) and r - x + 0.5 or x - 0.5
          local dy = i <= 2 and r - y + 0.5 or y - 0.5
          local part = math.max(0, math.min(1, r - math.sqrt(dx * dx + dy * dy) + 0.5))
          pixels[#pixels + 1] = math.floor(part * 255 + 0.5) * 0x1000000 + c
        end
      end
      local picture = real.imageFromBuffer(r, pixels)
      set[i] = { picture, picture.ref() }
    end
    corners[key] = set
  end
  return set
end
local function box(x, y, w, h, r, c)
  x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
  if w < 1 or h < 1 then return end
  r = math.min(math.floor(r), math.floor(w / 2), math.floor(h / 2))
  if r < 2 then return rect(x, y, w, h, c) end
  rect(x + r, y, w - 2 * r, r, c)
  rect(x, y + r, w, h - 2 * r, c)
  rect(x + r, y + h - r, w - 2 * r, r, c)
  local set = corner(r, c)
  g.drawImage(x, y, set[1][2], true)
  g.drawImage(x + w - r, y, set[2][2], true)
  g.drawImage(x, y + h - r, set[3][2], true)
  g.drawImage(x + w - r, y + h - r, set[4][2], true)
end
local function bar(x, y, w, h, part, c, back)
  box(x, y, w, h, h / 2, back or C.dark)
  part = math.max(0, math.min(1, part))
  if part > 0 then box(x, y, math.max(h, w * part), h, h / 2, c) end
end
-- Item pictures: /icons/<ns>.idx says where a PNG file (after 2 bytes of length) starts in <ns>.bin.
local iconIndex, icons, iconCount = {}, {}, 0
local function loadIcon(name, size)
  local ns, path = name:match("^([^:]+):(.+)$")
  if not ns then return end
  if iconIndex[ns] == nil then
    local f = fs.open("/icons/" .. ns .. ".idx", "r")
    iconIndex[ns] = f and f.readAll() or false
    if f then f.close() end
  end
  local index = iconIndex[ns]
  local _, stop = (index or ""):find("\n" .. path .. " ", 1, true)
  local at = stop and tonumber(index:match("^%d+", stop + 1))
  local f = at and fs.open("/icons/" .. ns .. ".bin", "rb")
  if not f then return end
  f.seek("set", at)
  local hi, lo = f.read(2):byte(1, 2)
  local png = f.read(hi * 256 + lo)
  f.close()
  local bytes = {}
  for i = 1, #png, 200 do
    local part = { png:byte(i, i + 199) }
    for k = 1, #part do bytes[i + k - 1] = part[k] end
  end
  local picture = real.decodeImage(bytes)
  local from = picture.getWidth()
  if size == from then return picture end
  -- another size: every new pixel is the average of the part of the picture it covers
  local old, new, step = { picture.getAsBuffer() }, {}, from / size -- one value per pixel
  picture.free()
  for y = 0, size - 1 do
    local y1, y2 = y * step, (y + 1) * step
    for x = 0, size - 1 do
      local x1, x2 = x * step, (x + 1) * step
      local a, r, g, b, area = 0, 0, 0, 0, 0
      for sy = math.floor(y1), math.min(from, math.ceil(y2)) - 1 do
        local dy = math.min(y2, sy + 1) - math.max(y1, sy)
        for sx = math.floor(x1), math.min(from, math.ceil(x2)) - 1 do
          local part = dy * (math.min(x2, sx + 1) - math.max(x1, sx))
          local c = old[sy * from + sx + 1] % 0x100000000
          local alpha = math.floor(c / 0x1000000) * part
          area = area + part
          a, r = a + alpha, r + alpha * (math.floor(c / 65536) % 256)
          g, b = g + alpha * (math.floor(c / 256) % 256), b + alpha * (c % 256)
        end
      end
      if a > 0 then r, g, b = math.floor(r / a + 0.5), math.floor(g / a + 0.5), math.floor(b / a + 0.5) end
      new[#new + 1] = math.floor(a / area + 0.5) * 0x1000000 + r * 65536 + g * 256 + b
    end
  end
  return real.imageFromBuffer(size, new)
end
local function icon(x, y, name, size)
  local key = size .. name
  local image = icons[key]
  if image == nil then
    local ok, p = pcall(loadIcon, name, size)
    image = ok and p and { p, p.ref() } or false
    icons[key] = image
  end
  if image then g.drawImage(math.floor(x), math.floor(y), image[2], true)
  else box(x, y, size, size, size * 0.2, C.key) end
end

-- widgets --------------------------------------------------------------------------------
local LOOKS = { plain = { C.key, C.white }, main = { C.blue, C.dark }, warn = { 0x5A2A33, 0xFFB3B3 }, ghost = { C.card, C.dim }, good = { 0x1F5A40, 0xB8F5D6 } }
local function hit(x, y, w, h, fn) hits[#hits + 1] = { x, y, x + w - 1, y + h - 1, fn } end
local function hitAt(list, x, y)
  for i = #list, 1, -1 do local h = list[i] if x >= h[1] and x <= h[3] and y >= h[2] and y <= h[4] then return h end end
end
local function button(x, y, w, h, caption, fn, look, style)
  local c = LOOKS[look or "plain"]
  box(x, y, w, h, U(9), fn and c[1] or C.card)
  text(x + w / 2, y + h / 2, caption, fn and c[2] or C.dim, style or "sb", "c", w - U(8))
  if fn then hit(x, y, w, h, fn) end
end
local function row(x, y, w, h, list) -- { caption, fn, look, share }
  local sum, gap = 0, U(8)
  for _, b in ipairs(list) do sum = sum + (b[4] or 1) end
  local part = (w - gap * (#list - 1)) / sum
  for _, b in ipairs(list) do
    local bw = part * (b[4] or 1)
    button(x, y, bw, h, b[1], b[2], b[3], b[5])
    x = x + bw + gap
  end
end
-- Rows with buttons at the right to scroll; `each` draws one: each(item, x, y, w, h, i)
local function list(win, x, y, w, h, items, rh, each, tap)
  local per = math.max(1, math.floor(h / rh))
  local most = math.max(0, #items - per)
  win.per = per
  win.scroll = math.max(0, math.min(most, win.scroll or 0))
  local lw = most > 0 and w - U(48) or w
  for i = 1, per do
    local item = items[win.scroll + i]
    if not item then break end
    local yy = y + (i - 1) * rh
    each(item, x, yy, lw, rh, win.scroll + i)
    if tap then hit(x, yy, lw, rh, function() tap(item, win.scroll + i) end) end
  end
  if most > 0 then
    local bx, bh = x + w - U(40), U(40)
    button(bx, y, U(40), bh, "↑", function() win.scroll = win.scroll - per end)
    button(bx, y + h - bh, U(40), bh, "↓", function() win.scroll = win.scroll + per end)
    local th = h - 2 * bh - U(16)
    if th > U(20) then
      rect(bx + U(18), y + bh + U(8), U(4), th, C.card)
      local size = math.max(U(12), th * per / #items)
      rect(bx + U(18), y + bh + U(8) + (th - size) * win.scroll / most, U(4), size, C.dim)
    end
  end
end
local function clockText(s)
  s = math.max(0, math.floor(s))
  local h, m = math.floor(s / 3600), math.floor(s / 60) % 60
  if h > 0 then return ("%d:%02d:%02d"):format(h, m, s % 60) end
  return ("%d:%02d"):format(m, s % 60)
end

-- a picture file (PNG or JPEG) as a string -> { image, ref }
local function picture(data)
  local image
  if #data <= 100000 then image = real.decodeImage(data:byte(1, -1))
  else
    local buffer = real.newBuffer(#data)
    for i = 1, #data, 4000 do buffer.write(data:byte(i, i + 3999)) end
    local ok, result = pcall(real.decodeImage, buffer.ref())
    buffer.free()
    if not ok then error(result, 0) end
    image = result
  end
  return { image, image.ref() }
end

-- the PC -----------------------------------------------------------------------------------
local asked, askCount = {}, 0
-- done(answer, problem); answer is a table, or a string when `raw`
local function ask(path, query, done, raw)
  askCount = askCount + 1
  local words = { "_=" .. askCount }
  for k, v in pairs(query or {}) do words[#words + 1] = k .. "=" .. textutils.urlEncode(tostring(v)) end
  local url = cfg.backend .. path .. "?" .. table.concat(words, "&")
  asked[url] = { done = done, raw = raw }
  local ok, err = pcall(http.request, { url = url, headers = { ["X-Token"] = cfg.token }, binary = true, timeout = 30 })
  if not ok then asked[url] = nil done(nil, tostring(err)) end
end
local function answered(url, handle, err)
  local a = asked[url]
  if not a then if handle then handle.close() end return end
  asked[url] = nil
  local data = handle and handle.readAll()
  if handle then handle.close() end
  if err then
    local t = data and textutils.unserialiseJSON(data)
    return a.done(nil, t and t.error or "offline")
  end
  if a.raw then return a.done(data) end
  a.done(textutils.unserialiseJSON(data or "") or {})
end

-- windows ----------------------------------------------------------------------------------
local wins, apps, all = {}, {}, true -- wins: bottom to top. all: draw the whole screen again
local menu, osk, grab, shift = false, false, nil, false
local toasts, wall = {}, nil
local BAR, TITLE = 48, 36
local external                       -- autocraft's panel
local open, D

local function notify(s, colour)
  toasts[#toasts + 1] = { s = tostring(s), c = colour or C.blue, till = os.clock() + 5 }
  if #toasts > 4 then table.remove(toasts, 1) end
  all = true
end
local function topWin() for i = #wins, 1, -1 do if not wins[i].min then return wins[i] end end end
local function wake(win) if win.external then os.queueEvent("autocraft_draw") else win.dirty = true end end
local function surface(win) -- a new picture for the window, its size or place has changed
  if win.gpu then pcall(win.gpu.free) end
  win.gpu = nil
  if not win.full then win.gpu = real.createWindow(win.x, win.y + U(TITLE), win.w, win.h) end
  all = true
  wake(win)
end
local function place(win, x, y, w, h) -- x, y: of the title bar; w, h: of the content
  local bottom = H - U(BAR)
  w, h = math.floor(math.min(w or win.w, W)), math.floor(math.min(h or win.h, bottom - U(TITLE)))
  win.x = math.floor(math.max(1, math.min(W - w + 1, x or win.x)))
  win.y = math.floor(math.max(1, math.min(bottom - U(TITLE) - h + 1, y or win.y)))
  win.w, win.h = w, h
  surface(win)
end
local function snap(win, how)
  if win.snap == how or not how then
    local o = win.old or { 1, 1, win.w, win.h }
    win.snap = nil
    return place(win, o[1], o[2], o[3], o[4])
  end
  if not win.snap then win.old = { win.x, win.y, win.w, win.h } end
  win.snap = how
  local h = H - U(BAR) - U(TITLE)
  if how == "all" then place(win, 1, 1, W, h)
  else place(win, how == "left" and 1 or math.floor(W / 2) + 1, 1, math.floor(W / 2), h) end
end
local function focus(win)
  for i, w in ipairs(wins) do if w == win then table.remove(wins, i) break end end
  wins[#wins + 1] = win
  if win.min then win.min = false wake(win) end
  all = true
end
local function close(win)
  for i, w in ipairs(wins) do
    if w == win then
      table.remove(wins, i)
      if win.close then
        local ok, err = pcall(win.close, win)
        if not ok then notify(err, C.red) end
      end
      if win.gpu then pcall(win.gpu.free) end
      if external and external.win == win then external.win = nil end
      if grab == win then grab = nil end
      all = true
      return
    end
  end
end
local function fullscreen(win, on)
  if (win.full or false) == on then return end
  win.full = on or nil
  osk = false
  surface(win)
end
local lost = -100
local function crashed(win, err)
  if tostring(err):find("Invalid reference") and os.clock() - lost > 20 then -- someone cleared the GPU: load everything again
    lost = os.clock()
    return os.queueEvent("desk_restart")
  end
  notify(win.title .. ": " .. tostring(err), C.red)
  close(win)
end
local function safely(win, name, ...)
  if not win[name] then return end
  local ok, err = pcall(win[name], win, ...)
  if not ok then crashed(win, err) end
  return ok and err
end
function open(id, arg)
  menu, all = false, true
  for _, win in ipairs(wins) do
    if win.app.id == id and not win.app.many then
      focus(win)
      if arg ~= nil then safely(win, "open", arg) win.dirty = true end
      return win
    end
  end
  local app
  for _, a in ipairs(apps) do if a.id == id then app = a end end
  if not app then return notify("Nie ma programu " .. tostring(id), C.red) end
  local n = #wins % 6
  local win = { app = app, title = app.name, x = U(110) + n * U(34), y = U(26) + n * U(26), w = U(app.w or 760), h = U(app.h or 520), dirty = true }
  if app.id == "craft" and external then win.external, external.win = true, win end
  wins[#wins + 1] = win
  if app.max or win.w > W * 0.9 then
    win.w, win.h = math.min(win.w, math.floor(W * 0.8)), math.min(win.h, math.floor(H * 0.7))
    snap(win, "all")
  else place(win) end
  local ok, err = pcall(app.create, win, arg)
  if not ok then crashed(win, err) return end
  return win
end

-- keyboard: the block or the letters on the screen -> the window on top
local function sendChar(ch)
  local win = topWin()
  if not win or menu then return end
  if win.external then os.queueEvent("tm_keyboard_char", external.id, ch) else safely(win, "char", ch) win.dirty = true end
end
local function sendKey(key, held)
  local win = topWin()
  if key == keys.f1 then menu, all = not menu, true return end
  if not win then return end
  if key == keys.f4 then return close(win) end
  if win.external then return os.queueEvent("tm_keyboard_key", external.id, key, held) end
  if (key == keys.pageUp or key == keys.pageDown) and win.per and not win.ownKeys then
    win.scroll = (win.scroll or 0) + (key == keys.pageUp and -win.per or win.per)
  else safely(win, "key", key, held) end
  win.dirty = true
end

-- drawing the screen -----------------------------------------------------------------------
local screenHits, barHits = {}, {}
local ICON = 48
local function loadWall()
  if wall then pcall(wall[1].free) wall = nil end
  local f = fs.open("/desktop/" .. cfg.wall .. ".jpg", "rb")
  if not f then return end
  local data = f.readAll()
  f.close()
  local ok, p = pcall(picture, data)
  if ok then wall = p end
end
local function drawIcons()
  local x, y, step = U(22), U(22), U(104)
  for _, app in ipairs(apps) do
    if y + step > H - U(BAR) then x, y = x + U(112), U(22) end
    icon(x + U(24), y, app.icon, ICON)
    local w = math.min(U(96), width(app.name, "sb"))
    box(x + U(48) - w / 2 - U(7), y + U(55), w + U(14), U(24), U(8), 0x0B111B)
    text(x + U(48), y + U(67), app.name, C.white, "sb", "c", U(96))
    hit(x, y - U(6), U(96), step - U(6), function() open(app.id) end)
    y = y + step
  end
end
local function drawTitle(win, top)
  local x, y, w, h = win.x, win.y, win.w, U(TITLE)
  local c = grab == win and C.blue or top and 0x22303F or 0x18212C
  rect(x - 1, y - 1, w + 2, h + win.h + 2, grab == win and C.blue or C.line)
  rect(x, y, w, h, c)
  icon(x + U(8), y + (h - 24) / 2, win.app.icon, 24)
  hit(x, y, w, h, function() if grab == win then grab = nil else grab = win end end)
  local bw = U(40)
  local bx = x + w - bw
  local function small(draw, fn, back)
    if back then rect(bx, y, bw, h, back) end
    draw(bx + bw / 2, y + h / 2)
    hit(bx, y, bw, h, fn)
    bx = bx - bw
  end
  local ink = top and C.white or C.dim
  local r = U(6)
  small(function(a, b) text(a, b, "×", ink, "mb", "c") end, function() close(win) end, top and 0x7A2B36 or nil)
  local function frame(a, b) rect(a - r, b - r, 2 * r, 2 * r, ink) rect(a - r + 2, b - r + 2, 2 * r - 4, 2 * r - 4, c) end
  small(frame, function() snap(win, win.snap == "all" and "all" or "all") end)
  small(function(a, b) frame(a, b) rect(a, b - r, r, 2 * r, ink) end, function() snap(win, "right") end)
  small(function(a, b) frame(a, b) rect(a - r, b - r, r, 2 * r, ink) end, function() snap(win, "left") end)
  small(function(a, b) rect(a - r, b + r - 2, 2 * r, 2, ink) end, function() win.min, all = true, true end)
  text(x + U(40), y + h / 2, win.title, ink, "sb", nil, bx - x - U(40))
end
local function drawBar()
  local h = U(BAR)
  local y = H - h + 1
  rect(1, y, W, h, 0x0B1119)
  rect(1, y, W, 1, C.line)
  hit(1, y, W, h, function() end)
  box(U(8), y + U(6), U(92), h - U(12), U(9), menu and C.blue or C.key)
  local s, a, b = U(7), U(22), y + h / 2 -- four squares
  for i = 0, 3 do rect(a + (i % 2) * (s + 2), b - s - 1 + math.floor(i / 2) * (s + 2), s, s, menu and C.dark or C.blue) end
  text(U(46), b, "Start", menu and C.dark or C.white, "sb")
  hit(U(8), y, U(92), h, function() menu = not menu end)
  local right = W - U(12)
  text(right, b, os.date("%H:%M"), C.white, "mb", "r")
  right = right - U(68)
  box(right - U(52), y + U(6), U(52), h - U(12), U(9), osk and C.blue or C.key)
  for i = 0, 5 do rect(right - U(40) + (i % 3) * U(10), b - U(7) + math.floor(i / 3) * U(8), U(6), U(5), osk and C.dark or C.dim) end
  hit(right - U(52), y, U(52), h, function() osk = not osk end)
  right = right - U(62)
  local x = U(112)
  local top = topWin()
  local cw = math.min(U(180), (right - x) / math.max(1, #wins) - U(6))
  local sorted = {}
  for _, win in ipairs(wins) do sorted[#sorted + 1] = win end
  for i, win in ipairs(sorted) do if not win.nr then D.count = (D.count or 0) + 1 win.nr = D.count end end
  table.sort(sorted, function(p, q) return p.nr < q.nr end)
  for _, win in ipairs(sorted) do
    local on = win == top
    box(x, y + U(6), cw, h - U(12), U(9), on and C.cardHi or C.side)
    icon(x + U(8), b - 12, win.app.icon, 24)
    if cw > U(70) then text(x + U(38), b, win.title, on and C.white or C.dim, "s", nil, cw - U(44)) end
    if on then rect(x + U(12), y + h - U(8), cw - U(24), 2, C.blue) end
    hit(x, y, cw, h, function() if win == topWin() then win.min = true else focus(win) end end)
    x = x + cw + U(6)
  end
end
local confirm -- a question before something that stops programs
local function drawMenu()
  local rh, w = U(54), U(330)
  local h = #apps * rh + U(112)
  local x, y = U(8), H - U(BAR) - h - U(6)
  hit(1, 1, W, H, function() menu, confirm = false, nil end)
  box(x - 1, y - 1, w + 2, h + 2, U(14), C.line)
  box(x, y, w, h, U(14), C.side)
  hit(x, y, w, h, function() end)
  text(x + U(18), y + U(26), "Legion OS", C.white, "mb")
  text(x + w - U(18), y + U(26), "komputer " .. os.getComputerID(), C.dim, "s", "r")
  for i, app in ipairs(apps) do
    local yy = y + U(48) + (i - 1) * rh
    icon(x + U(16), yy + (rh - 32) / 2, app.icon, 32)
    text(x + U(62), yy + rh / 2, app.name, C.white, "m", nil, w - U(80))
    hit(x, yy, w, rh, function() open(app.id) end)
  end
  local yy = y + h - U(54)
  if confirm then
    row(x + U(12), yy, w - U(24), U(42), { { confirm[1], confirm[2], "warn", 2 }, { "Nie", function() confirm = nil end } })
  else
    row(x + U(12), yy, w - U(24), U(42), {
      { "Odśwież pulpit", function() os.queueEvent("desk_restart") end },
      { "Restart", function() confirm = { "Restart komputera?", os.reboot } end, "warn", 0.7 } })
  end
end
local function drawKeys()
  local h, w = U(262), math.min(W, U(900))
  local x, y = math.floor((W - w) / 2) + 1, H - U(BAR) - h
  rect(x, y, w, h, 0x0B1119)
  rect(x, y, w, 1, C.line)
  hit(x, y, w, h, function() end)
  local kh = (h - U(12)) / 5
  local rows = shift and { "!@#$%^&*()", "QWERTYUIOP", "ASDFGHJKL\"", "ZXCVBNM<>?" } or { "1234567890", "qwertyuiop", "asdfghjkl'", "zxcvbnm,./" }
  for r, keysOf in ipairs(rows) do
    local l = {}
    for k in keysOf:gmatch(".") do l[#l + 1] = { k, function() sendChar(k) end, nil, 1, "m" } end
    row(x + U(8), y + U(8) + (r - 1) * kh, w - U(16), kh - U(7), l)
  end
  row(x + U(8), y + U(8) + 4 * kh, w - U(16), kh - U(7), {
    { "Shift", function() shift = not shift end, shift and "main" or nil, 1.3 }, { "-", function() sendChar(shift and "_" or "-") end }, { "=", function() sendChar(shift and "+" or "=") end },
    { ";", function() sendChar(shift and ":" or ";") end }, { "spacja", function() sendChar(" ") end, nil, 3 }, { "←", function() sendKey(keys.left) end }, { "→", function() sendKey(keys.right) end },
    { "Usuń", function() sendKey(keys.backspace) end, "warn", 1.4 }, { "Enter", function() sendKey(keys.enter) end, "main", 1.5 } })
end
local function drawToasts()
  local y = H - U(BAR) - U(12)
  for _, t in ipairs(toasts) do
    local lines = wrap(t.s, U(330), "s", 4)
    local h = #lines * U(22) + U(20)
    y = y - h
    local x = W - U(380)
    box(x, y, U(366), h, U(10), C.cardHi)
    rect(x + U(10), y + U(10), U(4), h - U(20), t.c)
    for i, s in ipairs(lines) do text(x + U(24), y + U(10) + (i - 0.5) * U(22), s, C.white, "s", nil, U(330)) end
    hit(x, y, U(366), h, function() t.till = 0 end)
    y = y - U(8)
  end
end
local function render(win)
  local list = onto(win.gpu, win.w, win.h)
  if not win.keep then g.fill(C.bg - 0x1000000) end
  safely(win, "draw", win.w, win.h)
  win.hits, win.dirty, win.fresh = list, false, true
end
local function compose()
  local first = 1 -- nothing below a window as big as the screen can be seen
  for i, win in ipairs(wins) do if win.snap == "all" and not win.min then first = i end end
  local covered = wins[first] and wins[first].snap == "all" and not wins[first].min
  screenHits = onto(real, W, H)
  if not covered then
    if wall then g.fill(C.bg - 0x1000000) g.drawImage(math.floor((W - wall[1].getWidth()) / 2) + 1, math.floor((H - wall[1].getHeight()) / 2) + 1, wall[2]) else g.fill(0x16202C - 0x1000000) end
    drawIcons()
  end
  local top = topWin()
  for i = first, #wins do
    local win = wins[i]
    if not win.min then
      drawTitle(win, win == top)
      if win.gpu then win.gpu.sync() end
      hit(win.x, win.y + U(TITLE), win.w, win.h, win) -- a window instead of a function: goes on inside
    end
  end
  if menu then drawMenu() end
  if osk then drawKeys() end
  drawBar()
  drawToasts()
end
local function flush()
  if not W then return end
  local top = topWin()
  if top and top.full then
    if all or top.dirty or top.fresh then
      local list = onto(real, W, H)
      top.whole = all or top.dirty
      safely(top, "draw", W, H)
      top.hits, top.dirty, top.fresh = list, false, false
      if #toasts > 0 then drawToasts() end
      all = not topWin() or topWin() ~= top
      real.sync()
    end
    if not all then return end
    top = topWin()
    if top and top.full then return end
  end
  local under = false
  for i = #wins, 1, -1 do
    local win = wins[i]
    if win and not win.min then
      if win.dirty and not win.external then render(win) end
      if win.fresh and win ~= top then under = true end
    end
  end
  top = topWin()
  if all or under and not (top and top.snap == "all") or top and top.fresh and (menu or osk or #toasts > 0) then
    all = false
    compose()
    real.sync()
  elseif top and top.fresh and top.gpu then
    top.gpu.sync()
    real.sync()
  end
  for _, win in ipairs(wins) do win.fresh = false end
end

-- input ------------------------------------------------------------------------------------
local function touch(x, y, how, extra)
  local top = topWin()
  if top and top.full then
    local h = hitAt(top.hits or {}, x, y)
    if h then h[5](x, y) end
    top.dirty = true
    return
  end
  if grab then -- the second touch puts the window down
    local win = grab
    grab = nil
    if win.snap then win.snap = nil win.w, win.h = win.old[3], win.old[4] end
    return place(win, x - win.w / 2, y - U(TITLE) / 2)
  end
  local h = hitAt(screenHits, x, y)
  if not h then return end
  local win = h[5]
  if type(win) == "function" then all = true return win(x, y) end
  if win ~= top then focus(win) end
  local wx, wy = x - win.x + 1, y - win.y - U(TITLE) + 1
  if win.external then return os.queueEvent(how, external.id, wx, wy, extra) end
  local inner = hitAt(win.hits or {}, wx, wy)
  if inner then
    local ok, err = pcall(inner[5], wx, wy)
    if not ok then crashed(win, err) end
  elseif win.touch then safely(win, "touch", wx, wy) end
  win.dirty = true
end

-- autocraft's panel ---------------------------------------------------------------------------
local desk = { beat = os.clock(), era = 0, test = nil }
function desk.connect()
  external = { id = "desk:autocraft", win = external and external.win }
  local function to(name)
    return function(...) local win = external and external.win if win and win.gpu then return win.gpu[name](...) end end
  end
  for _, win in ipairs(wins) do if win.app.id == "craft" then win.external, external.win = true, win end end
  local gpu = { fill = to("fill"), filledRectangle = to("filledRectangle"), drawImage = to("drawImage"),
    imageFromBuffer = function(...) return real.imageFromBuffer(...) end, decodeImage = function(...) return real.decodeImage(...) end,
    setSize = function() end, refreshSize = function() end, clearVRAM = function() end }
  function gpu.getSize()
    local win = external and external.win
    local w, h = win and win.w or W, win and win.h or H - U(BAR) - U(TITLE)
    return w, h, math.max(1, math.floor(w / 256 + 0.5)), math.max(1, math.floor(h / 256 + 0.5)), 256
  end
  function gpu.sync()
    if external.win then external.win.fresh = true os.queueEvent("desk_flush") end
  end
  return gpu, external.id
end
function desk.visible()
  local win = external and external.win
  return win and win.gpu and not win.min and not (topWin() and topWin().full) or false
end

-- start ----------------------------------------------------------------------------------------
D = {
  C = C, U = U, cfg = cfg, save = save, text = text, width = width, wrap = wrap, rect = rect, box = box, bar = bar, icon = icon, button = button,
  row = row, list = list, hit = hit, clock = clockText, picture = picture, ask = ask, notify = notify, close = close, focus = focus, full = fullscreen,
  open = function(...) return open(...) end, place = place, snap = snap, glyphs = loadFont, glyph = glyphImage, wins = wins, apps = apps, toasts = toasts,
  gpu = function() return real end, target = function() return g end, screen = function() return W, H end, top = topWin,
  keyboard = function(on) if osk ~= on then osk, all = on, true end end, redraw = function() all = true end, reloadWall = function() loadWall() all = true end,
  resize = function() os.queueEvent("desk_restart") end,
}
desk.test = D
local function loadApps()
  for i = #apps, 1, -1 do apps[i] = nil end
  for _, name in ipairs(fs.list("/desktop/apps")) do
    local code, err = loadfile("/desktop/apps/" .. name, nil, _ENV)
    local ok, app
    if code then ok, app = pcall(code, D) err = app end
    if ok and type(app) == "table" then apps[#apps + 1] = app else notify(name .. ": " .. tostring(err), C.red) end
  end
  table.sort(apps, function(a, b) return (a.order or 99) < (b.order or 99) end)
end
local function boot(part, s)
  onto(real, W, H)
  g.fill(C.dark - 0x1000000)
  local x, y, r = W / 2, H / 2 - U(40), U(26)
  for i = 0, 3 do box(x - r - U(4) + (i % 2) * (r + U(8)), y - r - U(24) + math.floor(i / 2) * (r + U(8)), r, r, U(5), i / 4 < part and C.blue or C.key) end
  text(x, y + U(70), "Legion OS", C.white, "xl", "c")
  text(x, y + U(114), s, C.dim, "s", "c")
  bar(x - U(130), y + U(142), U(260), U(6), part, C.blue, C.key)
  real.sync()
  sleep(0)
end
local function attach()
  real = peripheral.find("tm_gpu")
  if not real then return false end
  realName = peripheral.getName(real)
  pcall(real.refreshSize)
  local _, _, bw, bh = real.getSize()
  if not bw or bw < 1 or bh < 1 then return false end
  desk.era = desk.era + 1 -- every picture is gone now, autocraft's too
  pcall(real.clearVRAM)
  local want = math.max(64, math.min(256, math.floor(math.min(1536 / bw, 1024 / bh) / 16) * 16))
  for _, size in ipairs({ want, 192, 128, 96, 64 }) do if size <= want and pcall(real.setSize, size) then break end end
  W, H = real.getSize()
  desk.blocks = bw .. "x" .. bh
  ui = math.max(0.55, math.min(1.25, math.min(W / 1280, H / 768))) * (cfg.size or 1)
  return true
end
local BROADCAST = { http_success = true, http_failure = true, speaker_audio_empty = true }
local function main()
  local beat, shown = os.startTimer(0.5), nil
  while true do
    local ev = table.pack(os.pullEventRaw())
    local e, a, b, c, d = table.unpack(ev, 1, 5)
    if e == "terminate" then return
    elseif e == "desk_restart" then return "again"
    elseif e == "timer" and a == beat then
      beat = os.startTimer(0.5)
      desk.beat = os.clock()
      local now = os.date("%H:%M")
      if now ~= shown then shown, all = now, true end
      for i = #toasts, 1, -1 do if toasts[i].till < os.clock() then table.remove(toasts, i) all = true end end
      for i = #wins, 1, -1 do if wins[i] and wins[i].tick then safely(wins[i], "tick") end end
    elseif e == "http_success" and asked[a] then answered(a, b)
    elseif e == "http_failure" and asked[a] then answered(a, c, b)
    elseif a == realName and (e == "tm_monitor_touch" or e == "tm_monitor_mouse_click") then touch(b, c, e, d)
    elseif a == realName and e == "tm_monitor_mouse_scroll" then
      local win = topWin()
      if win and win.external then os.queueEvent(e, external.id, b, c, d)
      elseif win then win.scroll = (win.scroll or 0) + (tonumber(d) or 0) win.dirty = true end
    elseif a == realName and (e == "tm_monitor_mouse_move" or e == "tm_monitor_mouse_exit") then
      local win = topWin()
      if win and win.external and not win.full then os.queueEvent(e, external.id, b and b - win.x + 1, c and c - win.y - U(TITLE) + 1) end
    elseif type(a) == "string" and a:find("^desk:") then -- our own message to autocraft
    elseif e == "tm_keyboard_char" then sendChar(tostring(b))
    elseif e == "tm_keyboard_paste" then for ch in tostring(b):gmatch("[ -~]") do sendChar(ch) end
    elseif e == "tm_keyboard_key" then sendKey(b, c)
    elseif e == "tm_keyboard_key_up" then
      local win = topWin()
      if win and win.keyup then safely(win, "keyup", b) end
    elseif e ~= "char" and e ~= "key" and e ~= "key_up" and e ~= "paste" and not e:find("^mouse_") and not e:find("^tm_") then
      for i = #wins, 1, -1 do if wins[i] and wins[i].event then safely(wins[i], "event", ev) end end
    end
    flush()
  end
end
local function watch() -- a bigger or smaller monitor; in its own coroutine because refreshSize waits
  while true do
    sleep(5)
    if real then
      local ok = peripheral.isPresent(realName) and pcall(real.refreshSize)
      local _, _, bw, bh
      if ok then _, _, bw, bh = real.getSize() end
      if not ok or bw .. "x" .. bh ~= desk.blocks then os.queueEvent("desk_restart") end
    end
  end
end

print("Legion OS")
local again, reopen = true, {}
_G.legionDesk = desk -- from now on autocraft leaves the GPU alone
while again do
  again = false
  desk.beat = os.clock() + 30 -- starting takes a moment
  while not attach() do print("Czekam na GPU z monitorem...") desk.beat = os.clock() + 30 sleep(3) end
  fonts, fontFiles, corners, icons, iconCount = {}, {}, {}, {}, 0
  for i = #wins, 1, -1 do close(wins[i]) end
  external, menu, osk, grab, all = external and { id = external.id } or nil, false, false, nil, true
  boot(0.1, "czcionki")
  for _, s in ipairs({ "s", "sb", "m", "mb", "l" }) do width("a", s) end
  boot(0.4, "programy")
  loadApps()
  boot(0.7, "tapeta i ikony")
  loadWall()
  for _, app in ipairs(apps) do icon(-200, -200, app.icon, ICON) icon(-200, -200, app.icon, 24) end
  boot(1, "gotowe")
  desk.beat = os.clock()
  for _, id in ipairs(reopen) do pcall(open, id) end
  reopen = {}
  local result
  local ok, err = pcall(parallel.waitForAny, function() result = main() end, watch)
  for _, win in ipairs(wins) do reopen[#reopen + 1] = win.app.id end
  for i = #wins, 1, -1 do close(wins[i]) end
  if not ok then
    if err == "Terminated" then break end
    print("Blad: " .. tostring(err))
    sleep(2)
    again = true
  else again = result == "again" end
end
_G.legionDesk = nil
