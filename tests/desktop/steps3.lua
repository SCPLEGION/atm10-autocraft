local E = ... -- someone else clears the memory of the GPU
local function ids() local t = {} for i, w in ipairs(E.desk().test.wins) do t[i] = w.app.id end return table.concat(t, ",") end
E.run(1500)
E.desk().test.open("craft") E.run(1000) E.desk().test.open("calc") E.run(700)
local before, wipes, era = ids(), WIPES, E.desk().era
E.say("windows " .. before .. " wipes " .. wipes)
E.eq("autocraft left the memory alone", wipes, era)
peripheral.find("tm_gpu").clearVRAM()
E.desk().test.redraw() E.run(6000)
E.eq("the same windows are back", ids(), before)
E.eq("one new start", E.desk().era, era + 1)
E.eq("panel visible", E.desk().visible(), true)
E.eq("wiped by the desktop only", WIPES, wipes + 2)
E.shot("po_wymazaniu") E.toasts()
