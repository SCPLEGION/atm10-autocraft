// Shared between server_scripts and client_scripts/scplegion (global is read-only outside startup scripts).
(() => {
  const $SharedQueue = Java.loadClass('java.util.concurrent.ConcurrentLinkedQueue')
  const $SharedMap = Java.loadClass('java.util.concurrent.ConcurrentHashMap')
  global.aeAsk = new $SharedQueue()
  global.aeMachines = new $SharedMap()
  global.aeRecipes = new $SharedMap()
})()
