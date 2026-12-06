--- Structured errors shared by tokenization, parsing and evaluation.
local M = {}

---@return never
function M.fail(code, location, message, offset)
  -- Lua permits structured error objects; preserve them at the API boundary.
  -- selene: allow(incorrect_standard_library_use)
  error({ code = code, location = location, message = message, offset = offset }, 0)
end

return M
