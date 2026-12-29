-- A small text editor. arg: the file.
local D = ...
local C, U = D.C, D.U
local function create(win, path)
  path = path or "notatki.txt"
  local lines, cx, cy, changed, asking = { "" }, 1, 1, false, false
  local function read()
    lines = {}
    if fs.exists(path) then
      if fs.getSize(path) > 400000 then error("plik jest za duży", 0) end
      local f = fs.open(path, "rb")
      for l in ((f.readAll() or ""):gsub("\r", "") .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = l:gsub("\t", "  ") end
      f.close()
      if #lines > 1 and lines[#lines] == "" then lines[#lines] = nil end
    end
    if #lines == 0 then lines[1] = "" end
  end
  local locked = fs.isReadOnly(path)
  local function title() win.title = (changed and "* " or "") .. "Notatnik: " .. path end
  local function store()
    local f, err = fs.open(path, "wb")
    if not f then return D.notify(err, C.red) end
    f.write(table.concat(lines, "\n") .. "\n")
    f.close()
    changed = false
    title()
    D.notify("Zapisano " .. path, C.green)
  end
  read()
  title()
  local font = D.glyphs("m16")
  local cw, lh = font.glyphs[77].advance, font.height + 2
  local function follow()
    local per = win.per or 10
    win.scroll = math.max(cy - per, math.min(cy - 1, win.scroll or 0))
  end
  function win.draw(_, w, h)
    D.button(U(12), U(10), U(110), U(38), "Zapisz", not locked and store or nil, changed and "main" or "plain")
    if path:find("%.lua$") then D.button(U(130), U(10), U(110), U(38), "Uruchom", function() if changed then store() end D.open("term", "/" .. path) end, "good") end
    D.text(w - U(14), U(29), locked and "tylko do odczytu" or cy .. ":" .. cx, C.dim, "s", "r")
    local left = #tostring(#lines) * cw + U(26)
    local fit = math.max(1, math.floor((w - left - U(60)) / cw))
    local from = math.max(0, cx - fit)
    D.list(win, U(6), U(58), w - U(12), h - U(64), lines, lh, function(line, x, y, rw, rh, i)
      if i == cy then D.rect(x, y, rw, rh, C.card) end
      local function put(s, px, c)
        for k = 1, #s do
          local code = s:byte(k)
          local glyph = font.glyphs[code] or font.glyphs[63]
          if glyph.w > 0 then D.target().drawImage(px + (k - 1) * cw + glyph.x, y + 1 + glyph.y, D.glyph(font, code, glyph, c), true) end
        end
      end
      put(tostring(i), x + left - U(16) - #tostring(i) * cw, C.line)
      put(line:sub(from + 1, from + fit), x + left, line:find("^%s*%-%-") and C.dim or C.white)
      if i == cy then D.rect(x + left + (cx - 1 - from) * cw, y + 1, 2, rh - 2, C.blue) end
    end, function(_, i) cy, cx = i, #lines[i] + 1 D.keyboard(true) end)
  end
  local function edited() changed = true title() follow() end
  function win.char(_, ch)
    if locked then return end
    local l = lines[cy]
    lines[cy] = l:sub(1, cx - 1) .. ch .. l:sub(cx)
    cx = cx + #ch
    edited()
  end
  function win.key(_, key)
    local l = lines[cy]
    if key == keys.left then if cx > 1 then cx = cx - 1 elseif cy > 1 then cy = cy - 1 cx = #lines[cy] + 1 end
    elseif key == keys.right then if cx <= #l then cx = cx + 1 elseif cy < #lines then cy, cx = cy + 1, 1 end
    elseif key == keys.up then cy = math.max(1, cy - 1)
    elseif key == keys.down then cy = math.min(#lines, cy + 1)
    elseif key == keys.home then cx = 1
    elseif key == keys["end"] then cx = #l + 1
    elseif locked then return
    elseif key == keys.enter or key == keys.numPadEnter then
      lines[cy] = l:sub(1, cx - 1)
      local indent = l:match("^ *"):sub(1, cx - 1)
      table.insert(lines, cy + 1, indent .. l:sub(cx))
      cy, cx = cy + 1, #indent + 1
      edited()
    elseif key == keys.backspace then
      if cx > 1 then lines[cy] = l:sub(1, cx - 2) .. l:sub(cx) cx = cx - 1
      elseif cy > 1 then cx = #lines[cy - 1] + 1 lines[cy - 1] = lines[cy - 1] .. l table.remove(lines, cy) cy = cy - 1 end
      edited()
    elseif key == keys.delete then
      if cx <= #l then lines[cy] = l:sub(1, cx - 1) .. l:sub(cx + 1) elseif lines[cy + 1] then lines[cy] = l .. table.remove(lines, cy + 1) end
      edited()
    elseif key == keys.tab then return win:char("  ") end
    cx = math.min(cx, #lines[cy] + 1)
    follow()
  end
  function win.close() -- never lose text: what was not saved goes next to the file
    if not changed then return end
    local f = fs.open(path .. ".niezapisane", "wb")
    if f then f.write(table.concat(lines, "\n") .. "\n") f.close() D.notify("Niezapisany tekst jest w " .. path .. ".niezapisane", C.yellow) end
  end
end
return { id = "notes", name = "Notatnik", icon = "minecraft:writable_book", order = 5, w = 760, h = 520, many = true, create = create }
