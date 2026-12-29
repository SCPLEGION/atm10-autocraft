-- Films and series from Jellyfin. The server on the PC (server.py) turns them into chunks of one second:
-- frames count, sound length, sound (DFPWM), then every frame as a JPEG with its length.
local D = ...
local C, U = D.C, D.U
local dfpwm = require("cc.audio.dfpwm")
local TABS = { { "resume", "Oglądane" }, { "movies", "Filmy" }, { "series", "Seriale" }, { "search", "Szukaj" } }
local AHEAD = 4 -- chunks kept ready

local function create(win)
  local view, tab, page = "start", "movies", 1
  local items, total, busy, problem, code = {}, 0, false, nil, nil
  local query, asked, typedAt = "", 0, nil
  local pictures, pictureCount = {}, 0
  local film, from          -- the chosen film or series; where it was chosen
  local P                   -- what plays now
  local nextLink = 0
  local perPage = 10


  local function dirty() win.dirty = true end
  local function forget() for _, p in pairs(pictures) do if type(p) == "table" then p[1].free() end end pictures, pictureCount = {}, 0 end
  local function poster(id, w, h)
    local key = id .. w
    local p = pictures[key]
    if p then return p end
    if p == nil then
      if pictureCount > 80 then forget() end
      pictures[key], pictureCount = false, pictureCount + 1
      D.ask("/picture", { id = id, w = w, h = h }, function(data)
        if not data or pictures[key] ~= false then return end
        local ok, made = pcall(D.picture, data)
        if ok then pictures[key] = made dirty() end
      end, true)
    end
  end

  local load
  local function failed(err)
    busy = false
    if err == "login" then view, code, nextLink = "link", nil, 0
    elseif err == "offline" then view = "offline"
    else problem = err end
    dirty()
  end
  function load()
    if tab == "search" and #query < 2 and view == "browse" then items, total, busy = {}, 0, false return dirty() end
    busy, problem, asked = true, nil, asked + 1
    local mine = asked
    local q = { type = tab, start = (page - 1) * perPage, limit = perPage, q = query }
    if view == "series" then q.type, q.parent, q.limit = "episodes", film.id, 60 q.start = 0 end
    D.ask("/browse", q, function(r, err)
      if mine ~= asked then return end
      if err then return failed(err) end
      busy, items, total = false, r.items or {}, r.total or 0
      if view == "start" then view = "browse" end
      if tab == "resume" and view == "browse" and total == 0 and not win.looked then tab, win.looked = "movies", true return load() end
      dirty()
    end)
  end
  local function go(name) tab, page, view, win.scroll = name, 1, "browse", 0 items = {} D.keyboard(name == "search") load() dirty() end

  -- playing ----------------------------------------------------------------------------------
  local function now() return os.epoch("utc") end
  local speakers = {}
  local function findSpeakers() speakers = { peripheral.find("speaker") } end
  local function silence() for _, s in ipairs(speakers) do pcall(s.stop) end end
  local function frameAt() -- counted from the start of this stream
    if P.stopped then return P.stopped end
    return math.max(0, math.floor((now() - P.zero) * P.info.fps / 1000))
  end
  local function position() return P.info and P.info.at + frameAt() / P.info.fps or P.at end
  local function freeze() if not P.stopped then P.stopped = frameAt() end end
  local function feed() -- sound: always the next chunk, the speakers say when they want more
    if P.stopped or not P.info then return end
    while true do
      local chunk = P.chunks[P.sound]
      if not chunk then return end
      local pcm = chunk.pcm
      if #pcm == 0 then P.sound = P.sound + 1
      else
        if P.skip then -- the rest of a chunk after a break
          local rest = {}
          for i = P.skip + 1, #pcm do rest[#rest + 1] = pcm[i] end
          pcm = rest
        end
        local taken = #speakers == 0
        if #pcm > 0 then for _, s in ipairs(speakers) do local ok, yes = pcall(s.playAudio, pcm, D.cfg.volume) taken = taken or ok and yes end else taken = true end
        if not taken then return end
        P.sound, P.skip = P.sound + 1, nil
      end
    end
  end
  local function run() -- go on from P.stopped
    local f = P.stopped or 0
    P.zero, P.stopped, P.waiting = now() - f * 1000 / P.info.fps, nil, false
    P.sound = math.floor(f / P.info.fps)
    local into = f % P.info.fps
    P.skip = into > 0 and math.floor(into * 48000 / P.info.fps) or nil
    silence()
    feed()
  end
  local function tell(what) if P and P.info then D.ask(what, { key = P.info.key, at = math.floor(position()) }, function() end) end end
  local function stop()
    if not P then return end
    freeze()
    tell("/stop")
    silence()
    if P.image then P.image[1].free() end
    if P.item then P.item.at = math.floor(position()) end
    P = nil
    win.keep = nil
  end
  local fetch
  local function parse(data)
    local n, size = data:byte(1), data:byte(2) * 256 + data:byte(3)
    local chunk = { frames = {}, pcm = size > 0 and P.decode(data:sub(4, 3 + size)) or {} }
    local at = 4 + size
    for i = 1, n do
      local a, b, c, d = data:byte(at, at + 3)
      local long = ((a * 256 + b) * 256 + c) * 256 + d
      chunk.frames[i] = data:sub(at + 4, at + 3 + long)
      at = at + 4 + long
    end
    return chunk
  end
  function fetch()
    local mine = P
    if not P or P.fetching or P.last or not P.info or P.next > math.floor(frameAt() / P.info.fps) + AHEAD then return end
    P.fetching = true
    D.ask("/chunk", { key = P.info.key, n = P.next }, function(data, err)
      if P ~= mine then return end
      P.fetching = false
      if err == "wait" then return fetch() end
      if err then problem = err stop() D.full(win, false) view = "film" return dirty() end
      local chunk = parse(data)
      if #chunk.frames == 0 then P.last = P.next else
        P.chunks[P.next] = chunk
        P.next = P.next + 1
        if #chunk.frames < P.info.fps then P.last = P.next end
      end
      if P.waiting and (P.last or P.next > math.floor((P.stopped or 0) / P.info.fps) + 1) then run() end
      feed()
      fetch()
    end, true)
  end
  local function layout() -- where the picture goes
    local w, h = D.screen()
    if win.full then
      local x = math.floor((w - P.w) / 2) + 1
      local y = h - P.h >= U(44) and h - P.h < U(120) and 1 or math.max(1, math.floor((h - P.h) / 2) + 1)
      return x, y
    end
    return 1, 1
  end
  local function play(item, at, more)
    local w, h = D.screen()
    local big = not (more and more.small) and w >= 1280 and h >= 720
    stop()
    D.keyboard(false)
    view, problem = "play", nil
    P = { item = item, at = at or 0, w = big and 1280 or 640, h = big and 720 or 360, chunks = {}, next = 0, sound = 0, stopped = 0, waiting = true, seen = -1,
      decode = dfpwm.make_decoder(), show = now() + 4000, small = more and more.small, tracks = more or {} }
    findSpeakers()
    win.keep = true
    if P.small then
      if win.full then D.full(win, false) end
      win.snap = nil
      D.place(win, w - 640 - U(24), U(24), 640, 360 + U(56))
    else D.full(win, true) end
    local mine = P
    D.ask("/open", { id = item.id, at = P.at, hd = big and 1 or 0, audio = P.tracks.audio, sub = P.tracks.sub }, function(info, err)
      if P ~= mine then return end
      if err then
        stop()
        D.full(win, false)
        view = "film"
        return failed(err)
      end
      P.info = info
      P.tracks.audio, P.tracks.sub = info.sound, info.sub or -1
      dirty()
      fetch()
    end)
    os.queueEvent("desk_film")
    if #speakers == 0 and not win.warned then win.warned = true D.notify("Brak głośnika. Postaw Speaker przy komputerze albo podłącz go modemem.", C.yellow) end
    dirty()
  end
  local function again(at, small) -- the same film with other settings or from another place
    local small = small == nil and P.small or small == true
    play(P.item, math.max(0, math.min((P.info and P.info.seconds or 1e9) - 5, at)), { audio = P.tracks.audio, sub = P.tracks.sub, small = small })
  end
  local function pause()
    if not P or not P.info then return end
    if P.stopped and not P.waiting then run() elseif not P.stopped then freeze() silence() tell("/progress") end
    P.show = now() + 4000
    dirty()
  end
  local function cycle(list, key, none)
    if not P.info or #list == 0 then return end
    local current, at = P.tracks[key], nil
    for i, t in ipairs(list) do if t.id == current then at = i end end
    local to = at and list[at + 1] or not at and list[1] or not none and list[1]
    P.tracks[key] = to and to.id or -1
    D.notify((none and "Napisy: " or "Dźwięk: ") .. (to and to.name or "wyłączone"))
    again(position())
  end
  local function louder(by)
    D.cfg.volume = math.max(0, math.min(3, math.floor((D.cfg.volume + by) * 4 + 0.5) / 4))
    D.save()
    P.show = now() + 4000
    D.notify("Głośność " .. math.floor(D.cfg.volume * 100) .. "%")
  end
  local function leave() stop() D.full(win, false) view = "film" if win.w < U(900) then D.snap(win, "all") end dirty() end
  local function controls(x, y, w, h)
    D.rect(x, y, w, h, 0x0B1119)
    D.hit(x, y, w, h, function() P.show = now() + 4000 end)
    local bh, by = h - U(10), y + U(5)
    local at = x + U(6)
    local function add(bw, caption, fn, look) D.button(at, by, U(bw), bh, caption, function() P.show = now() + 4000 fn() end, look) at = at + U(bw) + U(5) end
    local narrow = w < U(900)
    add(44, "×", leave, "warn")
    add(narrow and 60 or 84, P.stopped and not P.waiting and "Graj" or "Pauza", pause, "main")
    add(48, "−30", function() again(position() - 30) end)
    add(48, "+30", function() again(position() + 30) end)
    local right = x + w - U(6)
    local function radd(bw, caption, fn, look) right = right - U(bw) D.button(right, by, U(bw), bh, caption, fn, look) right = right - U(5) end
    radd(narrow and 62 or 104, P.small and (narrow and "Ekran" or "Cały ekran") or "Okno", function() again(position(), not P.small) end)
    radd(38, "+", function() louder(0.25) end)
    radd(38, "−", function() louder(-0.25) end)
    if P.info and #P.info.subs > 0 then radd(narrow and 52 or 76, narrow and "Nap." or "Napisy", function() cycle(P.info.subs, "sub", true) end, P.tracks.sub ~= -1 and "good" or nil) end
    if P.info and #P.info.sounds > 1 then radd(narrow and 52 or 76, narrow and "Głos" or "Dźwięk", function() cycle(P.info.sounds, "audio") end) end
    local long = P.info and P.info.seconds or 0
    local pos = position()
    local tw = D.width("0:00:00", "s")
    if right - at > 2 * tw + U(60) then
      D.text(at + U(4), y + h / 2, D.clock(pos), C.white, "s")
      D.text(right - U(4), y + h / 2, D.clock(long), C.dim, "s", "r")
      at, right = at + tw + U(12), right - tw - U(12)
    end
    if right - at > U(30) and long > 0 then
      D.bar(at, y + h / 2 - U(4), right - at, U(8), pos / long, C.blue, C.key)
      D.hit(at, y, right - at, h, function(tx) again((tx - at) / (right - at) * long) end)
    end
  end
  local function drawPlay(w, h)
    local x, y = layout()
    local target = D.target()
    local whole = not win.full or win.whole
    if win.full and win.whole then target.fill(0) end
    if P.image then target.drawImage(x, y, P.image[2])
    elseif whole then
      D.rect(x, y, P.w, P.h, 0x000000)
      D.text(x + P.w / 2, y + P.h / 2, "Ładuję: " .. P.item.name, C.dim, "m", "c", P.w - U(40))
    end
    if P.waiting and P.image then D.box(x + P.w / 2 - U(70), y + P.h / 2 - U(20), U(140), U(40), U(10), C.side) D.text(x + P.w / 2, y + P.h / 2, "Ładuję...", C.white, "s", "c") end
    if win.full then
      local bh = U(46)
      local below = h - (y + P.h) + 1 >= bh - 2 -- room under the picture: always visible there
      if below then controls(1, h - bh + 1 + U(1), w, bh - U(1))
      else
        D.hit(1, 1, w, h, function() P.show = now() + 4000 end)
        if P.show > now() or P.stopped then controls(1, h - bh + 1, w, bh) end
      end
      if below then D.hit(x, y, P.w, P.h, pause) end
    else
      controls(1, P.h + 1, w, h - P.h)
      D.hit(1, 1, P.w, P.h, pause)
    end
  end
  local function step() -- shows the frame that is due
    if not P or not P.info then return end
    local time = now()
    if P.lastStep and time - P.lastStep > 700 and not P.stopped then P.zero = P.zero + (time - P.lastStep) - 50 end -- the game stood still
    P.lastStep = time
    if P.stopped then return end
    local f = frameAt() - math.floor(D.cfg.delay * P.info.fps + 0.5)
    if f < 0 or f == P.seen then return end
    local n = math.floor(f / P.info.fps)
    local chunk = P.chunks[n]
    local data = chunk and chunk.frames[f % P.info.fps + 1]
    if not data then
      if P.last and n >= P.last - 1 then P.item.at = 0 tell("/progress") local item = P.item leave() item.at = 0 return end
      P.stopped, P.waiting = math.max(0, n * P.info.fps), true
      silence()
      dirty()
      return fetch()
    end
    P.seen = f
    for k in pairs(P.chunks) do if k < n and k < P.sound then P.chunks[k] = nil end end
    fetch()
    if win.min then return end
    local ok, made = pcall(D.picture, data)
    if not ok then return end
    if P.image then P.image[1].free() end
    P.image = made
    P.shown = (P.shown or 0) + 1
    if win.full then win.fresh = true
    elseif win.gpu then
      win.gpu.drawImage(1, 1, made[2])
      win.fresh = true
      if f % P.info.fps == 0 then dirty() end
    end
    if f % (P.info.fps * 10) == 0 then tell("/progress") end
  end

  -- pages --------------------------------------------------------------------------------------
  local function message(w, h, title, lines, caption, fn)
    D.text(w / 2, h / 2 - U(90), title, C.white, "l", "c", w - U(40))
    for i, s in ipairs(lines) do D.text(w / 2, h / 2 - U(56) + i * U(28), s, C.dim, "m", "c", w - U(40)) end
    if fn then D.button(w / 2 - U(120), h / 2 - U(20) + #lines * U(28), U(240), U(50), caption, fn, "main") end
  end
  local function choose(item)
    from = view == "series" and from or nil
    if item.type == "Series" then film, view, win.scroll, items = item, "series", 0, {} D.keyboard(false) load()
    else from = view == "series" and film or nil film, view = item, "film" D.keyboard(false) end
    dirty()
  end
  local function drawTabs(w)
    local x = U(14)
    for _, t in ipairs(TABS) do
      local bw = D.width(t[2], "mb") + U(36)
      D.button(x, U(12), bw, U(42), t[2], function() go(t[1]) end, t[1] == tab and "main" or "ghost", "mb")
      x = x + bw + U(8)
    end
    if tab == "search" then
      local bw = w - x - U(14)
      D.box(x, U(12), bw, U(42), U(9), C.dark)
      D.text(x + U(14), U(33), query == "" and "wpisz tytuł" or query .. "|", query == "" and C.dim or C.white, "m", nil, bw - U(28))
      D.hit(x, U(12), bw, U(42), function() D.keyboard(true) end)
    end
    return U(66)
  end
  local function drawBrowse(w, h)
    local top = drawTabs(w)
    local bottom = h - U(54)
    local pw = U(150)
    local ph = math.floor(pw * 1.5)
    local cols = math.max(1, math.floor((w - U(14)) / (pw + U(18))))
    local rows = math.max(1, math.floor((bottom - top) / (ph + U(48))))
    if cols * rows ~= perPage then
      perPage = cols * rows
      page = 1
      return load()
    end
    local gap = (w - cols * pw) / (cols + 1)
    for i, item in ipairs(items) do
      local c, r = (i - 1) % cols, math.floor((i - 1) / cols)
      if r >= rows then break end
      local x, y = math.floor(gap + c * (pw + gap)), top + r * (ph + U(48))
      local p = item.picture and poster(item.id, pw, ph)
      if p then D.target().drawImage(x, y, p[2]) else
        D.box(x, y, pw, ph, U(10), C.card)
        for k, s in ipairs(D.wrap(item.name, pw - U(16), "sb", 5)) do D.text(x + pw / 2, y + ph / 2 + (k - 3) * U(22), s, C.dim, "sb", "c") end
      end
      if item.at > 0 and item.seconds > 0 then D.bar(x + U(6), y + ph - U(12), pw - U(12), U(6), item.at / item.seconds, C.blue, C.dark) end
      if item.seen then D.box(x + pw - U(32), y + U(6), U(26), U(26), U(13), C.green) D.text(x + pw - U(19), y + U(19), "✓", C.dark, "sb", "c") end
      D.text(x + pw / 2, y + ph + U(15), item.name, C.white, "sb", "c", pw + U(10))
      if item.year then D.text(x + pw / 2, y + ph + U(34), item.year, C.dim, "t", "c") end
      D.hit(x, y, pw, ph + U(44), function() choose(item) end)
    end
    if #items == 0 then
      D.text(w / 2, h / 2, busy and "Ładuję..." or problem or tab == "search" and (#query < 2 and "Wpisz co najmniej 2 litery" or "Nic nie znalazłem") or "Pusto", problem and C.red or C.dim, "m", "c", w - U(40))
    end
    local pages = math.max(1, math.ceil(total / perPage))
    if pages > 1 then
      D.button(w / 2 - U(190), h - U(48), U(110), U(40), "←", page > 1 and function() page = page - 1 load() end or nil)
      D.text(w / 2, h - U(28), page .. " / " .. pages, C.white, "m", "c")
      D.button(w / 2 + U(80), h - U(48), U(110), U(40), "→", page < pages and function() page = page + 1 load() end or nil)
    end
  end
  local function drawFilm(w, h)
    D.button(U(14), U(12), U(110), U(42), "← Wróć", function()
      if from then film, from, view, win.scroll = from, nil, "series", 0 else view = "browse" end
      load()
    end)
    local pw = math.min(U(300), math.floor(w * 0.3), math.floor((h - U(90)) / 1.5))
    local ph = math.floor(pw * 1.5)
    local x, y = U(24), U(72)
    local p = film.picture and poster(film.id, pw, ph)
    if p then D.target().drawImage(x, y, p[2]) else D.box(x, y, pw, ph, U(10), C.card) end
    x = x + pw + U(28)
    local tw = w - x - U(24)
    if film.series then D.text(x, y + U(8), film.series, C.dim, "m", nil, tw) y = y + U(32) end
    for _, s in ipairs(D.wrap(film.name, tw, "l", 2)) do D.text(x, y + U(14), s, C.white, "l", nil, tw) y = y + U(38) end
    local facts = {}
    if film.year then facts[#facts + 1] = tostring(film.year) end
    if film.seconds > 0 then facts[#facts + 1] = math.floor(film.seconds / 60) .. " min" end
    if film.rating then facts[#facts + 1] = ("ocena %.1f"):format(film.rating) end
    D.text(x, y + U(12), table.concat(facts, "  ·  "), C.dim, "m", nil, tw)
    y = y + U(44)
    if film.at > 10 then
      D.button(x, y, U(230), U(52), "Wznów od " .. D.clock(film.at), function() play(film, film.at) end, "main", "mb")
      D.button(x + U(240), y, U(170), U(52), "Od początku", function() play(film, 0) end)
    else D.button(x, y, U(200), U(52), "Odtwórz", function() play(film, 0) end, "main", "mb") end
    y = y + U(74)
    if problem then D.text(x, y, problem, C.red, "m", nil, tw) y = y + U(32) end
    for _, s in ipairs(D.wrap(film.about or "", tw, "m", math.max(1, math.floor((h - y - U(20)) / U(28))))) do D.text(x, y + U(8), s, C.dim, "m") y = y + U(28) end
  end
  local function drawSeries(w, h)
    D.button(U(14), U(12), U(110), U(42), "← Wróć", function() view, win.scroll = "browse", 0 load() end)
    D.text(U(142), U(33), film.name, C.white, "l", nil, w - U(160))
    if #items == 0 then D.text(w / 2, h / 2, busy and "Ładuję..." or problem or "Brak odcinków", C.dim, "m", "c") end
    D.list(win, U(14), U(68), w - U(28), h - U(78), items, U(54), function(item, x, y, rw, rh)
      D.box(x, y, rw, rh - U(6), U(9), C.card)
      D.text(x + U(16), y + (rh - U(6)) / 2, item.name, item.seen and C.dim or C.white, "m", nil, rw - U(220))
      D.text(x + rw - U(16), y + (rh - U(6)) / 2, item.at > 0 and "od " .. D.clock(item.at) or item.seen and "✓" or math.floor(item.seconds / 60) .. " min", item.at > 0 and C.blue or C.dim, "s", "r")
    end, choose)
  end
  function win.draw(_, w, h)
    if view == "play" and P then return drawPlay(w, h) end
    if view == "browse" then drawBrowse(w, h)
    elseif view == "series" then drawSeries(w, h)
    elseif view == "film" then drawFilm(w, h)
    elseif view == "link" then
      message(w, h, code and code:gsub("(%d%d%d)(%d%d%d)", "%1 %2") or "...", { "Zaloguj się: otwórz Jellyfin na telefonie albo PC,", "Ustawienia → Quick Connect i wpisz ten kod." })
    elseif view == "offline" then message(w, h, "Serwerek na PC nie działa", { "Uruchom go na PC:", "systemctl --user start atm10-desktop" }, "Spróbuj znowu", function() view = "start" load() end)
    else message(w, h, "Łączę z Jellyfinem...", {}) end
  end
  function win.char(_, ch)
    if view == "play" then
      if ch == " " then pause() elseif ch == "+" or ch == "=" then louder(0.25) elseif ch == "-" then louder(-0.25) elseif ch == "f" then again(position(), not P.small) end
      return
    end
    if view ~= "browse" then return end
    if tab ~= "search" then go("search") end
    if #query < 40 then query, typedAt = query .. ch, os.clock() end
  end
  function win.key(_, key)
    if view == "play" then
      if key == keys.left then again(position() - 10) elseif key == keys.right then again(position() + 10)
      elseif key == keys.up then louder(0.25) elseif key == keys.down then louder(-0.25) elseif key == keys.backspace then leave() end
    elseif view == "browse" and tab == "search" then
      if key == keys.backspace then query, typedAt = query:sub(1, -2), os.clock() elseif key == keys.enter then D.keyboard(false) typedAt = 0 end
    elseif key == keys.backspace and view == "film" or view == "series" and key == keys.backspace then view = "browse" load() end
  end
  function win.open() end
  function win.tick()
    if typedAt and os.clock() - typedAt > 0.6 then typedAt, page = nil, 1 load() end
    if view == "link" and os.clock() > nextLink then
      nextLink = os.clock() + 3
      D.ask("/link", {}, function(r, err)
        if err then if err ~= "login" then failed(err) end return end
        if r.linked then D.notify("Zalogowano: " .. tostring(r.user), C.green) view, tab = "start", "resume" load() else code = r.code end
        dirty()
      end)
    end
    if P and win.full and P.show > 0 and P.show < now() then P.show = 0 dirty() end
  end
  local timer
  function win.event(_, ev)
    if ev[1] == "timer" and ev[2] == timer then
      timer = P and os.startTimer(0.05) or nil
      step()
    elseif ev[1] == "desk_film" and not timer then timer = os.startTimer(0.05)
    elseif ev[1] == "speaker_audio_empty" and P then feed() end
  end
  function win.close() stop() forget() end
  win.state = function() return { view = view, tab = tab, items = #items, total = total, code = code, problem = problem, film = film, play = play, leave = leave, pause = pause, again = again, go = go, choose = choose, P = P, position = P and position() } end
  tab = "resume"
  load()
end
return { id = "films", name = "Filmy", icon = "minecraft:item_frame", order = 2, max = true, create = create }
