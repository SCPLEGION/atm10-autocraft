-- What runs, and how the computer is doing.
local D = ...
local C, U = D.C, D.U
local function create(win)
  local clock, epoch, tps, past = os.clock(), os.epoch("utc"), 20, {}
  local function mb(n) return ("%.1f MB"):format(n / 1048576) end
  function win.tick()
    local c, e = os.clock(), os.epoch("utc")
    if e - epoch >= 1900 then
      tps = math.min(20, (c - clock) * 20000 / (e - epoch))
      clock, epoch = c, e
      past[#past + 1] = tps
      if #past > 60 then table.remove(past, 1) end
      win.dirty = true
    end
  end
  function win.draw(_, w, h)
    local gpu, half = D.gpu(), (w - U(36)) / 2
    local used, most = gpu.getUsedMemory(), gpu.getMaxMemory()
    local sw, sh = D.screen()
    local function card(x, title, value, part, c)
      D.box(x, U(12), half, U(100), U(10), C.card)
      D.text(x + U(16), U(34), title, C.dim, "s")
      D.text(x + U(16), U(64), value, C.white, "l", nil, half - U(32))
      D.bar(x + U(16), U(90), half - U(32), U(8), part, c, C.dark)
    end
    card(U(12), "Szybkość gry", ("%.1f / 20 TPS"):format(tps), tps / 20, tps > 18 and C.green or tps > 12 and C.yellow or C.red)
    card(U(24) + half, "Pamięć karty", mb(used), used / most, C.violet)
    local bw = (w - U(24)) / 60
    D.box(U(12), U(122), w - U(24), U(64), U(10), C.card)
    for i, t in ipairs(past) do local bh = math.max(2, U(52) * t / 20) D.rect(U(12) + (i - 1) * bw, U(180) - bh, math.max(1, bw - 2), bh, t > 18 and C.green or t > 12 and C.yellow or C.red) end
    D.text(U(16), U(208), ("Ekran %dx%d · komputer %d działa %s · %s"):format(sw, sh, os.getComputerID(), D.clock(os.clock()), _HOST:match("ComputerCraft [%d%.]+") or ""), C.dim, "s", nil, w - U(32))
    D.text(U(16), U(238), "Otwarte okna", C.white, "mb")
    local open = {}
    for _, x in ipairs(D.wins) do open[#open + 1] = x end
    D.list(win, U(12), U(256), w - U(24), h - U(264), open, U(46), function(x, px, y, rw, rh)
      D.box(px, y, rw, rh - U(6), U(8), C.card)
      D.icon(px + U(10), y + (rh - U(6) - 24) / 2, x.app.icon, 24)
      D.text(px + U(46), y + (rh - U(6)) / 2, x.title, C.white, "m", nil, rw - U(170))
      D.button(px + rw - U(100), y + U(5), U(92), rh - U(16), "Zamknij", function() D.close(x) end, "warn")
    end)
  end
end
return { id = "system", name = "System", icon = "minecraft:clock", order = 7, w = 620, h = 540, create = create }
