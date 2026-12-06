local T = MiniTest.new_set()
local eq = MiniTest.expect.equality
local h = require "tests.bases.helpers"
local child, root
local definition = { 'filters: type == "task"', "views:", "  - type: table", "    order: [title]" }
local function start(name, lines, extra)
  vim.fn.writefile(lines, root .. "/" .. name)
  local init = {
    "package.path=" .. string.format(
      "%q",
      vim.uv.cwd() .. "/deps/penlight-1.15.0/lua/?.lua;" .. vim.uv.cwd() .. "/deps/penlight-1.15.0/lua/?/init.lua;"
    ) .. "..package.path",
    "vim.opt.rtp:prepend(" .. string.format("%q", vim.uv.cwd()) .. ")",
    "vim.opt.rtp:append(" .. string.format("%q", vim.env.OBSIDIAN_NVIM_PATH or "deps/obsidian.nvim") .. ")",
    "vim.cmd('filetype on')",
    "Obsidian = {dir=require('obsidian.path').new(" .. string.format("%q", root) .. "), opts={}}",
    "require('obsidian.cache').setup {enabled=true, backend='memory'}",
    "require('obsidian.bases').setup {renderer='plain',auto_render=true}",
  }
  vim.list_extend(init, extra or {})
  vim.fn.writefile(init, root .. "/init.lua")
  child.start { "-u", root .. "/init.lua", root .. "/" .. name }
end
local function viewer()
  h.child_wait(
    child,
    "return require('obsidian.bases').metadata(vim.api.nvim_get_current_buf()) ~= nil",
    { desc = "automatic reading view" }
  )
  return child.lua_get "vim.api.nvim_get_current_buf()"
end
T = MiniTest.new_set {
  hooks = {
    pre_case = function()
      root = vim.fn.tempname()
      vim.fn.mkdir(root, "p")
      vim.fn.writefile({ "---", "type: task", "title: Item", "---" }, root .. "/Item.md")
      vim.fn.writefile(definition, root .. "/table.base")
      child = MiniTest.new_child_neovim()
    end,
    post_case = function()
      child.stop()
      vim.fn.delete(root, "rf")
    end,
  },
}
T["ordinary source stays original and standalone Base opens on real read events"] = function()
  start("Plain.md", { "# Ordinary note" })
  child.lua "vim.wait(100, function() return false end)"
  eq("Plain.md", child.lua_get "vim.fs.basename(vim.api.nvim_buf_get_name(0))")
  eq(vim.NIL, child.lua_get "require('obsidian.bases').metadata(vim.api.nvim_get_current_buf())")
  child.cmd("edit " .. root .. "/table.base")
  viewer()
  eq(
    true,
    child.lua_get "vim.tbl_contains(require('obsidian.bases').metadata(vim.api.nvim_get_current_buf()).rows, 'Item.md')"
  )
end
T["edit from a generated table preserves first key undo and source block anchor"] = function()
  local lines = { "# Source", "", "```base" }
  vim.list_extend(lines, definition)
  vim.list_extend(lines, { "```", "", "After" })
  start("Source.md", lines)
  local view = viewer()
  child.lua [[local buf=vim.api.nvim_get_current_buf()
    local row=next(require('obsidian.bases').metadata(buf).rows)
    assert(row, 'missing actual query row')
    vim.api.nvim_win_set_cursor(0,{row,0})]]
  child.type_keys("i", " ")
  eq("i", child.lua_get "vim.fn.mode()")
  eq("Source.md", child.lua_get "vim.fs.basename(vim.api.nvim_buf_get_name(0))")
  eq({ 3, 1 }, child.lua_get "vim.api.nvim_win_get_cursor(0)")
  eq(" ```base", child.lua_get "vim.api.nvim_buf_get_lines(0,2,3,false)[1]")
  eq(true, child.lua_get "vim.bo.modified")
  eq(lines, vim.fn.readfile(root .. "/Source.md"))
  child.type_keys "<Esc>"
  local next_view = viewer()
  eq(false, view == next_view)
  eq(false, child.lua_get "vim.bo.modifiable")
  -- q is a table control: invoke it from that table's help row.
  child.lua [[for row,line in ipairs(vim.api.nvim_buf_get_lines(0,0,-1,false)) do
    if line:match('^Enter: open link/note') then vim.api.nvim_win_set_cursor(0,{row,0}); break end
  end]]
  -- q remains in raw source for this visit; it cannot immediately reopen itself.
  child.type_keys "q"
  child.lua "vim.wait(100, function() return false end)"
  eq("Source.md", child.lua_get "vim.fs.basename(vim.api.nvim_buf_get_name(0))")
  child.type_keys "u"
  eq(lines, child.lua_get "vim.api.nvim_buf_get_lines(0,0,-1,false)")
end
T["late readiness cannot steal a window after navigation"] = function()
  local extra = {
    "local cache=require('obsidian.cache'); local original=cache.when_ready",
    "cache.when_ready=function(fn) vim.defer_fn(function() original(fn) end,250) end",
    "vim.schedule(function() vim.cmd('edit ' .. " .. string.format("%q", root .. "/Other.md") .. ") end)",
  }
  vim.fn.writefile({ "# Other" }, root .. "/Other.md")
  start("Source.md", { "![[table.base]]" }, extra)
  child.lua "vim.wait(600, function() return false end)"
  eq("Other.md", child.lua_get "vim.fs.basename(vim.api.nvim_buf_get_name(0))")
  eq(vim.NIL, child.lua_get "require('obsidian.bases').metadata(vim.api.nvim_get_current_buf())")
end
for _, key in ipairs { "o", "c" } do
  local command = key
  T[command .. " edits the original embed without losing the first character"] = function()
    start("Source.md", { "# Source", "", "![[table.base]]" })
    viewer()
    child.lua [[local row=next(require('obsidian.bases').metadata(vim.api.nvim_get_current_buf()).rows)
      vim.api.nvim_win_set_cursor(0,{row,0})]]
    if command == "c" then
      child.type_keys("c", "$", "X")
    else
      child.type_keys("o", "X")
    end
    eq("i", child.lua_get "vim.fn.mode()")
    eq("Source.md", child.lua_get "vim.fs.basename(vim.api.nvim_buf_get_name(0))")
    local row = command == "c" and 3 or 4
    local expression = ("vim.api.nvim_buf_get_lines(0,%d,%d,false)[1]"):format(row - 1, row)
    eq("X", child.lua_get(expression))
    eq({ "# Source", "", "![[table.base]]" }, vim.fn.readfile(root .. "/Source.md"))
  end
end

T["native realpath separators permit automatic reading views"] = function()
  start("Plain.md", { "# Ordinary note" })
  child.lua [[
    require("obsidian.bases.render")
    require("pl.data")
    local realpath, normalize = vim.uv.fs_realpath, vim.fs.normalize
    local native_root = normalize(assert(realpath(tostring(Obsidian.dir))))
    vim.uv.fs_realpath = function(path, ...)
      local real = realpath(path, ...)
      if real and (normalize(real) == native_root or vim.startswith(normalize(real), native_root .. "/")) then
        return (real:gsub("/", "\\"))
      end
      return real
    end
    vim.fs.normalize = function(path, opts)
      if path:find("\\", 1, true) then
        opts = vim.tbl_extend("force", opts or {}, { win = true })
      end
      return normalize(path, opts)
    end
  ]]
  child.cmd("edit " .. root .. "/table.base")
  viewer()
  eq(
    true,
    child.lua_get "vim.tbl_contains(require('obsidian.bases').metadata(vim.api.nvim_get_current_buf()).rows, 'Item.md')"
  )
end
return T
