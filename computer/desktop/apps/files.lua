local D = ...
local C, U = D.C, D.U
local function size(n) return n >= 1048576 and ("%.1f MB"):format(n / 1048576) or n >= 1024 and ("%.0f KB"):format(n / 1024) or n .. " B" end
local function create(win, arg)
  local dir, items, shown, chosen = "", {}, nil, nil
  local function read(path)
    dir, items, chosen, win.scroll = path, {}, nil, 0
    for _, name in ipairs(fs.list(dir)) do
      local full = fs.combine(dir, name)
      items[#items + 1] = { name = name, path = full, dir = fs.isDir(full), size = fs.isDir(full) and 0 or fs.getSize(full) }
    end
    table.sort(items, function(a, b) if a.dir ~= b.dir then return a.dir end return a.name:lower() < b.name:lower() end)
    win.title = "Pliki: /" .. dir
  end
  local function look(item)
    if shown and shown[1] then shown[1].free() end
    shown = nil
    if item.size > 3000000 then return D.notify("Za duży obrazek", C.yellow) end
    local f = fs.open(item.path, "rb")
    local ok, p = pcall(D.picture, f.readAll())
    f.close()
    if ok then shown = p p.name = item.name else D.notify("Nie umiem pokazać: " .. tostring(p), C.red) end
  end
  local function use(item)
    if item.dir then return read(item.path) end
    if chosen ~= item then chosen = item return end
    local kind = item.name:lower():match("%.(%w+)$")
    if kind == "png" or kind == "jpg" or kind == "jpeg" then look(item) else D.open("notes", item.path) end
  end
  function win.draw(_, w, h)
    if shown then
      local iw, ih = shown[1].getWidth(), shown[1].getHeight()
      D.target().drawImage(math.floor((w - iw) / 2) + 1, math.floor((h - ih) / 2) + 1, shown[2], true)
      D.button(U(12), U(12), U(110), U(40), "← Wróć", function() shown[1].free() shown = nil end)
      return
    end
    D.button(U(12), U(12), U(110), U(40), "← W górę", dir ~= "" and function() read(fs.getDir(dir) == ".." and "" or fs.getDir(dir)) end or nil)
    D.text(U(138), U(32), "/" .. dir, C.white, "mb", nil, w - U(330))
    D.text(w - U(14), U(32), "wolne " .. size(fs.getFreeSpace(dir)), C.dim, "s", "r")
    local foot = chosen and U(58) or 0
    D.list(win, U(12), U(64), w - U(24), h - U(72) - foot, items, U(42), function(item, x, y, rw, rh)
      if item == chosen then D.box(x, y, rw, rh - U(3), U(8), C.cardHi) end
      local c = item.dir and C.yellow or item.name:find("%.lua$") and C.blue or C.dim
      D.box(x + U(10), y + U(11), U(24), U(18), U(3), c)
      if item.dir then D.rect(x + U(10), y + U(8), U(11), U(5), c) end
      D.text(x + U(46), y + rh / 2, item.name, C.white, "m", nil, rw - U(180))
      if not item.dir then D.text(x + rw - U(12), y + rh / 2, size(item.size), C.dim, "s", "r") end
    end, use)
    if #items == 0 then D.text(w / 2, h / 2, "Pusty folder", C.dim, "m", "c") end
    if chosen then
      local item, y = chosen, h - U(54)
      local l = { { "Otwórz", function() use(item) end, "main" } }
      if item.name:find("%.lua$") then l[2] = { "Uruchom", function() D.open("term", "/" .. item.path) end, "good" } end
      if win.sure == item.path then l[#l + 1] = { "Na pewno usunąć?", function()
        win.sure = nil
        local ok, err = pcall(fs.delete, item.path)
        if not ok then D.notify(err, C.red) end
        read(dir)
      end, "warn", 1.4 }
      elseif not fs.isReadOnly(item.path) then l[#l + 1] = { "Usuń", function() win.sure = item.path end, "warn" } end
      D.row(U(12), y, w - U(24), U(44), l)
    end
  end
  function win.key(_, key) if key == keys.backspace then if shown then shown[1].free() shown = nil elseif dir ~= "" then read(fs.getDir(dir)) end end end
  function win.close() if shown then shown[1].free() end end
  read(arg or "")
end
return { id = "files", name = "Pliki", icon = "minecraft:chest", order = 4, w = 760, h = 520, create = create }
