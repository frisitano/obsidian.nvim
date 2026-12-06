--- Explicit value operations for Bases. No Lua/JS evaluation or user callables.
local M = {}
local markers = { date = {}, duration = {}, link = {}, file = {}, object = { __jsontype = "object" } }
local file_records = setmetatable({}, { __mode = "k" })
local marker_kinds = {}
for kind, marker in pairs(markers) do
  marker_kinds[marker] = kind
end
function M.typed(kind, record)
  if kind ~= "object" then
    record._bases_type = kind
  end
  return setmetatable(record, markers[kind])
end

M.globals = {
  ["if"] = true,
  list = true,
  number = true,
  date = true,
  duration = true,
  now = true,
  today = true,
  min = true,
  max = true,
  link = true,
  file = true,
  escapeHTML = true,
}
M.methods = {}
for name in
  ("isTruthy isType toString isEmpty contains containsAll containsAny startsWith endsWith lower upper trim title replace repeat reverse slice split abs ceil floor round toFixed join flat unique sort map filter reduce sum mean min max median stddev keys values inFolder hasTag hasLink hasProperty asLink asFile linksTo date format time"):gmatch "%S+"
do
  M.methods[name] = true
end

function M.file(record, row)
  M.typed("file", record)
  file_records[record] = row
  return record
end

function M.kind(v)
  if v == nil or v == vim.NIL then
    return "null"
  end
  if type(v) == "table" then
    local kind = marker_kinds[getmetatable(v)]
    if kind then
      return kind
    end
    return vim.islist(v) and "list" or "object"
  end
  return type(v)
end

function M.truth(v)
  return M.kind(v) ~= "null" and v ~= false and v ~= "" and v ~= 0
end

local function json_bytes(value, memo, visiting, depth)
  if depth > 64 then
    return 1048577
  end
  if type(value) == "string" then
    local bytes = #value + 2
    for c in value:gmatch '[%z\1-\31\\"]' do
      bytes = bytes + ((c == '"' or c == "\\" or c:match "[\b\f\n\r\t]") and 1 or 5)
    end
    return bytes
  end
  if type(value) ~= "table" then
    return #vim.json.encode(value)
  end
  if memo[value] then
    return memo[value]
  end
  if visiting[value] then
    return 1048577
  end
  visiting[value] = true
  local bytes, list = 2, vim.islist(value)
  for key, item in pairs(value) do
    bytes = bytes + json_bytes(item, memo, visiting, depth + 1) + 1
    if not list then
      bytes = bytes + json_bytes(tostring(key), memo, visiting, depth + 1) + 1
    end
    if bytes > 1048576 then
      break
    end
  end
  visiting[value] = nil
  memo[value] = bytes
  return bytes
end

function M.text(v, fail, max_bytes)
  local k = M.kind(v)
  if k == "null" then
    return ""
  end
  if k == "duration" then
    return tostring(v.seconds) .. "s"
  end
  if k == "date" then
    return os.date("!%Y-%m-%dT%H:%M:%SZ", v.timestamp)
  end
  if k == "link" or k == "file" then
    return v.display or (v.path .. (v.fragment and "#" .. v.fragment or ""))
  end
  if k == "list" or k == "object" then
    if json_bytes(v, {}, {}, 0) > (max_bytes or 1048576) then
      if fail then
        fail("resource", "Serialized value limit exceeded")
      end
      return "[value exceeds display limit]"
    end
    return vim.json.encode(v)
  end
  return tostring(v)
end

function M.finite(n, fail)
  if type(n) ~= "number" or n ~= n or math.abs(n) == math.huge then
    fail("type", "Numeric result outside finite range")
  end
  return n
end

-- Measure expanded value shape, memoizing shared subtrees so an AST-created DAG
-- cannot hide exponentially large output behind a small number of references.
local function primitive_size(value, fail)
  local kind = type(value)
  if kind == "number" then
    M.finite(value, fail)
  end
  if kind == "function" or kind == "thread" or (kind == "userdata" and value ~= vim.NIL) then
    fail("type", "Non-data value is unsupported")
  end
  local bytes = kind == "string" and #value or 0
  if bytes > 1048576 then
    fail("resource", "Value string limit exceeded")
  end
  return 1, bytes, 0
