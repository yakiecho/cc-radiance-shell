local module = dofile("radiance-shell/core/storage.lua")
local output, errors = {}, {}
local directories = { ["/"] = true, ["/disk"] = true, ["/rom"] = true }
local fs = {
  combine = function(base, path)
    local joined = (base == "/" and "" or base) .. "/" .. tostring(path)
    local parts = {}
    for part in joined:gmatch("[^/]+") do
      if part == ".." then table.remove(parts)
      elseif part ~= "." and part ~= "" then parts[#parts + 1] = part end
    end
    return "/" .. table.concat(parts, "/")
  end,
  list = function(path) if path == "/" then return { "rom", "disk", "data" } end return {} end,
  isDriveRoot = function(path) return path == "/" or path == "/disk" or path == "/rom" end,
  exists = function(path) return directories[path] == true end,
  getDrive = function(path) return path == "/disk" and "disk0" or "rom" end,
  getCapacity = function(path) if path == "/disk" then return 4096 end error("capacity unavailable") end,
  getFreeSpace = function(path) if path == "/disk" then return 1024 end error("free space unavailable") end,
  isReadOnly = function(path) return path == "/rom" end
}
local peripheral = {
  getNames = function() return { "printer_0", "drive_right", "drive_left" } end,
  hasType = function(name, wanted) return wanted == "drive" and name:match("^drive_") ~= nil end
}
local storage = module.new({
  fs = fs,
  disk = { getLabel = function(side) return side .. "-label" end, eject = function() error("eject failed") end },
  peripheral = peripheral,
  redstone = { getSides = function() return { "back", "left" } end },
  colors = { red = 16384 },
  formatBytes = function(value) return tostring(value) .. " B" end,
  out = function(color, message) errors[#errors + 1] = { color, message } end,
  print = function(message) output[#output + 1] = message end
})
local passed = 0
local function check(condition, message)
  assert(condition, message)
  passed = passed + 1
end
local roots = storage.storageRoots()
check(table.concat(roots, ",") == "/,/disk,/rom", "storage roots were not normalized and sorted")
check(storage.storageInfo("/disk") == true, "storageInfo rejected mounted storage")
check(table.concat(output, "\n"):find("Usage: 75.0%", 1, true) ~= nil, "storage usage percent was wrong")
check(storage.storageInfo("/missing") == false, "storageInfo accepted missing path")
check(errors[1] and errors[1][2]:find("Path not found", 1, true) ~= nil, "missing path error was not reported")
local sides = storage.diskSides()
check(table.concat(sides, ",") == "drive_left,drive_right", "drive peripheral filter or sorting failed")
check(storage.diskValue("getLabel", "left") == "left-label", "diskValue returned wrong peripheral value")
check(storage.diskValue("missing", "left") == nil, "diskValue should return nil for a missing method")
check(storage.diskValue("eject", "left") == nil, "diskValue should contain peripheral errors")
local fallback = module.new({
  fs = fs, formatBytes = function(value) return tostring(value) end,
  out = function() end,
  peripheral = { getNames = function() return {} end },
  redstone = { getSides = function() return { "right", "left" } end }
})
check(table.concat(fallback.diskSides(), ",") == "left,right", "redstone fallback side list failed")
print(("Storage tests passed: %d"):format(passed))
