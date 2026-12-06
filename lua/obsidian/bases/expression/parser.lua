--- Pratt parser: tokens become data-only AST nodes, never executable Lua.
local values = require "obsidian.bases.functions"
local errors = require "obsidian.bases.expression.errors"
local precedence = require "obsidian.bases.expression.operators"
local tokenizer = require "obsidian.bases.expression.tokenizer"
local M = {}

function M.parse(source, location)
  local tokens = tokenizer.tokenize(source, location)
  local index, depth = 1, 0
  local function peek()
    return tokens[index] or { kind = "end", offset = #source + 1 }
  end
  local function consume(kind)
    local token = peek()
    if kind and token.kind ~= kind then
      errors.fail("expression", location, "Expected " .. kind, token.offset)
    end
    index = index + 1
    return token
  end
  ---@type fun(minimum: integer): table
  local parse_expression
  local function parse_arguments()
    consume "("
    local args = {}
    if peek().kind ~= ")" then
      args[1] = parse_expression(1)
      while peek().kind == "," do
        consume ","
        args[#args + 1] = parse_expression(1)
      end
    end
    consume ")"
    return args
  end
  parse_expression = function(minimum_precedence)
    depth = depth + 1
    if depth > 64 then
      errors.fail("expression", location, "Expression nesting limit exceeded", peek().offset)
    end
    local token, node = consume(), nil
    if token.kind == "literal" then
      node = { kind = "literal", value = token.value }
    elseif token.kind == "!" or token.kind == "-" or token.kind == "+" then
      node = { kind = "unary", op = token.kind, right = parse_expression(6) }
    elseif token.kind == "(" then
      node = parse_expression(1)
      consume ")"
    elseif token.kind == "[" then
      local items = {}
      if peek().kind ~= "]" then
        items[1] = parse_expression(1)
        while peek().kind == "," do
          consume ","
          items[#items + 1] = parse_expression(1)
        end
      end
      consume "]"
      node = { kind = "list", items = items }
    elseif token.kind == "{" then
      local items, seen = {}, {}
      while peek().kind ~= "}" do
        local key = consume()
        if (key.kind ~= "word" and key.kind ~= "literal") or type(key.value) ~= "string" then
          errors.fail("expression", location, "Expected object key", key.offset)
        end
        if seen[key.value] then
          errors.fail("expression", location, "Duplicate object key", key.offset)
        end
        seen[key.value] = true
        consume ":"
        items[#items + 1] = { key = key.value, value = parse_expression(1) }
        if peek().kind ~= "," then
          break
        end
        consume ","
      end
      consume "}"
      node = { kind = "object", items = items }
    elseif token.kind == "word" then
      local name = token.value
      if name == "true" or name == "false" or name == "null" then
        node = { kind = "literal", value = name == "true" }
        if name == "null" then
          node.value = nil
        end
      elseif peek().kind == "(" then
        if not values.globals[name] then
          errors.fail("unsupported", location, "Unsupported function: " .. name, token.offset)
        end
        local args = parse_arguments()
        if name == "if" and (#args < 2 or #args > 3) then
          errors.fail("expression", location, "if expects two or three arguments", token.offset)
        end
        node = { kind = "call", name = name, args = args }
      else
        node = { kind = "field", parts = { name } }
      end
    else
      errors.fail("expression", location, "Expected literal, field or function", token.offset)
    end
    ---@cast node table
    while peek().kind == "." or peek().kind == "[" do
      if peek().kind == "." then
        consume "."
        local member = consume "word"
        if peek().kind == "(" then
          if not values.methods[member.value] then
            errors.fail("unsupported", location, "Unsupported method: " .. member.value, member.offset)
          end
          node = { kind = "method", receiver = node, name = member.value, args = parse_arguments() }
        elseif node.kind == "field" then
          node.parts[#node.parts + 1] = member.value
        else
          node = { kind = "access", receiver = node, key = { kind = "literal", value = member.value } }
        end
      else
        consume "["
        local key = parse_expression(1)
        consume "]"
        node = { kind = "access", receiver = node, key = key }
      end
    end
    while (precedence[peek().kind] or 0) >= minimum_precedence do
      local op = consume().kind
      node = { kind = "binary", op = op, left = node, right = parse_expression(precedence[op] + 1) }
    end
    depth = depth - 1
    return node
  end
  local root = parse_expression(1)
  consume "end"
  return root
end

return M
