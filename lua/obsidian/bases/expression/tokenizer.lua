--- Convert bounded user text to tokens with one-based byte offsets.
local errors = require "obsidian.bases.expression.errors"
local precedence = require "obsidian.bases.expression.operators"
local M = {}

function M.tokenize(source, location)
  if type(source) ~= "string" or #source > 16384 then
    errors.fail("expression", location, "Expected expression of at most 16384 bytes")
  end
  local tokens, position = {}, 1
  while position <= #source do
    local character, start_offset = source:sub(position, position), position
    if character:match "%s" then
      position = position + 1
    elseif character == '"' or character == "'" then
      local quote, chars = character, {}
      position = position + 1
      while position <= #source and source:sub(position, position) ~= quote do
        character = source:sub(position, position)
        if character == "\\" then
          position = position + 1
          character = ({ n = "\n", t = "\t", r = "\r", ['"'] = '"', ["'"] = "'", ["\\"] = "\\" })[source:sub(
            position,
            position
          )]
          if not character then
            errors.fail("expression", location, "Unsupported string escape", position)
          end
        end
        chars[#chars + 1] = character
        position = position + 1
      end
      if position > #source then
        errors.fail("expression", location, "Unterminated string", start_offset)
      end
      position = position + 1
      tokens[#tokens + 1] = { kind = "literal", value = table.concat(chars), offset = start_offset }
    else
      local tail = source:sub(position)
      local identifier = tail:match "^[%a_][%w_]*"
      local number_literal = tail:match "^%d+%.?%d*[eE][+-]?%d+" or tail:match "^%d+%.?%d*"
      local operator = tail:sub(1, 2)
      if identifier then
        tokens[#tokens + 1] = { kind = "word", value = identifier, offset = start_offset }
        position = position + #identifier
      elseif number_literal then
        local number_value = tonumber(number_literal)
        if not number_value or number_value == math.huge then
          errors.fail("type", location, "Number outside finite range", start_offset)
        end
        tokens[#tokens + 1] = { kind = "literal", value = number_value, offset = start_offset }
        position = position + #number_literal
      elseif precedence[operator] then
        tokens[#tokens + 1] = { kind = operator, offset = start_offset }
        position = position + 2
      elseif character:match "[()%[%]{},.:!+<>*/%%%-]" then
        tokens[#tokens + 1] = { kind = character, offset = start_offset }
        position = position + 1
      else
        errors.fail("expression", location, "Unsupported token", position)
      end
    end
    if #tokens > 2048 then
      errors.fail("expression", location, "Expression token limit exceeded", position)
    end
  end
  tokens[#tokens + 1] = { kind = "end", offset = #source + 1 }
  return tokens
end

return M
