// Encodes missing AE2 crafting patterns for autocraft.lua on ComputerCraft computer 3.
// The computer writes encode/request.json in its folder, the answer goes to encode/response.json.
// Ops: ping (what is there), plan (dry run), encode, options (all recipes of an item, for the player to
// choose from), search (item names), reload (server scripts). Does nothing without a request.
// Crafting table recipes go to Providers touching a molecular assembler. Everything else comes from JEI
// (client_scripts/scplegion/pattern_recipes.js) and goes to a Provider touching a machine for that recipe.
// With request.loose nothing stops the work: an ingredient that cannot be made is assumed to be delivered
// by hand (answer.raw) and everything above it is encoded anyway. request.part: the item is only an
// ingredient of something else, so a recipe made mostly of missing things is not worth a pattern.
// A Provider renamed to the machine's name also counts, for multiblocks or machines behind pipes.
(() => {
  const COMPUTER = 3
  const DIR = 'saves/atm 10x12/computercraft/computer/' + COMPUTER + '/encode/'
  const MAX_PATTERNS = 160
  const MAX_STEPS = 400
  const MAX_ROUNDS = 25
  const MAX_MILLIS = 250 // per round, this runs in one server tick
  const JEI_TIMEOUT = 400 // ticks without an answer

  const $TickHandler = Java.loadClass('appeng.hooks.ticking.TickHandler')
  const $AEItemKey = Java.loadClass('appeng.api.stacks.AEItemKey')
  const $Actionable = Java.loadClass('appeng.api.config.Actionable')
  const $Patterns = Java.loadClass('appeng.api.crafting.PatternDetailsHelper')
  const $ProviderHost = Java.loadClass('appeng.helpers.patternprovider.PatternProviderLogicHost')
  const $Bridge = Java.loadClass('de.srendi.advancedperipherals.common.blocks.blockentities.MEBridgeEntity')
  const $Computer = Java.loadClass('dan200.computercraft.shared.computer.blocks.AbstractComputerBlockEntity')
  const $RecipeType = Java.loadClass('net.minecraft.world.item.crafting.RecipeType')
  const $Shaped = Java.loadClass('net.minecraft.world.item.crafting.ShapedRecipe')
  const $List = Java.loadClass('java.util.ArrayList')
  const $GenericStack = Java.loadClass('appeng.api.stacks.GenericStack')
  const $Registries = Java.loadClass('net.minecraft.core.registries.BuiltInRegistries')
  const $Target = Java.loadClass('appeng.helpers.patternprovider.PatternProviderTarget')
  const $Direction = Java.loadClass('net.minecraft.core.Direction')

  let ticks = 0
  let lastId = null
  let job = null
  let index = null // output item id -> recipe holders, built in slices to avoid a lag spike

  const itemKey = stack => $GenericStack.fromItemStack(stack).what() // AEItemKey.of is ambiguous for Rhino
  const keyOf = id => itemKey(Item.of(id))
  const keyText = key => String(key.getType().getId()) + '/' + String(key.getId()) + (key.hasComponents() ? '#' + key.hashCode() : '')

  function findBridge() {
    let found = null
    $TickHandler.instance().getGridList().forEach(grid => {
      grid.getMachines($Bridge).forEach(bridge => {
        let level = bridge.getLevel()
        let sides = $Direction.values()
        for (let i = 0; i < sides.length; i++) {
          let next = level.getBlockEntity(bridge.getBlockPos().relative(sides[i]))
          if (next instanceof $Computer && next.getComputerID() == COMPUTER) found = { grid: grid, bridge: bridge, level: level }
        }
      })
    })
    return found
  }

  // Pattern Providers with their free slots and the machines they serve (block ids and ~names).
  function findProviders(net) {
    let list = []
    let source = net.bridge.getActionSource()
    net.grid.getNodes().forEach(node => { // not getMachineClasses: Rhino cannot pass a plain Class back to Java
      let host = node.getOwner()
      if (!(host instanceof $ProviderHost)) return
      let entity = host.getBlockEntity()
      let provider = { assembler: false, tags: {}, free: [], slots: host.getTerminalPatternInventory() }
      let blocks = {}
      host.getTargets().forEach(side => {
        let pos = entity.getBlockPos().relative(side)
        let id = String($Registries.BLOCK.getKey(entity.getLevel().getBlockState(pos).getBlock()))
        if (id.indexOf('molecular_assembler') >= 0) { provider.assembler = true; return }
        let next = entity.getLevel().getBlockEntity(pos)
        if (next && $Target.get(entity.getLevel(), pos, next, side.getOpposite(), source)) blocks[id] = true
      })
      // Two different machines on one Provider: AE2 could push into the wrong one.
      let ids = Object.keys(blocks)
      if (ids.length == 1) provider.tags[ids[0]] = true
      if (ids.length < 2) provider.tags['~' + host.getTerminalGroup().name().getString().toLowerCase()] = true
      for (let i = 0; i < provider.slots.size(); i++) if (provider.slots.getStackInSlot(i).isEmpty()) provider.free.push(i)
      list.push(provider)
    })
    return list
  }

  function indexSlice(server) {
    if (!job.recipes) {
      job.recipes = server.getRecipeManager().getAllRecipesFor($RecipeType.CRAFTING)
      job.at = 0
      job.index = {}
    }
    let end = Math.min(job.at + 1500, job.recipes.size())
    for (; job.at < end; job.at++) {
      let holder = job.recipes.get(job.at)
      let recipe = holder.value()
      if (recipe.isSpecial() || recipe.getIngredients().isEmpty()) continue
      let id = null
      try { id = String(recipe.getResultItem(server.registryAccess()).id) } catch (error) { continue }
      if (!job.index[id]) job.index[id] = []
      job.index[id].push(holder)
    }
    if (job.at >= job.recipes.size()) index = job.index
  }

  // Works out which patterns are needed for a key (item, fluid or chemical). Stored things and things
  // that already have a pattern are fine as ingredients, everything else is resolved too.
  // Recipes JEI has not told us yet end up in `wanted`; the caller then waits and starts over.
  function resolver(net, server, providers) {
    let crafting = net.grid.getCraftingService()
    let stored = net.grid.getStorageService().getCachedInventory()
    let subs = String(job.request.subs) == 'true' // any plank for sticks, instead of only the chosen one
    let assembler = providers.some(p => p.assembler)
    let work = { plan: [], missing: {}, machines: {}, wanted: {}, errors: {}, full: {}, deep: false }
    let plan = work.plan
    let planned = {}
    let failed = {}
    let path = {}
    let loops = 0
    let steps = 0
    let deadline = Date.now() + MAX_MILLIS
    let loose = false // second try: raw things may be missing
    let relaxing = false
    let hopeless = {} // loose mode: nothing better than delivering it by hand
    const isRaw = key => { let step = planned[keyText(key)]; return !!step && step.raw === true }
    function mostlyRaw(picks) {
      let kinds = {}
      picks.forEach(pick => { if (pick) kinds[keyText(pick.what())] = isRaw(pick.what()) })
      let all = Object.keys(kinds)
      return all.filter(text => kinds[text]).length * 2 > all.length
    }
    const hasSlot = tags => providers.some(p => p.free.length > 0 && tags.some(tag => p.tags[tag]))

    const has = (key, n) => Number(stored.get(key)) >= n
    const known = key => planned[keyText(key)] || (crafting.isCraftable(key) && !circular(key))

    // Is every existing pattern for this key made from something we are resolving right now?
    // (flint <- flint block <- flint would only turn things back and forth)
    function circular(key) {
      let patterns = 0
      let loopsFound = 0
      crafting.getCraftingFor(key).forEach(pattern => {
        patterns++
        let inputs = pattern.getInputs()
        for (let i = 0; i < inputs.length; i++) {
          let options = inputs[i].getPossibleInputs()
          if (options.length > 0 && path[keyText(options[0].what())]) { loopsFound++; return }
        }
      })
      return patterns > 0 && loopsFound == patterns
    }
    const rollback = size => { while (plan.length > size) delete planned[plan.pop().key] }

    // One of the options (GenericStacks): stored first, then with a pattern, then with a new one.
    function choose(all, used, depth) {
      let options = all.filter(option => !path[keyText(option.what())]) // never from what we are making
      if (options.length < all.length) loops++
      let count = Math.min(options.length, 40)
      for (let o = 0; o < count; o++) {
        let text = keyText(options[o].what())
        if (has(options[o].what(), (used[text] || 0) + Number(options[o].amount()))) return options[o]
      }
      for (let o = 0; o < count; o++) if (known(options[o].what())) return options[o]
      let relaxed = loose
      loose = false
      for (let o = 0; o < Math.min(count, 4); o++) if (resolve(options[o].what(), depth + 1)) { loose = relaxed; return options[o] }
      loose = relaxed
      if (loose && count > 0) {
        for (let o = 0; o < Math.min(count, 2); o++) if (resolve(options[o].what(), depth + 1)) return options[o]
        let raw = { raw: true, key: keyText(options[0].what()), item: String(options[0].what().getId()), name: options[0].what() }
        plan.push(raw)
        planned[raw.key] = raw
        return options[0]
      }
      if (count > 0) {
        let id = String(options[0].what().getId())
        if (work.missing[id] === undefined || work.missing[id] > depth) work.missing[id] = depth
      }
      return null
    }

    // Picks an ingredient for every slot, null if one cannot be had. Empty slots stay null.
    function chooseAll(slots, depth) {
      let used = {}
      let picks = []
      for (let i = 0; i < slots.length; i++) {
        if (slots[i].length == 0) { picks.push(null); continue }
        let pick = choose(slots[i], used, depth)
        if (!pick) return null
        let text = keyText(pick.what())
        used[text] = (used[text] || 0) + Number(pick.amount())
        picks.push(pick)
      }
      return picks
    }

    const toList = list => { let out = []; list.forEach(entry => out.push(entry)); return out }
    const itemOf = pick => pick ? pick.what().toStack(1) : Item.of('minecraft:air')
    const checked = pattern => { if (!$Patterns.decodePattern(pattern, net.level)) throw 'rejected'; return pattern }

    function craft(holder, key, depth) {
      let recipe = holder.value()
      let result = recipe.getResultItem(server.registryAccess())
      if (!itemKey(result).equals(key)) return null // result with extra data
      let list = toList(recipe.getIngredients())
      let width = recipe instanceof $Shaped ? recipe.getWidth() : 3
      if (list.length > 9) return null
      let slots = list.map(ingredient => {
        let options = []
        let items = ingredient.isEmpty() ? [] : ingredient.getStackArray() // KubeJS hides getItems
        for (let o = 0; o < items.length && o < 40; o++) if (!items[o].isEmpty()) options.push(new $GenericStack(itemKey(items[o]), 1))
        return options
      })
      // an ingredient without any item (empty tag) is not an empty slot
      for (let i = 0; i < list.length; i++) if (!list[i].isEmpty() && slots[i].length == 0) return null
      let picks = chooseAll(slots, depth)
      if (!picks) return null
      let grid = []
      for (let i = 0; i < 9; i++) grid.push(Item.of('minecraft:air'))
      picks.forEach((pick, i) => { if (pick) grid[Math.floor(i / width) * 3 + i % width] = itemOf(pick) })
      return { recipe: String(holder.id()), machine: 'Molecular Assembler', tags: null, picks: picks, makes: result.getCount(),
        pattern: checked($Patterns.encodeCraftingPattern(holder, grid, result.copy(), subs, false)) }
    }

    // entry: [title, matched machines, inputs, output, recipe, uid, tools], see pattern_recipes.js
    function process(entry, key, depth) {
      let uid = String(entry.get(5))
      let slots = toList(entry.get(2)).map(toList)
      let table = uid == 'minecraft:stonecutting' || uid == 'minecraft:smithing'
      if (!table || String(entry.get(1))) slots = slots.filter(options => options.length > 0)
      if (slots.length == 0 || slots.length > 81) return null
      let picks = chooseAll(slots, depth)
      if (!picks) return null
      let holder = entry.get(4)
      if (table && assembler && picks.every(pick => pick)) {
        let what = picks.map(pick => pick.what())
        let pattern = uid == 'minecraft:stonecutting'
          ? $Patterns.encodeStonecuttingPattern(holder, what[0], key, false)
          : what.length == 3 ? $Patterns.encodeSmithingTablePattern(holder, what[0], what[1], what[2], key, false) : null
        if (pattern) return { recipe: String(holder.id()), machine: 'Molecular Assembler', tags: null, picks: picks, makes: Number(entry.get(3).amount()), pattern: checked(pattern) }
      }
      if (!String(entry.get(1))) return null
      if (!hasSlot(String(entry.get(1)).split('|'))) { work.full[String(entry.get(0))] = true; return null }
      let inputs = new $List()
      let outputs = new $List()
      picks.forEach(pick => { if (pick) inputs.add(pick) })
      outputs.add(entry.get(3))
      return { recipe: uid, machine: String(entry.get(0)), tags: String(entry.get(1)).split('|'), tools: String(entry.get(6)), picks: picks, makes: Number(entry.get(3).amount()),
        pattern: checked($Patterns.encodeProcessingPattern(inputs, outputs)) }
    }

    // The plain recipe (minecraft:oak_planks) before conversions such as oak_slab_to_block.
    function plainFirst(holders, key) {
      let id = String(key.getId())
      let name = id.substring(id.indexOf(':') + 1)
      let exact = []
      let named = []
      let rest = []
      holders.forEach(holder => {
        let recipe = String(holder.id())
        if (recipe == id) exact.push(holder)
        else if (recipe.substring(Math.max(recipe.lastIndexOf('/'), recipe.indexOf(':')) + 1) == name) named.push(holder)
        else rest.push(holder)
      })
      return exact.concat(named, rest)
    }

    // Stable name of a machine recipe, so that a choice can be sent back later.
    const machineId = entry => 'm:' + String(entry.get(5)) + '|' + toList(entry.get(2)).map(slot => slot.isEmpty() ? '' : keyText(slot.get(0).what())).join(',')

    // only: id of the one recipe to use for this key (the player's choice), even if there is a pattern already
    function resolve(key, depth, only) {
      if (!only && known(key)) return true
      let target = keyText(key)
      if (loose ? hopeless[target] : failed[target]) return false
      if (path[target]) { loops++; return false }
      if (++steps > MAX_STEPS || Date.now() > deadline || plan.length >= MAX_PATTERNS || depth > 14) { work.deep = true; loops++; return false }
      path[target] = true
      let loopsBefore = loops
      let start = plan.length
      let best = null
      const attempt = make => {
        if (best && best.added.length == 0) return
        let step = null
        try { step = make() } catch (error) { step = null; if (String(error) != 'rejected') work.errors[String(error)] = true }
        let added = plan.slice(start)
        let raws = added.filter(one => one.raw).length
        // A recipe made mostly of missing things is no progress (diamond <- diamond block): then the item
        // itself is easier to deliver. The item that was asked for is always encoded.
        if (step && raws > 0 && (depth > 0 || job.request.part) && mostlyRaw(step.picks)) step = null
        rollback(start)
        if (step && (!best || raws < best.raws || raws == best.raws && added.length < best.added.length)) {
          step.key = target
          step.item = String(key.getId())
          best = { added: added, step: step, raws: raws }
        }
      }

      let table = target.indexOf('#') < 0 && key instanceof $AEItemKey ? index[String(key.getId())] || [] : []
      if (only) table = table.filter(holder => 'c:' + String(holder.id()) == only)
      if (assembler) plainFirst(table, key).slice(0, loose ? 4 : 10).forEach(holder => attempt(() => craft(holder, key, depth)))
      else if (table.length > 0) work.machines['Molecular Assembler'] = true
      if (!best && !(only && only.indexOf('c:') == 0)) {
        let entries = global.aeRecipes.get(target)
        if (!entries) { work.wanted[target] = key }
        else entries.forEach(entry => {
          if (entry.get(2) && only && machineId(entry) != only) return
          if (entry.get(2)) attempt(() => process(entry, key, depth))
          else if (depth < 2) work.machines[String(entry.get(0))] = true
        })
      }
      delete path[target]
      if (!best) {
        if (loose) hopeless[target] = true
        else if (loops == loopsBefore || relaxing) failed[target] = true
        return false
      }
      best.added.concat([best.step]).forEach(step => { plan.push(step); planned[step.key] = step })
      return true
    }

    const nameOf = (key, n) => n + (String(key.getType().getId()) == 'ae2:i' ? 'x ' : ' mB ') + key.getDisplayName().getString()

    function describe(picks) {
      let order = []
      let sums = {}
      picks.forEach(pick => {
        if (!pick) return
        let text = keyText(pick.what())
        if (!sums[text]) { sums[text] = { key: pick.what(), n: 0 }; order.push(text) }
        sums[text].n += Number(pick.amount())
      })
      return order.map(text => nameOf(sums[text].key, sums[text].n)).join(', ')
    }

    // Every recipe of an item, with what it takes; null while JEI has not answered yet.
    work.options = key => {
      let target = keyText(key)
      let entries = global.aeRecipes.get(target)
      if (!entries) { work.wanted[target] = key; return null }
      let list = []
      const check = (id, machine, firsts) => {
        steps = 0
        let ok = resolve(key, 0, id)
        let step = ok ? plan[plan.length - 1] : null
        list.push({ id: id, machine: machine, ok: ok, extra: ok ? plan.length - 1 : 0, makes: step ? step.makes : 0, uses: describe(step ? step.picks : firsts()) })
        rollback(0)
      }
      if (assembler) plainFirst(index[String(key.getId())] || [], key).slice(0, 14).forEach(holder => {
        check('c:' + String(holder.id()), 'Molecular Assembler', () => toList(holder.value().getIngredients()).map(ingredient => {
          let items = ingredient.isEmpty() ? [] : ingredient.getStackArray()
          return items.length > 0 && !items[0].isEmpty() ? new $GenericStack(itemKey(items[0]), 1) : null
        }))
      })
      let absent = {}
      let seen = {}
      entries.forEach(entry => {
        if (!entry.get(2)) { absent[String(entry.get(0))] = true; return }
        let id = machineId(entry)
        if (seen[id] || list.length >= 24) return
        seen[id] = true
        check(id, String(entry.get(0)), () => toList(entry.get(2)).map(slot => slot.isEmpty() ? null : slot.get(0)))
      })
      work.absent = Object.keys(absent).slice(0, 8)
      return list.filter(option => option.ok).sort((a, b) => a.extra - b.extra).concat(list.filter(option => !option.ok))
    }

    work.resolve = (key, only) => resolve(key, 0, only)
    // Slower and never satisfied with "no": uses its own budget, and what failed once stays failed.
    work.resolveLoose = (key, only) => {
      loose = relaxing = true
      steps = 0
      work.deep = false
      deadline = Date.now() + 2 * MAX_MILLIS
      return resolve(key, 0, only)
    }
    return work
  }

  // Gives every step a free slot in a fitting Provider, or returns the machine that has none.
  function allot(plan, providers) {
    let taken = providers.map(() => 0)
    for (let s = 0; s < plan.length; s++) {
      let step = plan[s]
      let at = -1
      for (let i = 0; i < providers.length && at < 0; i++) {
        let fits = step.tags ? step.tags.some(tag => providers[i].tags[tag]) : providers[i].assembler
        if (fits && taken[i] < providers[i].free.length) at = i
      }
      if (at < 0) return step.machine
      step.slots = providers[at].slots
      step.slot = providers[at].free[taken[at]++]
    }
    return null
  }

  // Returns null while it is still waiting for recipes from JEI.
  function run(server, request) {
    let net = findBridge()
    if (!net) return { ok: false, error: 'no ME Bridge next to computer ' + COMPUTER }
    let providers = findProviders(net)
    let free = 0
    let machines = {}
    providers.forEach(p => {
      free += p.free.length
      if (p.assembler) machines['ae2:molecular_assembler'] = true
      Object.keys(p.tags).forEach(tag => { machines[tag] = true })
    })
    let blank = keyOf('ae2:blank_pattern')
    let blanks = Number(net.grid.getStorageService().getCachedInventory().get(blank))
    let answer = { ok: true, providers: providers.length, free: free, blanks: blanks }
    if (request.op == 'ping') { answer.serves = Object.keys(machines); return answer }

    if (!job.started) { // the machines may have changed since the last request
      job.started = true
      job.waited = 0
      job.rounds = 0
      global.aeAsk.clear()
      global.aeRecipes.clear()
      global.aeMachines.clear()
      Object.keys(machines).forEach(tag => global.aeMachines.put(tag, true))
    }
    // Item.of throws past the try below for an unknown id, and the request would repeat every tick
    if (!Item.exists(String(request.item)) || Item.of(request.item).isEmpty()) return { ok: false, error: 'no recipe' }
    let item = keyOf(request.item)
    if (!item || String(item.getId()) != String(request.item)) return { ok: false, error: 'no recipe' }
    let work = resolver(net, server, providers)
    if (request.op == 'options') {
      let options = work.options(item)
      let open = Object.keys(work.wanted)
      if (open.length > 0 && ++job.rounds <= (options ? 8 : MAX_ROUNDS)) {
        open.slice(0, 60).forEach(text => { job.waiting[text] = true; global.aeAsk.add(work.wanted[text]) })
        return null
      }
      answer.options = options || []
      answer.absent = work.absent || []
      return answer
    }
    let resolved = work.resolve(item, request.recipe)
    if (!resolved && request.loose && !(Object.keys(work.wanted).length > 0 && job.rounds < 6)) resolved = work.resolveLoose(item, request.recipe)
    if (!resolved || work.plan.some(step => step.raw)) { // JEI may know recipes for the missing things
      let wanted = Object.keys(work.wanted)
      if (wanted.length > 0 && ++job.rounds <= MAX_ROUNDS) {
        wanted.slice(0, 60).forEach(text => { job.waiting[text] = true; global.aeAsk.add(work.wanted[text]) })
        return null
      }
    }
    answer.raw = work.plan.filter(step => step.raw).map(step => step.item)
    answer.cut = work.deep
    work.plan = work.plan.filter(step => !step.raw)
    answer.patterns = work.plan.map(step => ({ item: step.item, recipe: step.recipe, machine: step.machine }))
    let errors = Object.keys(work.errors).slice(0, 5)
    if (errors.length > 0) { answer.errors = errors; console.warn('pattern_encoder: ' + errors.join(' | ')) }
    const fail = why => { answer.ok = false; answer.error = why; return answer }
    if (!resolved) {
      answer.missing = Object.keys(work.missing).sort((a, b) => work.missing[a] - work.missing[b]).slice(0, 8)
      answer.machines = Object.keys(work.machines).slice(0, 6)
      let full = Object.keys(work.full)
      if (full.length > 0 && answer.missing.length == 0) { answer.machines = full; return fail('no slots') }
      return fail(job.rounds > MAX_ROUNDS ? 'too deep' : answer.missing.length > 0 ? 'missing' : work.deep ? 'too deep' : answer.machines.length > 0 ? 'no machine' : 'no recipe')
    }
    let tools = {}
    work.plan.forEach(step => { if (step.tools) tools[step.machine + ': ' + step.tools] = true })
    answer.tools = Object.keys(tools)
    let full = allot(work.plan, providers)
    if (full) { answer.machines = [full]; return fail('no slots') }
    if (blanks < work.plan.length) { answer.need = work.plan.length; return fail('no blanks') }
    if (request.op != 'encode') return answer

    // every pattern is encoded and checked by now, so nothing has been touched if one was bad
    let storage = net.grid.getStorageService().getInventory()
    let source = net.bridge.getActionSource()
    let done = 0
    work.plan.forEach(step => {
      if (!step.slots.insertItem(step.slot, step.pattern, true).isEmpty()) return
      if (Number(storage.extract(blank, 1, $Actionable.MODULATE, source)) < 1) return
      step.slots.insertItem(step.slot, step.pattern, false)
      done++
    })
    answer.encoded = done
    return done == work.plan.length ? answer : fail('only ' + done + ' of ' + work.plan.length + ' inserted')
  }

  // All item names, read in slices once; then the best matches for the words in the text.
  let names = null
  let reading = null
  function search(text) {
    if (!names) {
      if (!reading) reading = { ids: $Registries.ITEM.keySet().iterator(), list: [] }
      for (let i = 0; i < 3000 && reading.ids.hasNext(); i++) {
        let id = reading.ids.next()
        let name = String($Registries.ITEM.get(id).getDescription().getString())
        reading.list.push({ id: String(id), name: name, find: (name + ' ' + String(id)).toLowerCase() })
      }
      if (reading.ids.hasNext()) return null
      names = reading.list
      reading = null
    }
    let words = text.toLowerCase().split(' ').filter(word => word.length > 0)
    let first = words.join(' ')
    const rank = entry => entry.find.indexOf(first) == 0 ? 0 : entry.find.indexOf(first) > 0 ? 1 : 2
    let hits = names.filter(entry => words.every(word => entry.find.indexOf(word) >= 0))
    let total = hits.length
    hits = hits.map(entry => ({ id: entry.id, name: entry.name, rank: rank(entry) * 1000 + entry.name.length }))
    hits.sort((a, b) => a.rank - b.rank)
    return { ok: true, total: total, items: hits.slice(0, 60).map(entry => ({ id: entry.id, name: entry.name })) }
  }

  function reply(answer) {
    answer.id = job.request.id
    lastId = job.request.id
    job = null
    JsonIO.write(DIR + 'response.json', answer)
  }

  ServerEvents.tick(event => {
    if (!job && ++ticks % 20 != 0) return
    try {
      if (!job) {
        let request = JsonIO.read(DIR + 'request.json')
        if (!request || !request.id || String(request.id) == lastId) return
        let old = JsonIO.read(DIR + 'response.json')
        if (old && String(old.id) == String(request.id)) { lastId = String(request.id); return }
        job = { request: { id: String(request.id), op: String(request.op), item: request.item, subs: request.subs, recipe: request.recipe ? String(request.recipe) : null, loose: String(request.loose) == 'true', part: String(request.part) == 'true' }, waiting: {} }
      }
      if (job.request.op == 'reload') { // same as typing /kubejs reload server-scripts
        let server = event.server
        reply({ ok: true })
        server.scheduleInTicks(2, () => { server.runCommandSilent('kubejs reload server-scripts') })
      } else if (job.request.op == 'search') {
        let found = search(String(job.request.item))
        if (found) reply(found)
      } else if (!index && job.request.op != 'ping') indexSlice(event.server)
      else {
        let open = Object.keys(job.waiting).filter(text => !global.aeRecipes.containsKey(text))
        if (open.length > 0) {
          if (++job.waited > JEI_TIMEOUT) reply({ ok: false, error: 'no jei' })
          return
        }
        job.waiting = {}
        job.waited = 0
        let answer = run(event.server, job.request)
        if (answer) reply(answer)
      }
    } catch (error) {
      console.error('pattern_encoder: ' + error)
      try { if (job) reply({ ok: false, error: String(error) }) } catch (again) { job = null }
    }
  })
})()
