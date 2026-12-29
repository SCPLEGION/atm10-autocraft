-- panel: touch screen for autocraft on a Tom's Peripherals GPU monitor.
-- autocraft.lua loads this file and passes `app` (its settings, state and actions).
-- A Tom's Peripherals keyboard works too: typing, arrows + enter, and the mouse on the monitor.
-- The layout follows the monitor size; the GPU has to touch the bottom left monitor block.
local app = ...
local cfg = app.cfg

local function rgb(c) return c - 0x1000000 end -- opaque; the GPU wants signed ARGB
local C = {
  bg = rgb(0x0E131A), bar = rgb(0x161D27), tile = rgb(0x1C2531), tileHi = rgb(0x2C3A4D), key = rgb(0x27323F),
  line = rgb(0x334154), white = rgb(0xF2F5F8), dim = rgb(0x8695A8), blue = rgb(0x3B9EFF), green = rgb(0x3DDC84),
  yellow = rgb(0xFFC542), red = rgb(0xFF5C5C), orange = rgb(0xFF9447), cyan = rgb(0x35D0D8), dark = rgb(0x0A0E13),
}
local STATE = {
  [colours.red] = C.red, [colours.orange] = C.orange, [colours.yellow] = C.yellow, [colours.cyan] = C.cyan,
  [colours.lightGrey] = C.dim, [colours.lime] = C.green, [colours.green] = C.green,
}
local TABS = { "Reguly", "Braki", "CPU", "Rezerwa", "Wzory", "Craft" }
local ORDER = { 6, 1, 2, 3, 4, 5 } -- how the tabs are shown
local function nextTab(from, d)
  for i, t in ipairs(ORDER) do if t == from then return ORDER[(i - 1 + d) % #ORDER + 1] end end
end

local gpu, gpuName, W, H
local tab, scroll, modal = 6, 0, nil
local hits, flash = {}, nil
local typing = false       -- the last input came from the keyboard block
local focus, focusOn       -- { x, y } picked with the arrow keys, and the page it belongs to
local hover                -- { x, y } of the mouse while the keyboard is open
local maxScroll = 0
local headerHits = 0       -- so many hits belong to the header; dialogs keep the focus below it
local tick = 0
local history = {} -- history[item] = stock samples, one per sample round

-- drawing ---------------------------------------------------------------------------
local clipTop, clipBottom = 1, 1
local function rect(x, y, w, h, c)
  x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
  if x < 1 then x, w = 1, w + x - 1 end
  if y < clipTop then y, h = clipTop, h - (clipTop - y) end
  w, h = math.min(w, W - x + 1), math.min(h, clipBottom - y + 1)
  if w > 0 and h > 0 then gpu.filledRectangle(x, y, w, h, c) end
end

local widths = {}
local function charWidth(ch)
  local w = widths[ch]
  if not w then
    w = gpu.getTextLength(ch, 1, 1)
    widths[ch] = w
  end
  return w
end
local function width(text, size)
  local n = 0
  for ch in text:gmatch(".") do n = n + charWidth(ch) end
  return n * (size or 1)
end
local function fit(text, w, size)
  if width(text, size) <= w then return text end
  w = w - width("..", size)
  local out, n = {}, 0
  for ch in text:gmatch(".") do
    n = n + charWidth(ch) * (size or 1)
    if n > w then break end
    out[#out + 1] = ch
  end
  return #out > 0 and table.concat(out) .. ".." or ""
end
-- align: nil left, "r" right edge at x, "c" centred on x. Returns the width drawn.
local function text(x, y, s, c, size, align, max)
  s = tostring(s):gsub("[^\32-\126]", "?")
  if max then s = fit(s, max, size) end
  local w = width(s, size)
  if align == "r" then x = x - w elseif align == "c" then x = x - w / 2 end
  x, y = math.max(1, math.floor(x)), math.floor(y)
  if x + w - 1 > W then s = fit(s, W - x + 1, size) w = width(s, size) end
  if s ~= "" and y >= clipTop and y + 8 * (size or 1) - 1 <= clipBottom + 1 and y + 7 <= H then
    gpu.drawText(x, y, s, c or C.white, -1, size or 1, 1)
  end
  return w
end
-- Item icons from /icons, made on the PC by icons.py: <ns>.idx says where an icon starts in <ns>.bin,
-- which holds a palette and 256 colour numbers (0 = background).
local ICON = 16
local iconIndex, icons, iconCount = {}, {}, 0
local function iconPixels(name, back)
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
  local data = f.read(1 + 3 * 255 + 256)
  f.close()
  local n = data:byte(1)
  local colour, out = { [0] = back }, {}
  for i = 1, n do
    local r, g, b = data:byte(3 * i - 1, 3 * i + 1)
    colour[i] = rgb(r * 65536 + g * 256 + b)
  end
  for i = 1, 256 do out[i] = colour[data:byte(1 + 3 * n + i)] end
  return out
end
local function icon(x, y, name, back)
  x, y = math.floor(x), math.floor(y)
  if y < clipTop or y + ICON - 1 > clipBottom or x + ICON - 1 > W then return end
  local key = name .. back
  local image = icons[key]
  if image == nil then
    if iconCount >= 600 then -- keep the graphics memory free
      for _, old in pairs(icons) do if old then old.free() end end
      icons, iconCount = {}, 0
    end
    local pixels = iconPixels(name, back)
    image = pixels and gpu.imageFromBuffer(ICON, table.unpack(pixels)) or false
    icons[key], iconCount = image, iconCount + 1
  end
  if image then gpu.drawImage(x, y, image.ref()) return end
  rect(x + 1, y + 1, 14, 14, C.key) -- no picture: the first letter
  text(x + 8, y + 4, app.label(name):sub(1, 1):upper(), C.dim, 1, "c")
end
-- Icon at the left of a tile; returns where its text starts. Very narrow tiles have no room for it.
local function tileIcon(name, x, y, w, h, back)
  if w < 80 then return x + 5 end
  icon(x + 4, y + (h - ICON) / 2, name, back)
  return x + 23
end

local function wrap(s, w)
  local lines, line = {}, ""
  for word in s:gmatch("%S+") do
    local try = line == "" and word or line .. " " .. word
    if width(try) <= w or line == "" then line = try else lines[#lines + 1] = line line = word end
  end
  if line ~= "" then lines[#lines + 1] = line end
  return lines
end

local function hit(x, y, w, h, fn, kind) -- only what is inside the visible part can be touched
  local y2 = math.min(y + h - 1, clipBottom)
  y = math.max(y, clipTop)
  if y2 >= y then hits[#hits + 1] = { x, y, x + w - 1, y2, fn, kind } end
end
local function hitAt(p)
  for i = #hits, 1, -1 do
    local h = hits[i]
    if p and p.x >= h[1] and p.x <= h[3] and p.y >= h[2] and p.y <= h[4] then return h end
  end
end
local function hovered(x, y, w, h)
  return hover and hover.x >= x and hover.x < x + w and hover.y >= y and hover.y < y + h
end
local function pressed(x, y, w, h)
  return flash and flash.x >= x and flash.x < x + w and flash.y >= y and flash.y < y + h
end
local function button(x, y, w, h, caption, fn, bg, fg, kind)
  x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
  local on = pressed(x, y, w, h)
  rect(x, y, w, h, on and C.white or bg or C.key)
  text(x + w / 2 + 0.5, y + (h - 7) / 2, caption, on and C.dark or fg or C.white, 1, "c", w - 2)
  if fn and not on and hovered(x, y, w, h) then rect(x, y + h - 1, w, 1, C.white) end
  if fn then hit(x, y, w, h, fn, kind) end
end
-- A row of buttons sharing the width: { caption, fn, bg, fg }
local function buttons(x, y, w, h, list, kind)
  local step = (w + 2) / #list
  for i, b in ipairs(list) do
    local x1, x2 = math.floor(x + (i - 1) * step), math.floor(x + i * step) - 2
    button(x1, y, x2 - x1, h, b[1], b[2], b[3], b[4], kind)
  end
end
local function bar(x, y, w, h, part, c)
  rect(x, y, w, h, C.dark)
  part = math.max(0, math.min(1, part))
  if part > 0 then rect(x, y, math.max(1, w * part), h, c) end
end

-- helpers -------------------------------------------------------------------------------
local function stock(name) return app.stock()[name] or 0 end
local function open(m) modal = m end
local function close() modal = nil end
local function go(i) tab, scroll, modal, focus = i, 0, nil, nil end

local function ruleState(rule)
  local s = app.state[rule.name]
  if rule.off then return "stop", C.dim end
  if s then return s.text, STATE[s.colour] or C.white end
  return "ok", C.green
end

local keypad, keyboard, ruleSheet, reserveSheet, missingSheet, orderSheet

local function setTarget(name)
  local rule
  for _, r in ipairs(cfg.rules) do if r.name == name then rule = r end end
  keypad("Ile ma byc", name, rule and rule.target, function(n)
    if n < 1 then return end
    if rule then rule.target = n else table.insert(cfg.rules, { name = name, target = n }) end
    app.state[name] = nil
    app.save()
    go(1)
  end)
end
local function setReserve(name)
  keypad("Zostaw zawsze", name, cfg.reserves[name], function(n)
    cfg.reserves[name] = n > 0 and n or nil
    app.save()
    go(4)
  end)
end
local function craft(name)
  local have = app.craftable()[name] and "w ME: " .. app.short(stock(name)) or "bez wzoru, zakoduje sam"
  keypad("Ile zrobic (" .. have .. ")", name, 1, function(n)
    if n >= 1 then app.order(name, n) end
    go(6)
  end, "Craftuj")
end
local function recipes(name)
  if app.options(name) then go(5) else close() end
end

-- dialogs ------------------------------------------------------------------------------
-- Each dialog is { draw = function(x, y, w, h) }; it covers everything below the header.
function keypad(title, name, old, done, okText)
  local value, fresh = old and tostring(old) or "", true
  local function press(d)
    return function()
      if fresh then value, fresh = "", false end
      if #value < 9 then value = (value .. d):gsub("^0+(%d)", "%1") end
    end
  end
  local function add(n) return function() value, fresh = tostring((tonumber(value) or 0) + n), false end end
  local function finish() modal = nil done(tonumber(value) or 0) app.wake() end
  local function wipe() value, fresh = value:sub(1, -2), false end
  open({
    char = function(ch) if ch:find("%d") then press(ch)() end end,
    key = function(k) if k == keys.backspace then wipe() elseif k == keys.enter or k == keys.numPadEnter then finish() end end,
    draw = function(x, y, w, h)
    local left = name:find(":", 1, true) and w >= 80 and 20 or 0
    if left > 0 then icon(x, y + 1, name, C.bg) end
    text(x + left, y, title .. ":", C.dim, 1, nil, w - left)
    text(x + left, y + 10, left > 0 and app.label(name) or name, C.white, 1, nil, w - left)
    rect(x, y + 21, w, 13, C.dark)
    text(x + w - 3, y + 24, value == "" and "0" or value, fresh and C.dim or C.yellow, 1, "r", w - 6)
    local top, wide = y + 37, w >= 150
    local rows = wide and 4 or 5
    local kh = math.min(26, math.floor((h - 37) / rows))
    local kw = wide and math.floor(w * 0.62) or w
    local keys = { "7", "8", "9", "4", "5", "6", "1", "2", "3" }
    for r = 0, 2 do
      local row = {}
      for c = 1, 3 do local k = keys[r * 3 + c] row[c] = { k, press(k) } end
      buttons(x, top + r * kh, kw, kh - 2, row)
    end
    buttons(x, top + 3 * kh, kw, kh - 2, {
      { "C", function() value, fresh = "", false end, nil, C.orange }, { "0", press("0") },
      { "<", wipe, nil, C.orange },
    })
    local yes = { okText or "OK", finish, C.green, C.dark }
    if wide then
      local sx, sw = x + kw + 3, w - kw - 3
      buttons(sx, top, sw, kh - 2, { { "+64", add(64) }, { "+256", add(256) } })
      buttons(sx, top + kh, sw, kh - 2, { { "+1k", add(1000) }, { "+10k", add(10000) } })
      button(sx, top + 2 * kh, sw, kh - 2, "Anuluj", close)
      button(sx, top + 3 * kh, sw, kh - 2, yes[1], yes[2], yes[3], yes[4])
    else
      buttons(x, top + 4 * kh, w, kh - 2, { { "X", close, nil, C.red }, yes })
    end
  end })
end

-- find(text) returns a list of item names to pick from; without it the text itself is the answer.
-- everywhere: also offers items without a pattern, found by asking the game once typing stops.
function keyboard(title, find, done, start, everywhere)
  local value = start or ""
  local list, from, at = find and find(value) or nil, 0, 1 -- `at` is what enter picks
  local columns, visible = 1, 1
  local asked, still = nil, 0
  local function changed() still = tick if find then list, from, at = find(value), 0, 1 end end
  local function askGame()
    if not everywhere or #value < 3 or value == asked or tick - still < 1 or app.asking() then return end
    local text_ = value
    if app.find(text_, function(more)
      if value ~= text_ then return end
      local seen = {}
      for _, name in ipairs(list) do seen[name] = true end
      for _, name in ipairs(more) do if not seen[name] then list[#list + 1] = name end end
    end) then asked = text_ end
  end
  local function move(d)
    if not find or #list == 0 then return end
    at = math.max(1, math.min(#list, at + d))
    if at <= from then from = math.floor((at - 1) / columns) * columns
    elseif at > from + visible then from = math.ceil((at - visible) / columns) * columns end
  end
  local function type_(k) return function() value = value .. k changed() end end
  local function erase() value = value:sub(1, -2) changed() end
  local function accept() if value ~= "" and not find then modal = nil done(value) end end
  open({
    char = function(ch) value = value .. ch:lower() changed() end,
    scroll = function(d) from = from + d * columns at = math.max(from + 1, math.min(at, from + visible)) end,
    key = function(k)
      if k == keys.backspace then erase()
      elseif k == keys.up then move(-columns) elseif k == keys.down then move(columns)
      elseif k == keys.left then move(-1) elseif k == keys.right then move(1)
      elseif k == keys.pageUp then move(-visible) elseif k == keys.pageDown then move(visible)
      elseif k == keys.enter or k == keys.numPadEnter then
        if not find then accept() elseif list[at] then modal = nil done(list[at]) end
      end
    end,
    draw = function(x, y, w, h)
      askGame()
      button(x + w - 13, y, 13, 13, "X", close, nil, C.red)
      rect(x, y, w - 15, 13, C.dark)
      text(x + 3, y + 3, value == "" and title or value .. (tick % 2 == 0 and "_" or ""), value == "" and C.dim or C.yellow, 1, nil, w - 21)
      local rows
      if typing then
        rows = {} -- the real keyboard is in use, leave the room to the list
        text(x, y + h - 8, find and "enter wybierz   strzalki   tab anuluj" or "enter szukaj   tab anuluj", C.dim, 1, nil, w)
        h = h - 12
      elseif w >= 150 then
        rows = { "1234567890", "qwertyuiop", "asdfghjkl:", "zxcvbnm_ <" }
      else
        local all, n = "abcdefghijklmnopqrstuvwxyz0123456789:_ <", math.max(5, math.floor(w / 12))
        rows = {}
        for i = 1, #all, n do rows[#rows + 1] = all:sub(i, i + n - 1) end
      end
      local kh = math.max(9, math.min(20, math.floor((h - 38) / math.max(1, #rows))))
      local top = y + h - kh * #rows
      for r, row in ipairs(rows) do
        local line = {}
        for k in row:gmatch(".") do
          line[#line + 1] = k == "<" and { "<", erase, nil, C.orange } or k == " " and { "SP", type_(" "), nil, C.dim } or { k, type_(k) }
        end
        buttons(x, top + (r - 1) * kh, w, kh - 1, line)
      end
      local y1 = y + 16
      if not find then
        button(x, y1, w, math.min(16, top - y1 - 2), "Szukaj", accept, C.green, C.dark)
        return
      end
      local pictures = top - y1 >= 54 and w >= 80
      local lh, cols = pictures and 18 or 12, math.max(1, math.floor(w / 130))
      local fits = math.max(1, math.floor((top - y1 - 1) / lh))
      local arrows = #list > fits * cols
      local lw = (arrows and w - 14 or w) / cols
      columns, visible = cols, fits * cols
      from = math.max(0, math.min(from, math.ceil(#list / cols) * cols - fits * cols))
      for i = 1, math.min(#list, fits * cols) do
        local name = list[from + i]
        if name then
          local lx, ly = x + ((i - 1) % cols) * lw, y1 + math.floor((i - 1) / cols) * lh
          local back = (pressed(lx, ly, lw, lh) or typing and from + i == at) and C.blue or hovered(lx, ly, lw - 2, lh) and C.tileHi or C.tile
          rect(lx, ly, lw - 2, lh - 1, back)
          local ty, tx = ly + (pictures and 5 or 2), lx + (pictures and 21 or 3)
          if pictures then icon(lx + 2, ly, name, back) end
          local n = lw > 90 and text(lx + lw - 5, ty, everywhere and not app.craftable()[name] and "auto" or app.short(stock(name)), typing and from + i == at and C.white or C.dim, 1, "r") or 0
          text(tx, ty, app.label(name), C.white, 1, nil, lx + lw - n - 9 - tx)
          hit(lx, ly, lw - 2, lh - 1, function() modal = nil done(name) end)
        end
      end
      if #list == 0 then text(x + 2, y1 + 2, app.asking() and "Szukam w calej grze..." or "Nic nie pasuje", C.dim, 1, nil, w) end
      if arrows then
        local ah = math.floor(fits * lh / 2)
        button(x + w - 12, y1, 12, ah - 1, "^", function() from = from - fits * cols end)
        button(x + w - 12, y1 + ah, 12, ah - 1, "v", function() from = from + fits * cols end)
      end
    end,
  })
end

local function graph(x, y, w, h, name, target)
  rect(x, y, w, h, C.dark)
  local list = history[name] or {}
  local top = math.max(target, 1)
  for _, n in ipairs(list) do top = math.max(top, n) end
  top = top * 1.1
  local goal = y + h - 1 - math.floor((h - 1) * target / top)
  local step = w / 60
  for i, n in ipairs(list) do
    local bh = math.max(1, math.floor((h - 1) * n / top))
    rect(x + w - (#list - i + 1) * step, y + h - bh, math.max(1, math.ceil(step)), bh, n >= target * 0.9 and C.green or C.orange)
  end
  rect(x, goal, w, 1, C.white)
end

local function change(rule, n)
  return function()
    rule.target = math.max(1, rule.target + n)
    app.state[rule.name] = nil
    app.save()
  end
end

function ruleSheet(rule)
  local sure = false
  open({ char = function(ch)
    if ch:find("%d") then setTarget(rule.name) modal.char(ch)
    elseif ch == "+" or ch == "=" then change(rule, 1)() elseif ch == "-" then change(rule, -1)() end
  end, draw = function(x, y, w, h)
    local words, c = ruleState(rule)
    local left = w >= 80 and 20 or 0
    local size = width(app.label(rule.name), 2) <= w - 16 - left and h >= 130 and 2 or 1
    button(x + w - 13, y, 13, 13, "X", close, nil, C.red)
    if left > 0 then icon(x, y, rule.name, C.bg) end
    text(x + left, y + (size == 2 and 1 or 4), app.label(rule.name), C.white, size, nil, w - 16 - left)
    local y1 = y + 19
    local have = app.short(stock(rule.name)) .. " / " .. app.short(rule.target)
    text(x, y1, have, C.yellow, 1, nil, w)
    if w >= 150 then text(x + w, y1, words, c, 1, "r") else y1 = y1 + 10 text(x, y1, words, c, 1, nil, w) end
    y1 = y1 + 10
    local delete = { sure and "Na pewno?" or "Usun", function()
      if not sure then sure = true return end
      for i, r in ipairs(cfg.rules) do if r == rule then table.remove(cfg.rules, i) break end end
      app.state[rule.name] = nil
      app.save()
      close()
    end, sure and C.red or nil, sure and C.white or C.red }
    local stop = { rule.off and "Wznow" or "Stop", function()
      rule.off = not rule.off or nil
      app.state[rule.name] = nil
      app.save()
    end, nil, rule.off and C.green or C.orange }
    local prio = rule.prio or 0
    local function setPrio(d) return function() rule.prio = prio + d app.save() end end
    local count = { "Ile...", function() setTarget(rule.name) end, C.blue }
    local how = { "Przepisy", function() recipes(rule.name) end }
    local limit = { "Prog " .. (rule.refill or app.refill) .. "%", function()
      keypad("Zacznij, gdy zostanie mniej niz % celu", rule.name, rule.refill or app.refill, function(n)
        n = math.max(1, math.min(100, n))
        rule.refill = n ~= app.refill and n or nil
        app.state[rule.name] = nil
        app.save()
        ruleSheet(rule)
      end)
    end, nil, C.yellow }
    local rows
    if w >= 150 then
      rows = {
        { { "-64", change(rule, -64) }, { "-1", change(rule, -1) }, count, { "+1", change(rule, 1) }, { "+64", change(rule, 64) } },
        { { "Prio -", setPrio(-1) }, { "Prio " .. prio, nil, C.bar }, { "Prio +", setPrio(1) }, limit },
        { stop, how, delete },
      }
    else
      rows = { { { "-64", change(rule, -64) }, { "+64", change(rule, 64) } }, { count }, { { "P-", setPrio(-1) }, { tostring(prio), nil, C.bar }, { "P+", setPrio(1) } }, { limit }, { stop }, { how }, { delete } }
    end
    local bh = math.max(11, math.min(22, math.floor((h - (y1 - y) - 14) / #rows)))
    local top = y + h - bh * #rows
    if top - y1 >= 8 then graph(x, y1, w, top - y1 - 3, rule.name, rule.target) end
    for i, row in ipairs(rows) do buttons(x, top + (i - 1) * bh, w, bh - 2, row) end
  end })
end

local function smallSheet(name, lines, actions)
  open({ draw = function(x, y, w, h)
    button(x + w - 13, y, 13, 13, "X", close, nil, C.red)
    local left = w >= 80 and 20 or 0
    if left > 0 then icon(x, y, name, C.bg) end
    text(x + left, y + 4, app.label(name), C.white, 1, nil, w - 16 - left)
    local y1 = y + 20
    for _, line in ipairs(lines) do
      for _, part in ipairs(wrap(line, w)) do text(x, y1, part, C.dim, 1, nil, w) y1 = y1 + 10 end
    end
    local bh = math.max(11, math.min(24, math.floor((h - (y1 - y)) / #actions)))
    for i, a in ipairs(actions) do button(x, y1 + 4 + (i - 1) * bh, w, bh - 2, a[1], a[2], a[3], a[4]) end
  end })
end

function missingSheet(item)
  local lines = { ("Brakuje %s, potrzebne do: %s"):format(app.short(item.count), app.label(item.rule)) }
  if app.patterns()[item.name] then lines[2] = "Wzor jest, ale brakuje skladnikow." end
  smallSheet(item.name, lines, {
    { "Zakoduj wzor", function() app.encode(item.name) close() end, C.blue },
    { "Wybierz przepis", function() recipes(item.name) end },
    { "Zapas...", function() setTarget(item.name) end },
  })
end

function reserveSheet(item)
  smallSheet(item.name, { ("W ME: %s. Zawsze zostaje: %s."):format(app.short(stock(item.name)), app.short(item.count)) }, {
    { "Zmien ilosc", function() setReserve(item.name) end, C.blue },
    { "Usun rezerwe", function() cfg.reserves[item.name] = nil app.save() close() end, nil, C.red },
  })
end

local function orderState(order)
  local s = app.state["@" .. order.name]
  if not cfg.on then return "pauza", C.dim end
  if s then return s.text, STATE[s.colour] or C.white, s.missing end
  return "czeka", C.dim
end

function orderSheet(order)
  local words, _, missing = orderState(order)
  local lines, names = { ("Zamowione: %d, zlecone: %d. Stan: %s"):format(order.count, math.min(order.count, order.sent), words) }, {}
  for name, n in pairs(missing or {}) do names[#names + 1] = app.short(n) .. "x " .. app.label(name) end
  table.sort(names)
  if names[1] then lines[2] = "Brakuje: " .. table.concat(names, ", ", 1, math.min(6, #names)) end
  smallSheet(order.name, lines, {
    { "Dodaj wiecej", function() craft(order.name) end, C.blue },
    { "Przepisy", function() recipes(order.name) end },
    { "Anuluj zamowienie", function() app.cancel(order) close() end, nil, C.red },
  })
end

-- item lists for the keyboard: names starting with the text first
local function finder(all)
  return function(query)
    local out, rank = {}, {}
    query = query:lower()
    for name in pairs(all()) do
      local title = app.label(name):lower()
      local at = title:find(query, 1, true)
      if at or name:find(query, 1, true) then
        out[#out + 1] = name
        rank[name] = (at == 1 and "0" or at and "1" or "2") .. title .. name
      end
    end
    table.sort(out, function(a, b) return rank[a] < rank[b] end)
    return out
  end
end

-- tabs ----------------------------------------------------------------------------------
-- rows(): the list; tile(item, i, x, y, w, h): draws one; tap(item); wide, tall: tile size
local views = {}

views[1] = {
  wide = 116, tall = 27, empty = "Brak regul. Dotknij + Dodaj.",
  rows = function() return cfg.rules end,
  tile = function(rule, _, x, y, w, h, back)
    local words, c = ruleState(rule)
    local have = stock(rule.name)
    rect(x, y, 2, h, c)
    local tx = tileIcon(rule.name, x, y, w, h - 3, back)
    local tw = x + w - 3 - tx
    text(tx, y + 3, app.label(rule.name), rule.off and C.dim or C.white, 1, nil, tw - ((rule.prio or 0) ~= 0 and 14 or 0))
    if (rule.prio or 0) ~= 0 then text(x + w - 3, y + 3, ("%+d"):format(rule.prio), C.yellow, 1, "r") end
    local n = text(tx, y + 13, app.short(have) .. "/" .. app.short(rule.target), C.dim, 1, nil, tw)
    if tw - n > 24 then text(x + w - 3, y + 13, words, c, 1, "r", tw - n - 4) end
    bar(x + 5, y + h - 4, w - 8, 2, have / rule.target, c == C.cyan and C.cyan or have >= rule.target * 0.9 and C.green or C.orange)
  end,
  tap = function(rule) ruleSheet(rule) end,
  type = function(s) keyboard("Szukaj itemu", finder(app.craftable), setTarget, s, true) end,
  actions = function() return { { "+ Dodaj", function() views[1].type() end, C.blue } } end,
}

views[2] = {
  wide = 116, tall = 24, empty = "Niczego nie brakuje.",
  rows = function() return app.missing() end,
  tile = function(item, _, x, y, w, h, back)
    local has = app.patterns()[item.name]
    rect(x, y, 2, h, has and C.orange or C.red)
    local tx = tileIcon(item.name, x, y, w, h, back)
    local tw = x + w - 3 - tx
    local n = text(x + w - 3, y + 3, app.short(item.count), C.yellow, 1, "r")
    text(tx, y + 3, app.label(item.name), C.white, 1, nil, tw - n - 4)
    text(tx, y + 13, (has and "do: " or "bez wzoru, do: ") .. app.label(item.rule), C.dim, 1, nil, tw)
  end,
  tap = function(item) missingSheet(item) end,
  actions = function()
    return { { "Samo kodowanie: " .. (cfg.encode and "ON" or "OFF"), function() cfg.encode = not cfg.encode app.save() end, nil, cfg.encode and C.green or C.red } }
  end,
}

views[3] = {
  wide = 116, tall = 24, empty = "Siec nie ma CPU.",
  rows = function() return app.cpus() end,
  tile = function(cpu, i, x, y, w, h, back)
    local job = cpu.isBusy and cpu.craftingJob
    local c = cpu.isBusy and C.cyan or C.green
    rect(x, y, 2, h, c)
    local tx = job and job.resource and tileIcon(job.resource.name, x, y, w, h, back) or x + 5
    local tw = x + w - 3 - tx
    local n = text(x + w - 3, y + 3, app.short((cpu.storage or 0) / 1024) .. "k", C.dim, 1, "r")
    text(tx, y + 3, "CPU " .. i, C.white, 1, nil, tw - n - 4)
    local what = cpu.isBusy and "zajety" or "wolny"
    if job and job.resource then what = app.short(job.quantity or 0) .. "x " .. app.label(job.resource.name) end
    text(tx, y + 13, what, c, 1, nil, tw)
  end,
  actions = function()
    local function free(d) return function() cfg.freeCpus = math.max(0, cfg.freeCpus + d) app.save() app.wake() end end
    return {
      { "-", free(-1) }, { "Wolne: " .. cfg.freeCpus, nil, C.bar }, { "+", free(1) },
      { "Partia " .. cfg.batch, function() keypad("Najwieksza partia", "na jeden CPU", cfg.batch, function(n) cfg.batch = math.max(1, n) app.save() end) end },
    }
  end,
}

views[4] = {
  wide = 116, tall = 24, empty = "Brak rezerw. Rezerwy nie zuzywam do craftingu.",
  rows = function() return app.reserves() end,
  tile = function(item, _, x, y, w, h, back)
    rect(x, y, 2, h, stock(item.name) >= item.count and C.green or C.orange)
    local tx = tileIcon(item.name, x, y, w, h, back)
    local tw = x + w - 3 - tx
    text(tx, y + 3, app.label(item.name), C.white, 1, nil, tw)
    text(tx, y + 13, "zostaw " .. app.short(item.count) .. ", jest " .. app.short(stock(item.name)), C.dim, 1, nil, tw)
  end,
  tap = function(item) reserveSheet(item) end,
  type = function(s) keyboard("Szukaj itemu", finder(app.stock), setReserve, s) end,
  actions = function() return { { "+ Dodaj", function() views[4].type() end, C.blue } } end,
}

views[5] = {
  wide = 150, empty = "Dotknij Szukaj i wpisz nazwe itemu.",
  tall = function() return app.choice.options and 44 or 24 end,
  rows = function() return app.choice.options or app.choice.found or app.choice.queue end,
  tile = function(item, _, x, y, w, h, back)
    if not app.choice.options then
      rect(x, y, 2, h, app.patterns()[item.name] and C.green or C.blue)
      local tx = tileIcon(item.name, x, y, w, h, back)
      local tw = x + w - 3 - tx
      text(tx, y + 3, item.title or app.label(item.name), C.white, 1, nil, tw)
      text(tx, y + 13, item.name, C.dim, 1, nil, tw)
      return
    end
    rect(x, y, 2, h, item.ok and C.green or C.red)
    text(x + 5, y + 3, ((item.makes or 0) > 0 and item.makes .. "x, " or "") .. tostring(item.machine), item.ok and C.green or C.red, 1, nil, w - 8)
    local lines = wrap((item.ok and "" or "BRAK: ") .. tostring(item.uses), w - 8)
    for i = 1, math.min(#lines, 3) do
      text(x + 5, y + 3 + i * 10, i == 3 and #lines > 3 and lines[i] .. " ..." or lines[i], C.white, 1, nil, w - 8)
    end
  end,
  tap = function(item)
    if not app.choice.options then app.options(item.name) scroll = 0
    else app.encode(app.choice.item, item.id) end
  end,
  type = function(start) keyboard("Nazwa itemu", nil, function(s) app.search(s) scroll = 0 end, start) end,
  back = function()
    if app.choice.options then app.choice.options, app.choice.item = nil, nil else app.choice.found = nil end
    app.say("")
    scroll = 0
  end,
  actions = function()
    local list = { { "Szukaj", function() views[5].type() end, C.blue } }
    if app.choice.options or app.choice.found then list[#list + 1] = { "Wroc", views[5].back } end
    list[#list + 1] = { cfg.pick and "Tryb: ja" or "Tryb: auto", function() cfg.pick = not cfg.pick app.save() end, nil, C.yellow }
    list[#list + 1] = { "Zam. " .. (cfg.subs and "ON" or "OFF"), function() cfg.subs = not cfg.subs app.save() end, nil, cfg.subs and C.green or C.dim }
    return list
  end,
}

-- What to craft: running orders first, then what was ordered lately, then everything with a pattern.
local all, allAt = {}, -1
views[6] = {
  wide = 116, tall = 24, empty = "Dotknij Szukaj i wybierz, co zrobic.",
  rows = function()
    if tick - allAt > 10 or #all == 0 then
      all, allAt = {}, tick
      for name in pairs(app.craftable()) do all[#all + 1] = name end
      table.sort(all, function(a, b)
        local la, lb = app.label(a):lower(), app.label(b):lower()
        if la ~= lb then return la < lb end
        return a < b
      end)
    end
    local list, seen = {}, {}
    for _, order in ipairs(cfg.orders) do list[#list + 1] = { order = order, name = order.name } end
    for _, name in ipairs(cfg.recent) do seen[name] = true list[#list + 1] = { name = name, recent = true } end
    for _, name in ipairs(all) do if not seen[name] then list[#list + 1] = { name = name } end end
    return list
  end,
  tile = function(item, _, x, y, w, h, back)
    local order = item.order
    local tx = tileIcon(item.name, x, y, w, order and h - 2 or h, back)
    local tw = x + w - 3 - tx
    if order then
      local words, c = orderState(order)
      rect(x, y, 2, h, c)
      text(tx, y + 3, order.count .. "x " .. app.label(item.name), C.white, 1, nil, tw)
      text(tx, y + 12, words, c, 1, nil, tw)
      bar(x + 5, y + h - 3, w - 8, 2, order.sent / order.count, C.cyan)
      return
    end
    rect(x, y, 2, h, item.recent and C.yellow or C.line)
    text(tx, y + 3, app.label(item.name), C.white, 1, nil, tw)
    text(tx, y + 13, "w ME: " .. app.short(stock(item.name)), C.dim, 1, nil, tw)
  end,
  tap = function(item) if item.order then orderSheet(item.order) else craft(item.name) end end,
  type = function(s) keyboard("Co zrobic?", finder(app.craftable), craft, s, true) end,
  actions = function() return { { "Szukaj", function() views[6].type() end, C.blue } } end,
}

-- frame ---------------------------------------------------------------------------------
local function drawHeader()
  local cpus, busyCpus = app.cpus(), 0
  for _, cpu in ipairs(cpus) do if cpu.isBusy then busyCpus = busyCpus + 1 end end
  rect(1, 1, W, 15, C.bar)
  button(W - 27, 2, 27, 13, cfg.on and "ON" or "OFF", function() cfg.on = not cfg.on app.save() app.wake() end, cfg.on and C.green or C.red, C.dark)
  local x = W - 32
  x = x - text(x, 5, ("%d/%d"):format(busyCpus, #cpus), busyCpus > 0 and C.cyan or C.dim, 1, "r")
  if W >= 110 then
    x = x - 4 - text(x - 3, 5, "CPU", C.dim, 1, "r")
    button(x - 13, 2, 12, 13, "+", function() app.zoom(8) end)
    button(x - 27, 2, 12, 13, "-", function() app.zoom(-8) end)
    x = x - 30
  end
  rect(3, 5, 5, 5, app.problem() and C.red or cfg.on and C.green or C.dim)
  text(11, 5, W >= 110 and "AUTOCRAFT" or "AC", C.white, 1, nil, x - 12)

  local badge = { [2] = #app.missing(), [5] = #app.choice.queue, [6] = #cfg.orders }
  local names, total = {}, 0
  for i, name in ipairs(TABS) do
    names[i] = (badge[i] or 0) > 0 and name .. " " .. badge[i] or name
    total = total + width(names[i]) + 6
  end
  if total <= W then
    local x1, spare = 1, (W - total) / #TABS
    for at, i in ipairs(ORDER) do
      local name = names[i]
      local x2 = at == #ORDER and W + 1 or math.floor(x1 + width(name) + 6 + spare)
      button(x1, 16, x2 - x1, 14, name, function() go(i) end, i == tab and C.bg or C.bar, i == tab and C.white or (badge[i] or 0) > 0 and (i == 6 and C.cyan or C.orange) or C.dim)
      if i == tab then rect(x1, 28, x2 - x1, 2, C.blue) end
      x1 = x2
    end
  else
    button(1, 16, 13, 14, "<", function() go(nextTab(tab, -1)) end)
    button(W - 12, 16, 13, 14, ">", function() go(nextTab(tab, 1)) end)
    button(14, 16, W - 26, 14, names[tab], nil, C.bg)
    rect(14, 28, W - 26, 2, C.blue)
  end
  return 31
end

local function drawMessage(y)
  local problem = app.problem()
  local s = problem or app.message()
  if s == "" and app.asking() then s = "Pytam gre o przepisy..." end
  if s == "" then return end
  s = s:gsub("[^\32-\126]", "?")
  if width(s) > W - 4 then -- long messages scroll, one step per redraw
    local all = s .. "   *   "
    local at = (tick * 2) % #all
    s = (all:sub(at + 1) .. all .. all):sub(1, W)
    while width(s) > W - 4 do s = s:sub(1, -2) end
  end
  text(3, y, s, problem and C.red or C.blue, 1)
end

local function drawList(y1, y2)
  local view = views[tab]
  local list = view.rows()
  local tall = type(view.tall) == "function" and view.tall() or view.tall
  local cols = math.max(1, math.floor((W - 2) / view.wide))
  local lines = math.ceil(#list / cols)
  local fits = math.max(1, math.floor((y2 - y1 + 3) / (tall + 2)))
  local right = lines > fits and W - 14 or W
  maxScroll = math.max(0, lines - fits)
  scroll = math.max(0, math.min(scroll, maxScroll))
  if #list == 0 then
    local y = y1 + 6
    for _, line in ipairs(wrap(view.empty, W - 8)) do text(W / 2, y, line, C.dim, 1, "c") y = y + 11 end
  end
  local tw = (right - 2) / cols
  for i = scroll * cols + 1, math.min(#list, (scroll + fits) * cols) do
    local at = i - scroll * cols - 1
    local x = math.floor(2 + (at % cols) * tw)
    local y = y1 + math.floor(at / cols) * (tall + 2)
    local w = math.floor(tw) - 2
    local back = (pressed(x, y, w, tall) or view.tap and hovered(x, y, w, tall)) and C.tileHi or C.tile
    rect(x, y, w, tall, back)
    view.tile(list[i], i, x, y, w, tall, back)
    if view.tap then local item = list[i] hit(x, y, w, tall, function() view.tap(item) end, "tile") end
  end
  if lines > fits then
    local h = y2 - y1 + 1
    local half = math.min(40, math.floor((h - 12) / 2))
    button(W - 13, y1, 13, half, "^", function() scroll = scroll - fits end, scroll > 0 and C.key or C.bar)
    button(W - 13, y2 - half + 1, 13, half, "v", function() scroll = scroll + fits end, scroll < lines - fits and C.key or C.bar)
    local th = h - 2 * half - 4
    if th > 6 then
      rect(W - 8, y1 + half + 2, 3, th, C.bar)
      rect(W - 8, y1 + half + 2 + th * scroll / lines, 3, math.max(3, th * fits / lines), C.line)
    end
  end
end

-- Arrow keys walk over everything that can be touched, enter presses it.
local function focused()
  if focusOn ~= (modal or tab) then focus, focusOn = nil, modal or tab end
  local h = hitAt(focus)
  if h then return h end
  if modal then return hits[headerHits + 2] or hits[headerHits + 1] end -- the first one is X
  for _, kind in ipairs({ "tile", "action" }) do
    for _, one in ipairs(hits) do if one[6] == kind then return one end end
  end
end
local function moveFocus(dx, dy)
  local from, best, score = focused(), nil, nil
  if not from then return end
  local x, y = (from[1] + from[3]) / 2, (from[2] + from[4]) / 2
  for i = modal and headerHits + 1 or 1, #hits do
    local h = hits[i]
    local ox, oy = (h[1] + h[3]) / 2 - x, (h[2] + h[4]) / 2 - y
    local ahead, aside = ox * dx + oy * dy, math.abs(ox * dy) + math.abs(oy * dx)
    -- sideways only within the row; up and down may land beside when buttons differ in width
    if h ~= from and ahead > 3 and (dy ~= 0 or aside < 8) and (not score or ahead + aside * 0.3 < score) then
      best, score = h, ahead + aside * 0.3
    end
  end
  if not modal and from[6] == "tile" and dy ~= 0 and not (best and best[6] == "tile")
    and scroll + dy >= 0 and scroll + dy <= maxScroll then
    scroll, focus = scroll + dy, { x = x, y = y }
    return
  end
  best = best or from
  focus = { x = math.floor((best[1] + best[3]) / 2), y = math.floor((best[2] + best[4]) / 2) }
end
local function drawFocus()
  local h = typing and not (modal and modal.key) and focused()
  if not h then return end
  local x, y, w, t = h[1], h[2], h[3] - h[1] + 1, h[4] - h[2] + 1
  rect(x, y, w, 1, C.yellow) rect(x, y + t - 1, w, 1, C.yellow)
  rect(x, y, 1, t, C.yellow) rect(x + w - 1, y, 1, t, C.yellow)
end

local function draw()
  hits = {}
  clipTop, clipBottom = 1, H
  gpu.filledRectangle(1, 1, W, H, C.bg)
  local y = drawHeader()
  headerHits = #hits
  if modal then
    modal.draw(4, y + 3, W - 6, H - y - 4)
  else
    local actions = views[tab].actions()
    local perRow = math.max(1, math.min(#actions, math.floor(W / 48)))
    local rows = math.ceil(#actions / perRow)
    local bottom = H - rows * 15
    for r = 1, rows do
      buttons(2, bottom + 1 + (r - 1) * 15, W - 2, 14, { table.unpack(actions, (r - 1) * perRow + 1, math.min(#actions, r * perRow)) }, "action")
    end
    drawMessage(bottom - 9)
    drawList(y + 1, bottom - 12)
  end
  drawFocus()
  gpu.sync()
end

-- monitor -------------------------------------------------------------------------------
-- Pixels per block: small monitors get all 64, big ones fewer so that text stays readable
-- from further away. The -/+ buttons change it.
local function pixels(blocks)
  local auto = math.floor(384 / blocks / 8) * 8
  return math.max(16, math.min(64, math.max(32, auto) + (cfg.zoom or 0)))
end

local function attach()
  if not (gpuName and peripheral.isPresent(gpuName)) then
    gpu = peripheral.find("tm_gpu")
    gpuName = gpu and peripheral.getName(gpu)
    icons, iconCount = {}, 0
    W = nil
    if not gpu then return false end
  end
  local w, h, bw, bh, size = gpu.getSize()
  if not bw or bw < 1 then W = nil return false end
  if size ~= pixels(bw) then
    gpu.setSize(pixels(bw))
    w, h = gpu.getSize()
  end
  W, H = w, h
  return true
end

function app.zoom(d) -- bigger letters = fewer pixels per block
  local _, _, bw = gpu.getSize()
  local old = pixels(bw)
  cfg.zoom = (cfg.zoom or 0) - d
  if pixels(bw) == old then cfg.zoom = cfg.zoom + d else app.save() end
end

local function touch(x, y)
  flash = { x = x, y = y }
  local h = hitAt(flash)
  if not h then return end
  if attach() then draw() end -- shows the pressed button before it does its work
  h[5]()
end

local function onChar(ch)
  if modal then
    if modal.char then modal.char(ch) end
  elseif ch:find("[1-6]") then go(ORDER[tonumber(ch)])
  elseif ch:find("%a") and views[tab].type then views[tab].type(ch:lower()) end
end

local ARROWS = { [keys.up] = { 0, -1 }, [keys.down] = { 0, 1 }, [keys.left] = { -1, 0 }, [keys.right] = { 1, 0 } }
local function onKey(key) -- true: a button was pressed, keep it on screen for a moment
  if key == keys.tab then
    if modal then close() else go(nextTab(tab, 1)) end
  elseif modal and modal.key then modal.key(key)
  elseif ARROWS[key] then moveFocus(ARROWS[key][1], ARROWS[key][2])
  elseif key == keys.enter or key == keys.numPadEnter then
    local h = focused()
    if h then
      local page = modal or tab
      focus = { x = math.floor((h[1] + h[3]) / 2), y = math.floor((h[2] + h[4]) / 2) }
      focusOn = page
      touch(focus.x, focus.y)
      return true
    end
  elseif key == keys.backspace then
    if modal then close() elseif views[tab].back then views[tab].back() end
  elseif not modal and key == keys.pageUp then scroll = scroll - 3
  elseif not modal and key == keys.pageDown then scroll = scroll + 3 end
end

local function sample()
  for _, rule in ipairs(cfg.rules) do
    local list = history[rule.name] or {}
    history[rule.name] = list
    list[#list + 1] = stock(rule.name)
    if #list > 60 then table.remove(list, 1) end
  end
end

local function run()
  local timer, unflash = os.startTimer(0), nil
  while true do
    local e, a, b, c, d = os.pullEvent()
    local redraw = true
    if e == "timer" and a == timer then
      tick = tick + 1
      if tick % 5 == 0 and gpu then pcall(gpu.refreshSize) end -- the monitor may have grown
      if tick % 10 == 1 then sample() end
      timer = os.startTimer(0.5)
    elseif e == "timer" and a == unflash then
      flash = nil
    elseif (e == "tm_monitor_touch" or e == "tm_monitor_mouse_click") and a == gpuName and W then
      if e == "tm_monitor_touch" then typing, hover = false, nil end -- a hand on the screen, no keyboard
      touch(b, c)
      unflash, redraw = os.startTimer(0.1), false -- keep the pressed button on screen for a moment
    elseif e == "tm_monitor_mouse_move" and a == gpuName and W then
      local old = hitAt(hover)
      hover = { x = b, y = c }
      redraw = hitAt(hover) ~= old
    elseif e == "tm_monitor_mouse_exit" and a == gpuName then hover = nil
    elseif e == "tm_monitor_mouse_scroll" and a == gpuName then
      if not modal then scroll = scroll + d elseif modal.scroll then modal.scroll(d) end
    elseif e == "tm_keyboard_char" and W then
      typing = true
      onChar(tostring(b))
    elseif e == "tm_keyboard_paste" and W then
      typing = true
      if modal and modal.char then for ch in tostring(b):gmatch("[ -~]") do modal.char(ch) end end
    elseif e == "tm_keyboard_key" and W then
      typing = true
      if onKey(b) then unflash, redraw = os.startTimer(0.1), false end
    elseif e ~= "autocraft_draw" then redraw = false end
    if redraw and attach() then draw() end
  end
end

-- The screen must never stop the crafting: report the error and go on.
while true do
  local ok, err = pcall(run)
  if err == "Terminated" then error(err, 0) end
  if not ok then
    app.say("Panel: " .. tostring(err))
    modal, flash, gpuName = nil, nil, nil
    sleep(2)
  end
end
