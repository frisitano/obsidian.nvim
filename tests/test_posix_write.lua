local write = require("obsidian.posix_write").write
local eq = MiniTest.expect.equality
local T = MiniTest.new_set()
local function probe(os_name, arch)
  local original_ffi, original_uv = package.loaded.ffi, vim.uv
  local calls = {}
  local constants = { O_RDONLY = 0, O_WRONLY = 1, O_NONBLOCK = 2048, O_CREAT = 64, O_EXCL = 128 }
  local function opened(path, flags)
    calls[#calls + 1] = { path = path, flags = flags }
    return #calls
  end
  package.loaded.ffi = {
    os = os_name,
    arch = arch,
    cdef = function() end,
    C = {
      openat = function(_, path, flags)
        return opened(path, flags)
      end,
    },
    new = function(_, mode)
      return mode
    end,
    errno = function()
      return 0
    end,
  }
  vim.uv = {
    constants = constants,
    fs_open = opened,
    fs_fstat = function()
      return { type = "file" }
    end,
    fs_ftruncate = function()
      return true
    end,
    fs_write = function(_, bytes)
      return #bytes
    end,
    fs_close = function()
      return true
    end,
  }
  local ok, err = pcall(write, "/vault/Note.md", "payload", "/vault", false)
  package.loaded.ffi, vim.uv = original_ffi, original_uv
  return ok, err, calls, constants
end
T["selects exact supported OS and architecture flags"] = function()
  for _, case in ipairs {
    { "OSX", "x64", 1048576, 256, 16777216 },
    { "OSX", "arm64", 1048576, 256, 16777216 },
    { "Linux", "x64", 65536, 131072, 524288 },
    { "Linux", "arm64", 16384, 32768, 524288 },
  } do
    local ok, err, calls, constants = probe(case[1], case[2])
    assert(ok, tostring(err))
    eq(3, #calls)
    eq(bit.bor(case[3], case[4], case[5]), calls[1].flags)
    eq(calls[1].flags, calls[2].flags)
    eq(bit.bor(constants.O_WRONLY, constants.O_NONBLOCK, case[4], case[5]), calls[3].flags)
  end
end
T["unsupported ABI refuses before opening"] = function()
  for _, case in ipairs { { "Linux", "ppc64" }, { "OSX", "x86" }, { "Windows", "x64" } } do
    local ok, err, calls = probe(case[1], case[2])
    eq(false, ok)
    assert(tostring(err):find("supported Linux/macOS x64/arm64 ABI", 1, true))
    eq(0, #calls)
  end
end
return T
