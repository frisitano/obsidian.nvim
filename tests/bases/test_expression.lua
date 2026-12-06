local T = MiniTest.new_set()
local eq = MiniTest.expect.equality
local expression = require "obsidian.bases.expression"
local location = "$.filters[1]"

local function parse(source)
  return expression.parse(source, location)
end

local function evaluate(source, context)
  context = context or { note = {}, location = location }
  return expression.evaluate(parse(source), context)
end

local function parse_error(source, code, message, offset)
  local ok, err = pcall(parse, source)
  eq(false, ok)
  eq({ code = code, location = location, message = message, offset = offset }, err)
end

T["facade preserves the five expression entrypoints"] = function()
  local names = vim.tbl_keys(expression)
  table.sort(names)
  eq({ "evaluate", "fail", "field", "parse", "truth" }, names)
  eq(false, expression.truth(0))
  eq(true, expression.truth {})
  eq("local", expression.field({ "title" }, { note = { title = "note" }, locals = { title = "local" } }))
end

T["precedence and associativity retain their public AST shape"] = function()
  eq({
    kind = "binary",
    op = "+",
    left = { kind = "literal", value = 1 },
    right = {
      kind = "binary",
      op = "*",
      left = { kind = "literal", value = 2 },
      right = { kind = "literal", value = 3 },
    },
  }, parse "1 + 2 * 3")
  eq(5, evaluate "10 - 3 - 2")
  eq(-9, evaluate "-(1 + 2) * 3")
end

T["tokenizer preserves escapes and one-based byte diagnostics"] = function()
  eq("\n\t\r\"'\\", evaluate [['\n\t\r\"\'\\']])
  parse_error([["bad\x"]], "expression", "Unsupported string escape", 6)
  parse_error([["unfinished]], "expression", "Unterminated string", 1)
  parse_error([["é" @]], "expression", "Unsupported token", 6)
  parse_error("1 +", "expression", "Expected literal, field or function", 4)
  parse_error("1e999", "type", "Number outside finite range", 1)
end

T["structured parse errors retain location and exact offsets"] = function()
  parse_error("{x: 1, x: 2}", "expression", "Duplicate object key", 8)
  parse_error("unknown()", "unsupported", "Unsupported function: unknown", 1)
  parse_error("name.unknown()", "unsupported", "Unsupported method: unknown", 6)
  parse_error("if(true)", "expression", "if expects two or three arguments", 1)
  parse_error("[1,]", "expression", "Expected literal, field or function", 4)
end

T["lazy branches and collection locals preserve evaluation scope"] = function()
  eq("safe", evaluate 'if(true, "safe", 1 / 0)')
  eq(false, evaluate "false && (1 / 0)")
  eq(true, evaluate "true || (1 / 0)")
  local context = { note = {}, locals = { outer = 7 }, location = location }
  eq({ 10, 21 }, evaluate("[1, 2].map(value * 10 + index)", context))
  eq({ outer = 7 }, context.locals)
  eq(6, evaluate "[1, 2, 3].reduce(acc + value, 0)")
  eq("nested", evaluate '{name: "nested"}["name"]')
end

T["work budget and runtime errors remain structured"] = function()
  local context = { note = {}, location = location, steps = 100000 }
  local ok, err = pcall(evaluate, "1", context)
  eq(false, ok)
  eq(100001, context.steps)
  eq({ code = "resource", location = location, message = "Expression work budget exceeded" }, err)
  ok, err = pcall(evaluate, "1 / 0")
  eq(false, ok)
  eq({ code = "type", location = location, message = "Division by zero" }, err)
end

T["input token and nesting limits are unchanged"] = function()
  eq(1, evaluate("1" .. string.rep(" ", 16383)))
  parse_error(string.rep(" ", 16385), "expression", "Expected expression of at most 16384 bytes")
  parse_error(string.rep("x ", 2049), "expression", "Expression token limit exceeded", 4098)
  eq(1, evaluate(string.rep("(", 63) .. "1" .. string.rep(")", 63)))
  parse_error(string.rep("(", 64) .. "1" .. string.rep(")", 64), "expression", "Expression nesting limit exceeded", 65)
end

T["user text cannot invoke the Lua compiler"] = function()
  local saved_load, saved_loadstring = load, loadstring
  local function forbidden()
    error "Expression text reached a Lua compiler"
  end
  -- Deliberately trap compiler entrypoints, restoring them even if the assertion fails.
  -- selene: allow(incorrect_standard_library_use)
  load, loadstring = forbidden, forbidden
  local ok, err = pcall(function()
    eq(3, evaluate "1 + 2")
    parse_error("os.execute('anything')", "unsupported", "Unsupported method: execute", 4)
  end)
  load, loadstring = saved_load, saved_loadstring
  assert(ok, err)
end

return T
