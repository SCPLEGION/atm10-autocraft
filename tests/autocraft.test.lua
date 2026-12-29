local src = io.open("autocraft.lua"):read("a")
local a, b = src:find("local stock, labels", 1, true), src:find("-- missing patterns ----", 1, true)
local clock = 0
local env = setmetatable({ colours = setmetatable({}, { __index = function(_, k) return k end }), os = { clock = function() return clock end } }, { __index = _G })
local head = "local REFILL, SCAN, PATTERN_SCAN = 90, 5, 60 local function save() end local cfg = ... "
local tail = [[ return { sched = function(me) markStarted() readStock(me) readCpus(me) checkPending() schedule(me) end, readPatterns = readPatterns, settle = settle, addOrder = addOrder, cancelOrder = cancelOrder,
  state = state, pending = pending, msg = function() return message end } ]]
local function world(cfg, items, pats, ncpu)
  local W = { cpus = {}, calls = {}, ids = 0, items = items }
  for i = 1, ncpu do W.cpus[i] = { isBusy = false } end
  W.me = {
    getItems = function() local l = {} for n, c in pairs(items) do l[#l+1] = { name = n, count = c, tags = W.tags and W.tags[n] } end return l end,
    getCraftableItems = function() return {} end, getFluids = function() return {} end, getChemicals = function() return {} end,
    getCraftingCPUs = function() return W.cpus end, getPatterns = function() return pats end,
    craftItem = function(r) W.ids = W.ids + 1
      local j = { id = W.ids, name = r.name, count = r.count }
      j.getId = function() return j.id end j.isDone = function() return j.done or false end j.isCanceled = function() return false end
      j.isCraftingStarted = function() return j.started or false end
      W.calls[#W.calls+1] = j return j end }
  function W.start(j) j.started = true for _, c in ipairs(W.cpus) do if not c.isBusy then c.isBusy, c.craftingJob = true, { quantity = j.count, resource = { name = j.name } } j.cpu = c return end end error("no cpu") end
  function W.finish(j) j.done = true j.cpu.isBusy, j.cpu.craftingJob = false, nil items[j.name] = (items[j.name] or 0) + j.count end
  W.a = assert(load(head .. src:sub(a, b - 1) .. tail, "ac", "t", env))(cfg) W.a.readPatterns(W.me)
  return W
end
local function pat(out, n, ...) local p = { primaryOutput = { name = out, count = n }, inputs = {} }
  for _, i in ipairs({ ... }) do p.inputs[#p.inputs+1] = { multiplier = i[2], primaryInput = { name = i[1], count = 1 }, remaining = i[3] and { name = i[1] } } end return p end
local function show(W) local t = {} for _, j in ipairs(W.calls) do t[#t+1] = j.name .. j.count end return table.concat(t, " ") end
local function cfg(rules, t) local c = { on = true, batch = 256, freeCpus = 2, rules = rules, reserves = {}, orders = {}, recent = {} } for k, v in pairs(t or {}) do c[k] = v end return c end
local bad = 0
local function eq(what, got, want) if got ~= want then bad = bad + 1 print("FAIL " .. what .. "\n  got  " .. tostring(got) .. "\n  want " .. tostring(want)) else print("ok   " .. what) end end
local dust = pat("dust", 1, { "ore", 1 })
local W = world(cfg{ { name = "dust", target = 512 } }, { ore = 9999 }, { dust }, 6)
W.a.sched(W.me) eq("one item uses all 4 usable CPUs evenly", show(W), "dust128 dust128 dust128 dust128")
W.a.sched(W.me) eq("not ordered twice while calculating", #W.calls, 4)
for _, j in ipairs(W.calls) do W.start(j) end W.a.sched(W.me) eq("not ordered twice while crafting", #W.calls, 4)
eq("state text", W.a.state.dust.text, "robi 4 CPU")
W.finish(W.calls[1]) W.a.sched(W.me) eq("nothing extra after one piece is done", #W.calls, 4)
W = world(cfg{ { name = "dust", target = 512 }, { name = "gem", target = 512 } }, { ore = 9999, gem = 256 }, { dust, pat("gem", 64, { "ore", 16 }) }, 6)
W.a.sched(W.me) eq("two items share", show(W), "dust256 gem128 dust256 gem128")
W = world(cfg{ { name = "dust", target = 512 } }, { ore = 100 }, { dust }, 6)
W.a.sched(W.me) local sum = 0 for _, j in ipairs(W.calls) do sum = sum + j.count end
eq("never plans the same ingredients twice", sum <= 100 and sum > 60, true) print("     " .. show(W))
W = world(cfg{ { name = "dust", target = 512 } }, { ore = 999, dust = 470 }, { dust }, 6) W.a.sched(W.me) eq("above 90% nothing happens", #W.calls, 0)
W = world(cfg{ { name = "sup", target = 128 } }, { inf = 9999, crystal = 1 }, { pat("sup", 1, { "tert", 4 }, { "crystal", 1, true }), pat("tert", 1, { "inf", 4 }, { "crystal", 1, true }) }, 6)
W.a.sched(W.me) eq("one shared crystal: one job, all levels", show(W), "sup120")
W = world(cfg{ { name = "sup", target = 128 } }, { inf = 9999, crystal = 3 }, { pat("sup", 1, { "tert", 4 }, { "crystal", 1, true }), pat("tert", 1, { "inf", 4 }, { "crystal", 1, true }) }, 6)
W.a.sched(W.me) eq("three crystals: three even jobs", show(W), "sup43 sup43 sup42")
-- the whole essence chain: 85 crafts for one, two crystals, 71 missing
local function essence(crystals, want, extra) local X = { "crystal", 1, true }
  local l = { pat("sup", 1, { "imp", 4 }, X), pat("imp", 1, { "tert", 4 }, X), pat("tert", 1, { "pru", 4 }, X), pat("pru", 1, { "inf", 4 }, X), extra }
  return world(cfg{ { name = "sup", target = want } }, { inf = 99999, crystal = crystals }, l, 6) end
W = essence(2, 71) W.a.sched(W.me) eq("two crystals: two short, even jobs", show(W), "sup7 sup7")
eq("says what it waits for", W.a.state.sup.tool, "crystal")
for _, j in ipairs(W.calls) do W.start(j) end W.items.crystal = 0 W.a.sched(W.me) eq("no crystal, no new job", #W.calls, 2)
W.finish(W.calls[1]) W.items.crystal = 1 W.a.sched(W.me) eq("the free crystal goes on", show(W), "sup7 sup7 sup7")
local rounds = 0 while (W.items.sup or 0) < 71 and rounds < 50 do rounds = rounds + 1
  local running = {} for _, j in ipairs(W.calls) do if not j.started then W.start(j) end if not j.done then running[#running + 1] = j end end
  for _, j in ipairs(running) do W.finish(j) end W.items.crystal = 2 W.a.sched(W.me) end
eq("exactly what was missing", W.items.sup, 71)
W = essence(2, 6) W.a.sched(W.me) eq("small amounts are shared too", show(W), "sup3 sup3")
-- as in the game: the patterns name the ordinary crystal, the network holds Master ones, only the tag links them
local function real(masters, want)
  local tag = { ["minecraft:item/myst:infusion_crystals"] = true, ["minecraft:item/c:enchantables"] = true }
  local l, names = {}, { "myst:inf", "myst:prud", "myst:tert", "myst:imp", "myst:sup" }
  for i = 2, 5 do l[#l + 1] = pat(names[i], 1, { names[i - 1], 4 }, { "myst:crystal", 1, true }) l[#l].inputs[2].primaryInput.tags = tag end
  l[#l + 1] = pat("myst:crystal", 1, { "myst:inf", 4 })
  local w = world(cfg{ { name = "myst:sup", target = want } }, { ["myst:inf"] = 99999, ["myst:master"] = masters, ["c:sword"] = 1 }, l, 6)
  w.tags = { ["myst:master"] = tag, ["c:sword"] = { ["minecraft:item/c:enchantables"] = true } }
  w.a.readPatterns(w.me)
  return w end
W = real(4, 62) W.a.sched(W.me) eq("free Master crystals are used", show(W), "myst:sup7 myst:sup7 myst:sup7 myst:sup7")
for _, j in ipairs(W.calls) do W.start(j) end W.items["myst:master"] = 0 W.a.sched(W.me) eq("all Masters busy: waits, makes no ordinary one", #W.calls, 4)
eq("waits for the Master", W.a.state["myst:sup"].tool, "myst:master")
W = real(1, 62) W.a.sched(W.me) eq("one Master, one job", show(W), "myst:sup7")
W = real(0, 62) W.a.sched(W.me) eq("no Master at all: makes an ordinary one", show(W), "myst:sup7")
W = essence(1, 71, pat("crystal", 1, { "inf", 1 })) W.a.sched(W.me) eq("does not make crystals by itself while one works", show(W), "sup7")
W = world(cfg{ { name = "dust", target = 512 } }, { ore = 9999 }, { dust }, 6)
W.cpus[1].isBusy, W.cpus[1].craftingJob = true, { quantity = 64, resource = { name = "dust" } }
W.a.sched(W.me) sum = 0 for _, j in ipairs(W.calls) do sum = sum + j.count end
eq("ME Requester's own job is subtracted", sum .. " in " .. #W.calls, "448 in 3")
W = world(cfg{ { name = "dust", target = 5 } }, { ore = 9 }, { dust }, 6) W.a.sched(W.me) eq("small order", show(W), "dust4 dust1")
W = world(cfg({ { name = "dust", target = 512 } }, { reserves = { ore = 9999 } }), { ore = 9999 }, { dust }, 6) W.a.sched(W.me) eq("reserve holds", W.a.state.dust.text .. #W.calls, "rezerwa0")
W = world(cfg({ { name = "dust", target = 512 } }, { on = false }), { ore = 9999 }, { dust }, 6) W.a.sched(W.me) eq("pause", W.a.state.dust.text .. #W.calls, "pauza0")
W = world(cfg({ { name = "dust", target = 512 } }), { ore = 9999 }, { dust }, 2) W.a.sched(W.me) eq("no spare CPU", W.a.state.dust.text .. #W.calls, "czeka na CPU0")
W = world(cfg({ { name = "x", target = 5 } }), { ore = 9999 }, { dust }, 6) W.a.sched(W.me) eq("no pattern", W.a.state.x.text, "brak wzoru")
W = world(cfg({ { name = "dust", target = 512 }, { name = "gem", target = 512, prio = 1 } }), { ore = 9999 }, { dust, pat("gem", 64, { "ore", 16 }) }, 6) W.a.sched(W.me) eq("priority first", show(W):sub(1, 14), "gem256 gem128 ")
-- own thresholds and one-time orders
W = world(cfg{ { name = "dust", target = 100, refill = 100 } }, { ore = 999, dust = 99 }, { dust }, 6) W.a.sched(W.me) eq("threshold 100%: one missing is enough", show(W), "dust1")
W = world(cfg{ { name = "dust", target = 100, refill = 50 } }, { ore = 999, dust = 60 }, { dust }, 6) W.a.sched(W.me) eq("threshold 50%: 60 of 100 is fine", #W.calls, 0)
local c = cfg{ { name = "dust", target = 512 } }
W = world(c, { ore = 9999, gold = 99 }, { dust, pat("ring", 1, { "gold", 1 }) }, 6)
W.a.addOrder("ring", 40) W.a.sched(W.me)
local rings = 0 for _, j in ipairs(W.calls) do if j.name == "ring" then rings = rings + j.count end end
eq("order first, whole amount", rings .. " " .. W.calls[1].name .. " sent " .. c.orders[1].sent, "40 ring sent 40")
for _, j in ipairs(W.calls) do W.start(j) end for _, j in ipairs(W.calls) do if j.name == "ring" then W.finish(j) end end
W.a.sched(W.me) eq("order is removed when done", #c.orders, 0)
c = cfg{} W = world(c, { gold = 5 }, { pat("ring", 1, { "gold", 1 }) }, 6) W.a.addOrder("ring", 8) W.a.sched(W.me)
sum = 0 for _, j in ipairs(W.calls) do sum = sum + j.count end
eq("makes what it can, order stays", sum .. " " .. c.orders[1].sent .. "/" .. c.orders[1].count, "5 5/8")
c = cfg{} W = world(c, { gold = 5 }, { pat("ring", 1, { "gold", 1 }) }, 2) W.a.addOrder("ring", 1) W.a.sched(W.me) eq("orders may use the CPUs kept free", #W.calls, 1)
W.a.settle(W.calls[1].id, true, "CALCULATION_FAILED") eq("failed part is made again", c.orders[1].sent, 0)
c = cfg{} W = world(c, {}, {}, 2) W.a.addOrder("ring", 1) W.a.sched(W.me) eq("no pattern yet", W.a.state["@ring"].text, "szukam wzoru")
W.a.cancelOrder(c.orders[1]) eq("cancelled", #c.orders, 0)
W = world(cfg{ }, { gold = 99 }, { pat("ring", 8, { "gold", 1 }) }, 6) W.a.addOrder("ring", 3) W.a.sched(W.me) eq("whole pattern runs", show(W), "ring8")
print(bad == 0 and "ALL OK" or bad .. " failed")
