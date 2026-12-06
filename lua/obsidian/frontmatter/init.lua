local M = {}
local yaml = require "obsidian.yaml"
local validator = require "obsidian.frontmatter.validator"

---@param list string[]
local function sort_by_list(list)
  return function(a, b)
    local a_idx, b_idx = nil, nil
    for i, k in ipairs(list) do
      if a == k then
        a_idx = i
      end
      if b == k then
        b_idx = i
      end
    end
    if a_idx ~= nil and b_idx ~= nil then
      return a_idx < b_idx
    elseif a_idx ~= nil then
      return true
    elseif b_idx ~= nil then
      return false
    else
      return a < b
    end
  end
end

--- Get frontmatter lines to be written
---
---@param t table<string, any>
---@param order? string[] | fun(a: any, b: any): boolean
---
---@return string[]
M.dump = function(t, order)
  local lines = { "---" }
  local order_f

  if order and type(order) == "table" and not vim.tbl_isempty(order) then
    order_f = sort_by_list(order)
  elseif order and type(order) == "function" then
    order_f = order
  end

  for _, line in ipairs(yaml.dumps_lines(t, order_f)) do
    table.insert(lines, line)
  end

  table.insert(lines, "---")

  return lines
end

---Normalize parsed frontmatter for Note/navigation APIs, without modifying the source mapping.
---@param data table
---@param path string|obsidian.Path?
---@return { id: string|?, tags: string[]|?, aliases: string[]|? } info
---@return table metadata
---@return string[] errors
M.normalize = function(data, path)
  local metadata, ret, errors = {}, {}, {}
  for k, v in pairs(data) do
    if validator[k] ~= nil then
      local value, err = validator[k](v, tostring(path))
      if err ~= nil then
        errors[#errors + 1] = err
      else
        ret[k] = value
      end
    else
      metadata[k] = v
    end
  end
  return ret, metadata, errors
end

---Parse once, returning authored values separately from normalized Note metadata.
---@param frontmatter_lines string[]
---@param path string|obsidian.Path?
---@param opts obsidian.yaml.ParseOpts?
---@return { id: string|?, tags: string[]|?, aliases: string[]|? } info
---@return table metadata
---@return string[] errors
---@return obsidian.yaml.Element[] elements
---@return table authored
M.parse = function(frontmatter_lines, path, opts)
  local ok, data, _, elements = pcall(yaml.loads, frontmatter_lines, opts)
  if not ok then
    return {}, {}, {}, {}, vim.empty_dict()
  end
  if type(data) ~= "table" then
    data = vim.empty_dict()
  end
  local info, metadata, errors = M.normalize(data, path)
  return info, metadata, errors, elements, data
end

return M
