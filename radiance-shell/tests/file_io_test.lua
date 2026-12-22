local module = dofile("radiance-shell/core/file_io.lua")
local files = { ["/read.txt"] = "radiance" }
local fs = {
  exists = function(path) return files[path] ~= nil end,
  open = function(path, mode)
    if mode == "r" then
      if files[path] == nil then return nil, "not found" end
      return {
        readAll = function() return files[path] end,
        close = function() end
      }
    end
    if mode == "w" then
      local value = ""
      return {
        write = function(chunk) value = value .. chunk end,
        close = function() files[path] = value end
      }
    end
    error("unexpected file mode: " .. tostring(mode))
  end
}
local io = module.new(fs)
local passed = 0
local function check(condition, message)
  assert(condition, message)
  passed = passed + 1
end

check(io.readText("/read.txt") == "radiance", "text file read failed")
check(io.readText("/missing.txt") == nil, "missing file did not return nil")
local wrote = io.writeText("/write.txt", "saved")
check(wrote and files["/write.txt"] == "saved", "text file write failed")

local originalOpen = fs.open
fs.open = function() return nil, "permission denied" end
local openValue, openError = io.readText("/read.txt")
check(openValue == nil and openError == "permission denied", "read open error was lost")
local openWrite, openWriteError = io.writeText("/write-fail.txt", "data")
check(openWrite == false and openWriteError == "permission denied", "write open error was lost")

fs.open = function() error("injected open exception") end
local thrownRead, thrownReadError = io.readText("/read.txt")
check(thrownRead == nil and tostring(thrownReadError):find("injected open exception", 1, true),
  "read open exception was not returned")
local thrownWrite, thrownWriteError = io.writeText("/write-fail.txt", "data")
check(thrownWrite == false and tostring(thrownWriteError):find("injected open exception", 1, true),
  "write open exception was not returned")

local readClosed = false
fs.open = function()
  return {
    readAll = function() error("injected read exception") end,
    close = function() readClosed = true end
  }
end
local readFailure, readFailureError = io.readText("/read.txt")
check(readFailure == nil and readClosed and tostring(readFailureError):find("injected read exception", 1, true),
  "read handle was not closed after a read exception")

local writeClosed = false
fs.open = function()
  return {
    write = function() error("injected write exception") end,
    close = function() writeClosed = true end
  }
end
local writeFailure, writeFailureError = io.writeText("/write-fail.txt", "data")
check(writeFailure == false and writeClosed and tostring(writeFailureError):find("injected write exception", 1, true),
  "write handle was not closed after a write exception")

fs.open = function()
  return {
    readAll = function() return "value" end,
    close = function() error("injected read close exception") end
  }
end
local closeRead, closeReadError = io.readText("/read.txt")
check(closeRead == nil and tostring(closeReadError):find("injected read close exception", 1, true),
  "read close exception was not returned")

fs.open = function()
  return {
    write = function() end,
    close = function() error("injected write close exception") end
  }
end
local closeWrite, closeWriteError = io.writeText("/write-fail.txt", "data")
check(closeWrite == false and tostring(closeWriteError):find("injected write close exception", 1, true),
  "write close exception was not returned")

fs.open = originalOpen
print(("File I/O tests passed: %d"):format(passed))
