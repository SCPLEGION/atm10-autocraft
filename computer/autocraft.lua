-- autocraft: keeps items in the ME network stocked through an ME Bridge.
-- Rules say how much of an item there should be; reserves are never used as ingredients.
-- Settings live in /autocraft.cfg. Nothing is crafted until a rule is added.
local CFG = "/autocraft.cfg"
local SCAN, PATTERN_SCAN = 5, 60 -- seconds
local REFILL = 90                -- a rule wakes up below this % of its target (rule.refill: its own)

local cfg = { on = true, encode = true, pick = false, subs = false, batch = 256, freeCpus = 2, rules = {}, reserves = {}, orders = {}, recent = {} }
if fs.exists(CFG) then
  local f = fs.open(CFG, "r")
  for k, v in pairs(textutils.unserialise(f.readAll()) or {}) do cfg[k] = v end
  f.close()
end
local function save()
  local f = fs.open(CFG .. ".new", "w")
  f.write(textutils.serialise(cfg))
  f.close()
  fs.delete(CFG)
  fs.move(CFG .. ".new", CFG)
end

local stock, labels, craftable = {}, {}, {}
local patterns, patternsAt = {}, nil
local toolNames = {}         -- ingredients that come back after a craft
local toolTags = {}          -- tag of such an ingredient -> items seen with it (they can replace each other)
local cpus, busy = {}, {}   -- busy[name] = amount being crafted right now
local pending = {}          -- jobs we asked for: id -> { name, job, at }
local state = {}            -- per item: { text, colour, missing, retry, wait }
local problem = "Lacze z ME..."
local message = ""

local function label(name)
  return labels[name] or (name:gsub("^.-:", ""):gsub("_", " "))
end

local function short(n)
  if n >= 1e6 then return ("%.1fM"):format(n / 1e6) end
  if n >= 1e4 then return ("%.1fk"):format(n / 1e3) end
  return tostring(math.floor(n))
end