end

function M.measure(value, env, fail)
  if type(value) ~= "table" then
    return primitive_size(value, fail)
  end
  if M.kind(value) == "file" then
    return 1, #value.path, 0
  end
  env.measured = env.measured or {}
  local visiting = {}
  local function size(v, depth)
    if depth > 64 then
      fail("resource", "Value nesting limit exceeded")
    end
    if type(v) ~= "table" then
      return primitive_size(v, fail)
    end
    if M.kind(v) == "file" then
      return 1, #v.path, 0
    end
    local cached = env.measured[v]
    if cached then
      if depth + cached[3] > 64 then
        fail("resource", "Value nesting limit exceeded")
      end
      return cached[1], cached[2], cached[3]
    end
    if visiting[v] then
      fail("resource", "Cyclic values are unsupported")
    end
    visiting[v] = true
    local nodes, bytes, height = 1, 0, 0
    for key, item in pairs(v) do
      env.steps = (env.steps or 0) + 1
      if env.steps > 100000 then
        fail("resource", "Value traversal budget exceeded")
      end
      local n, b, h = size(item, depth + 1)
      nodes, bytes, height = nodes + n, bytes + b + (type(key) == "string" and #key or 0), math.max(height, h + 1)
      if nodes > 100000 or bytes > 1048576 then
        fail("resource", "Expanded value limit exceeded")
      end
    end
    visiting[v] = nil
    env.measured[v] = { nodes, bytes, height }
    return nodes, bytes, height
  end
  return size(value, 0)
end

function M.bound(value, env, fail)
  M.measure(value, env, fail)
  return value
end

-- Check each addition before accumulating a materialized list/object. This also
-- records subtree height, so cached shapes cannot bypass the depth invariant.
function M.builder(env, fail, kind)
  local out = kind == "object" and M.typed("object", {}) or {}
  local nodes, bytes, height = 1, 0, 0
  env.measured = env.measured or {}
  local function add(key, value)
    local n, b, h = M.measure(value, env, fail)
    nodes, bytes, height = nodes + n, bytes + b + (type(key) == "string" and #key or 0), math.max(height, h + 1)
    if nodes > 100000 or bytes > 1048576 or height > 64 then
      fail("resource", "Expanded value limit exceeded")
    end
    out[key] = value
    env.measured[out] = { nodes, bytes, height }
  end
  return out, add
end

function M.copy(value, budget, fail, depth)
  depth = depth or 0
  if depth > 64 then
    fail("resource", "Projection nesting limit exceeded")
  end
  budget = budget or { nodes = 0, bytes = 0 }
  budget.nodes = budget.nodes + 1
  budget.bytes = budget.bytes + (type(value) == "string" and #value or 0)
  if budget.nodes > 1000000 or budget.bytes > 16777216 then
    fail("resource", "Query projection budget exceeded")
  end
  if type(value) ~= "table" then
    return value
  end
  local out = {}
  for key, item in pairs(value) do
    budget.bytes = budget.bytes + (type(key) == "string" and #key or 0)
    out[key] = M.copy(item, budget, fail, depth + 1)
  end
  local kind = M.kind(value)
  if markers[kind] then
    M.typed(kind, out)
  end
  if kind == "file" then
    out.links = M.copy(M.property(value, "links") or {}, budget, fail, depth + 1)
  end
  return out
end

function M.equal(a, b)
  local k = M.kind(a)
  if k ~= M.kind(b) then
    return false
  end
  if k == "null" then
    return true
  end
  if k == "date" then
    return a.timestamp == b.timestamp
  end
  if k == "duration" then
    return a.seconds == b.seconds
  end
  if k == "link" or k == "file" then
    return a.path == b.path
  end
  if type(a) ~= "table" then
    return a == b
  end
  return vim.deep_equal(a, b)
end

local ranks = { null = 0, boolean = 1, number = 2, date = 3, duration = 4, string = 5, link = 6, file = 7 }
function M.key(value)
  local kind = M.kind(value)
  if kind == "date" then
    return kind .. ":" .. string.format("%.17g", value.timestamp)
  end
  if kind == "duration" then
    return kind .. ":" .. string.format("%.17g", value.seconds)
  end
  if kind == "number" then
    return kind .. ":" .. string.format("%.17g", value == 0 and 0 or value)
  end
  if kind == "link" or kind == "file" then
    return kind .. ":" .. value.path
  end
  return kind .. ":" .. M.text(value)
end

function M.compare(a, b, fail)
  local ka, kb = M.kind(a), M.kind(b)
  local ra, rb = ranks[ka], ranks[kb]
  if not ra or not rb then
    fail("unsupported", "Cannot order lists or objects")
  end
  if ra ~= rb then
    return ra < rb and -1 or 1
  end
  if M.equal(a, b) then
    return 0
  end
  if ka == "boolean" then
    return a == false and -1 or 1
  end
  if ka == "date" then
    a, b = a.timestamp, b.timestamp
  end
  if ka == "duration" then
    a, b = a.seconds, b.seconds
  end
  if ka == "link" or ka == "file" then
    a, b = a.path, b.path
  end
  return a < b and -1 or 1
end

---@return number
local function number(v, fail)
  local k = M.kind(v)
  if k == "date" then
    return v.timestamp * 1000
  end
  if k == "boolean" then
    return v and 1 or 0
  end
  local n = (k == "number" or k == "string") and tonumber(v) or nil
  if not n or n ~= n or math.abs(n) == math.huge then
    fail("type", "Expected a finite number")
  end
  ---@cast n number
  return n
end

local function integer(v, fail, lower, upper)
  local n = number(v, fail)
  if n % 1 ~= 0 or n < lower or n > upper then
    fail("type", "Integer outside supported range")
  end
  return n
end

local function date(v, fail)
  if M.kind(v) == "date" then
    return v
  end
  if type(v) ~= "string" then
    fail("type", "date() expects ISO date text")
  end
  local y, m, d, rest = v:match "^(%d%d%d%d)%-(%d%d)%-(%d%d)(.*)$"
  if not y then
    fail("type", "Expected YYYY-MM-DD with optional ISO time and offset")
  end
  local h, minute, second, fraction, zone = "00", "00", "00", "", ""
  if rest ~= "" then
    h, minute, second, fraction, zone = rest:match "^[T ](%d%d):(%d%d):(%d%d)(%.?%d*)(.*)$"
    if not h then
      fail("type", "Expected HH:mm:ss time")
    end
  end
  local function digits(text)
    return math.floor(assert(tonumber(text), "Date capture must be numeric"))
  end
  if fraction == "." then
    fail("type", "Expected fractional seconds after decimal point")
  end
  local year, month, day, hour, minutes, seconds =
    digits(y), digits(m), digits(d), digits(h), digits(minute), digits(second)
  local leap = year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0)
  local days = { 31, leap and 29 or 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
  if year < 1 or not days[month] or day < 1 or day > days[month] or hour > 23 or minutes > 59 or seconds > 59 then
    fail("type", "Invalid calendar date/time")
  end
  ---@type number
  local stamp
  if zone == "" then
    stamp = os.time { year = year, month = month, day = day, hour = hour, min = minutes, sec = seconds, isdst = nil }
    local checked = os.date("*t", stamp)
    if checked.hour ~= hour or checked.min ~= minutes then
      fail("type", "Nonexistent local time")
    end
  else
    if zone == nil then
      error "Date timezone capture must exist"
    end
    local zh, zm = zone:match "^([+-]%d%d):?(%d%d)$"
    if zone ~= "Z" and (not zh or math.abs(digits(zh)) > 23 or digits(zm) > 59) then
      fail("type", "Invalid ISO timezone")
    end
    -- Gregorian civil days to Unix time; explicit offsets do not depend on DST.
    local yy = year - (month <= 2 and 1 or 0)
    local era = math.floor(yy / 400)
    local yr = yy - era * 400
    local doy = math.floor((153 * (month + (month > 2 and -3 or 9)) + 2) / 5) + day - 1
    stamp = (era * 146097 + yr * 365 + math.floor(yr / 4) - math.floor(yr / 100) + doy - 719468) * 86400
      + hour * 3600
      + minutes * 60
      + seconds
    if zh then
      stamp = stamp - (math.abs(digits(zh)) * 3600 + digits(zm) * 60) * (zh:sub(1, 1) == "-" and -1 or 1)
    end
  end
  return M.quantity("date", stamp + (tonumber(fraction) or 0), fail)
end

local units = {
  s = 1,
  second = 1,
  seconds = 1,
  m = 60,
  minute = 60,
  minutes = 60,
  h = 3600,
  hour = 3600,
  hours = 3600,
  d = 86400,
  day = 86400,
  days = 86400,
  w = 604800,
  week = 604800,
  weeks = 604800,
}
function M.quantity(kind, n, fail)
  if type(n) ~= "number" or n ~= n or math.abs(n) == math.huge then
    fail("type", "Non-finite date/duration")
  end
  if kind == "date" and (n < -62135596800 or n >= 253402300800) then
    fail("type", "Date outside years 1–9999")
  end
  return M.typed(kind, { [kind == "date" and "timestamp" or "seconds"] = n })
end

function M.duration(v, fail)
  if M.kind(v) == "duration" then
    return v
  end
  if type(v) ~= "string" then
    fail("type", "duration() expects text")
  end
  local n, unit = v:match "^%s*([+-]?%d+%.?%d*)%s*(%a+)%s*$"
  if not n or not units[unit] then
    fail("unsupported", "Use a fixed duration in seconds/minutes/hours/days/weeks; calendar months/years are deferred")
  end
  return M.quantity(
    "duration",
    assert(tonumber(n), "Duration capture must be numeric") * assert(units[unit], "Duration unit must exist"),
    fail
  )
end

function M.property(v, key)
  local k = M.kind(v)
  if key == "length" and k == "string" then
    return vim.fn.strchars(v)
  end
  if key == "length" and k == "list" then
    return #v
  end
  if k == "file" and key == "links" then
    local row = file_records[v]
    if row then
      local links = {}
      for i, link in ipairs(row.links_out or {}) do
        links[i] = link.target
      end
      return links
    end
  end
  if k == "date" then
    local fields = { year = "year", month = "month", day = "day", hour = "hour", minute = "min", second = "sec" }
    if key == "millisecond" then
      return math.floor((v.timestamp % 1) * 1000)
    end
    if fields[key] then
      return os.date("*t", math.floor(v.timestamp))[fields[key]]
    end
  end
  if type(v) ~= "table" then
    return nil
  end
  if k == "list" and type(key) == "number" then
    return rawget(v, key + 1)
  end
  local value = rawget(v, key)
  if value ~= vim.NIL then
    return value
  end
end

local function path(v)
  local s = type(v) == "table" and v.path or v
  if type(s) ~= "string" then
    return nil
  end
  s = s:gsub("^%[%[", ""):gsub("%]%]$", ""):match "^[^|#]+" or ""
  return s:gsub("%.md$", "")
end

local global_arity = {
  number = { 1, 1 },
  list = { 1, 1 },
  date = { 1, 1 },
  duration = { 1, 1 },
  now = { 0, 0 },
  today = { 0, 0 },
  min = { 1, 1000 },
  max = { 1, 1000 },
  link = { 1, 2 },
  file = { 1, 1 },
  escapeHTML = { 1, 1 },
}

local function replace_literal(text, pattern, replacement, env, fail)
  if pattern == "" then
    fail("unsupported", "Empty replacement pattern is deferred")
  end
  local growth = #replacement - #pattern
  if growth > 0 then
    local start, count = 1, 0
    while true do
      local found = text:find(pattern, start, true)
      if not found then
        break
      end
      count, start = count + 1, found + #pattern
      env.steps = (env.steps or 0) + 1
      if env.steps > 100000 or #text + count * growth > 1048576 then
        fail("resource", "Replacement output/work limit exceeded")
      end
    end
  end
  return (text:gsub(vim.pesc(pattern), function()
    return replacement
  end))
end

function M.global(name, args, env, fail)
  local a = args[1]
  local bounds = global_arity[name]
  if not bounds or #args < bounds[1] or #args > bounds[2] then
    fail("type", "Wrong arity for " .. name)
  end
  if name == "number" then
    return number(a, fail)
  end
  if name == "list" then
    return M.kind(a) == "list" and a or { a == nil and vim.NIL or a }
  end
  if name == "date" then
    return date(a, fail)
  end
  if name == "duration" then
    return M.duration(a, fail)
  end
  if name == "now" then
    return M.quantity("date", env.now, fail)
  end
  if name == "today" then
    local t = os.date("*t", env.now)
    t.hour, t.min, t.sec, t.isdst = 0, 0, 0, nil
    return M.quantity("date", os.time(t), fail)
  end
  if name == "min" or name == "max" then
    if #args == 0 then
      fail("type", name .. " needs at least one number")
    end
    local result = number(a, fail)
    for i = 2, #args do
      result = math[name](result, number(args[i], fail))
    end
    return result
  end
  if name == "link" then
    if not path(a) then
      fail("type", "link() expects a path")
    end
    local raw = type(a) == "table" and a.path or a
    local fragment = type(a) == "table" and a.fragment or nil
    if fragment ~= nil and type(fragment) ~= "string" then
      fail("type", "Link fragment must be text")
    end
    raw = raw:gsub("^%[%[", ""):gsub("%]%]$", "")
    fragment = fragment or raw:match "#([^|]+)"
    local display = args[2] and M.text(args[2], fail) or (M.kind(a) == "link" and a.display) or raw:match "|(.*)$"
    return M.typed("link", { path = path(a), fragment = fragment, display = display })
  end
  if name == "file" then
    local wanted = path(a)
    if not wanted then
      fail("type", "file() expects a path or link")
    end
    if not env.resolve_file then
      fail("unsupported", "File lookup is unavailable in summary scope")
    end
    return env.resolve_file(wanted)
  end
  if name == "escapeHTML" then
    local text = M.text(a, fail)
    for _, pair in ipairs { { "&", "&amp;" }, { "<", "&lt;" }, { ">", "&gt;" }, { '"', "&quot;" }, { "'", "&#39;" } } do
      text = replace_literal(text, pair[1], pair[2], env, fail)
    end
    return text
  end
  fail("unsupported", "Unsupported function: " .. name)
end

local zero_arity = { 0, 0 }
local method_arity = {
  isType = { 1, 1 },
  contains = { 1, 1 },
  containsAll = { 1, 1000 },
  containsAny = { 1, 1000 },
  startsWith = { 1, 1 },
  endsWith = { 1, 1 },
  replace = { 2, 2 },
  ["repeat"] = { 1, 1 },
  slice = { 1, 2 },
  split = { 1, 2 },
  round = { 0, 1 },
  toFixed = { 0, 1 },
  join = { 1, 1 },
  inFolder = { 1, 1 },
  hasTag = { 1, 1000 },
  hasLink = { 1, 1 },
  hasProperty = { 1, 1 },
  asLink = { 0, 1 },
  linksTo = { 1, 1 },
  format = { 1, 1 },
}

function M.method(v, name, args, env, fail)
  local k, a = M.kind(v), args[1]
  local bounds = method_arity[name] or zero_arity
  if #args < bounds[1] or #args > bounds[2] then
    fail("type", "Wrong arity for " .. name)
  end
  if k == "list" then
    env.steps = (env.steps or 0) + (name == "unique" and #v * #v or #v)
    if env.steps > 100000 then
      fail("resource", "Collection work budget exceeded")
    end
  end
  if name == "isTruthy" then
    return M.truth(v)
  end
  if name == "isType" then
    return k == a
  end
  if name == "toString" then
    return M.text(v, fail)
  end
  if name == "isEmpty" then
    return k == "null" or v == "" or (k == "list" or k == "object") and next(v) == nil
  end
  if name == "contains" then
    if k == "string" and type(a) == "string" then
      return v:find(a, 1, true) ~= nil
    end
    if k == "list" then
      for _, x in ipairs(v) do
        if M.equal(x, a) then
          return true
        end
      end
      return false
    end
  elseif name == "containsAll" or name == "containsAny" then
    local any = name == "containsAny"
    for _, x in ipairs(args) do
      if M.method(v, "contains", { x }, env, fail) == any then
        return any
      end
    end
    return not any
  elseif k == "string" then
    if name == "lower" then
      return vim.fn.tolower(v)
    end
    if name == "upper" then
      return vim.fn.toupper(v)
    end
    if name == "trim" then
      return vim.trim(v)
    end
    if name == "title" then
      return (v:gsub("(%a)([%w']*)", function(first, tail)
        return first:upper() .. tail:lower()
      end))
    end
    if name == "startsWith" and type(a) == "string" then
      return v:sub(1, #a) == a
    end
    if name == "endsWith" and type(a) == "string" then
      return a == "" or v:sub(-#a) == a
    end
    if name == "replace" and type(a) == "string" and type(args[2]) == "string" then
      return replace_literal(v, a, args[2], env, fail)
    end
    if name == "repeat" then
      local n = integer(a, fail, 0, 10000)
      if #v * n > 1048576 then
        fail("resource", "String output limit exceeded")
      end
      return v:rep(n)
    end
    if name == "split" and type(a) == "string" then
      local limit = args[2] ~= nil and integer(args[2], fail, 0, 100000) or math.huge
      local out, add = M.builder(env, fail, "list")
      if limit == 0 then
        return out
      end
      if a == "" then
        local count = math.min(vim.fn.strchars(v), limit)
        if count > 100000 then
          fail("resource", "Split item limit exceeded")
        end
        for i = 0, count - 1 do
          add(#out + 1, vim.fn.strcharpart(v, i, 1))
        end
      else
        local start = 1
        while #out < limit do
          local found = v:find(a, start, true)
          add(#out + 1, found and v:sub(start, found - 1) or v:sub(start))
          if not found then
            break
          end
          start = found + #a
        end
      end
      return out
    end
  elseif k == "number" then
    if name == "abs" or name == "floor" or name == "ceil" then
      return math[name](v)
    end
    if name == "round" or name == "toFixed" then
      local digits = integer(a or 0, fail, 0, 20)
      local scale = 10 ^ digits
      local rounded = math.floor(v * scale + 0.5) / scale
      if name == "toFixed" and v < 0 then
        rounded = -math.floor(-v * scale + 0.5) / scale
      end
      if rounded ~= rounded or math.abs(rounded) == math.huge then
        fail("type", "Rounding outside finite range")
      end
      if name == "round" then
        return rounded
      end
      return string.format("%." .. digits .. "f", rounded)
    end
  elseif k == "date" then
    if name == "format" and type(a) == "string" then
      return require("obsidian.date").format(math.floor(v.timestamp), a)
    end
    if name == "time" then
      return os.date("%H:%M:%S", math.floor(v.timestamp))
    end
    if name == "date" then
      return date(os.date("%Y-%m-%d", math.floor(v.timestamp)), fail)
    end
  elseif k == "file" then
    if name == "inFolder" and type(a) == "string" then
      if a:match "^/" or a:match "%.%." then
        fail("type", "Expected relative folder without '..'")
      end
      a = a:gsub("/+$", "")
      return a == "" or v.folder == a or v.folder:sub(1, #a + 1) == a .. "/"
    end
    if name == "hasProperty" and type(a) == "string" then
      return rawget(v.properties or {}, a) ~= nil
    end
    if name == "hasTag" then
      for _, tag in ipairs(args) do
        if type(tag) ~= "string" then
          fail("type", "hasTag expects tag names")
        end
        tag = tag:gsub("^#", ""):lower()
        for _, existing in ipairs(v.tags or {}) do
          if existing == tag or existing:sub(1, #tag + 1) == tag .. "/" then
            return true
          end
        end
      end
      return false
    end
    if name == "hasLink" then
      local target = path(a)
      if not target then
        fail("type", "hasLink expects a file/path")
      end
      for _, target_link in ipairs(M.property(v, "links") or {}) do
        if path(target_link) == target then
          return true
        end
      end
      return false
    end
    if name == "asLink" then
      return M.typed("link", { path = path(v.path), display = a and M.text(a, fail) or v.name })
    end
  elseif k == "link" then
    if name == "asFile" then
      if not env.resolve_file then
        fail("unsupported", "File lookup is unavailable in summary scope")
      end
      return env.resolve_file(v.path)
    end
    if name == "linksTo" then
      if not env.resolve_file then
        fail("unsupported", "File lookup is unavailable in summary scope")
      end
      local linked = env.resolve_file(v.path)
      return linked ~= nil and M.method(linked, "hasLink", args, env, fail)
    end
  elseif k == "object" and (name == "keys" or name == "values") then
    local keys, out = {}, {}
    for key in pairs(v) do
      keys[#keys + 1] = key
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
      out[#out + 1] = name == "keys" and key or v[key]
    end
    return out
  end
  if (k == "list" or k == "string") and name == "slice" then
    local length = k == "list" and #v or vim.fn.strchars(v)
    local first = integer(a, fail, -1000000, 1000000)
    local last = args[2] ~= nil and integer(args[2], fail, -1000000, 1000000) or length
    first = math.max(0, math.min(length, first < 0 and length + first or first))
    last = math.max(first, math.min(length, last < 0 and length + last or last))
    if k == "string" then
      return vim.fn.strcharpart(v, first, last - first)
    end
    local out = {}
    for i = first + 1, last do
      out[#out + 1] = v[i]
    end
    return out
  end
  if (k == "list" or k == "string") and name == "reverse" then
    local out = {}
    local n = k == "list" and #v or vim.fn.strchars(v)
    if n > 100000 then
      fail("resource", "Reverse item limit exceeded")
    end
    for i = n, 1, -1 do
      out[#out + 1] = k == "list" and v[i] or vim.fn.strcharpart(v, i - 1, 1)
    end
    return k == "list" and out or table.concat(out)
  end
  if k == "list" then
    if name == "join" then
      if type(a) ~= "string" then
        fail("type", "join expects separator text")
      end
      local out, length = {}, 0
      for i, x in ipairs(v) do
        local separator = i > 1 and #a or 0
        local remaining = 1048576 - length - separator
        if remaining < 0 then
          fail("resource", "String output limit exceeded")
        end
        local text = M.text(x, fail, remaining)
        if #text > remaining then
          fail("resource", "String output limit exceeded")
        end
        length = length + separator + #text
        out[i] = text
      end
      return table.concat(out, a)
    end
    if name == "unique" then
      local out = {}
      for _, x in ipairs(v) do
        if not M.method(out, "contains", { x }, env, fail) then
          out[#out + 1] = x
        end
      end
      return out
    end
    if name == "flat" then
      local out = {}
      local function append(items, depth)
        if depth > 32 then
          fail("resource", "List nesting limit exceeded")
        end
        for _, x in ipairs(items) do
          env.steps = (env.steps or 0) + 1
          if env.steps > 100000 then
            fail("resource", "Collection work budget exceeded")
          end
          if M.kind(x) == "list" then
            append(x, depth + 1)
          else
            out[#out + 1] = x
          end
        end
      end
      append(v, 0)
      return out
    end
    if name == "sort" then
      local out = vim.list_slice(v)
      table.sort(out, function(x, y)
        return M.compare(x, y, fail) < 0
      end)
      return out
    end
    if name == "sum" or name == "mean" or name == "min" or name == "max" or name == "median" or name == "stddev" then
      if #v == 0 then
        return name == "sum" and 0 or nil
      end
      local numbers = {}
      for i, x in ipairs(v) do
        numbers[i] = number(x, fail)
      end
      if name == "min" or name == "max" then
        local result = numbers[1] or 0
        for i = 2, #numbers do
          result = name == "min" and math.min(result, numbers[i]) or math.max(result, numbers[i])
        end
        return result
      end
      if name == "median" then
        table.sort(numbers)
        return M.finite(numbers[math.floor((#v + 1) / 2)] / 2 + numbers[math.ceil((#v + 1) / 2)] / 2, fail)
      end
      local sum = 0.0
      for _, x in ipairs(numbers) do
        sum = M.finite(sum + (name == "sum" and x or x / #v), fail)
      end
      if name == "sum" or name == "mean" then
        return sum
      end
      local variance = 0.0
      for _, x in ipairs(numbers) do
        variance = M.finite(variance + (x - sum) ^ 2 / #v, fail)
      end
      return M.finite(math.sqrt(variance), fail)
    end
  end
  fail("type", "Unsupported receiver/arguments for " .. k .. "." .. name)
end

return M
