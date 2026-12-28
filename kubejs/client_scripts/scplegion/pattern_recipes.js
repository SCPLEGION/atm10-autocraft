// Recipe lookup for server_scripts/scplegion/pattern_encoder.js. JEI knows the inputs, outputs and
// machines of every recipe of every mod, but only on the client, so the server script asks here.
// The three shared objects are made in startup_scripts/scplegion/pattern_shared.js.
// global.aeAsk: queue of AEKeys, global.aeMachines: what the Pattern Providers touch,
// global.aeRecipes: key text -> list of [title, matched machines, inputs, output, recipe, uid, tools]
(() => {
  const $List = Java.loadClass('java.util.ArrayList')
  const $Jei = Java.loadClass('mezz.jei.common.Internal')
  const $Role = Java.loadClass('mezz.jei.api.recipe.RecipeIngredientRole')
  const $Converters = Java.loadClass('tamaized.ae2jeiintegration.api.integrations.jei.IngredientConverters')
  const $Stacks = Java.loadClass('tamaized.ae2jeiintegration.integration.modules.jei.GenericEntryStackHelper')
  const $GenericStack = Java.loadClass('appeng.api.stacks.GenericStack')
  const $Recipe = Java.loadClass('net.minecraft.world.item.crafting.Recipe')
  const $Holder = Java.loadClass('net.minecraft.world.item.crafting.RecipeHolder')
  const $JsonOps = Java.loadClass('com.mojang.serialization.JsonOps')
  const $Minecraft = Java.loadClass('net.minecraft.client.Minecraft')
  const MAX_RECIPES = 24 // per item and machine type
  const SKIP = { 'minecraft:crafting': true, 'jei:information': true }

  const keyText = key => String(key.getType().getId()) + '/' + String(key.getId()) + (key.hasComponents() ? '#' + key.hashCode() : '')

  // Does this recipe give the item for sure, or only with a chance? AE2 would wait forever for the latter.
  function scan(node, id, chanced, found) {
    if (!node || typeof node != 'object') return
    if (Array.isArray(node)) { node.forEach(child => scan(child, id, chanced, found)); return }
    let keys = Object.keys(node)
    let prefixes = []
    keys.forEach(name => {
      let at = name.toLowerCase().search(/chance|probab/)
      if (at < 0 || typeof node[name] != 'number' || node[name] >= 1) return
      let prefix = name.substring(0, at).replace('_', '')
      if (prefix && keys.some(other => other != name && other.indexOf(prefix) == 0)) prefixes.push(prefix)
      else chanced = true
    })
    keys.forEach(name => {
      if (/^(input|ingredient|catalyst)/i.test(name)) return
      let maybe = chanced || prefixes.some(prefix => name.indexOf(prefix) == 0)
      if (node[name] === id) { if (maybe) found.maybe = true; else found.sure = true }
      else scan(node[name], id, maybe, found)
    })
  }

  function onlyByChance(recipe, id) {
    try {
      if (!(recipe instanceof $Holder)) return false
      let ops = $Minecraft.getInstance().level.registryAccess().createSerializationContext($JsonOps.INSTANCE)
      let json = $Recipe.CODEC.encodeStart(ops, recipe.value()).result().orElse(null)
      if (!json) return false
      let found = {}
      scan(JSON.parse(String(json)), id, false, found)
      return !!found.maybe && !found.sure
    } catch (error) {
      return false
    }
  }

  function matches(category, catalysts) {
    let hits = {}
    const test = tag => { if (global.aeMachines.containsKey(tag)) hits[tag] = true }
    test('~' + category.getTitle().getString().toLowerCase())
    test('~' + String(category.getRecipeType().getUid()))
    catalysts.forEach(stack => {
      test(String(stack.id))
      test('~' + stack.getHoverName().getString().toLowerCase())
    })
    return Object.keys(hits).join('|')
  }

  function lookup(key) {
    let answer = new $List()
    let runtime = $Jei.getJeiRuntime()
    let recipes = runtime.getRecipeManager()
    let factory = runtime.getJeiHelpers().getFocusFactory()
    let focuses = new $List()
    $Converters.getConverters().forEach(converter => {
      let ingredient = converter.getIngredientFromStack(new $GenericStack(key, 1))
      if (ingredient) focuses.add(factory.createFocus($Role.OUTPUT, converter.getIngredientType(), ingredient))
    })
    if (focuses.isEmpty()) return answer
    let group = factory.createFocusGroup(focuses)

    recipes.createRecipeCategoryLookup().limitFocus(focuses).get().toList().forEach(category => {
      let type = category.getRecipeType()
      let uid = String(type.getUid())
      if (SKIP[uid]) return
      let catalysts = recipes.createRecipeCatalystLookup(type).getItemStack().toList()
      let title = catalysts.isEmpty() ? category.getTitle().getString() : catalysts.get(0).getHoverName().getString()
      let machines = matches(category, catalysts)
      let table = uid == 'minecraft:stonecutting' || uid == 'minecraft:smithing' // a molecular assembler does these
      const add = (inputs, output, recipe, tools) => {
        let entry = new $List()
        entry.add(title); entry.add(machines); entry.add(inputs); entry.add(output)
        entry.add(recipe); entry.add(uid); entry.add(tools)
        answer.add(entry)
      }
      if (!machines && !table) { add(null, null, null, ''); return } // only tells which machine is needed
      recipes.createRecipeLookup(type).limitFocus(focuses).get().limit(MAX_RECIPES).toList().forEach(recipe => {
        try {
          let layout = recipes.createRecipeLayoutDrawable(category, recipe, group).orElse(null)
          if (!layout) return
          let slots = layout.getRecipeSlotsView()
          let output = null
          $Stacks.ofOutputs(slots).forEach(stack => {
            if (stack.what().equals(key) && (!output || Number(stack.amount()) < Number(output.amount()))) output = stack
          })
          if (!output || onlyByChance(recipe, String(key.getId()))) return
          let tools = {}
          slots.getSlotViews($Role.CATALYST).forEach(slot => {
            let stack = slot.getDisplayedItemStack().orElse(null)
            if (stack && !stack.isEmpty()) tools[stack.getHoverName().getString()] = true
          })
          add($Stacks.ofInputs(slots), output, recipe, Object.keys(tools).slice(0, 3).join(', '))
        } catch (error) {
          console.error('pattern_recipes: ' + uid + ': ' + error)
        }
      })
    })
    return answer
  }

  ClientEvents.tick(() => {
    if (!global.aeAsk) return
    for (let i = 0; i < 4; i++) {
      let key = global.aeAsk.poll()
      if (!key) return
      let answer = null
      try { answer = lookup(key) } catch (error) { console.error('pattern_recipes: ' + error) }
      global.aeRecipes.put(keyText(key), answer || new $List())
    }
  })
})()