-- reading the network ---------------------------------------------------------
-- The bridge does not tell that a pattern allows substitutes, so a Master Infusion Crystal used in
-- place of the ordinary one is found by a tag from the item's own mod (mysticalagriculture:infusion_crystals).
local function ownTags(item)
  local list, mod = {}, item.name:match("^[^:]+")
  for tag in pairs(item.tags or {}) do
    if type(tag) == "string" and tag:match("([^/:]+):[^:]*$") == mod then list[#list + 1] = tag end
  end
  return list
end

local function noteTool(item)
  for _, tag in ipairs(ownTags(item)) do
    local seen = toolTags[tag]
    if seen and not seen[item.name] then
      seen[item.name], seen[#seen + 1], toolNames[item.name] = true, item.name, true
    end
  end
end

local function namesOf(input)
  if not input.tags or #input.tags == 0 then return input.names end
  local names, have = {}, {}
  local function add(list) for _, name in ipairs(list or {}) do if not have[name] then have[name] = true names[#names + 1] = name end end end
  add(input.names)
  for _, tag in ipairs(input.tags) do add(toolTags[tag]) end
  return names
end

local function readPatterns(me)
  local list = {}
  for _, p in ipairs(me.getPatterns()) do
    local out = p.primaryOutput or p.outputs and p.outputs[1]
    if out and out.name and (out.count or 0) > 0 then
      local entry = { count = out.count, inputs = {} }
      for _, input in ipairs(p.inputs or {}) do
        local first = input.primaryInput or {}
        local names = { first.name }
        for _, other in ipairs(input.possibleInputs or {}) do names[#names + 1] = other.name end
        local kept = input.remaining and input.remaining.name == first.name
        local tags = kept and ownTags(first) or nil
        if kept then
          for _, name in ipairs(names) do toolNames[name] = true end
          for _, tag in ipairs(tags) do toolTags[tag] = toolTags[tag] or {} end
        end
        entry.inputs[#entry.inputs + 1] = { names = names, need = (input.multiplier or 1) * (first.count or 1), kept = kept, tags = tags }
      end
      list[out.name] = list[out.name] or {}
      table.insert(list[out.name], entry)
    end
  end
  patterns, patternsAt = list, os.clock()
end

local function readStock(me)
  local new, can = {}, {}
  local function add(list)
    for _, item in ipairs(list or {}) do
      new[item.name] = (new[item.name] or 0) + (item.count or 0)
      if item.tags then noteTool(item) end
      labels[item.name] = (item.displayName or item.name):gsub("^%[(.*)%]$", "%1")
      if item.isCraftable then can[item.name] = true end
    end
  end
  add(assert(me.getItems()))
  for _, method in ipairs({ "getFluids", "getChemicals" }) do
    local ok, list = pcall(me[method])
    if ok then add(list) end
  end
  for _, item in ipairs(me.getCraftableItems() or {}) do
    can[item.name] = true
    labels[item.name] = (item.displayName or item.name):gsub("^%[(.*)%]$", "%1")
  end
  stock, craftable = new, can
end

local function readCpus(me)
  cpus, busy = me.getCraftingCPUs() or {}, {}
  for _, cpu in ipairs(cpus) do
    local job = cpu.isBusy and cpu.craftingJob
    if job and job.resource then
      busy[job.resource.name] = (busy[job.resource.name] or 0) + (job.quantity or 0)
    end
  end
end

-- Things a craft needs but gives back (infusion crystals). Every job holds one of them until it ends.
local function toolsInUse()
  local used = {}
  for _, p in pairs(pending) do for name in pairs(p.tools or {}) do used[name] = true end end
  return used
end

-- planning ----------------------------------------------------------------------
-- Works out what a craft would use, so that reserves hold and missing items are
-- known before asking AE2. AE2 makes the real plan, this one is an estimate.
local function fork(plan)
  return { stock = setmetatable({}, { __index = plan.stock }), missing = {}, steps = plan.steps, runs = 0 }
end

local function merge(plan, part)
  for name, n in pairs(part.stock) do plan.stock[name] = n end
  for name, n in pairs(part.missing) do plan.missing[name] = (plan.missing[name] or 0) + n end
  plan.runs = plan.runs + part.runs
end

local obtain

local function craft(plan, name, amount, path)
  local options = patterns[name]
  plan.steps.n = plan.steps.n + 1
  if not options or path[name] or plan.steps.n > 1500 then
    plan.missing[name] = (plan.missing[name] or 0) + amount
    return false
  end
  path[name] = true
  local failed
  for _, pattern in ipairs(options) do
    local part, ok = fork(plan), true
    local runs = math.ceil(amount / pattern.count)
    for _, input in ipairs(pattern.inputs) do
      local need = input.kept and input.need or input.need * runs
      local pick, inUse
      local names = namesOf(input)
      for _, option in ipairs(names) do
        if input.kept and plan.steps.busyTools[option] then inUse = option end
      end
      for _, option in ipairs(names) do
        if (part.stock[option] or 0) - (cfg.reserves[option] or 0) >= need then pick = option break end
      end
      if not pick then
        for _, option in ipairs(names) do
          if patterns[option] and not path[option] then pick = option break end
        end
      end
      pick = pick or input.names[1]
      if inUse and (part.stock[pick] or 0) < need then -- wait for it, do not make another one
        part.missing[inUse] = need
        ok = false
      elseif pick and not obtain(part, pick, need, path) then ok = false
      elseif pick and input.kept then
        part.stock[pick] = (part.stock[pick] or 0) + need
        plan.steps.kept[pick] = math.max(plan.steps.kept[pick] or 0, need)
      end
    end
    if ok then
      part.stock[name] = (part.stock[name] or 0) + runs * pattern.count - amount
      part.runs = part.runs + runs
      merge(plan, part)
      path[name] = nil
      return true
    end
    failed = failed or part
  end
  path[name] = nil
  merge(plan, failed)
  return false
end

function obtain(plan, name, amount, path)
  -- AE2 always uses stored items before crafting new ones, so a craft that needs
  -- more than the reserve leaves over cannot be started at all
  local have = plan.stock[name] or 0
  local take = math.min(have, amount)
  if take > 0 and have - take < (cfg.reserves[name] or 0) then
    plan.missing[name] = (plan.missing[name] or 0) + amount
    plan.steps.held = true
    return false
  end
  if take > 0 then plan.stock[name] = have - take end
  if take == amount then return true end
  return craft(plan, name, amount - take, path)
end

local function simulate(from, name, amount)
  local plan = { stock = setmetatable({}, { __index = from }), missing = {}, runs = 0, steps = { n = 0, kept = {}, busyTools = toolsInUse() } }
  return craft(plan, name, amount, {}), plan
end

-- crafting ------------------------------------------------------------------------
local function setState(name, text, colour, missing)
  local s = state[name] or {}
  s.text, s.colour, s.missing = text, colour, missing
  state[name] = s
  return s
end

local function backOff(name)
  local s = state[name]
  if busy[name] then s.retry = os.clock() + 10 return end -- its other jobs still run
  s.wait = math.min(600, (s.wait or 30) * 2)
  s.retry = os.clock() + s.wait
end

local function missingFrom(job)
  local missing = {}
  local ok, list = pcall(job.getMissingItems)
  for _, item in ipairs(ok and type(list) == "table" and list or {}) do
    if item.name then missing[item.name] = item.count or 1 end
  end
  return missing
end

local again = false -- something finished: look for the next piece at once
local function settle(id, failed, why)
  local p = pending[id]
  if not p then return end
  again = true
  local key = p.order and "@" .. p.name or p.name
  if p.order and why ~= "JOB_DONE" and (failed or why == "JOB_CANCELED") then -- this part has to be made again
    p.order.sent = math.max(0, p.order.sent - p.amount)
    save()
  end
  if why == "JOB_DONE" then
    pending[id] = nil
    if p.order or not busy[p.name] then state[key] = nil end
    message = "Gotowe: " .. p.amount .. "x " .. label(p.name)
  elseif why == "JOB_CANCELED" then
    pending[id] = nil
    setState(key, "anulowane", colours.orange)
    backOff(key)
  elseif failed then
    pending[id] = nil
    local missing = why == "MISSING_ITEMS" and missingFrom(p.job) or nil
    setState(key, missing and "brak skladn." or tostring(why):lower(), colours.red, missing)
    backOff(key)
  end
end

local function checkPending()
  for id, p in pairs(pending) do
    local ok, done = pcall(p.job.isDone)
    local _, cancelled = pcall(p.job.isCanceled)
    if ok and done then settle(id, false, "JOB_DONE")
    elseif cancelled == true then settle(id, false, "JOB_CANCELED")
    -- events can get lost; a job neither done nor on a CPU for a while is gone
    elseif os.clock() - p.at > 30 and not (p.on and busy[p.name]) then pending[id] = nil end
  end
end

-- Marked before the stock is read: a started job has already taken its ingredients out.
local function markStarted()
  for _, p in pairs(pending) do
    if not p.on then
      local ok, started = pcall(p.job.isCraftingStarted)
      p.on = ok and started == true
    end
  end
end

local MIN_RUNS = 4 -- fewer crafts than this are not worth a CPU of their own

-- One job's share of what is missing, in whole pattern runs.
local function pieceFor(name, want, parts)
  local per = patterns[name][1].count
  local runs = math.ceil(want / per)
  local piece = math.max(per > 1 and 1 or MIN_RUNS, math.ceil(runs / parts))
  return math.max(1, math.min(runs, piece, math.floor(cfg.batch / per))) * per
end

-- The biggest amount up to `want` there are ingredients for: amount, plan, missing.
local function affordable(left, name, want)
  local ok, plan = simulate(left, name, want)
  local missing, per = plan.missing, patterns[name][1].count
  while not ok and want > per do
    want = math.max(1, math.floor(want / per / 2)) * per
    ok, plan = simulate(left, name, want)
  end
  return ok and want or nil, plan, missing
end

local TOOL_RUNS = 600 -- crafts in one job that holds a tool, about a minute

-- Jobs that need the same tool can only run side by side while there are copies of it. Even pieces for
-- as many jobs as can start now, and short ones: a tool that comes back gets the next piece at once.
local function pieceForTools(left, name, want, parts, part, plan)
  local tools = parts
  for tool, need in pairs(plan.steps.kept) do tools = math.min(tools, math.floor((left[tool] or 0) / need)) end
  local per = patterns[name][1].count
  local runs = math.ceil(math.ceil(want / per) / math.max(1, tools))
  runs = math.min(runs, math.floor(TOOL_RUNS * part / per / math.max(1, plan.runs)), math.floor(cfg.batch / per))
  return math.max(1, runs) * per
end

-- Ingredients the plan takes from the stock. Things it makes on the way do not count as
-- stock for the next job: they do not exist yet.
local function usedBy(plan, left)
  local used = {}
  for name, n in pairs(plan.stock) do
    if n < (left[name] or 0) then used[name] = left[name] - n end
  end
  for name, n in pairs(plan.steps.kept) do used[name] = (used[name] or 0) + n end
  return used
end

local filling = {} -- rules that fell below their threshold and are being brought back to the target

-- One-time orders (cfg.orders): { name, count, sent }. `sent` is what has been handed to AE2.
local function addOrder(name, count)
  for i = #cfg.recent, 1, -1 do if cfg.recent[i] == name then table.remove(cfg.recent, i) end end
  table.insert(cfg.recent, 1, name)
  cfg.recent[13] = nil
  local order
  for _, o in ipairs(cfg.orders) do if o.name == name then order = o end end
  if order then order.count = order.count + count
  else table.insert(cfg.orders, { name = name, count = count, sent = 0 }) end
  state["@" .. name] = nil
  message = ("Zamowione: %dx %s"):format(count, label(name))
  again = true
  save()
end

local function cancelOrder(order)
  for i, o in ipairs(cfg.orders) do if o == order then table.remove(cfg.orders, i) break end end
  for id, p in pairs(pending) do
    if p.order == order then
      pending[id] = nil
      pcall(p.job.cancel)
    end
  end
  state["@" .. order.name] = nil
  message = "Anulowane: " .. label(order.name)
  again = true
  save()
end

-- Every item gets a CPU first, then the spare CPUs help the item with the fewest of them.
-- A big order is cut into even pieces that run side by side.
local function schedule(me)
  local free, coming, lanes = -cfg.freeCpus, {}, {}
  for _, cpu in ipairs(cpus) do
    local made = cpu.isBusy and cpu.craftingJob and cpu.craftingJob.resource
    if not cpu.isBusy then free = free + 1
    elseif made then lanes[made.name] = (lanes[made.name] or 0) + 1 end
  end
  for name, n in pairs(busy) do coming[name] = n end
  local left = setmetatable({}, { __index = stock })
  local function take(used) for name, n in pairs(used) do left[name] = (left[name] or 0) - n end end
  for _, p in pairs(pending) do
    if p.order then lanes["@" .. p.name] = (lanes["@" .. p.name] or 0) + 1 end
    if not p.on then
      free = free - 1
      lanes[p.name] = (lanes[p.name] or 0) + 1
      coming[p.name] = (coming[p.name] or 0) + p.amount
      take(p.used)
    end
  end

  local queue = {}
  for i = #cfg.orders, 1, -1 do
    local order = cfg.orders[i]
    local name, key = order.name, "@" .. order.name
    local s, want = state[key], order.count - order.sent
    if want <= 0 and not lanes[key] then
      table.remove(cfg.orders, i)
      state[key] = nil
      message = ("Gotowe zamowienie: %dx %s"):format(order.count, label(name))
      save()
    else
      if lanes[key] then setState(key, "robi " .. lanes[key] .. " CPU", colours.cyan) end
      if want > 0 and not patterns[name] then setState(key, "szukam wzoru", colours.yellow, { [name] = want })
      elseif want > 0 and not (s and s.retry and os.clock() < s.retry) then
        queue[#queue + 1] = { name = name, key = key, order = order, want = want, prio = 1000, full = i, sent = 0, jobs = 0 }
      end
    end
  end
  for _, rule in ipairs(cfg.rules) do
    local name, have = rule.name, stock[rule.name] or 0
    local s = state[name]
    if have >= rule.target then filling[name] = nil
    elseif have < math.ceil(rule.target * (rule.refill or REFILL) / 100) then filling[name] = true end
    local want = rule.target - have - (coming[name] or 0)
    if rule.off then
      setState(name, "wstrzymane", colours.lightGrey)
    elseif filling[name] and want > 0 and not patterns[name] then
      setState(name, "brak wzoru", colours.red, { [name] = want })
    else
      if lanes[name] then setState(name, "robi " .. lanes[name] .. " CPU", colours.cyan)
      elseif not filling[name] then state[name] = nil end
      if filling[name] and want > 0 and not (s and s.retry and os.clock() < s.retry) then
        queue[#queue + 1] = { name = name, key = name, want = want, prio = rule.prio or 0, full = have / rule.target, sent = 0, jobs = 0 }
      end
    end
  end

  local function first(a, b)
    if a.prio ~= b.prio then return a.prio > b.prio end
    local lanesA, lanesB = lanes[a.key] or 0, lanes[b.key] or 0
    if lanesA ~= lanesB then return lanesA < lanesB end
    if a.full ~= b.full then return a.full < b.full end
    return a.name < b.name
  end
  while #queue > 0 do
    table.sort(queue, first)
    local item = queue[1]
    local name, key, running = item.name, item.key, lanes[item.key]
    local usable = item.order and free + cfg.freeCpus or free -- the CPUs kept for the player are for orders too
    local parts = math.max(1, math.ceil(usable / #queue))
    local want, plan, missing = affordable(left, name, pieceFor(name, item.want, parts))
    if want and next(plan.steps.kept) then
      want, plan, missing = affordable(left, name, pieceForTools(left, name, item.want, parts, want, plan))
    end
    local over = true -- nothing more to do for this item now
    if not want then
      if not running then setState(key, plan.steps.held and "rezerwa" or "brak skladn.", colours.red, missing)
      else for tool in pairs(missing) do if toolNames[tool] and state[key] then state[key].tool = tool end end end
    elseif not cfg.on then
      if not running then setState(key, "pauza", colours.lightGrey) end
    elseif usable <= 0 then
      if not running then setState(key, "czeka na CPU", colours.yellow) end
    else
      local job, err = me.craftItem({ name = name, count = want })
      if job then
        local used = usedBy(plan, left)
        pending[job.getId()] = { name = name, amount = want, job = job, at = os.clock(), used = used, tools = plan.steps.kept, order = item.order }
        take(used)
        if item.order then
          item.order.sent = item.order.sent + want
          save()
        end
        free, lanes[key] = free - 1, (running or 0) + 1
        item.want, item.sent, item.jobs = item.want - want, item.sent + want, item.jobs + 1
        setState(key, "robi " .. lanes[key] .. " CPU", colours.cyan)
        message = ("Zlecone: %dx %s"):format(item.sent, label(name)) .. (item.jobs > 1 and (" na %d CPU"):format(item.jobs) or "")
        over = item.want <= 0
      else
        setState(key, tostring(err):lower(), colours.red)
        backOff(key)
      end
    end
    if over then table.remove(queue, 1) end
  end
end

-- missing patterns ------------------------------------------------------------------
-- kubejs/server_scripts/scplegion/pattern_encoder.js encodes them on request.
local ENCODE = "/encode"
local asking, encodeRetry = nil, {}
local ENCODE_ERRORS = {
  missing = "brak skladnikow: ", ["no recipe"] = "brak przepisu", ["no slots"] = "brak wolnych slotow w Providerze przy: ",
  ["no machine"] = "brak maszyny przy Providerze: ", ["too deep"] = "zbyt dlugi lancuch przepisow",
  ["no jei"] = "JEI nie odpowiada",
  ["no blanks"] = "brak pustych wzorow (Blank Pattern)",
}

-- Choosing a recipe by hand (tab Wzory): `found` are search results, `options` the recipes of
-- `item`, `queue` the items automatic encoding left for the player to decide.
local choice = { queue = {} }

local function ask(op, name, extra, done)
  if asking then message = "Jeszcze czekam na poprzednia odpowiedz" return false end
  asking = { id = tostring(os.epoch("utc")), name = name, at = os.clock(), done = done, extra = extra }
  local request = { id = asking.id, op = op, item = name, subs = cfg.subs }
  for k, v in pairs(extra or {}) do request[k] = v end
  fs.makeDir(ENCODE)
  fs.delete(ENCODE .. "/request.json")
  local f = fs.open(ENCODE .. "/request.tmp", "w")
  f.write(textutils.serialiseJSON(request))
  f.close()
  fs.move(ENCODE .. "/request.tmp", ENCODE .. "/request.json")
  return true
end

local function unqueue(name)
  for i = #choice.queue, 1, -1 do if choice.queue[i].name == name then table.remove(choice.queue, i) end end
end

-- Patterns wait here while the network makes the blank ones: { name, extra, need, at }
local BLANK = "ae2:blank_pattern"
local waiting

local function encoded(answer, item, extra)
  if answer.ok then
    message = ("Zakodowane wzory: %d (%s)"):format(answer.encoded or 0, label(item))
    if answer.tools and answer.tools[1] then message = message .. ", wloz do maszyny: " .. table.concat(answer.tools, "; ") end
    if answer.raw and answer.raw[1] then
      local names = {}
      for i, name in ipairs(answer.raw) do names[i] = label(name) end
      message = message .. ". Dostarcz sam: " .. table.concat(names, ", ")
    end
    patternsAt, again = nil, true
    unqueue(item)
    if choice.item == item then choice.item, choice.options = nil, nil end
    return
  end
  if state["@" .. item] and answer.error ~= "no blanks" then setState("@" .. item, "brak wzoru", colours.red) end
  message = "Wzor " .. label(item) .. ": " .. (ENCODE_ERRORS[answer.error] or tostring(answer.error))
  local machines = table.concat(answer.machines or {}, " / ")
  if answer.error == "missing" then
    local names = {}
    for i, name in ipairs(answer.missing or {}) do names[i] = label(name) end
    message = message .. table.concat(names, ", ")
    if machines ~= "" then message = message .. " (albo maszyna: " .. machines .. ")" end
  elseif answer.error == "no blanks" and patterns[BLANK] then
    waiting = { name = item, extra = extra, need = answer.need or 1, at = os.clock() }
    message = ("%s: potrzeba %d wzorow, robie puste (jest %d)"):format(label(item), answer.need or 1, answer.blanks or 0)
    again = true
  elseif answer.error == "no blanks" then
    message = message .. (", trzeba %d, jest %d"):format(answer.need or 1, answer.blanks or 0)
  else
    message = message .. machines
  end
end

-- loose: things nobody can make do not stop the rest. part: only an ingredient, see the encoder.
local function askEncode(name, recipe, part)
  if not ask("encode", name, { recipe = recipe, loose = true, part = part }, encoded) then return false end
  encodeRetry[name] = os.clock() + 600
  message = "Koduje wzor: " .. label(name)
  return true
end

local function checkEncode()
  if not asking then return end
  local now = asking
  local f = fs.open(ENCODE .. "/response.json", "r")
  local answer = f and textutils.unserialiseJSON(f.readAll() or "")
  if f then f.close() end
  if type(answer) == "table" and tostring(answer.id) == now.id then
    asking = nil
    now.done(answer, now.name, now.extra)
  elseif os.clock() - now.at > 120 then
    asking = nil
    message = "Skrypt KubeJS nie odpowiada"
  else
    return
  end
  if not asking then fs.delete(ENCODE .. "/request.json") end
end

local missingList

-- Rules without a pattern first, then ingredients that ran out and have no pattern.
-- Blank patterns for the waiting item; asks again once they are there.
local function makeBlanks(me)
  local have = stock[BLANK] or 0
  if have >= waiting.need then
    local job = waiting
    if ask("encode", job.name, job.extra, encoded) then waiting = nil end
    return
  end
  for _, p in pairs(pending) do if p.name == BLANK then return end end
  if busy[BLANK] then return end
  local want = waiting.need - have
  local ok, plan = simulate(stock, BLANK, want)
  local job = ok and me.craftItem({ name = BLANK, count = want })
  if job then
    pending[job.getId()] = { name = BLANK, amount = want, job = job, at = os.clock(), used = usedBy(plan, stock) }
  end
  if not job or os.clock() - waiting.at > 300 then
    local names = {}
    for name in pairs(plan.missing) do names[#names + 1] = label(name) end
    message = ("%s: nie moge zrobic %d pustych wzorow"):format(label(waiting.name), want) .. (names[1] and ", brak: " .. table.concat(names, ", ") or "")
    waiting = nil
  end
end

local function autoEncode(me)
  if asking then return end
  if waiting then return makeBlanks(me) end
  if not cfg.on or not cfg.encode and not cfg.orders[1] then return end
  local function try(name, part)
    if patterns[name] or os.clock() <= (encodeRetry[name] or 0) then return false end
    if not cfg.pick then return askEncode(name, nil, part) end
    for _, item in ipairs(choice.queue) do if item.name == name then return false end end
    table.insert(choice.queue, { name = name })
    message = "Wybierz przepis w zakladce Wzory: " .. label(name)
    return false
  end
  for _, order in ipairs(cfg.orders) do if order.sent < order.count and try(order.name) then return end end
  if not cfg.encode then return end
  for _, rule in ipairs(cfg.rules) do
    if not rule.off and (stock[rule.name] or 0) < rule.target and try(rule.name) then return end
  end
  for _, item in ipairs(missingList()) do if try(item.name, true) then return end end
end

local function cycle()
  local me = peripheral.find("me_bridge")
  if not me then problem = "Nie widze ME Bridge" return end
  if not me.isOnline() then problem = "Siec ME nie dziala (prad/kanaly?)" return end
  if not patternsAt or os.clock() - patternsAt > PATTERN_SCAN then readPatterns(me) end
  markStarted()
  readStock(me)
  readCpus(me)
  checkPending()
  schedule(me)
  autoEncode(me)
  problem = nil
end

-- screen ----------------------------------------------------------------------------
local W, H = term.getSize()
local win = window.create(term.current(), 1, 1, W, H)
local TABS = { "Reguly", "Braki", "CPU", "Rezerwa", "Wzory" }
local HELP = {
  "n dodaj  enter ile  d usun  spacja stop  +- prio",
  "* bez wzoru  e zakoduj  w wybierz przepis  a auto",
  "f wolne CPU dla ciebie  b najwieksza partia",
  "n dodaj  enter ile  d usun (tego nie ruszam)",
  "n szukaj  enter wybierz  <- wroc  t tryb  s zamien.",
}
local tab, sel, top, prompt = 1, 1, 0, nil
local tabHits = {}

local function showOptions(name)
  local sent = ask("options", name, nil, function(answer, item)
    if not answer.ok then message = "Przepisy: " .. (ENCODE_ERRORS[answer.error] or tostring(answer.error)) return end
    choice.item, choice.options = item, answer.options or {}
    tab, sel, top, prompt = 5, 1, 0, nil
    local absent = table.concat(answer.absent or {}, ", ")
    message = ("%s: %d przepisow"):format(label(item), #choice.options)
    if patterns[item] then message = message .. ", jeden wzor juz jest" end
    if absent ~= "" then message = message .. ", bez Providera: " .. absent end
  end)
  if sent then message = "Szukam przepisow: " .. label(name) end
end

local function searchItems(text)
  if text:gsub("%s", "") == "" then return end
  local sent = ask("search", text, nil, function(answer)
    if not answer.ok then message = "Szukanie: " .. tostring(answer.error) return end
    choice.found, choice.item, choice.options = {}, nil, nil
    for i, item in ipairs(answer.items or {}) do
      choice.found[i] = { name = item.id, title = item.name }
      labels[item.id] = labels[item.id] or item.name
    end
    sel, top = 1, 0
    message = ("Znalazlem %d, pokazuje %d"):format(answer.total or 0, #choice.found)
  end)
  if sent then message = "Szukam: " .. text end
end

-- All items of the game matching the text, also those without a pattern: done(list of ids).
local function findItems(text, done)
  if asking then return false end
  return ask("search", text, nil, function(answer)
    local list = {}
    for i, item in ipairs(answer.items or {}) do
      list[i] = item.id
      labels[item.id] = labels[item.id] or item.name
    end
    done(list)
  end)
end

local function put(x, y, text, fg, bg)
  win.setCursorPos(x, y)
  win.setTextColour(fg or colours.white)
  win.setBackgroundColour(bg or colours.black)
  win.write(text)
end

function missingList()
  local total, forWhat, list = {}, {}, {}
  local function add(key, item)
    local s = state[key]
    for name, n in pairs(s and s.missing or {}) do
      total[name] = (total[name] or 0) + n
      forWhat[name] = forWhat[name] or item
    end
  end
  for _, order in ipairs(cfg.orders) do add("@" .. order.name, order.name) end
  for _, rule in ipairs(cfg.rules) do add(rule.name, rule.name) end
  for name, n in pairs(total) do list[#list + 1] = { name = name, count = n, rule = forWhat[name] } end
  table.sort(list, function(a, b) return a.count == b.count and a.name < b.name or a.count > b.count end)
  return list
end

local function reserveList()
  local list = {}
  for name, n in pairs(cfg.reserves) do list[#list + 1] = { name = name, count = n } end
  table.sort(list, function(a, b) return label(a.name) < label(b.name) end)
  return list
end

local function rows()
  if tab == 1 then return cfg.rules elseif tab == 2 then return missingList()
  elseif tab == 3 then return cpus elseif tab == 4 then return reserveList() end
  return choice.options or choice.found or choice.queue
end

local function fit(text, width) return (text .. (" "):rep(width)):sub(1, width) end

-- Long messages scroll: a step per redraw, see the ticker.
local function scroll(text)
  if #text <= W then return fit(text, W) end
  local long = text .. "   *   "
  local at = math.floor(os.clock() * 4) % #long
  return (long .. long):sub(at + 1, at + W)
end

local function drawRow(item, i, y)
  local bg = i == sel and colours.grey or colours.black
  put(1, y, (" "):rep(W), nil, bg)
  if tab == 1 then
    local have, s = stock[item.name] or 0, state[item.name]
    local prio = (item.prio or 0) ~= 0 and ("%+d "):format(item.prio) or ""
    put(1, y, fit(prio .. label(item.name), W - 28), nil, bg)
    put(W - 26, y, ("%6s/%-6s"):format(short(have), short(item.target)), have >= item.target and colours.lime or colours.orange, bg)
    put(W - 12, y, fit(s and s.text or "ok", 13), s and s.colour or colours.lime, bg)
  elseif tab == 2 then
    local noPattern = not patterns[item.name]
    put(1, y, fit((noPattern and "*" or " ") .. label(item.name), W - 28), noPattern and colours.red or colours.orange, bg)
    put(W - 26, y, ("%6s"):format(short(item.count)), nil, bg)
    put(W - 19, y, fit("do " .. label(item.rule), 20), colours.lightGrey, bg)
  elseif tab == 3 then
    local job = item.isBusy and item.craftingJob
    put(1, y, ("CPU %d %4dk  "):format(i, item.storage / 1024), colours.lightGrey, bg)
    put(15, y, fit(job and job.resource and job.quantity .. "x " .. label(job.resource.name) or item.isBusy and "zajety" or "wolny", W - 15),
      item.isBusy and colours.cyan or colours.lime, bg)
  elseif tab == 5 and choice.options then
    local text = ("%s%s  [%s]%s"):format(item.ok and item.makes .. "x <- " or "BRAK: ", item.uses, item.machine,
      item.extra > 0 and " +" .. item.extra .. " wzorow" or "")
    put(1, y, i == sel and scroll(text) or fit(text, W), item.ok and colours.white or colours.red, bg)
  elseif tab == 5 then
    put(1, y, fit((patterns[item.name] and "+ " or "  ") .. (item.title or label(item.name)), 30), patterns[item.name] and colours.lime or colours.white, bg)
    put(32, y, fit(item.name, W - 31), colours.lightGrey, bg)
  else
    put(1, y, fit(label(item.name), W - 28), nil, bg)
    put(W - 26, y, ("%6s, min. %s"):format(short(stock[item.name] or 0), short(item.count)), colours.lightGrey, bg)
  end
end

local function draw()
  win.setVisible(false)
  win.setBackgroundColour(colours.black)
  win.clear()
  put(1, 1, (" "):rep(W), nil, colours.grey)
  tabHits = {}
  local x = 1
  for i, name in ipairs(TABS) do
    local text = " " .. name .. " "
    put(x, 1, text, i == tab and colours.white or colours.lightGrey, i == tab and colours.blue or colours.grey)
    tabHits[i] = { x, x + #text - 1 }
    x = x + #text
  end
  put(W - 6, 1, cfg.on and " p: ON" or " p:OFF", cfg.on and colours.lime or colours.red, colours.grey)

  local list, height = rows(), H - 3
  if prompt and prompt.choices then list = prompt.choices end
  local at = prompt and prompt.choices and prompt.sel or math.max(1, math.min(sel, #list))
  if not (prompt and prompt.choices) then sel = at end
  top = math.max(0, math.min(top, at - 1, math.max(0, #list - height)))
  if at > top + height then top = at - height end
  for i = top + 1, math.min(#list, top + height) do
    if prompt and prompt.choices then
      local bg = i == at and colours.grey or colours.black
      put(1, i - top + 1, fit(label(list[i]), W - 10), nil, bg)
      put(W - 9, i - top + 1, ("%9s "):format(craftable[list[i]] and short(stock[list[i]] or 0) or stock[list[i]] and short(stock[list[i]]) or "brak wz."), colours.lightGrey, bg)
    else
      drawRow(list[i], i, i - top + 1)
    end
  end
  if #list == 0 then
    put(2, 3, ({ "Brak regul. Nacisnij n, zeby dodac pierwsza.", "Niczego nie brakuje.", "Siec nie ma zadnego CPU.",
      "Brak rezerw. Nacisnij n, zeby cos chronic.",
      choice.options and "Nie ma zadnego przepisu." or choice.found and "Nic nie znalazlem." or "Nacisnij n i wpisz nazwe itemu." })[prompt and prompt.choices and 2 or tab], colours.lightGrey)
  end
  if tab == 3 and not prompt then
    put(1, H - 1, ("Dla ciebie wolne: %d CPU   Partia: %d"):format(cfg.freeCpus, cfg.batch), colours.lightGrey)
  else
    local text = tab == 2 and message == "" and "Samo kodowanie: " .. (cfg.encode and "ON" or "OFF") or message
    if tab == 5 and text == "" then
      text = "Tryb: " .. (cfg.pick and "wybiera gracz" or "sam wybiera") .. "   Zamienniki: " .. (cfg.subs and "ON" or "OFF")
    end
    put(1, H - 1, scroll(problem or text), problem and colours.red or colours.lightBlue)
  end
  if prompt then
    put(1, H, fit(prompt.title .. prompt.text, W), colours.yellow)
    win.setCursorPos(math.min(W, #prompt.title + #prompt.text + 1), H)
  else
    put(1, H, fit(HELP[tab], W), colours.lightGrey)
  end
  win.setCursorBlink(prompt ~= nil)
  win.setVisible(true)
end

-- input -------------------------------------------------------------------------------
local function filter()
  local all, seen, out, query = tab == 1 and { craftable } or { stock }, {}, {}, prompt.text:lower()
  for _, set in ipairs(all) do
    for name in pairs(set) do
      if not seen[name] and (name:lower():find(query, 1, true) or label(name):lower():find(query, 1, true)) then
        seen[name] = true
        out[#out + 1] = name
      end
    end
  end
  table.sort(out, function(a, b) return label(a) < label(b) end)
  -- a full id can be added before its pattern exists
  if query:find("^[%w_.-]+:[%w_./-]+$") and not seen[query] then table.insert(out, 1, query) end
  prompt.choices, prompt.sel = out, 1
end

local function askNumber(title, old, done)
  prompt = { title = title, text = old and tostring(old) or "", number = true, done = done }
end

local function setTarget(name)
  local rule
  for _, r in ipairs(cfg.rules) do if r.name == name then rule = r end end
  askNumber("Ile ma byc " .. label(name):sub(1, 25) .. ": ", rule and rule.target, function(n)
    if n < 1 then return end
    if rule then rule.target = n else table.insert(cfg.rules, { name = name, target = n }) sel = #cfg.rules end
    state[name] = nil
  end)
end

local function setReserve(name)
  askNumber("Zostaw zawsze " .. label(name):sub(1, 22) .. ": ", cfg.reserves[name], function(n)
    cfg.reserves[name] = n > 0 and n or nil
  end)
end

local function accept()
  local p = prompt
  if p.choices then
    local name = p.choices[p.sel]
    if not name then return end
    prompt, top = nil, 0;
    (tab == 1 and setTarget or setReserve)(name)
  elseif p.submit then
    prompt = nil
    p.submit(p.text)
  else
    prompt = nil
    local n = tonumber(p.text)
    if n then p.done(math.floor(n)) save() again = true end
  end
end

local function command(c)
  local item = rows()[sel]
  if c == "p" then cfg.on = not cfg.on save()
  elseif c == "n" and (tab == 1 or tab == 4) then prompt = { title = "Szukaj: ", text = "" } filter()
  elseif c == "f" and tab == 3 then askNumber("Ile CPU zostawic wolnych: ", cfg.freeCpus, function(n) cfg.freeCpus = math.max(0, n) end)
  elseif c == "b" and tab == 3 then askNumber("Najwieksza partia: ", cfg.batch, function(n) cfg.batch = math.max(1, n) end)
  elseif c == "n" and tab == 5 then prompt = { title = "Szukaj itemu: ", text = "", submit = searchItems }
  elseif c == "t" and tab == 5 then
    cfg.pick = not cfg.pick
    if not cfg.pick then choice.queue = {} end
    message = cfg.pick and "Tryb: przepis wybiera gracz" or "Tryb: sam wybiera przepis"
    save()
  elseif c == "s" and tab == 5 then
    cfg.subs = not cfg.subs
    message = "Zamienniki (np. dowolne deski): " .. (cfg.subs and "ON" or "OFF")
    save()
  elseif c == "a" and tab == 2 then
    cfg.encode = not cfg.encode
    message = "Samo kodowanie: " .. (cfg.encode and "ON" or "OFF")
    save()
  elseif not item then return
  elseif c == "e" and tab == 2 then
    if patterns[item.name] then message = label(item.name) .. " ma juz wzor"
    elseif not askEncode(item.name) then message = "Jeszcze koduje poprzedni wzor" end
  elseif c == "w" and tab == 2 then showOptions(item.name)
  elseif c == "d" and tab == 1 then table.remove(cfg.rules, sel) state[item.name] = nil save()
  elseif c == "d" and tab == 4 then cfg.reserves[item.name] = nil save()
  elseif c == " " and tab == 1 then item.off = not item.off or nil state[item.name] = nil save()
  elseif (c == "+" or c == "=") and tab == 1 then item.prio = (item.prio or 0) + 1 save()
  elseif c == "-" and tab == 1 then item.prio = (item.prio or 0) - 1 save() end
end

local function choose()
  local item = rows()[sel]
  if not item then return end
  if not choice.options then showOptions(item.name)
  else askEncode(choice.item, item.id) end
end

local function back()
  if choice.options then choice.options, choice.item = nil, nil elseif choice.found then choice.found = nil end
  sel, top, message = 1, 0, ""
end

local function move(d)
  if prompt and prompt.choices then prompt.sel = math.max(1, math.min(#prompt.choices, prompt.sel + d))
  elseif not prompt then sel = math.max(1, sel + d) end
end

local function onKey(key)
  if key == keys.up then move(-1) elseif key == keys.down then move(1)
  elseif key == keys.pageUp then move(3 - H) elseif key == keys.pageDown then move(H - 3)
  elseif prompt then
    if key == keys.enter then accept()
    elseif key == keys.tab then prompt = nil
    elseif key == keys.backspace then
      prompt.text = prompt.text:sub(1, -2)
      if prompt.choices then filter() end
    end
  elseif key == keys.tab then tab, sel, top = tab % #TABS + 1, 1, 0
  elseif key == keys.enter then
    local item = rows()[sel]
    if item and tab == 1 then setTarget(item.name) elseif item and tab == 4 then setReserve(item.name)
    elseif tab == 5 then choose() end
  elseif tab == 5 and (key == keys.left or key == keys.backspace) then back()
  end
end

local function onClick(x, y)
  if y == 1 then
    if x >= W - 6 then command("p") end
    for i, hit in ipairs(tabHits) do
      if x >= hit[1] and x <= hit[2] then tab, sel, top, prompt = i, 1, 0, nil end
    end
  elseif y <= H - 2 then
    local i = top + y - 1
    if prompt and prompt.choices then
      if prompt.choices[i] then prompt.sel = i accept() end
    elseif not prompt then
      if tab == 5 and sel == i then choose() else sel = i end
    end
  end
end

local function ui()
  while true do
    draw()
    local e, a, b, c = os.pullEvent()
    if e == "key" then onKey(a)
    elseif e == "char" then
      if not prompt then command(a)
      elseif not prompt.number or a:find("%d") then
        prompt.text = prompt.text .. a
        if prompt.choices then filter() end
      end
    elseif e == "mouse_click" then onClick(b, c)
    elseif e == "mouse_scroll" then move(a)
    elseif e == "term_resize" then
      W, H = term.getSize()
      win.reposition(1, 1, W, H)
    end
  end
end

-- Every event makes ui redraw, so waking up is enough to scroll a long message.
local function ticker()
  while true do
    sleep((asking or tab == 5 or #tostring(problem or message) > W) and 0.25 or 1)
    checkEncode()
  end
end

-- Peripheral calls swallow events, so each of these needs its own coroutine.
local function worker()
  while true do
    again = false
    local ok, err = pcall(cycle)
    if not ok then
      if err == "Terminated" then error(err, 0) end
      problem = "Blad: " .. tostring(err)
    end
    os.queueEvent("autocraft_draw")
    local wake = os.clock() + SCAN
    repeat sleep(0.25) until again or os.clock() >= wake
  end
end

local function listener()
  while true do
    local _, failed, id, why = os.pullEvent("ae_crafting")
    settle(id, failed, why)
  end
end

-- Touch screen on a Tom's Peripherals GPU monitor; this terminal keeps working next to it.
local function panel()
  local code, err = loadfile("/panel.lua", nil, _ENV)
  if not code then
    if fs.exists("/panel.lua") then message = "Panel: " .. tostring(err) end
    while true do os.pullEvent("never") end
  end
  code({
    cfg = cfg, save = save, state = state, label = label, short = short, choice = choice,
    stock = function() return stock end, craftable = function() return craftable end,
    cpus = function() return cpus end, patterns = function() return patterns end,
    missing = missingList, reserves = reserveList,
    problem = function() return problem end, message = function() return message end,
    say = function(text) message = text end, asking = function() return asking end,
    wake = function() again = true end,
    options = showOptions, search = searchItems, encode = askEncode, find = findItems,
    order = addOrder, cancel = cancelOrder, refill = REFILL,
  })
end

local ok, err = pcall(parallel.waitForAny, ui, worker, listener, ticker, panel)
term.setBackgroundColour(colours.black)
term.setTextColour(colours.white)
term.clear()
term.setCursorPos(1, 1)
if not ok and err ~= "Terminated" then error(err, 0) end
