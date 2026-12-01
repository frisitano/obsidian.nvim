-- Descriptor-relative nontraversing writes for Note.save raw_content.
-- libuv has descriptor I/O, but exposes no openat; FFI supplies only that syscall.
local M = {}

---@param path string
---@param contents string
---@param root string
---@param exclusive? boolean
M.write = function(path, contents, root, exclusive)
  local ffi = require "ffi"
  local uv = vim.uv
  local constants = uv.constants
  -- Linux arm64 overrides the generic DIRECTORY/NOFOLLOW values.
  local platform = ({
    OSX = {
      x64 = { directory = 1048576, nofollow = 256, cloexec = 16777216 },
      arm64 = { directory = 1048576, nofollow = 256, cloexec = 16777216 },
    },
    Linux = {
      x64 = { directory = 65536, nofollow = 131072, cloexec = 524288 },
      arm64 = { directory = 16384, nofollow = 32768, cloexec = 524288 },
    },
  })[ffi.os]
  local flags = platform and platform[ffi.arch]
  assert(flags, "confined writes require supported Linux/macOS x64/arm64 ABI")
  ffi.cdef [[int openat(int dirfd, const char *pathname, int flags, ...);]]
  local openat = ffi.C.openat -- Resolve platform support before opening anything.
  local function components(value)
    assert(
      type(value) == "string" and value:sub(1, 1) == "/" and not value:find("\0", 1, true),
      "absolute path required"
    )
    local out = {}
    for part in value:gmatch "[^/]+" do
      assert(part ~= "." and part ~= "..", "parent/current path traversal refused")
      out[#out + 1] = part
    end
    assert("/" .. table.concat(out, "/") == value, "canonical lexical path required")
    return out
  end
  local root_parts = components(root)
  components(path)
  assert(path:sub(1, #root + 1) == root .. "/", "raw destination outside root")
  local relative = path:sub(#root + 2)
  local parts = {}
  for part in relative:gmatch "[^/]+" do
    parts[#parts + 1] = part
  end
  local owned = {}
  local function own(fd, err)
    assert(fd and fd >= 0, err or ("openat failed, errno " .. ffi.errno()))
    owned[#owned + 1] = fd
    return fd
  end
  local directory_flags = bit.bor(constants.O_RDONLY, flags.directory, flags.nofollow, flags.cloexec)
  local ok, failure = pcall(function()
    local parent = own(uv.fs_open("/", directory_flags, 0))
    for _, part in ipairs(root_parts) do
      parent = own(tonumber(openat(parent, part, directory_flags)))
    end
    for i = 1, #parts - 1 do
      parent = own(tonumber(openat(parent, parts[i], directory_flags)))
    end
    local leaf_flags = bit.bor(constants.O_WRONLY, constants.O_NONBLOCK, flags.nofollow, flags.cloexec)
    if exclusive then
      leaf_flags = bit.bor(leaf_flags, constants.O_CREAT, constants.O_EXCL)
    end
    -- C varargs require an explicitly typed mode_t rather than Lua's double.
    local fd = own(tonumber(openat(parent, parts[#parts], leaf_flags, ffi.new("unsigned int", 438))))
    local stat, stat_error = uv.fs_fstat(fd)
    assert(stat, stat_error)
    assert(stat.type == "file", "raw destination is not a regular file")
    if not exclusive then
      local truncated, truncate_error = uv.fs_ftruncate(fd, 0)
      assert(truncated, truncate_error)
    end
    local offset = 0
    while offset < #contents do
      local count, err = uv.fs_write(fd, contents:sub(offset + 1), offset)
      assert(count and count > 0, err or "file write made no progress")
      offset = offset + count
    end
  end)
  local close_failure
  for i = #owned, 1, -1 do
    local close_ok, closed, err = pcall(uv.fs_close, owned[i])
    if not close_ok or not closed then
      close_failure = close_failure or err or closed
    end
  end
  assert(ok, failure)
  assert(not close_failure, close_failure)
end
return M
