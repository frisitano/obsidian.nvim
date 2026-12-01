local eq = MiniTest.expect.equality
local h = require "tests.helpers"
local client = require "obsidian.sync.client"
local backend = require "obsidian.sync.backends.obsidian"
local runner = require "obsidian.sync.runner"
local status = require "obsidian.sync.status"
local saved = {}
local T = MiniTest.new_set {
  hooks = {
    pre_case = function()
      saved = {
        obsidian = Obsidian,
        cli = rawget(client, "cli"),
        confirm = require("obsidian.api").confirm,
        config = client.set_config,
      }
      Obsidian = { opts = { sync = { noninteractive = true } } }
      require("obsidian.api").confirm = function()
        error "headless prompt"
      end
      runner.procs = {}
      runner.stopping = {}
      runner.exits = {}
      client.set_config = function()
        return { code = 0 }
      end
    end,
    post_case = function()
      Obsidian = saved.obsidian
      client.cli = saved.cli
      client.set_config = saved.config
      require("obsidian.api").confirm = saved.confirm
    end,
  },
}
T["sync auth failure returns without prompting"] = function()
  client.cli = {
    run_sync = function()
      return { code = 2, stderr = 'No account logged in. Run "ob login" first.' }
    end,
  }
  eq(2, client.run("sync-status").code)
  eq(false, client.login())
end
T["configuration failure spawns no child"] = function()
  client.cli = {
    run = function()
      error "must not spawn"
    end,
  }
  client.set_config = function()
    return { code = 2 }
  end
  backend.start "/tmp/managed-sync"
  eq(nil, runner.procs["/tmp/managed-sync"])
  eq("error", status.state.kind)
end
T["all exits clear process and allow same-process retry"] = function()
  local callbacks, spawns = {}, 0
  client.cli = {
    run = function(_, _, flags, opts, callback)
      eq(true, flags.continuous)
      eq("", opts.stdin)
      spawns = spawns + 1
      callbacks[spawns] = callback
      return { kill = function() end }
    end,
  }
  local dir = "/tmp/managed-sync"
  for _, outcome in ipairs { { 2, 0 }, { 1, 0 }, { 0, 0 }, { 0, 15 } } do
    local code, signal = unpack(outcome)
    backend.start(dir)
    assert(runner.procs[dir], "continuous child must be tracked")
    callbacks[spawns] {
      code = code,
      signal = signal,
      stderr = code == 2 and 'No account logged in. Run "ob login" first.' or "",
    }
    h.wait(function()
      return runner.procs[dir] == nil
    end, { desc = "child exit cleanup" })
    eq(code, runner.exits[dir].code)
    eq(code == 0 and signal == 0 and "paused" or "error", status.state.kind)
  end
  eq(4, spawns)
end
T["pause keeps ownership until actual child exit and ignores stale exits"] = function()
  local callbacks = {}
  client.cli = {
    run = function(_, _, _, _, callback)
      callbacks[#callbacks + 1] = callback
      return { kill = function() end }
    end,
  }
  local dir = "/tmp/managed-sync"
  backend.start(dir)
  local first = runner.procs[dir]
  eq(true, backend.pause(dir))
  eq(first, runner.procs[dir])
  backend.start(dir)
  eq(1, #callbacks)
  callbacks[1] { code = 143, signal = 15 }
  h.wait(function()
    return runner.procs[dir] == nil
  end, { desc = "paused process exit" })
  eq("paused", status.state.kind)
  backend.start(dir)
  local second = runner.procs[dir]
  callbacks[1] { code = 1 }
  h.wait(function()
    return runner.exits[dir] == nil
  end, { desc = "stale callback ignored" })
  eq(second, runner.procs[dir])
  eq("syncing", status.state.kind)
  callbacks[2] { code = 0 }
  h.wait(function()
    return runner.procs[dir] == nil
  end, { desc = "second process cleanup" })
end
return T
