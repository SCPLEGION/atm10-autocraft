-- autocraft's panel draws this window itself; this is only seen while autocraft does not run.
local D = ...
return { id = "craft", name = "Autocraft", icon = "ae2:molecular_assembler", order = 1, max = true, create = function(win)
  function win.draw(_, w, h)
    D.text(w / 2, h / 2 - D.U(40), "Autocraft nie działa", D.C.white, "l", "c")
    D.button(w / 2 - D.U(130), h / 2, D.U(260), D.U(52), "Uruchom", function() D.close(win) D.open("term", "/autocraft.lua") end, "main")
  end
end }
