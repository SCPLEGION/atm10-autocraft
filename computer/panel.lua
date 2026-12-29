-- panel: touch screen for autocraft on a high resolution GPU monitor (Legion Peripherals).
-- autocraft.lua loads this file and passes `app` (its settings, state and actions).
-- Needs /fonts and /icons, made on the PC by fonts.py and icons.py. A GPU that is limited to 64 pixels
-- per block (the original Tom's Peripherals) gets the old panel, /panel64.lua, when that file is there.
-- Input: touch, a keyboard block (typing, arrows + enter) and the mouse while the keyboard is open.
local app = ...
local cfg = app.cfg

local C = {
  bg = 0x0B0F15, side = 0x111821, card = 0x17202C, cardHi = 0x202C3B, key = 0x253243, keyHi = 0x33445A,
  line = 0x2B394A, dark = 0x080B10, white = 0xF1F5F9, dim = 0x8A9BB0, blue = 0x4C9DFF, green = 0x3FD68B,
  yellow = 0xFFC857, red = 0xFF6464, orange = 0xFF9A4D, cyan = 0x3CCFDD, violet = 0xA78BFA,
}
local STATE = {
  [colours.red] = C.red, [colours.orange] = C.orange, [colours.yellow] = C.yellow, [colours.cyan] = C.cyan,
  [colours.lightGrey] = C.dim, [colours.lime] = C.green, [colours.green] = C.green,
}
local ORDER = { "home", "craft", "rules", "missing", "cpu", "reserve", "patterns" }
local SCALES = { 0.6, 0.7, 0.8, 0.9, 1, 1.15, 1.3, 1.5 }

local gpu, gpuName, W, H, S -- S: pixels per block
local sharp                 -- this GPU can do more than 64 pixels per block
local ui = 1                -- size of everything
local pages, tab = {}, "home"
local picker                -- a page shown instead of the tab, to choose an item
local pane                  -- details at the right side: { draw(x, y, w, h), key, char }
local osk = false           -- on-screen letters are visible
local typing = false        -- the last input came from the keyboard block
local hits, flash, hover = {}, nil, nil
local focus, focusOn
local tick = 0
local maxScroll, perPage = 0, 1
local history, journal = {}, {}

local function U(n) return math.floor(n * ui + 0.5) end
local function mix(a, b, part)
  local out = 0
  for _, unit in ipairs({ 65536, 256, 1 }) do
    local x, y = math.floor(a / unit) % 256, math.floor(b / unit) % 256
    out = out + math.floor(x + (y - x) * part + 0.5) * unit
  end
  return out
end

-- text -----------------------------------------------------------------------------------
-- autocraft writes plain ASCII for the computer's own screen, here the Polish letters come back.
local POLISH = {}
for word in ([[skladnikow=składników skladn=składn Wzor=Wzór wzor=wzór wzorow=wzorów regul=reguł Reguly=Reguły Blad=Błąd
juz=już wloz=włóż Lacze=Łączę poprzednia=poprzednią odpowiedz=odpowiedź Koduje=Koduję koduje=koduję zamowienie=zamówienie
Zamowione=Zamówione slotow=slotów lancuch=łańcuch przepisow=przepisów Siec=Sieć dziala=działa prad=prąd kanaly=kanały
zadnego=żadnego znalazlem=znalazłem Znalazlem=Znalazłem pokazuje=pokazuję dlugi=długi zakladce=zakładce]]):gmatch("%S+") do
  local plain, nice = word:match("(.-)=(.+)")
  POLISH[plain] = nice
end
local function polish(s) return (tostring(s):gsub("%a+", POLISH)) end

local FONT_SIZES = { 12, 13, 14, 16, 18, 20, 22, 24, 28, 32, 36, 44, 56 }
local STYLES = { s = { "r", 16 }, sb = { "b", 16 }, m = { "r", 20 }, mb = { "b", 20 }, l = { "b", 28 }, xl = { "b", 44 } }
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
    local picture = gpu.imageFromBuffer(glyph.w, pixels)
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
    if glyph.w > 0 then gpu.drawImage(at + glyph.x, top + glyph.y, glyphImage(font, code, glyph, colour), true) end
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
  w, h = math.min(w, W - x + 1), math.min(h, H - y + 1)
  if w > 0 and h > 0 then gpu.filledRectangle(x, y, w, h, c - 0x1000000) end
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
      local picture = gpu.imageFromBuffer(r, pixels)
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
  gpu.drawImage(x, y, set[1][2], true)
  gpu.drawImage(x + w - r, y, set[2][2], true)
  gpu.drawImage(x, y + h - r, set[3][2], true)
  gpu.drawImage(x + w - r, y + h - r, set[4][2], true)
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
  local picture = gpu.decodeImage(bytes)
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
  return gpu.imageFromBuffer(size, new)
end
local function iconSize(n) return math.max(16, math.floor(n * ui / 16 + 0.5) * 16) end -- whole pixels of the art
local function icon(x, y, name, size)
  local key = size .. name
  local image = icons[key]
  if image == nil then
    if iconCount >= 500 then -- keep the graphics memory free
      for _, old in pairs(icons) do if old then old[1].free() end end
      icons, iconCount = {}, 0
    end
    local ok, picture = pcall(loadIcon, name, size)
    if not ok and tostring(picture):find("VRAM") then error(picture, 0) end
    image = ok and picture and { picture, picture.ref() } or false
    icons[key], iconCount = image, iconCount + 1
  end
  if image then gpu.drawImage(math.floor(x), math.floor(y), image[2], true) return end
  box(x + size * 0.1, y + size * 0.1, size * 0.8, size * 0.8, size * 0.16, C.key) -- no picture: the first letter
  text(x + size / 2, y + size / 2, app.label(name):sub(1, 1):upper(), C.dim, "mb", "c")
end

-- touch ----------------------------------------------------------------------------------
local function hit(x, y, w, h, fn, kind) hits[#hits + 1] = { x, y, x + w - 1, y + h - 1, fn, kind } end
local function hitAt(p)
  for i = #hits, 1, -1 do
    local h = hits[i]
    if p and p.x >= h[1] and p.x <= h[3] and p.y >= h[2] and p.y <= h[4] then return h end
  end
end
local function inside(p, x, y, w, h) return p and p.x >= x and p.x < x + w and p.y >= y and p.y < y + h end
-- colour of something that can be touched, right now
local function live(c, x, y, w, h)
  if inside(flash, x, y, w, h) then return mix(c, C.white, 0.45) end
  if inside(hover, x, y, w, h) then return mix(c, C.white, 0.1) end
  return c
end
local LOOK = { -- background, letters
  main = { C.blue, C.dark }, ok = { C.green, C.dark }, stop = { C.red, C.dark }, plain = { C.key, C.white },
  danger = { C.key, C.red }, warn = { C.key, C.orange }, good = { C.key, C.green }, info = { C.key, C.yellow }, quiet = { C.card, C.dim },
}
local function button(x, y, w, h, caption, fn, look, kind, style)
  x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
  local paint = LOOK[look or "plain"]
  box(x, y, w, h, U(10), fn and live(paint[1], x, y, w, h) or paint[1])
  style = style or (paint[2] == C.dark and "mb" or "m")
  if width(caption, style) > w - U(8) then style = style == "mb" and "sb" or "s" end
  text(x + w / 2, y + h / 2, caption, paint[2], style, "c", w - U(6))
  if fn then hit(x, y, w, h, fn, kind) end
end
-- buttons sharing a width: { caption, fn, look, weight }
local function buttons(x, y, w, h, list, kind)
  local gap, total = U(8), 0
  for _, b in ipairs(list) do total = total + (b[4] or 1) end
  local unit = (w - gap * (#list - 1)) / total
  for _, b in ipairs(list) do
    local bw = unit * (b[4] or 1)
    button(x, y, bw, h, b[1], b[2], b[3], kind)
    x = x + bw + gap
  end
end
local function pill(x, y, s, c, align) -- small coloured label, y is its middle
  local w, h = width(s, "sb") + U(16), U(26)
  if align == "r" then x = x - w end
  box(x, y - h / 2, w, h, h / 2, mix(C.card, c, 0.22))
  text(x + w / 2, y, s, c, "sb", "c")
  return w
end

-- helpers --------------------------------------------------------------------------------
local function stock(name) return app.stock()[name] or 0 end
local function count(name) return app.craftable()[name] and app.short(stock(name)) or "auto" end
local function page() return picker or pages[tab] end
local function closePane() pane = nil end
local function go(name)
  tab, picker, pane, osk, focus = name, nil, nil, false, nil
  pages[name].filter, pages[name].sent = nil, nil
end
local function ruleOf(name) for _, r in ipairs(cfg.rules) do if r.name == name then return r end end end
local function full(rule) return stock(rule.name) >= rule.target * (rule.refill or app.refill) / 100 end
local function ruleState(rule)
  if rule.off then return "stop", C.dim end
  local s = app.state[rule.name]
  if s then return polish(s.text), STATE[s.colour] or C.white end
  return "ok", C.green
end
local function orderState(order)
  local s = app.state["@" .. order.name]
  if not cfg.on then return "pauza", C.dim end
  if s then return polish(s.text), STATE[s.colour] or C.white, s.missing end
  return "czeka", C.dim
end
local function fill(rule, c) -- colour of the bar of a rule
  return rule.off and C.keyHi or c == C.cyan and C.cyan or full(rule) and C.green or C.orange
end

-- details at the right side --------------------------------------------------------------
local keypad, rulePane
local function heading(x, y, w, name, above) -- picture, name and the X; returns the next free y
  local size = iconSize(64)
  button(x + w - U(44), y, U(44), U(44), "×", closePane, "danger", "x", "l")
  icon(x, y, name, size)
  local tx, tw = x + size + U(14), w - size - U(14) - U(54)
  local lines = wrap(app.label(name), tw, "mb", above and 2 or 3)
  local ty = y + U(12)
  if above then text(tx, ty, above, C.dim, "s", nil, tw) ty = ty + U(25) end
  for _, line in ipairs(lines) do text(tx, ty, line, C.white, "mb", nil, tw) ty = ty + U(25) end
  return y + math.max(size, ty - y - U(12)) + U(16)
end

local function setTarget(name)
  local rule = ruleOf(name)
  keypad("Ile ma być w ME", name, rule and rule.target, function(n)
    if n < 1 then return end
    if rule then rule.target = n else
      rule = { name = name, target = n }
      table.insert(cfg.rules, rule)
    end
    app.state[name] = nil
    app.save()
    go("rules")
    rulePane(rule)
  end)
end
local function setReserve(name)
  keypad("Zostaw zawsze", name, cfg.reserves[name], function(n)
    cfg.reserves[name] = n > 0 and n or nil
    app.save()
    go("reserve")
  end)
end
local function craft(name)
  local have = app.craftable()[name] and "Zrób teraz, w ME: " .. app.short(stock(name)) or "Bez wzoru, zakoduję sam"
  keypad(have, name, 1, function(n)
    if n >= 1 then app.order(name, n) end
    go("craft")
  end, "Craftuj")
end
local function recipes(name)
  if app.options(name) then go("patterns") end
end

function keypad(title, name, old, done, okText)
  local value, fresh = old and tostring(old) or "", true
  local function press(d)
    return function()
      if fresh then value, fresh = "", false end
      if #value < 9 then value = (value .. d):gsub("^0+(%d)", "%1") end
    end
  end
  local function add(n) return function() value, fresh = tostring(math.min(999999999, (fresh and 0 or tonumber(value) or 0) + n)), false end end
  local function finish() pane = nil done(tonumber(value) or 0) app.wake() end
  local function wipe() value, fresh = fresh and "" or value:sub(1, -2), false end
  osk = false
  pane = {
    char = function(ch) if ch:find("%d") then press(ch)() end end,
    key = function(k)
      if k == keys.backspace then wipe() return true end
      if k == keys.enter or k == keys.numPadEnter then finish() return true end
    end,
    draw = function(x, y, w, h)
      local top = heading(x, y, w, name, title)
      local kh = math.min(U(68), math.floor((y + h - top) / 6.9))
      box(x, top, w, kh, U(10), C.dark)
      text(x + w - U(16), top + kh / 2, value == "" and "0" or value, fresh and C.dim or C.yellow, "l", "r", w - U(24))
      top = top + kh + U(8)
      buttons(x, top, w, kh * 0.75, { { "+16", add(16), "quiet" }, { "+64", add(64), "quiet" }, { "+256", add(256), "quiet" }, { "+1k", add(1000), "quiet" } })
      top = top + kh * 0.75 + U(8)
      for r, row in ipairs({ "789", "456", "123" }) do
        local line = {}
        for k in row:gmatch(".") do line[#line + 1] = { k, press(k) } end
        buttons(x, top + (r - 1) * kh, w, kh - U(8), line)
      end
      buttons(x, top + 3 * kh, w, kh - U(8), { { "C", function() value, fresh = "", false end, "warn" }, { "0", press("0") }, { "←", wipe, "warn" } })
      buttons(x, top + 4 * kh, w, kh - U(4), { { "Anuluj", closePane }, { okText or "OK", finish, "ok", 1.6 } }, "main")
    end,
  }
end

local function graph(x, y, w, h, rule)
  box(x, y, w, h, U(10), C.dark)
  local list = history[rule.name] or {}
  local top = rule.target
  for _, n in ipairs(list) do top = math.max(top, n) end
  local base = y + h - U(4)
  local function at(n) return base - math.floor((h - U(16)) * n / (top * 1.05)) end
  local step = math.max(2, math.floor((w - U(16)) / 120))
  for i = 1, #list do
    local n = list[#list - i + 1]
    local gx = x + w - U(8) - i * step
    if gx < x + U(8) then break end
    local c, gy = n >= rule.target * (rule.refill or app.refill) / 100 and C.green or C.orange, at(n)
    rect(gx, gy, step, base - gy, mix(C.dark, c, 0.28))
    rect(gx, gy, step, math.max(2, U(3)), c)
  end
  local goal = at(rule.target)
  for gx = x + U(8), x + w - U(16), U(12) do rect(gx, goal, U(6), math.max(1, U(2)), C.white) end
  text(x + U(12), y + h - U(18), "ostatnie 10 minut", C.dim, "s", nil, w - U(24))
end

function rulePane(rule)
  local sure = false
  local function change(n)
    return function()
      rule.target = math.max(1, rule.target + n)
      app.state[rule.name] = nil
      app.save()
    end
  end
  local function prio(d) return function() rule.prio = (rule.prio or 0) + d app.save() end end
  osk = false
  pane = {
    rule = rule,
    char = function(ch)
      if ch:find("%d") then setTarget(rule.name) pane.char(ch)
      elseif ch == "+" or ch == "=" then change(1)() elseif ch == "-" then change(-1)() end
    end,
    draw = function(x, y, w, h)
      local words, c = ruleState(rule)
      local top = heading(x, y, w, rule.name)
      local n = text(x, top + U(18), app.short(stock(rule.name)), C.white, "xl")
      text(x + n + U(10), top + U(24), "z " .. app.short(rule.target), C.dim, "m", nil, w - n - U(10))
      pill(x + w, top + U(18), words, c, "r")
      bar(x, top + U(48), w, U(10), stock(rule.name) / rule.target, fill(rule, c))
      top = top + U(74)
      local tool = (app.state[rule.name] or {}).tool
      if tool then text(x, top, "Robi tyle CPU, ile jest: " .. app.label(tool), C.yellow, "s", nil, w) top = top + U(24) end
      local bh = math.min(U(50), math.floor((y + h - top) / 5) - U(8))
      local bottom = y + h - 5 * (bh + U(8)) + U(8)
      if bottom - top >= U(70) then graph(x, top, w, bottom - top - U(14), rule) end
      local rows = {
        { { "−64", change(-64) }, { "−1", change(-1) }, { app.short(rule.target), function() setTarget(rule.name) end, "main", 1.4 }, { "+1", change(1) }, { "+64", change(64) } },
        { { "−", prio(-1) }, { "Priorytet " .. (rule.prio or 0), nil, "quiet", 2.6 }, { "+", prio(1) } },
        { { "Zacznij poniżej " .. (rule.refill or app.refill) .. "% celu", function()
          keypad("Zacznij poniżej % celu", rule.name, rule.refill or app.refill, function(p)
            p = math.max(1, math.min(100, p))
            rule.refill = p ~= app.refill and p or nil
            app.state[rule.name] = nil
            app.save()
            rulePane(rule)
          end)
        end, "info" } },
        { { "Zrób teraz", function() craft(rule.name) end }, { "Przepisy", function() recipes(rule.name) end } },
        { { rule.off and "Wznów" or "Wstrzymaj", function()
          rule.off = not rule.off or nil
          app.state[rule.name] = nil
          app.save()
          app.wake()
        end, rule.off and "good" or "warn" }, { sure and "Na pewno?" or "Usuń", function()
          if not sure then sure = true return end
          for i, r in ipairs(cfg.rules) do if r == rule then table.remove(cfg.rules, i) break end end
          app.state[rule.name] = nil
          app.save()
          pane = nil
        end, sure and "stop" or "danger" } },
      }
      for i, row in ipairs(rows) do buttons(x, bottom + (i - 1) * (bh + U(8)), w, bh, row, "main") end
    end,
  }
end

local function infoPane(name, lines, actions)
  osk = false
  pane = { draw = function(x, y, w, h)
    local top = heading(x, y, w, name)
    local bh = math.min(U(56), math.floor((h - (top - y)) / (#actions + 1)))
    local last = y + h - #actions * (bh + U(8))
    for _, line in ipairs(lines()) do
      for _, part in ipairs(wrap(line, w, "m")) do
        if top + U(28) > last then break end
        text(x, top + U(12), part, C.dim, "m", nil, w)
        top = top + U(28)
      end
      top = top + U(8)
    end
    for i, a in ipairs(actions) do button(x, last + (i - 1) * (bh + U(8)) + U(8), w, bh, a[1], a[2], a[3], "main") end
  end }
end
local function missingPane(item)
  infoPane(item.name, function()
    return { ("Brakuje %s, w ME jest %s."):format(app.short(item.count), app.short(stock(item.name))), "Potrzebne do: " .. app.label(item.rule),
      app.patterns()[item.name] and "Wzór jest, ale brakuje składników." or "Nie ma wzoru." }
  end, {
    { "Zakoduj wzór", function() app.encode(item.name) pane = nil end, "main" },
    { "Wybierz przepis", function() recipes(item.name) end },
    { "Pilnuj zapasu", function() setTarget(item.name) end },
  })
end
local function reservePane(item)
  infoPane(item.name, function()
    return { ("W ME jest %s, zawsze zostaje %s."):format(app.short(stock(item.name)), app.short(cfg.reserves[item.name] or 0)), "Tych zapasów nie zużywam do craftowania." }
  end, {
    { "Zmień ilość", function() setReserve(item.name) end, "main" },
    { "Usuń rezerwę", function() cfg.reserves[item.name] = nil app.save() pane = nil end, "danger" },
  })
end
local function orderPane(order)
  infoPane(order.name, function()
    local words, _, missing = orderState(order)
    local lines, names = { ("Zamówione %d, zlecone %d."):format(order.count, math.min(order.count, order.sent)), "Stan: " .. words }, {}
    for name, n in pairs(missing or {}) do names[#names + 1] = app.short(n) .. "× " .. app.label(name) end
    table.sort(names)
    if names[1] then lines[3] = "Brakuje: " .. table.concat(names, ", ") end
    return lines
  end, {
    { "Dodaj więcej", function() craft(order.name) end, "main" },
    { "Przepisy", function() recipes(order.name) end },
    { "Anuluj zamówienie", function() app.cancel(order) pane = nil end, "danger" },
  })
end

-- item lists -----------------------------------------------------------------------------
local extras = {} -- extras[text] = item names without a pattern, answered by the game
local function search(all, query, everywhere) -- names starting with the text first
  local out, rank = {}, {}
  query = query:lower()
  for name in pairs(all) do
    local title = app.label(name):lower()
    local at = title:find(query, 1, true)
    if at or name:find(query, 1, true) then
      out[#out + 1] = name
      rank[name] = (at == 1 and "0" or at and "1" or "2") .. title .. name
    end
  end
  table.sort(out, function(a, b) return rank[a] < rank[b] end)
  for _, name in ipairs(everywhere and extras[query] or {}) do if not rank[name] then out[#out + 1] = name end end
  return out
end
-- The same list is needed for every redraw; it is made again when the text changes or after 5 seconds.
local function cached(owner, key, make)
  local old = owner.list
  if not old or old.key ~= key or tick - old.at >= 10 or #old.items == 0 then
    owner.list = { key = key, at = tick, items = make() }
  end
  return owner.list.items
end
local asked, still = nil, 0
local function askGame() -- items without a pattern, once the typing stops
  local p = page()
  local query = p.everywhere and (p.filter or ""):lower() or ""
  if #query < 3 or extras[query] or query == asked or tick - still < 1 or app.asking() then return end
  if app.find(query, function(more) extras[query], p.list = more, nil end) then asked = query end
end
local function setFilter(s)
  local p = page()
  p.filter, p.scroll, still, asked = s, 0, tick, nil
end
local function pick(title, all, everywhere, done)
  pane, osk, focus = nil, not typing, nil
  local function cancel() picker, osk = nil, false end
  local me
  me = {
    title = title, search = "Szukaj itemu", everywhere = everywhere, filter = "", wide = 310, tall = 82, empty = "Nic nie pasuje.",
    rows = function() return cached(me, me.filter, function() return search(all(), me.filter, everywhere) end) end,
    tile = function(name, x, y, w, h)
      local size = iconSize(48)
      icon(x + U(14), y + (h - size) / 2, name, size)
      local tx = x + U(26) + size
      text(tx, y + U(30), app.label(name), C.white, "mb", nil, x + w - U(12) - tx)
      local auto = everywhere and count(name) == "auto"
      text(tx, y + U(56), auto and "zakoduję wzór sam" or "w ME: " .. app.short(stock(name)), auto and C.violet or C.dim, "s", nil, x + w - U(12) - tx)
    end,
    tap = done, back = cancel,
    actions = function() return { { "Anuluj", cancel, "danger" } } end,
  }
  picker = me
end

-- pages ----------------------------------------------------------------------------------
-- rows(): the list; tile(item, x, y, w, h); tap(item); wide, tall: smallest tile; actions(): buttons at the top
local function tileFrame(x, y, w, h, name, title, badge)
  local size = iconSize(48)
  icon(x + U(14), y + (h - size) / 2, name, size)
  local tx, right = x + U(26) + size, x + w - U(14)
  local bw = badge and text(right, y + U(23), badge[1], badge[2], "sb", "r") + U(8) or 0
  text(tx, y + U(23), title, C.white, "mb", nil, right - bw - tx)
  return tx, right
end
local function only(list)
  local out, query = {}, (pages[tab].filter or ""):lower()
  for _, item in ipairs(list) do
    if query == "" or app.label(item.name):lower():find(query, 1, true) or item.name:find(query, 1, true) then out[#out + 1] = item end
  end
  return out
end

pages.rules = {
  title = "Reguły", icon = "minecraft:writable_book", wide = 310, tall = 82, search = "Filtruj",
  empty = "Brak reguł. Dotknij Dodaj i wybierz item, którego mam pilnować.",
  sub = function()
    local ok, on = 0, 0
    for _, r in ipairs(cfg.rules) do if not r.off then ok, on = ok + (full(r) and 1 or 0), on + 1 end end
    return ("%d z %d w normie"):format(ok, on)
  end,
  rows = function() return only(cfg.rules) end,
  tile = function(rule, x, y, w, h)
    local words, c = ruleState(rule)
    local prio = rule.prio or 0
    local tx, right = tileFrame(x, y, w, h, rule.name, app.label(rule.name), prio ~= 0 and { ("%+d"):format(prio), C.yellow })
    local n = text(tx, y + U(46), app.short(stock(rule.name)) .. " / " .. app.short(rule.target), C.dim, "s")
    text(right, y + U(46), words, c, "sb", "r", right - tx - n - U(8))
    bar(tx, y + U(63), right - tx, U(7), stock(rule.name) / rule.target, fill(rule, c))
  end,
  tap = function(rule) rulePane(rule) end,
  chosen = function(rule) return pane and pane.rule == rule end,
  actions = function() return { { "+ Dodaj", function() pick("Dodaj regułę", app.craftable, true, setTarget) end, "main" } } end,
}

pages.missing = {
  title = "Braki", icon = "minecraft:hopper", wide = 310, tall = 82, empty = "Niczego nie brakuje.",
  sub = function() return "czego nie mogę zrobić sam" end,
  rows = function() return app.missing() end,
  tile = function(item, x, y, w, h)
    local has = app.patterns()[item.name]
    local tx, right = tileFrame(x, y, w, h, item.name, app.label(item.name), { app.short(item.count), C.yellow })
    text(tx, y + U(45), has and "brak składników" or "bez wzoru", has and C.orange or C.red, "sb", nil, right - tx)
    text(tx, y + U(66), "do: " .. app.label(item.rule), C.dim, "s", nil, right - tx)
  end,
  tap = missingPane,
  actions = function()
    return { { "Samo kodowanie: " .. (cfg.encode and "tak" or "nie"), function() cfg.encode = not cfg.encode app.save() end, cfg.encode and "good" or "danger" } }
  end,
}

pages.cpu = {
  title = "Procesory", icon = "ae2:64k_crafting_storage", wide = 310, tall = 82, empty = "Sieć nie ma żadnego CPU.",
  sub = function() return "craftujące w sieci ME" end,
  rows = function() return app.cpus() end,
  tile = function(cpu, x, y, w, h, i)
    local job = cpu.isBusy and cpu.craftingJob
    local name = job and job.resource and job.resource.name
    local size = app.short((cpu.storage or 0) / 1024) .. "k"
    local tx, right = tileFrame(x, y, w, h, name or "ae2:64k_crafting_storage", name and app.label(name) or "CPU " .. i, { size, C.dim })
    if name then
      text(tx, y + U(52), app.short(job.quantity or 0) .. " szt.", C.cyan, "sb")
      text(right, y + U(52), "CPU " .. i, C.dim, "s", "r")
    else text(tx, y + U(52), cpu.isBusy and "zajęty" or "wolny", cpu.isBusy and C.cyan or C.green, "sb") end
  end,
  actions = function()
    local function free(d) return function() cfg.freeCpus = math.max(0, cfg.freeCpus + d) app.save() app.wake() end end
    return {
      { "−", free(-1) }, { "Dla ciebie: " .. cfg.freeCpus, nil, "quiet" }, { "+", free(1) },
      { "Partia " .. cfg.batch, function()
        keypad("Największa partia", "ae2:64k_crafting_storage", cfg.batch, function(n) cfg.batch = math.max(1, n) app.save() end)
      end, "info" },
    }
  end,
}

pages.reserve = {
  title = "Rezerwa", icon = "minecraft:chest", wide = 310, tall = 82, search = "Filtruj",
  empty = "Brak rezerw. Dodaj item, którego nie mam zużywać do craftowania.",
  sub = function() return "tego nie zużywam" end,
  rows = function() return only(app.reserves()) end,
  tile = function(item, x, y, w, h)
    local have = stock(item.name)
    local tx, right = tileFrame(x, y, w, h, item.name, app.label(item.name))
    text(tx, y + U(46), "zostaw " .. app.short(item.count) .. ", jest " .. app.short(have), C.dim, "s", nil, right - tx)
    bar(tx, y + U(63), right - tx, U(7), have / item.count, have >= item.count and C.green or C.orange)
  end,
  tap = reservePane,
  actions = function() return { { "+ Dodaj", function() pick("Dodaj rezerwę", app.stock, false, setReserve) end, "main" } } end,
}

pages.craft = {
  title = "Craft", icon = "minecraft:crafting_table", wide = 310, tall = 82, search = "Co zrobić?", everywhere = true,
  empty = "Nic nie pasuje.",
  sub = function()
    local n = 0
    for _ in pairs(app.craftable()) do n = n + 1 end
    return n .. " itemów ze wzorem"
  end,
  rows = function()
    local list, query, seen = {}, pages.craft.filter or "", {}
    for _, order in ipairs(only(cfg.orders)) do list[#list + 1] = { order = order, name = order.name } end
    if query == "" then for _, name in ipairs(cfg.recent) do seen[name] = true list[#list + 1] = { name = name, recent = true } end end
    for _, name in ipairs(cached(pages.craft, query, function() return search(app.craftable(), query, true) end)) do
      if not seen[name] then list[#list + 1] = { name = name } end
    end
    return list
  end,
  tile = function(item, x, y, w, h)
    local order = item.order
    if order then
      local words, c = orderState(order)
      local tx, right = tileFrame(x, y, w, h, item.name, app.label(item.name), { order.count .. "×", C.yellow })
      text(tx, y + U(46), words, c, "sb", nil, right - tx)
      bar(tx, y + U(63), right - tx, U(7), order.sent / order.count, C.cyan)
      return
    end
    local tx, right = tileFrame(x, y, w, h, item.name, app.label(item.name))
    local have = count(item.name)
    text(tx, y + U(52), have == "auto" and "zakoduję wzór sam" or "w ME: " .. have, have == "auto" and C.violet or C.dim, "s")
    if item.recent then text(right, y + U(52), "ostatnio", C.yellow, "s", "r") end
  end,
  tap = function(item) if item.order then orderPane(item.order) else craft(item.name) end end,
}

pages.patterns = {
  title = "Wzory", icon = "ae2:blank_pattern", search = "Nazwa itemu", submit = true,
  empty = "Wpisz nazwę itemu i zatwierdź, a pokażę wszystkie jego przepisy.",
  wide = function() return app.choice.options and 460 or 310 end,
  tall = function() return app.choice.options and 128 or 82 end,
  sub = function() return app.choice.options and "przepisy: " .. app.label(app.choice.item) or "wybór i kodowanie przepisów" end,
  rows = function() return app.choice.options or app.choice.found or app.choice.queue end,
  tile = function(item, x, y, w, h)
    if not app.choice.options then
      local has = app.patterns()[item.name]
      local tx, right = tileFrame(x, y, w, h, item.name, item.title or app.label(item.name))
      text(tx, y + U(52), has and "ma wzór" or item.name, has and C.green or C.dim, "s", nil, right - tx)
      return
    end
    local c = item.ok and C.green or C.red
    box(x, y + U(14), U(6), h - U(28), U(3), c)
    local tx, right = x + U(20), x + w - U(14)
    local bw = (item.makes or 0) > 0 and text(right, y + U(24), item.makes .. "×", C.yellow, "mb", "r") + U(8) or 0
    text(tx, y + U(24), tostring(item.machine), c, "mb", nil, right - bw - tx)
    for i, line in ipairs(wrap((item.ok and "" or "Brak: ") .. tostring(item.uses), right - tx, "s", 3)) do
      text(tx, y + U(28) + i * U(24), line, item.ok and C.white or C.dim, "s", nil, right - tx)
    end
  end,
  tap = function(item)
    if not app.choice.options then app.options(item.name) pages.patterns.scroll = 0
    else app.encode(app.choice.item, item.id) end
  end,
  back = function()
    if app.choice.options then app.choice.options, app.choice.item = nil, nil else app.choice.found = nil end
    app.say("")
    pages.patterns.scroll = 0
  end,
  actions = function()
    local list = {}
    if app.choice.options or app.choice.found then list[1] = { "Wróć", function() pages.patterns.back() end } end
    list[#list + 1] = { cfg.pick and "Wybieram: ja" or "Wybieram: auto", function()
      cfg.pick = not cfg.pick
      if not cfg.pick then app.choice.queue = {} end
      app.save()
    end, "info" }
    list[#list + 1] = { "Zamienniki: " .. (cfg.subs and "tak" or "nie"), function() cfg.subs = not cfg.subs app.save() end, cfg.subs and "good" or "plain" }
    return list
  end,
}
local function submit()
  local p = page()
  if p.submit and (p.filter or "") ~= "" then app.search(p.filter) p.sent, p.scroll = p.filter, 0 end
  osk = false
end

-- first page: what is going on
local function section(x, y, w, h, title)
  box(x, y, w, h, U(14), C.card)
  text(x + U(18), y + U(26), title, C.dim, "sb", nil, w - U(36))
  return y + U(48)
end
local function line(x, y, w, h, name, words, c, part, fn) -- one row of a section
  x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
  if inside(flash, x, y, w, h) or inside(hover, x, y, w, h) then box(x, y, w, h, U(10), live(C.cardHi, x, y, w, h)) end
  local size = iconSize(32)
  icon(x + U(10), y + (h - size) / 2, name, size)
  local tx, right = x + U(22) + size, x + w - U(12)
  local n = text(right, y + h * 0.36, words, c, "sb", "r", (right - tx) * 0.5)
  text(tx, y + h * 0.36, app.label(name), C.white, "m", nil, right - tx - n - U(10))
  bar(tx, y + h * 0.72, right - tx, U(6), part, c)
  hit(x, y, w, h, fn, "tile")
end
local function jobs() -- { name, amount, cpus, order } of everything being crafted
  local list, byName = {}, {}
  for _, cpu in ipairs(app.cpus()) do
    local job = cpu.isBusy and cpu.craftingJob
    local name = job and job.resource and job.resource.name
    if name then
      local one = byName[name]
      if not one then
        one = { name = name, amount = 0, cpus = 0 }
        byName[name], list[#list + 1] = one, one
      end
      one.amount, one.cpus = one.amount + (job.quantity or 0), one.cpus + 1
    end
  end
  for _, order in ipairs(cfg.orders) do
    local one = byName[order.name]
    if one then one.order = order else list[#list + 1] = { name = order.name, amount = order.count, cpus = 0, order = order } end
  end
  return list
end
local function openItem(name, order)
  if order then go("craft") orderPane(order)
  elseif ruleOf(name) then go("rules") rulePane(ruleOf(name)) else go("craft") craft(name) end
end
pages.home = {
  title = "Pulpit", icon = "minecraft:clock",
  sub = function() return cfg.on and "pilnuję zapasów" or "wstrzymane" end,
  draw = function(x, y, w, h)
    local gap = U(12)
    local cpus, busy, ok = app.cpus(), 0, 0
    for _, cpu in ipairs(cpus) do if cpu.isBusy then busy = busy + 1 end end
    local low = {}
    for _, r in ipairs(cfg.rules) do
      if not r.off then
        low[#low + 1] = r
        if full(r) then ok = ok + 1 end
      end
    end
    local missing = #app.missing()
    local cards = {
      { ok .. "/" .. #low, "reguły w normie", ok == #low and C.green or C.orange, "rules" },
      { busy .. "/" .. #cpus, "CPU pracuje", busy > 0 and C.cyan or C.dim, "cpu" },
      { missing, "braki", missing > 0 and C.red or C.green, "missing" },
      { #cfg.orders, "zamówienia", #cfg.orders > 0 and C.yellow or C.dim, "craft" },
    }
    local cols = w >= U(560) and 4 or 2
    local ch, cw = math.floor(math.min(U(104), h / 5)), math.floor((w - gap * (cols - 1)) / cols)
    for i, card in ipairs(cards) do
      local cx, cy = x + (i - 1) % cols * (cw + gap), y + math.floor((i - 1) / cols) * (ch + gap)
      box(cx, cy, cw, ch, U(14), live(C.card, cx, cy, cw, ch))
      text(cx + U(18), cy + ch * 0.38, card[1], card[3], ch >= U(84) and "xl" or "l", nil, cw - U(24))
      text(cx + U(18), cy + ch * 0.77, card[2], C.dim, "s", nil, cw - U(24))
      hit(cx, cy, cw, ch, function() go(card[4]) end, "tile")
    end
    local top = y + 4 / cols * (ch + gap)
    local rest = y + h - top
    local logLines = math.max(0, math.min(6, math.floor((rest * 0.36 - U(56)) / U(27))))
    local logHeight = logLines > 0 and U(56) + logLines * U(27) or 0
    local mid = rest - (logLines > 0 and logHeight + gap or 0)
    local wide, rowHeight = w >= U(620), U(56)
    local pw, ph = wide and (w - gap) / 2 or w, wide and mid or (mid - gap) / 2
    local fits = math.floor((ph - U(54)) / rowHeight)
    if fits >= 1 then
      local ly, list = section(x, top, pw, ph, "W ROBOCIE"), jobs()
      for i = 1, math.min(fits, #list) do
        local job = list[i]
        local order, c, words = job.order, C.cyan, nil
        if job.cpus > 0 then words = app.short(job.amount) .. " szt., CPU: " .. job.cpus else words, c = orderState(order) end
        line(x + U(6), ly + (i - 1) * rowHeight, pw - U(12), rowHeight - U(4), job.name, words, c, order and order.sent / order.count or 1, function() openItem(job.name, order) end)
      end
      if #list == 0 then text(x + U(18), ly + U(16), "Nic się teraz nie robi.", C.dim, "m", nil, pw - U(36)) end
      local rx, ry = wide and x + pw + gap or x, wide and top or top + ph + gap
      ly = section(rx, ry, pw, ph, "NAJMNIEJSZY ZAPAS")
      table.sort(low, function(a, b)
        local pa, pb = stock(a.name) / a.target, stock(b.name) / b.target
        if pa ~= pb then return pa < pb end
        return a.name < b.name
      end)
      for i = 1, math.min(fits, #low) do
        local rule = low[i]
        local _, c = ruleState(rule)
        line(rx + U(6), ly + (i - 1) * rowHeight, pw - U(12), rowHeight - U(4), rule.name,
          app.short(stock(rule.name)) .. " / " .. app.short(rule.target), fill(rule, c), stock(rule.name) / rule.target, function() openItem(rule.name) end)
      end
      if #low == 0 then text(rx + U(18), ly + U(16), "Brak reguł.", C.dim, "m", nil, pw - U(36)) end
    end
    if logLines > 0 then
      local ly = section(x, y + h - logHeight, w, logHeight, "DZIENNIK")
      for i = 1, math.min(logLines, #journal) do
        local entry = journal[#journal - i + 1]
        local at = ly + U(8) + (i - 1) * U(27)
        local n = text(x + U(18), at, entry.at, C.dim, "s")
        text(x + U(32) + n, at, entry.text, entry.bad and C.red or C.white, "s", nil, w - n - U(50))
      end
    end
  end,
}

-- frame ----------------------------------------------------------------------------------
local function badges()
  local missing = #app.missing()
  return {
    missing = missing > 0 and { missing, C.orange } or nil,
    patterns = #app.choice.queue > 0 and { #app.choice.queue, C.violet } or nil,
    craft = #cfg.orders > 0 and { #cfg.orders, C.cyan } or nil,
  }
end
local function toggle() cfg.on = not cfg.on app.save() app.wake() end
local function rescale(d)
  local at = 5
  for i, n in ipairs(SCALES) do if n == (cfg.ui or 1) then at = i end end
  cfg.ui = SCALES[math.max(1, math.min(#SCALES, at + d))]
  app.save()
end

local function drawSide(w)
  rect(1, 1, w, H, C.side)
  local pad = U(14)
  local problem = app.problem()
  text(pad + U(4), U(34), "AUTOCRAFT", C.white, "mb", nil, w - 2 * pad)
  box(pad + U(4), U(56), U(10), U(10), U(5), problem and C.red or cfg.on and C.green or C.orange)
  text(pad + U(22), U(61), problem and "problem" or cfg.on and "działa" or "wstrzymane", C.dim, "s", nil, w - pad - U(24))
  text(w - pad, U(61), os.date("%H:%M"), C.dim, "s", "r")
  local top, bottom = U(88), H - U(66)
  button(pad, bottom, w - 2 * pad, U(52), cfg.on and "Włączony" or "Pauza", toggle, cfg.on and "ok" or "stop", "side")
  bottom = bottom - U(52)
  buttons(pad, bottom, w - 2 * pad, U(42), { { "A−", function() rescale(-1) end }, { "A+", function() rescale(1) end } }, "side")
  local cpus = app.cpus()
  if #cpus > 0 and bottom - top > #ORDER * U(46) + U(60) then
    bottom = bottom - U(56)
    local busy = 0
    for _, cpu in ipairs(cpus) do if cpu.isBusy then busy = busy + 1 end end
    text(pad, bottom + U(10), "CPU", C.dim, "s")
    text(w - pad, bottom + U(10), busy .. " z " .. #cpus, busy > 0 and C.cyan or C.dim, "s", "r")
    local n = math.min(#cpus, 16)
    local step = (w - 2 * pad + U(4)) / n
    for i = 1, n do box(pad + (i - 1) * step, bottom + U(26), step - U(4), U(8), U(4), i <= math.ceil(busy * n / #cpus) and C.cyan or C.key) end
  end
  local badge = badges()
  local each = math.min(U(56), math.floor((bottom - U(8) - top) / #ORDER))
  local size = math.min(iconSize(32), math.max(16, math.floor((each - U(6)) / 16) * 16))
  for i, name in ipairs(ORDER) do
    local x, y, bw, bh = U(8), top + (i - 1) * each, w - U(16), each - U(4)
    local on = name == tab and not picker
    if on or inside(hover, x, y, bw, bh) or inside(flash, x, y, bw, bh) then box(x, y, bw, bh, U(10), live(on and C.cardHi or C.card, x, y, bw, bh)) end
    if on then box(x, y + bh * 0.25, U(5), bh * 0.5, U(2), C.blue) end
    icon(x + U(14), y + (bh - size) / 2, pages[name].icon, size)
    local n = badge[name] and pill(x + bw - U(8), y + bh / 2, tostring(badge[name][1]), badge[name][2], "r") or 0
    text(x + U(26) + size, y + bh / 2, pages[name].title, on and C.white or C.dim, on and "mb" or "m", nil, bw - U(34) - size - n)
    hit(x, y, bw, bh, function() go(name) end, "nav")
  end
end
local function drawStrip() -- narrow monitors: the pages at the top
  local h, badge = U(60), badges()
  rect(1, 1, W, h, C.side)
  local w = W / (#ORDER + 1)
  local size = math.min(iconSize(32), math.max(16, math.floor((w - U(4)) / 16) * 16))
  for i, name in ipairs(ORDER) do
    local x = math.floor((i - 1) * w) + 1
    local on = name == tab and not picker
    if on then rect(x, 1, w, h, C.cardHi) rect(x, h - U(4), w, U(4), C.blue) end
    icon(x + (w - size) / 2, (h - size) / 2, pages[name].icon, size)
    if badge[name] then box(x + w / 2 + size / 2 - U(6), U(8), U(14), U(14), U(7), badge[name][2]) end
    hit(x, 1, math.floor(w), h, function() go(name) end, "nav")
  end
  local x = math.floor(#ORDER * w) + 1
  button(x + U(4), U(8), W - x - U(8), h - U(16), cfg.on and "ON" or "OFF", toggle, cfg.on and "ok" or "stop", "side")
  return h
end

local function drawField(p, x, y, w, h)
  local value, active = p.filter or "", osk or typing and not pane
  box(x, y, w, h, U(10), active and C.blue or C.line)
  box(x + 2, y + 2, w - 4, h - 4, U(10) - 2, C.dark)
  local room = w - U(28) - (value ~= "" and h or 0)
  if value == "" then text(x + U(14), y + h / 2, p.search .. (active and "" or "…"), C.dim, "m", nil, room)
  else
    local shown = value .. (active and tick % 2 == 0 and "_" or "")
    while width(shown, "m") > room and #shown > 1 do shown = shown:sub(2) end -- the end of a long text matters
    text(x + U(14), y + h / 2, shown, C.yellow, "m")
  end
  hit(x, y, w, h, function() osk = not osk end, "field")
  if value ~= "" then button(x + w - h + 2, y + 4, h - 6, h - 8, "×", function() setFilter("") end, "danger", "field") end
end
local function drawHead(x, y, w)
  local p = page()
  local h, gap = U(46), U(8)
  local list = p.actions and p.actions() or {}
  local widths, total = {}, 0
  for i, a in ipairs(list) do
    widths[i] = math.max(h, width(a[1], LOOK[a[3] or "plain"][2] == C.dark and "mb" or "m") + U(32))
    total = total + widths[i] + (i > 1 and gap or 0)
  end
  local sub = p.sub and p.sub() or ""
  local titleWidth = math.max(width(p.title, "l"), math.min(U(300), width(sub, "s"))) + U(20)
  local field = p.search and U(270) or 0
  local controls = total + (p.search and total > 0 and gap or 0) + field
  local oneRow = titleWidth + controls <= w
  text(x, y + U(16), p.title, C.white, "l", nil, w)
  if sub ~= "" then text(x, y + U(43), sub, C.dim, "s", nil, oneRow and w - controls - U(12) or w) end
  local used, rx, ry = U(66), x + w - controls, y + U(4)
  if not oneRow and controls > 0 then
    rx, ry, used = x, y + U(62), U(62) + h + U(14)
    if p.search and total > 0 and total + gap + U(180) > w then -- the buttons do not fit next to the field
      drawField(p, x, ry, w, h)
      ry, used, field = ry + h + gap, used + h + gap, 0
    elseif p.search then field = w - total - (total > 0 and gap or 0) end
    if total > w then
      local gaps = gap * (#widths - 1)
      for i, n in ipairs(widths) do widths[i] = n * (w - gaps) / (total - gaps) end
    end
  end
  if p.search and field > 0 then drawField(p, rx, ry, field, h) rx = rx + field + gap end
  for i, a in ipairs(list) do
    button(rx, ry, widths[i], h, a[1], a[2], a[3], "action")
    rx = rx + widths[i] + gap
  end
  return y + used
end
local function drawMessage(x, y, w)
  local problem = app.problem()
  local s = problem or app.asking() and "Pytam grę o przepisy…" or app.message()
  if s == "" then return end
  box(x, y - U(5), U(10), U(10), U(5), problem and C.red or C.blue)
  text(x + U(20), y, polish(s), problem and C.red or C.dim, "s", nil, w - U(20))
end
local function drawKeys(x, y, w, h)
  local kh = h / 5
  local function add(k) return function() setFilter((page().filter or "") .. k) end end
  for r, row in ipairs({ "1234567890", "qwertyuiop", "asdfghjkl:", "zxcvbnm_-" }) do
    local list = {}
    for k in row:gmatch(".") do list[#list + 1] = { k, add(k) } end
    if r == 4 then list[#list + 1] = { "←", function() setFilter((page().filter or ""):sub(1, -2)) end, "warn", 1.4 } end
    buttons(x, y + (r - 1) * kh, w, kh - U(7), list, "osk")
  end
  buttons(x, y + 4 * kh, w, kh - U(7), {
    { "Ukryj", function() osk = false end }, { "spacja", add(" "), "plain", 2.4 },
    { page().submit and "Szukaj" or "Gotowe", submit, "main", 1.2 },
  }, "osk")
end
local function drawTiles(x, y, w, h)
  local p = page()
  local list = p.rows()
  local wide, tall = type(p.wide) == "function" and p.wide() or p.wide, type(p.tall) == "function" and p.tall() or p.tall
  wide, tall = U(wide), U(tall)
  local gap = U(10)
  local fits = math.max(1, math.floor((h + gap) / (tall + gap)))
  local function columns(room) return math.max(1, math.floor((room + gap) / (wide + gap))) end
  local cols, inner = columns(w), w
  if math.ceil(#list / cols) > fits then inner = w - U(54) cols = columns(inner) end
  local lines = math.ceil(#list / cols)
  maxScroll, perPage = math.max(0, lines - fits), fits
  p.scroll = math.max(0, math.min(p.scroll or 0, maxScroll))
  if #list == 0 then
    local words = p.everywhere and app.asking() and "Szukam w całej grze…" or (p.filter or "") ~= "" and not p.submit and "Nic nie pasuje." or p.empty
    for i, part in ipairs(wrap(words, w - U(40), "m")) do text(x + w / 2, y + U(20) + i * U(30), part, C.dim, "m", "c") end
  end
  local tw = math.floor((inner - gap * (cols - 1)) / cols)
  for i = p.scroll * cols + 1, math.min(#list, (p.scroll + fits) * cols) do
    local at, item = i - p.scroll * cols - 1, list[i]
    local tx, ty = x + at % cols * (tw + gap), y + math.floor(at / cols) * (tall + gap)
    local chosen = p.chosen and p.chosen(item)
    if chosen then box(tx - 2, ty - 2, tw + 4, tall + 4, U(14), C.blue) end
    box(tx, ty, tw, tall, U(12), p.tap and live(chosen and C.cardHi or C.card, tx, ty, tw, tall) or C.card)
    p.tile(item, tx, ty, tw, tall, i)
    if p.tap then hit(tx, ty, tw, tall, function() p.tap(item) end, "tile") end
  end
  if maxScroll > 0 then
    local sx, sw = x + w - U(44), U(44)
    local bh = math.min(U(90), h * 0.3)
    button(sx, y, sw, bh, "↑", function() p.scroll = p.scroll - fits end, p.scroll > 0 and "plain" or "quiet", "scroll")
    button(sx, y + h - bh, sw, bh, "↓", function() p.scroll = p.scroll + fits end, p.scroll < maxScroll and "plain" or "quiet", "scroll")
    local ty, th = y + bh + U(10), h - 2 * bh - U(20)
    if th > U(30) then
      box(sx + sw / 2 - U(4), ty, U(8), th, U(4), C.card)
      local size = math.max(U(16), th * fits / lines)
      box(sx + sw / 2 - U(4), ty + (th - size) * p.scroll / maxScroll, U(8), size, U(4), C.keyHi)
    end
  end
end

-- Arrow keys walk over everything that can be touched, enter presses it.
local function focused()
  local on = tostring(pane) .. tostring(picker) .. tab .. (page().filter or "")
  if focusOn ~= on then focus, focusOn = nil, on end
  local h = hitAt(focus)
  if h then return h end
  for _, kind in ipairs(pane and { "main" } or { "tile", "action", "nav" }) do
    for _, one in ipairs(hits) do if one[6] == kind then return one end end
  end
end
local function moveFocus(dx, dy)
  local from, best, score = focused(), nil, nil
  if not from then return end
  local x, y = (from[1] + from[3]) / 2, (from[2] + from[4]) / 2
  for _, h in ipairs(hits) do
    -- distance between the edges, so that wide and narrow buttons next to each other work
    local ox = h[1] > from[3] and h[1] - from[3] or h[3] < from[1] and h[3] - from[1] or 0
    local oy = h[2] > from[4] and h[2] - from[4] or h[4] < from[2] and h[4] - from[2] or 0
    local ahead, aside = ox * dx + oy * dy, math.abs(ox * dy) + math.abs(oy * dx)
    local middle = math.abs(((h[1] + h[3]) / 2 - x) * dy) + math.abs(((h[2] + h[4]) / 2 - y) * dx)
    if h ~= from and ahead > 0 then
      local s = ahead + aside * 3 + middle * 0.05
      if not score or s < score then best, score = h, s end
    end
  end
  local p = page()
  if from[6] == "tile" and dy ~= 0 and p.rows and not (best and best[6] == "tile") and p.scroll + dy >= 0 and p.scroll + dy <= maxScroll then
    p.scroll, focus = p.scroll + dy, { x = x, y = y }
    return
  end
  best = best or from
  focus = { x = math.floor((best[1] + best[3]) / 2), y = math.floor((best[2] + best[4]) / 2) }
end
local function drawFocus()
  local h = typing and focused()
  if not h then return end
  local x, y, w, t, n = h[1], h[2], h[3] - h[1] + 1, h[4] - h[2] + 1, math.max(2, U(3))
  rect(x, y, w, n, C.yellow) rect(x, y + t - n, w, n, C.yellow)
  rect(x, y, n, t, C.yellow) rect(x + w - n, y, n, t, C.yellow)
end

local function draw()
  hits = {}
  gpu.fill(C.bg - 0x1000000)
  local side, top = U(212), U(16)
  if W - side >= U(560) then drawSide(side) else side = 0 top = drawStrip() + U(12) end
  local pad = U(20)
  local x, w = side + pad, W - side - 2 * pad
  if pane then
    local pw = U(400)
    local beside = w - pw >= U(330)
    if not beside then pw = W - side end
    local px, py = W - pw + 1, side > 0 and 1 or top - U(12) + 1
    rect(px, py, pw, H - py + 1, C.side)
    pane.draw(px + pad, py + U(18), pw - 2 * pad, H - py - U(34))
    if not beside then return drawFocus() end
    w = w - pw
  end
  local p = page()
  if osk and p.search and H < U(560) then -- small monitor: only the field and the letters
    drawField(p, x, top, w, U(46))
    drawKeys(x, top + U(56), w, H - top - U(60))
    return drawFocus()
  end
  local y = drawHead(x, top, w)
  if p.draw then p.draw(x, y, w, H - y - U(16)) return drawFocus() end
  local bottom = H - U(40)
  drawMessage(x, H - U(19), w)
  if osk and p.search then
    local kh = math.min(U(290), (bottom - y) * 0.6)
    drawKeys(x, bottom - kh, w, kh)
    bottom = bottom - kh - U(10)
  end
  drawTiles(x, y, w, bottom - y)
  drawFocus()
end

-- monitor --------------------------------------------------------------------------------
local function dropPictures() fonts, fontFiles, corners, icons, iconCount = {}, {}, {}, {}, 0 end
-- As many pixels per block as the GPU allows, but not more than about 1536x1024 for the whole screen.
local function sharpest(bw, bh)
  sharp = pcall(gpu.setSize, 128)
  local want = math.max(64, math.min(256, math.floor(math.min(1536 / bw, 1024 / bh) / 16) * 16))
  for _, size in ipairs({ want, 192, 128, 96, 64 }) do
    if size <= want and pcall(gpu.setSize, size) then break end
  end
end
local attached -- "columns x rows" the resolution was chosen for
-- desktop.lua, when it runs, gives this panel a window: a GPU of its own, with its own name in the events
local desk, era
local function findDesk()
  local now = _G.legionDesk
  if now and os.clock() - now.beat > 5 then now = nil end -- it was stopped
  if now ~= desk or now and now.era ~= era then desk, era, gpuName = now, now and now.era, nil end -- a new era: it cleared the memory
  return desk
end
local function attach()
  if desk then
    if not gpuName then
      gpu, gpuName = desk.connect()
      attached, W = nil, nil
      dropPictures()
    end
  elseif not (gpuName and peripheral.isPresent(gpuName)) then
    gpu = peripheral.find("tm_gpu")
    gpuName = gpu and peripheral.getName(gpu)
    attached, W = nil, nil
    dropPictures()
    if not gpu then return false end
    pcall(function() gpu.clearVRAM() end) -- pictures of an earlier run
  end
  local w, h, bw, bh, size = gpu.getSize()
  if not bw or bw < 1 or bh < 1 then W = nil return false end
  if attached ~= bw .. "x" .. bh or size ~= S then
    sharpest(bw, bh)
    attached = bw .. "x" .. bh
    w, h, bw, bh, S = gpu.getSize()
  end
  local scale = math.max(0.8, math.min(1.25, math.min(w / 1280, h / 768))) * (cfg.ui or 1)
  if scale ~= ui then ui, fonts = scale, {} end
  W, H = w, h
  return true
end
local function show()
  if findDesk() and gpuName and not desk.visible() then return end
  if not attach() or desk and not desk.visible() then return end
  if not sharp and fs.exists("/panel64.lua") then error("OLD", 0) end
  local ok, err = pcall(draw)
  if not ok and (tostring(err):find("VRAM") or tostring(err):find("Invalid reference")) then -- full, or cleared by someone: start again with empty memory
    dropPictures()
    pcall(function() gpu.clearVRAM() end)
    ok, err = pcall(draw)
  end
  if not ok then error(err, 0) end
  gpu.sync()
end

-- input ----------------------------------------------------------------------------------
local function touch(x, y)
  flash = { x = x, y = y }
  local h = hitAt(flash)
  if not h then return end
  show() -- the pressed button lights up before it does its work
  h[5]()
end
local function onChar(ch)
  typing, osk = true, false
  if pane then
    if pane.char then pane.char(ch) end
    return
  end
  local p = page()
  if not picker and (p.filter or "") == "" and ch:find("^[1-7]$") then return go(ORDER[tonumber(ch)]) end
  if not p.search then
    if not ch:find("^%a$") then return end
    go("craft")
    p = page()
    p.filter = ""
  end
  if ch == " " and (p.filter or "") == "" then return end
  setFilter((p.filter or "") .. ch:lower())
end
local ARROWS = { [keys.up] = { 0, -1 }, [keys.down] = { 0, 1 }, [keys.left] = { -1, 0 }, [keys.right] = { 1, 0 } }
local function onKey(key) -- true: a button was pressed, keep it lit for a moment
  typing, osk = true, false
  if pane and pane.key and pane.key(key) then return end
  local p = page()
  if ARROWS[key] then moveFocus(ARROWS[key][1], ARROWS[key][2])
  elseif key == keys.enter or key == keys.numPadEnter then
    if not pane and p.submit and (p.filter or "") ~= "" and p.sent ~= p.filter then return submit() end
    local h = focused()
    if h then
      focus = { x = math.floor((h[1] + h[3]) / 2), y = math.floor((h[2] + h[4]) / 2) }
      touch(focus.x, focus.y)
      return true
    end
  elseif key == keys.tab then
    if pane then pane = nil elseif picker then picker = nil else
      for i, name in ipairs(ORDER) do if name == tab then go(ORDER[i % #ORDER + 1]) break end end
    end
  elseif key == keys.backspace then
    if pane then pane = nil
    elseif (p.filter or "") ~= "" then p.sent = nil setFilter(p.filter:sub(1, -2))
    elseif p.back then p.back() end
  elseif not pane and key == keys.pageUp then p.scroll = (p.scroll or 0) - perPage
  elseif not pane and key == keys.pageDown then p.scroll = (p.scroll or 0) + perPage end
end

local said
local function sample()
  local problem = app.problem()
  local now = problem or app.message()
  if now ~= said and now ~= "" then
    journal[#journal + 1] = { at = os.date("%H:%M"), text = polish(now), bad = problem ~= nil }
    if #journal > 30 then table.remove(journal, 1) end
  end
  said = now
  if tick % 10 ~= 1 then return end
  for _, rule in ipairs(cfg.rules) do
    local list = history[rule.name] or {}
    history[rule.name] = list
    list[#list + 1] = stock(rule.name)
    if #list > 120 then table.remove(list, 1) end
  end
end

local function run()
  local timer, unflash = os.startTimer(0), nil
  while true do
    local e, a, b, c, d = os.pullEvent()
    local redraw = true
    if desk and type(e) == "string" and e:find("^tm_") and a ~= gpuName then e = "" end -- for another window
    if e == "timer" and a == timer then
      tick = tick + 1
      if tick % 5 == 0 and gpu then pcall(gpu.refreshSize) end -- the monitor may have grown
      sample()
      if W then askGame() end
      timer = os.startTimer(0.5)
    elseif e == "timer" and a == unflash then flash = nil
    elseif (e == "tm_monitor_touch" or e == "tm_monitor_mouse_click") and a == gpuName and W then
      if e == "tm_monitor_touch" then typing, hover = false, nil end -- a hand on the screen, no keyboard
      touch(b, c)
      unflash = os.startTimer(0.1)
      redraw = false -- keep the pressed button lit
    elseif e == "tm_monitor_mouse_move" and a == gpuName and W then
      local old = hitAt(hover)
      hover = { x = b, y = c }
      redraw = hitAt(hover) ~= old
    elseif e == "tm_monitor_mouse_exit" and a == gpuName then hover = nil
    elseif e == "tm_monitor_mouse_scroll" and a == gpuName and W then page().scroll = (page().scroll or 0) + d
    elseif e == "tm_keyboard_char" and W then onChar(tostring(b))
    elseif e == "tm_keyboard_paste" and W then for ch in tostring(b):gmatch("[ -~]") do onChar(ch) end
    elseif e == "tm_keyboard_key" and W then
      if onKey(b) then unflash, redraw = os.startTimer(0.1), false end
    elseif e ~= "autocraft_draw" then redraw = false end
    if redraw then show() end
  end
end

-- The screen must never stop the crafting: report the error and go on.
while true do
  local ok, err = pcall(run)
  if err == "Terminated" then error(err, 0) end
  if err == "OLD" then
    local old = assert(loadfile("/panel64.lua", nil, _ENV))
    return old(app)
  end
  if not ok then
    app.say("Panel: " .. tostring(err))
    pane, picker, flash, gpuName = nil, nil, nil, nil
    sleep(2)
  end
end
