local D = ...
local C, U, cfg = D.C, D.U, D.cfg
local WALLS = { { "noc", "Noc" }, { "zachod", "Zachód" }, { "las", "Las" }, { "czerwony", "Czerwony" } }
local function create(win)
  local pc = "sprawdzam..."
  local function check()
    D.ask("/status", {}, function(r, err) pc = err and (err == "offline" and "serwerek na PC nie działa" or err) or r.linked and "zalogowano jako " .. tostring(r.user) or "działa, bez logowania" win.dirty = true end)
  end
  check()
  local function change(key, by, low, high)
    return function() cfg[key] = math.max(low, math.min(high, math.floor((cfg[key] + by) * 100 + 0.5) / 100)) D.save() end
  end
  function win.draw(_, w, h)
    local y = U(14)
    local function line(title, note)
      D.text(U(20), y + (note and U(14) or U(24)), title, C.white, "m", nil, w * 0.5)
      if note then D.text(U(20), y + U(38), note, C.dim, "s", nil, w - U(270)) end
    end
    local function number(title, note, value, less, more)
      line(title, note)
      D.button(w - U(230), y + U(4), U(50), U(42), "−", less, nil, "mb")
      D.text(w - U(125), y + U(25), value, C.white, "mb", "c")
      D.button(w - U(70), y + U(4), U(50), U(42), "+", more, nil, "mb")
      y = y + U(66)
    end
    line("Tapeta")
    y = y + U(46)
    local l = {}
    for i, x in ipairs(WALLS) do l[i] = { x[2], function() cfg.wall = x[1] D.save() D.reloadWall() end, cfg.wall == x[1] and "main" or nil } end
    D.row(U(20), y, w - U(40), U(44), l)
    y = y + U(62)
    number("Wielkość pulpitu", "zamyka otwarte okna", math.floor(cfg.size * 100) .. "%", function() change("size", -0.1, 0.7, 1.4)() D.resize() end, function() change("size", 0.1, 0.7, 1.4)() D.resize() end)
    number("Głośność filmów", nil, math.floor(cfg.volume * 100) .. "%", change("volume", -0.25, 0, 3), change("volume", 0.25, 0, 3))
    number("Opóźnienie obrazu", "gdy dźwięk spóźnia się za obrazem, dodaj", ("%.2f s"):format(cfg.delay), change("delay", -0.05, 0, 2), change("delay", 0.05, 0, 2))
    line("Jellyfin", pc)
    D.button(w - U(170), y + U(4), U(150), U(42), "Sprawdź", check)
    y = y + U(66)
    line("Głośniki", #{ peripheral.find("speaker") } .. " podłączonych")
  end
end
return { id = "settings", name = "Ustawienia", icon = "minecraft:redstone_torch", order = 8, w = 640, h = 480, create = create }
