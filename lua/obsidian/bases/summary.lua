local expression = require "obsidian.bases.expression"
local values = require "obsidian.bases.functions"
local M = {}

function M.evaluate(name, items, custom, now)
  local function fail(code, message)
    expression.fail(code, "summaries." .. tostring(name), message)
  end
  local env = {
    note = {},
    this = {},
    file = {},
    locals = { values = items },
    now = now,
    location = "summaries." .. tostring(name),
  }
  if custom[name] then
    return expression.evaluate(custom[name], env)
  end
  local numeric, filled, checked = {}, 0, 0
  for _, v in ipairs(items) do
    if not values.method(v, "isEmpty", {}, env, fail) then
      filled = filled + 1
    end
    if v == true then
      checked = checked + 1
    end
    if values.kind(v) == "number" then
      numeric[#numeric + 1] = v
    end
  end
  if name == "Empty" then
    return #items - filled
  end
  if name == "Filled" then
    return filled
  end
  if name == "Checked" then
    return checked
  end
  if name == "Unchecked" then
    local n = 0
    for _, v in ipairs(items) do
      if v == false then
        n = n + 1
      end
    end
    return n
  end
  if name == "Unique" then
    return #values.method(items, "unique", {}, env, fail)
  end
  local methods = { Average = "mean", Sum = "sum", Min = "min", Max = "max", Median = "median", Stddev = "stddev" }
  if methods[name] then
    return values.method(numeric, methods[name], {}, env, fail)
  end
  if name == "Range" then
    if #numeric == 0 then
      return nil
    end
    return values.finite(
      values.method(numeric, "max", {}, env, fail) - values.method(numeric, "min", {}, env, fail),
      fail
    )
  end
  if name == "Earliest" or name == "Latest" then
    local best
    for _, v in ipairs(items) do
      if
        values.kind(v) == "date"
        and (
          not best
          or (name == "Earliest" and v.timestamp < best.timestamp or name == "Latest" and v.timestamp > best.timestamp)
        )
      then
        best = v
      end
    end
    return best
  end
  fail("unsupported", "Unknown summary")
end
return M
