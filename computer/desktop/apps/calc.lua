local D = ...
local C, U = D.C, D.U
local ROWS = { { "C", "(", ")", "/" }, { "7", "8", "9", "×" }, { "4", "5", "6", "−" }, { "1", "2", "3", "+" }, { "0", ".", "←", "=" } }
local PLAIN = { ["×"] = "*", ["−"] = "-" }
local function create(win)
  local sum, result = "", nil
  local function press(k)
    k = PLAIN[k] or k
    if k == "C" then sum, result = "", nil
    elseif k == "←" then sum, result = sum:sub(1, -2), nil
    elseif k == "=" then
      local code = sum ~= "" and not sum:find("[^%d%.%+%-%*/%(%)%%%^ ]") and #sum < 200 and not sum:find("%^.*%^") and load("return " .. sum, "=", "t", {})
      local ok, n = pcall(code or error)
      result = ok and type(n) == "number" and (n % 1 == 0 and math.abs(n) < 1e15 and ("%d"):format(n) or ("%.8g"):format(n)) or "błąd"
    elseif #sum < 60 then
      if result and result ~= "błąd" and k:find("[%+%-%*/%^%%]") then sum = result elseif result then sum = "" end
      sum, result = sum .. k, nil
    end
  end
  function win.draw(_, w, h)
    D.box(U(12), U(12), w - U(24), U(96), U(10), C.dark)
    D.text(w - U(28), U(38), sum == "" and "0" or sum, result and C.dim or C.white, result and "m" or "l", "r")
    if result then D.text(w - U(28), U(80), result, C.white, "l", "r", w - U(56)) end
    local y, rh = U(120), (h - U(128)) / #ROWS
    for i, r in ipairs(ROWS) do
      local l = {}
      for k, s in ipairs(r) do l[k] = { s, function() press(s) end, s == "=" and "main" or s == "C" and "warn" or s:find("^%d$") and "plain" or "ghost", 1, "mb" } end
      D.row(U(12), y + (i - 1) * rh, w - U(24), rh - U(8), l)
    end
  end
  function win.char(_, ch) if ch:find("[%d%.%+%-%*/%(%)%%%^]") then press(ch) elseif ch == "=" then press("=") end end
  function win.key(_, key) if key == keys.enter or key == keys.numPadEnter then press("=") elseif key == keys.backspace then press("←") end end
end
return { id = "calc", name = "Kalkulator", icon = "minecraft:comparator", order = 6, w = 330, h = 470, create = create }
