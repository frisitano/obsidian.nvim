--- Interpret AST values using the caller's scope and shared work budget.
local values = require "obsidian.bases.functions"
local errors = require "obsidian.bases.expression.errors"
local M = {}

function M.field(parts, context)
  local first, value, start = parts[1], context.note, 1
  if context.locals and context.locals[first] ~= nil then
    value, start = context.locals[first], 2
  elseif first == "this" then
    value, start = context.this, 2
  elseif first == "note" then
    start = 2
  elseif first == "file" then
    value, start = context.file, 2
  elseif first == "formula" then
    if #parts ~= 2 then
      errors.fail("unsupported", context.location, "Expected formula.name")
    end
    if not context.formula then
      errors.fail("unsupported", context.location, "Formula references unavailable in this scope")
    end
    return context.formula(parts[2])
  end
  for i = start, #parts do
    value = values.property(value, parts[i])
  end
  if value ~= vim.NIL then
    return value
  end
end

local function evaluate_list_transform(node, receiver, context, evaluate_child, fail)
  if values.kind(receiver) ~= "list" or #node.args ~= (node.name == "reduce" and 2 or 1) then
    fail("type", "Invalid list transformation")
  end
  local saved_locals, acc = context.locals, evaluate_child(node.args[2])
  local out, add = values.builder(context, fail, "list")
  for i, item in ipairs(receiver) do
    context.locals =
      vim.tbl_extend("force", saved_locals or {}, { value = item, index = i - 1, acc = acc == nil and vim.NIL or acc })
    local v = evaluate_child(node.args[1])
    if node.name == "reduce" then
      acc = v
    elseif node.name == "map" then
      add(#out + 1, v == nil and vim.NIL or v)
    elseif values.truth(v) then
      add(#out + 1, item)
    end
  end
  context.locals = saved_locals
  if node.name == "reduce" then
    return values.bound(acc, context, fail)
  end
  return values.bound(out, context, fail)
end

local function evaluate_binary(node, context, evaluate_child, fail)
  local op = node.op
  if op == "&&" then
    return values.truth(evaluate_child(node.left)) and values.truth(evaluate_child(node.right))
  end
  if op == "||" then
    return values.truth(evaluate_child(node.left)) or values.truth(evaluate_child(node.right))
  end
  local left_value, right_value = evaluate_child(node.left), evaluate_child(node.right)
  local left_kind, right_kind = values.kind(left_value), values.kind(right_value)
  if type(left_value) == "table" then
    values.bound(left_value, context, fail)
  end
  if type(right_value) == "table" then
    values.bound(right_value, context, fail)
  end
  if op == "==" then
    return values.equal(left_value, right_value)
  end
  if op == "!=" then
    return not values.equal(left_value, right_value)
  end
  if op == "<" or op == ">" or op == "<=" or op == ">=" then
    if left_kind == "null" or right_kind == "null" then
      return false
    end
    if left_kind ~= right_kind then
      fail("type", "Ordered comparison expects matching types")
    end
    local c = values.compare(left_value, right_value, fail)
    if op == "<" then
      return c < 0
    elseif op == ">" then
      return c > 0
    elseif op == "<=" then
      return c <= 0
    else
      return c >= 0
    end
  end
  if left_kind == "date" and (op == "+" or op == "-") then
    if right_kind == "date" and op == "-" then
      return values.quantity("duration", left_value.timestamp - right_value.timestamp, fail)
    end
    local duration = values.duration(right_value, fail)
    return values.quantity("date", left_value.timestamp + duration.seconds * (op == "-" and -1 or 1), fail)
  end
  if left_kind == "duration" then
    if right_kind == "duration" and (op == "+" or op == "-") then
      return values.quantity("duration", left_value.seconds + right_value.seconds * (op == "-" and -1 or 1), fail)
    end
    if right_kind == "number" and (op == "*" or (op == "/" and right_value ~= 0)) then
      return values.quantity(
        "duration",
        op == "*" and left_value.seconds * right_value or left_value.seconds / right_value,
        fail
      )
    end
  end
  if op == "+" and left_kind == "string" and right_kind == "string" then
    if #left_value + #right_value > 1048576 then
      fail("resource", "String output limit exceeded")
    end
    return left_value .. right_value
  end
  if left_kind ~= "number" or right_kind ~= "number" then
    fail("type", "Arithmetic expects two numbers, or + with two strings")
  end
  if (op == "/" or op == "%") and right_value == 0 then
    fail("type", "Division by zero")
  end
  local result
  if op == "+" then
    result = left_value + right_value
  elseif op == "-" then
    result = left_value - right_value
  elseif op == "*" then
    result = left_value * right_value
  elseif op == "/" then
    result = left_value / right_value
  elseif op == "%" then
    result = left_value - math.modf(left_value / right_value) * right_value
  end
  if not result or result ~= result or math.abs(result) == math.huge then
    fail("type", "Arithmetic outside finite range")
  end
  return result
end

function M.evaluate(node, context)
  context.steps = (context.steps or 0) + 1
  if context.steps > 100000 then
    errors.fail("resource", context.location, "Expression work budget exceeded")
  end
  local function fail(code, message)
    errors.fail(code, context.location, message)
  end
  local function evaluate_child(child)
    if child then
      return M.evaluate(child, context)
    end
  end
  local kind = node.kind
  if kind == "literal" then
    return node.value
  end
  if kind == "field" then
    return M.field(node.parts, context)
  end
  if kind == "access" then
    local key = evaluate_child(node.key)
    if type(key) ~= "string" and (type(key) ~= "number" or key < 0 or key % 1 ~= 0) then
      fail("type", "Expected property name or nonnegative list index")
    end
    return values.property(evaluate_child(node.receiver), key)
  end
  if kind == "list" or kind == "object" then
    local out, add = values.builder(context, fail, kind)
    for i, item in ipairs(node.items) do
      local v = evaluate_child(kind == "list" and item or item.value)
      add(kind == "list" and i or item.key, v == nil and vim.NIL or v)
    end
    return out
  end
  if kind == "call" or kind == "method" then
    if kind == "call" and node.name == "if" then
      if values.truth(evaluate_child(node.args[1])) then
        return evaluate_child(node.args[2])
      end
      return evaluate_child(node.args[3])
    end
    local receiver
    if kind == "method" then
      receiver = evaluate_child(node.receiver)
    end
    if kind == "method" and (node.name == "map" or node.name == "filter" or node.name == "reduce") then
      return evaluate_list_transform(node, receiver, context, evaluate_child, fail)
    end
    local args = {}
    for i, arg in ipairs(node.args) do
      local v = evaluate_child(arg)
      args[i] = v == nil and vim.NIL or v
    end
    if kind == "call" then
      for _, arg in ipairs(args) do
        values.bound(arg, context, fail)
      end
      return values.bound(values.global(node.name, args, context, fail), context, fail)
    end
    values.bound(receiver, context, fail)
    for _, arg in ipairs(args) do
      values.bound(arg, context, fail)
    end
    return values.bound(values.method(receiver, node.name, args, context, fail), context, fail)
  end
  if kind == "unary" then
    local right_value = evaluate_child(node.right)
    if node.op == "!" then
      return not values.truth(right_value)
    end
    if type(right_value) ~= "number" then
      fail("type", "Unary arithmetic expects number")
    end
    return node.op == "-" and -right_value or right_value
  end
  return evaluate_binary(node, context, evaluate_child, fail)
end

return M
