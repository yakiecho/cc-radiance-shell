local StorageCommands = dofile("radiance-shell/core/storage_commands.lua")

local output = {}
local ejected, writtenLabel
local sides = { "left", "right" }
local disk = {
  isPresent = function(side) return side == "left" end,
  hasData = function(side) return side == "left" end,
  hasAudio = function() return false end,
  getMountPath = function(side) return side == "left" and "/disk" or nil end,
  getLabel = function(side) return side == "left" and "test-disk" or nil end,
  eject = function(side) ejected = side end,
  setLabel = function(side, label) writtenLabel = side .. ":" .. label end,
}
local fs = {
  getDrive = function(path) return path == "/" and "hdd" or "disk" end,
  isReadOnly = function() return false end,
  getCapacity = function(path) return path == "/" and 1024 or 2048 end,
  getFreeSpace = function(path) return path == "/" and 512 or 1024 end,
  exists = function(path) return path == "/" or path == "/disk" or path == "/rom" end,
  isDir = function(path) return path == "/" or path == "/disk" or path == "/rom" end,
  isDriveRoot = function(path) return path == "/" or path == "/disk" end,
  getDir = function(path) return path == "/" and "/" or "/" end,
  combine = function(a, b)
    if a == "/" then return "/" .. b end
    return a .. "/" .. b
  end,
  list = function() return {} end,
  delete = function() end,
}
local storage = {
  storageRoots = function() return { "/", "/disk" } end,
  storageInfo = function(path)
    output[#output + 1] = "info:" .. path
    return fs.exists(path)
  end,
  diskSides = function() return sides end,
  diskValue = function(method, side)
    if method == "hasData" then return side == "left" end
    if method == "hasAudio" then return false end
    if method == "getMountPath" then return side == "left" and "/disk" or nil end
    if method == "getLabel" then return side == "left" and "test-disk" or nil end
  end,
}
local shell = {
  resolve = function(path)
    if path == "" then return "/" end
    if path:sub(1, 1) == "/" then return path end
    return "/" .. path
  end,
  dir = function() return "/" end,
}
local colors = { red = 1, yellow = 2 }
local commands = StorageCommands.new({
  fs = fs,
  shell = shell,
  storage = storage,
  disk = disk,
  formatBytes = function(value) return tostring(value) .. " B" end,
  out = function(_, value) output[#output + 1] = tostring(value) end,
  print = function(value) output[#output + 1] = tostring(value) end,
  usage = function(value) output[#output + 1] = "Usage: " .. value end,
  isProtectedPath = function(path) return path == "/" or path == "/usr" end,
  pathWithin = function(path, root)
    return path == root or path:sub(1, #root + 1) == root .. "/"
  end,
  appDir = "/usr/lib/radiance-shell",
  os = { epoch = function() return 100 end, clock = function() return 1 end, getComputerID = function() return 7 end },
  colors = colors,
})

local function invoke(...)
  output = {}
  local args = { "dk", ... }
  local status = commands.run(args)
  return status, table.concat(output, "\n")
end

local status, text = invoke("list")
assert(status == 0 and text:find("/disk", 1, true) and text:find("2048 B", 1, true))
assert(invoke("list", "extra") == 2)

status, text = invoke("info", "/disk")
assert(status == 0 and text:find("info:/disk", 1, true))
assert(invoke("info", "/", "extra") == 2)
assert(invoke("space", "/", "extra") == 2)

status, text = invoke("media", "left")
assert(status == 0 and text:find("left: present", 1, true)
  and text:find("mounted at /disk", 1, true))
assert(invoke("media", "not-a-side") == 2)
assert(invoke("media", "left", "extra") == 2)

assert(invoke("eject", "not-a-side") == 2)
status, text = invoke("eject", "left")
assert(status == 0 and ejected == "left")
assert(invoke("eject", "left", "extra") == 2)

assert(invoke("label", "not-a-side") == 2)
status, text = invoke("label", "left")
assert(status == 0 and text:find("test-disk", 1, true))
status = invoke("label", "left", "new", "label")
assert(status == 0 and writtenLabel == "left:new label")

assert(invoke("format", "/disk") == 2)
assert(invoke("format", "/", "--yes") == 1)
assert(invoke("unknown-action") == 2)

print("Storage command tests passed.")
