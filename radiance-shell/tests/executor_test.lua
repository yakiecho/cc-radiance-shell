local Executor = dofile("radiance-shell/core/executor.lua")
local shellVariables = {}
local shellFunctions = {}
local commands = {
  ok = { run = function() return 0 end },
  fail = { run = function() return false end },
  numbered = { run = function() return 300 end },
  boom = { run = function() error("command failure") end }
}
local config = { aliases = { short = "ok" } }
local colors = { red = 1, yellow = 2 }
local output = {}
local path = "/bin"
local commandEnv = { BASE = "value" }
local shellArguments = { [0] = "rshell" }
local lastStatus = 0
local exitRequested = false
local outputCapture, outputCaptureSink, outputCaptureSinkError
local files = { ["/work"] = true }
local fs = {
  exists = function(name) return files[name] ~= nil end,
  isDir = function(name) return name == "/work" end,
  getDir = function(name) return name:match("^(.*)/[^/]+$") or "/" end,
  open = function(name, mode)
    local contents = mode == "a" and (files[name] or "") or ""
    return {
      write = function(value) contents = contents .. value end,
      close = function() files[name] = contents end
    }
  end
}
local shell = {
  path = function() return path end,
  setPath = function(value) path = value end,
  resolve = function(name) return "/work/" .. name end
}
local function emit(_, message) output[#output + 1] = tostring(message) end
local executor = Executor.new({
  expandWord = function(value) return value end,
  shellVariables = shellVariables,
  shell = shell,
  split = function(value)
    local parts = {}
    for part in value:gmatch("%S+") do parts[#parts + 1] = part end
    return parts
  end,
  getLastStatus = function() return lastStatus end,
  setLastStatus = function(value) lastStatus = value end,
  getExitRequested = function() return exitRequested end,
  setExitRequested = function(value) exitRequested = value end,
  getShellArguments = function() return shellArguments end,
  setShellArguments = function(value) shellArguments = value end,
  getCommandEnv = function() return commandEnv end,
  setCommandEnv = function(value) commandEnv = value end,
  getCaptureState = function() return outputCapture, outputCaptureSink, outputCaptureSinkError end,
  setCaptureState = function(value, sink, err)
    outputCapture, outputCaptureSink, outputCaptureSinkError = value, sink, err
  end,
  config = config,
  out = emit,
  colors = colors,
  shellFunctions = shellFunctions,
  commands = commands,
  resolveExecutable = function(name) return name == "external" and "/bin/external.lua" or nil end,
  runShellProgram = function(path, args)
    assert(path == "/bin/external.lua")
    assert(args[1] == "argument")
    assert(commandEnv.RUN == "scoped")
    return 7
  end,
  fs = fs,
  isProtectedPath = function(name) return name == "/protected" end
})

local function check(condition, message)
  assert(condition, message)
end

check(executor.normalizeExitStatus(0) == 0, "zero exit status changed")
check(executor.normalizeExitStatus(256) == 0, "exit status did not wrap to 8 bits")
check(executor.normalizeExitStatus(257) == 1, "exit status modulo was incorrect")
check(executor.normalizeExitStatus(-1) == 255, "negative exit status was not normalized")
check(executor.normalizeExitStatus(false) == 1, "false was not treated as failure")
check(executor.normalizeExitStatus(nil) == 0, "nil was not treated as success")
check(executor.normalizeExitStatus(math.huge) == 1, "infinite exit status was accepted")

local function simple(...)
  return { kind = "simple", words = { ... } }
end
check(executor.executeSimpleRaw({ words = { "ok" } }) == 0, "built-in success failed")
check(executor.executeSimpleRaw({ words = { "fail" } }) == 1, "false command result was not failure")
check(executor.executeSimpleRaw({ words = { "numbered" } }) == 44, "built-in status was not normalized")
check(executor.executeSimpleRaw({ words = { "boom" } }) == 1, "command exception was not failure")
check(executor.executeSimpleRaw({ words = { "missing" } }) == 127, "missing program was not status 127")
check(executor.executeSimpleRaw({ words = { "short" } }) == 0, "alias expansion failed")

local pathStatus = executor.executeSimpleRaw({ words = { "PATH=/custom" } })
check(pathStatus == 0 and path == "/custom", "standalone assignment did not change PATH")
check(executor.executeSimpleRaw({ words = { "PATH=/temporary", "ok" } }) == 0
  and path == "/custom", "command-scoped PATH was not restored")

check(executor.executeSimpleRaw({ words = { "RUN=scoped", "external", "argument" } }) == 7,
  "external command status or arguments were lost")
check(commandEnv.RUN == nil and commandEnv.BASE == "value",
  "external command environment was not restored")

shellFunctions.greet = { simple("ok") }
check(executor.executeSimpleRaw({ words = { "greet", "world" } }) == 0,
  "shell function execution failed")
check(shellArguments[0] == "rshell", "shell argument state was not restored")

check(executor.executeSimpleRaw({ words = { "return", "9" } }) == 9,
  "return status was not normalized")
local exitStatus, exitFlow = executor.executeSimpleRaw({ words = { "exit", "3" } })
check(exitStatus == 3 and exitFlow == "exit" and exitRequested,
  "exit command did not set exit state")
exitRequested = false

local chain = {
  kind = "chain",
  parts = {
    simple("fail"),
    { operator = "&&", command = simple("missing") },
    { operator = "||", command = simple("ok") }
  }
}
check(executor.executeNode(chain) == 0, "AND/OR chain flow failed")
check(lastStatus == 0, "executor did not publish the final command status")

local redirected = {
  kind = "simple",
  words = { "ok" },
  redirect = { target = "output.txt", mode = ">" }
}
check(executor.executeSimple(redirected) == 0 and files["/work/output.txt"] == "",
  "output redirection failed")
local protected = {
  kind = "simple", words = { "ok" },
  redirect = { target = "/protected", mode = ">" }
}
check(executor.executeSimple(protected) == 1, "protected redirection path was not blocked")

print("Executor tests passed.")
