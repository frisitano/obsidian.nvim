local h = require "tests.helpers"
local eq = MiniTest.expect.equality
local child, root
local T = MiniTest.new_set {
  hooks = {
    pre_case = function()
      root = vim.fn.tempname()
      vim.fn.mkdir(root, "p")
      root = assert(vim.uv.fs_realpath(root))
      child = MiniTest.new_child_neovim()
      child.start { "--headless", "-u", "NONE" }
      child.lua("vim.opt.rtp:prepend(...)", { vim.uv.cwd() })
    end,
    post_case = function()
      child.stop()
      vim.fn.delete(root, "rf")
    end,
  },
}
local function setup(options)
  child.lua(
    [[local root, options = ...
    options = vim.tbl_extend("force", { legacy_commands = false,
      workspaces = {{name="fixture", path=root}}, log_level=vim.log.levels.ERROR }, options or {})
    require("obsidian").setup(options)
    vim.cmd("runtime plugin/obsidian.lua")]],
    { root, options or {} }
  )
end
T["native setup leaves cache and automatic reading disabled without external plugin"] = function()
  setup()
  eq(false, child.lua_get "Obsidian.opts.cache.enabled")
  eq(false, child.lua_get "Obsidian.opts.bases.auto_render")
  eq(0, child.lua_get "#vim.api.nvim_get_autocmds({group='ObsidianBasesAutomatic'})")
  eq(0, child.lua_get "vim.fn.exists(':ObsidianBases')")
  eq(false, child.lua_get "package.loaded['obsidian_bases'] ~= nil")
  eq(false, child.lua_get "package.loaded['pl.data'] ~= nil")
  eq(false, child.lua_get "package.loaded.markview ~= nil")
  child.lua "require('obsidian.commands.bases')()"
  eq(false, child.lua_get "require('obsidian.cache').is_enabled()")
end
T["nested native configuration rejects malformed values"] = function()
  for _, options in ipairs {
    { bases = false },
    { bases = { auto_render = "yes" } },
    { bases = { renderer = "invalid" } },
    { bases = { page_size = 0 } },
    { bases = { page_size = 1.5 } },
    { bases = { max_width = 121 } },
  } do
    eq(false, child.lua_get("pcall(require('obsidian.config').normalize, ...)", { options }))
  end
  setup { bases = { page_size = 7, max_width = 24, renderer = "plain" } }
  eq(7, child.lua_get "Obsidian.opts.bases.page_size")
  eq(24, child.lua_get "Obsidian.opts.bases.max_width")
end
T["workspace overrides update automatic Bases ownership"] = function()
  local second = root .. "/second"
  vim.fn.mkdir(second, "p")
  setup {
    workspaces = {
      { name = "fixture", path = root },
      {
        name = "other",
        path = second,
        overrides = { bases = { auto_render = true, renderer = "plain", page_size = 5 } },
      },
    },
  }
  eq(0, child.lua_get "#vim.api.nvim_get_autocmds({group='ObsidianBasesAutomatic'})")
  child.lua "require('obsidian.workspace').set('other')"
  eq(true, child.lua_get "#vim.api.nvim_get_autocmds({group='ObsidianBasesAutomatic'}) > 0")
  eq(5, child.lua_get "Obsidian.opts.bases.page_size")
  child.lua "require('obsidian.workspace').set('fixture')"
  eq(0, child.lua_get "#vim.api.nvim_get_autocmds({group='ObsidianBasesAutomatic'})")
end
T["native command opens a source-preserving projection using configured cache"] = function()
  vim.fn.writefile({ "---", "status: active", "---", "# Item" }, root .. "/Item.md")
  vim.fn.writefile({ "views:", "  - type: table", "    order: [file.name]" }, root .. "/table.base")
  setup { cache = { enabled = true, backend = "memory" }, bases = { renderer = "plain", page_size = 7 } }
  h.child_wait(child, "return require('obsidian.cache').is_ready()", { desc = "native cache ready" })
  child.cmd("edit " .. root .. "/table.base")
  child.lua "source=vim.api.nvim_get_current_buf(); before=vim.api.nvim_buf_get_lines(source,0,-1,false)"
  child.cmd "Obsidian bases"
  eq(true, child.lua_get "require('obsidian.bases').metadata(vim.api.nvim_get_current_buf()).source == source")
  eq(true, child.lua_get "vim.deep_equal(before,vim.api.nvim_buf_get_lines(source,0,-1,false))")
  eq(false, child.lua_get "vim.bo[source].modified")
  eq(false, child.lua_get "package.loaded['obsidian_bases'] ~= nil")
end
T["native notes query domain does not silently include generic cached files"] = function()
  vim.fn.writefile({ "# Note" }, root .. "/Note.md")
  vim.fn.writefile({ "opaque" }, root .. "/artifact.bin")
  setup { cache = { enabled = true, backend = "memory" } }
  h.child_wait(child, "return require('obsidian.cache').is_ready()", { desc = "notes-domain cache" })
  eq(true, child.lua_get("require('obsidian.cache').notes.find(...) == nil", { root .. "/artifact.bin" }))
  eq(1, child.lua_get "#assert(require('obsidian.bases').query({views={{type='table',order={'file.name'}}}})).rows")
end
return T
