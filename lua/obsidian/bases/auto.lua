---Optional same-window reading views; the query cache and renderer remain owners.
local M = {}
local pending, held, editing, viewers = {}, {}, {}, {}
local options, group

local function normal()
  return vim.fn.mode() == "n"
end

local function source_buffer(buf)
  if not vim.api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= "" or vim.b[buf].document_source then
    return false
  end
  local path = vim.api.nvim_buf_get_name(buf)
  if not path:match "%.md$" and not path:match "%.base$" then
    return false
  end
  if not Obsidian or not Obsidian.dir then
    return false
  end
  local root = vim.fs.normalize(vim.uv.fs_realpath(tostring(Obsidian.dir)) or tostring(Obsidian.dir)):gsub("/+$", "")
  local real = vim.fs.normalize(vim.uv.fs_realpath(path) or path)
  if real:sub(1, #root + 1) ~= root .. "/" then
    return false
  end
  local ok, blocks = pcall(require("obsidian.bases.render").blocks, buf, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  return ok and #blocks > 0
end

local function hold(buf)
  held[buf] = held[buf] or {}
  local state = package.loaded["markview.state"]
  local native = state and state.get_buffer_state(buf, false)
  if native and native.enable then
    held[buf].restore = true
    package.loaded.markview.commands.disable(buf)
  end
end

local function release(buf)
  local prior = held[buf]
  if prior and prior.restore and options and vim.api.nvim_buf_is_loaded(buf) and vim.fn.bufwinid(buf) < 0 then
    return -- restore on the next visible visit, without exporting a hidden source
  end
  held[buf] = nil
  if prior and prior.restore and vim.api.nvim_buf_is_loaded(buf) and package.loaded.markview then
    package.loaded.markview.commands.enable(buf)
  end
end

function M.pause(buf)
  if options then
    pending[buf], editing[buf] = nil, true
  end
end

function M.consider(buf)
  if not options or editing[buf] or not normal() then
    return
  end
  if not source_buffer(buf) then
    release(buf)
    return
  end
  local win = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(win) ~= buf then
    return
  end
  -- MarkviewAttach runs after the original callback but before on_enable/render.
  hold(buf)
  if pending[buf] then
    return
  end
  local token = { win = win, root = tostring(Obsidian.dir) }
  pending[buf] = token
  local function ready()
    vim.schedule(function()
      if pending[buf] ~= token or not options then
        return
      end
      pending[buf] = nil
      if
        not vim.api.nvim_win_is_valid(win)
        or vim.api.nvim_get_current_win() ~= win
        or vim.api.nvim_win_get_buf(win) ~= buf
        or not normal()
        or editing[buf]
        or not Obsidian
        or tostring(Obsidian.dir) ~= token.root
        or not source_buffer(buf)
      then
        release(buf)
        return
      end
      local render = require "obsidian.bases.render"
      viewers[buf] = render.open(
        buf,
        vim.tbl_extend("force", options, {
          on_close = function()
            viewers[buf] = nil
            if not editing[buf] then
              release(buf)
            end
          end,
        })
      )
    end)
  end
  require("obsidian.cache").when_ready(ready)
end

function M.setup(opts)
  options = opts
  group = group or vim.api.nvim_create_augroup("ObsidianBasesAutomatic", { clear = true })
  vim.api.nvim_clear_autocmds { group = group }
  if not options then
    pending = {}
    for buf in pairs(held) do
      release(buf)
    end
    return
  end
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufWinEnter", "FileType" }, {
    group = group,
    callback = function(event)
      M.consider(event.buf)
    end,
  })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "MarkviewAttach",
    callback = function(event)
      local buf = (event.data or {}).buffer
      if buf then
        M.consider(buf)
      end
    end,
  })
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = group,
    pattern = "*:n",
    callback = function(event)
      editing[event.buf] = nil
      M.consider(event.buf)
    end,
  })
  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    callback = function(event)
      editing[event.buf] = nil
    end,
  })
  vim.api.nvim_create_autocmd({ "BufUnload", "BufWipeout" }, {
    group = group,
    callback = function(event)
      pending[event.buf], editing[event.buf], held[event.buf] = nil, nil, nil
      local viewer = viewers[event.buf]
      viewers[event.buf] = nil
      if viewer and vim.api.nvim_buf_is_valid(viewer) then
        vim.api.nvim_buf_delete(viewer, { force = true })
      end
    end,
  })
  -- Covers setup after a file was already read, without forcing Markview attach.
  vim.schedule(function()
    M.consider(vim.api.nvim_get_current_buf())
  end)
end
return M
