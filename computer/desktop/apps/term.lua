-- A computer terminal in a window. arg: a command to type.
local D = ...
local C, U = D.C, D.U
local HEX = "0123456789abcdef"
local function create(win, arg)
  local sizes, font = { 14, 16, 18, 20, 24 }, nil
  local nr = D.cfg.termSize or 2
  local cw, ch, cols, rows, lines, changed, out, co, filter
  local palette, cx, cy, blink, lit = {}, 1, 1, false, true
  for i = 0, 15 do palette[i + 1] = colours.packRGB(term.nativePaletteColour(2 ^ i)) end
  local parent = {}
  local fg = 0
  function parent.getSize() return cols, rows end
  function parent.isColour() return true end
  parent.isColor = parent.isColour
  function parent.setCursorPos(x, y) if y ~= cy then changed[cy], changed[y] = true, true end changed[y] = true cx, cy = x, y end
  function parent.setCursorBlink(on) blink = on changed[cy] = true end
  function parent.setTextColour() end
  parent.setTextColor = parent.setTextColour
  function parent.setBackgroundColour() end
  parent.setBackgroundColor = parent.setBackgroundColour
  function parent.getPaletteColour(c) return colours.unpackRGB(palette[math.floor(math.log(c, 2) + 0.5) + 1]) end
  parent.getPaletteColor = parent.getPaletteColour
  function parent.setPaletteColour(c, r, gg, b)
    palette[math.floor(math.log(c, 2) + 0.5) + 1] = gg and colours.packRGB(r, gg, b) or r
    for y = 1, rows do changed[y] = true end
  end
  parent.setPaletteColor = parent.setPaletteColour
  function parent.blit(s, f, b) -- window.create only sends whole lines
    lines[cy] = { s, f:lower(), b:lower() }
    changed[cy] = true
  end
  local function drawLine(y)
    local l, top = lines[y], (y - 1) * ch + 1
    if not l then return D.rect(1, top, win.w, ch, palette[16]) end
    local s, f, b = l[1], l[2], l[3]
    local x = 1
    while x <= cols do
      local from, c = x, b:sub(x, x)
      while x <= cols and b:sub(x, x) == c do x = x + 1 end
      D.rect((from - 1) * cw + 1, top, (x == cols + 1 and win.w or (x - 1) * cw) - (from - 1) * cw, ch, palette[HEX:find(c, 1, true) or 16])
    end
    for i = 1, cols do
      local code = s:byte(i) or 32
      if code ~= 32 and code ~= 0 then
        local ink = palette[HEX:find(f:sub(i, i), 1, true) or 1]
        local px = (i - 1) * cw + 1
        if code >= 128 and code < 160 then -- blocks of 2x3
          for k = 0, 4 do
            if math.floor((code - 128) / 2 ^ k) % 2 == 1 then
              local y1, y2 = math.floor(math.floor(k / 2) * ch / 3), math.floor((math.floor(k / 2) + 1) * ch / 3)
              local x1 = k % 2 == 1 and math.floor(cw / 2) or 0
              D.rect(px + x1, top + y1, k % 2 == 1 and cw - x1 or math.floor(cw / 2), y2 - y1, ink)
            end
          end
        else
          local glyph = font.glyphs[code] or font.glyphs[63]
          if glyph.w > 0 then D.target().drawImage(px + glyph.x, top + glyph.y, D.glyph(font, code, glyph, ink), true) end
        end
      end
    end
    if blink and lit and y == cy and cx >= 1 and cx <= cols then D.rect((cx - 1) * cw + 1, top + ch - 3, cw, 2, C.white) end
  end
  local function resume(...)
    if not co then return end
    local old = term.redirect(out)
    local ok, what = coroutine.resume(co, ...)
    out = term.current()
    term.redirect(old)
    if not ok then D.notify("Terminal: " .. tostring(what), C.red) co = nil D.close(win) return end
    filter = what
    if coroutine.status(co) == "dead" then co = nil D.close(win) return end
    if next(changed) then win.dirty = true end
  end
  local function send(name, ...) if filter == nil or filter == name or name == "terminate" then resume(name, ...) end end
  local base
  local function measure()
    font = D.glyphs("m" .. sizes[nr])
    cw, ch = font.glyphs[77].advance, font.height
    cols, rows = math.floor(win.w / cw), math.floor(win.h / ch)
    lines, changed = lines or {}, {}
    win.measured = win.w .. "x" .. win.h .. "/" .. nr
    if base then base.reposition(1, 1, cols, rows, parent) base.redraw() send("term_resize") else base = window.create(parent, 1, 1, cols, rows, true) out = base end
    win.again = true
  end
  win.keep, win.ownKeys = true, true
  local surface
  function win.draw()
    if win.measured ~= win.w .. "x" .. win.h .. "/" .. nr then measure() end
    if surface ~= win.gpu then surface, win.again = win.gpu, true D.rect(1, 1, win.w, win.h, palette[16]) end
    for y = 1, rows do if win.again or changed[y] then drawLine(y) end end
    win.again, changed = false, {}
  end
  measure()
  co = coroutine.create(function()
    os.run(setmetatable({ shell = shell }, { __index = _ENV }), "/rom/programs/shell.lua")
  end)
  resume()
  function win.open(_, command) for c in (command .. "\n"):gmatch(".") do send("char", c) end send("key", keys.enter, false) send("key_up", keys.enter) end
  if arg then win:open(arg) end
  function win.char(_, c) send("char", c) end
  local held = {}
  function win.key(_, key, again)
    held[key] = true
    if held[keys.leftCtrl] and key == keys.t then return send("terminate") end
    if held[keys.leftCtrl] and (key == keys.equals or key == keys.minus) then
      nr = math.max(1, math.min(#sizes, nr + (key == keys.equals and 1 or -1)))
      D.cfg.termSize = nr
      D.save()
      return
    end
    send("key", key, again and true or false)
  end
  function win.keyup(_, key) held[key] = nil send("key_up", key) end
  function win.touch(_, x, y) x, y = math.ceil(x / cw), math.ceil(y / ch) send("mouse_click", 1, x, y) send("mouse_up", 1, x, y) end
  function win.event(_, ev) if ev[1] ~= "term_resize" then send(table.unpack(ev, 1, ev.n)) end end
  function win.tick() lit = not lit if blink then changed[cy] = true win.dirty = true end end
end
return { id = "term", name = "Terminal", icon = "computercraft:computer_advanced", order = 3, w = 860, h = 480, many = true, create = create }
