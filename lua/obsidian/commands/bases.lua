local log = require "obsidian.log"

return function()
  if not require("obsidian.cache").is_enabled() then
    return log.warn "Bases requires cache.enabled = true"
  end
  require("obsidian.bases").render()
end
