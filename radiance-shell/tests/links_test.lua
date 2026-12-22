local module = dofile("radiance-shell/core/links.lua")

local function clone(value, seen)
  if type(value) ~= "table" then return value end
  seen = seen or {}
  if seen[value] then return seen[value] end
  local result = {}
  seen[value] = result
  for key, item in pairs(value) do result[clone(key, seen)] = clone(item, seen) end
  return result
end

local files = {
  ["/work/alias"] = "",
  ["/work/source.txt"] = "source",
  ["/work/shortcut"] = "",
  ["/work/delete-me"] = "",
  ["/work/fail-delete"] = ""
}
local directories = {
  ["/"] = true, ["/work"] = true, ["/work/target"] = true, ["/work/target/sub"] = true,
  ["/work/source-dir"] = true
}
local function normalize(path)
  local parts = {}
  for part in tostring(path):gmatch("[^/]+") do
    if part == ".." then table.remove(parts)
    elseif part ~= "." and part ~= "" then parts[#parts + 1] = part end
  end
  return "/" .. table.concat(parts, "/")
end
local fs = {}
function fs.combine(base, path)
  if tostring(path):sub(1, 1) == "/" then return normalize(path) end
  return normalize((base == "/" and "" or base) .. "/" .. tostring(path))
end
function fs.getDir(path)
  path = normalize(path)
  return path:match("^(.*)/[^/]+$") or ""
end
function fs.getName(path) return normalize(path):match("([^/]+)$") or "" end
function fs.exists(path) path = normalize(path); return files[path] ~= nil or directories[path] == true end
function fs.isDir(path) return directories[normalize(path)] == true end
function fs.makeDir(path) directories[normalize(path)] = true end
function fs.open(path, mode)
  path = normalize(path)
  if path == failOpenPath then return nil, "injected open failure" end
  if mode == "w" then
    return {
      write = function(value)
        if path == failWritePath then error("injected write failure") end
        files[path] = tostring(value)
      end,
      close = function() end
    }
  end
  if files[path] == nil then return nil, "missing file" end
  local content = files[path]
  return {
    readAll = function() return content end,
    close = function() end
  }
end
local failDelete, failMove, failOpenPath, failWritePath
function fs.delete(path)
  path = normalize(path)
  if path == failDelete then error("delete denied") end
  files[path] = nil
  directories[path] = nil
  local prefix = path == "/" and "/" or path .. "/"
  for name in pairs(files) do if name:sub(1, #prefix) == prefix then files[name] = nil end end
  for name in pairs(directories) do if name:sub(1, #prefix) == prefix then directories[name] = nil end end
end
function fs.move(source, destination)
  source, destination = normalize(source), normalize(destination)
  if source == failMove then error("injected move failure") end
  if not fs.exists(source) then error("source missing") end
  if files[source] ~= nil then files[destination], files[source] = files[source], nil end
  if directories[source] then directories[destination], directories[source] = true, nil end
  local oldPrefix = source == "/" and "/" or source .. "/"
  for name, value in pairs(files) do
    if name:sub(1, #oldPrefix) == oldPrefix then
      files[destination .. name:sub(#source + 1)] = value
      files[name] = nil
    end
  end
  for name in pairs(directories) do
    if name:sub(1, #oldPrefix) == oldPrefix then
      directories[destination .. name:sub(#source + 1)] = true
      directories[name] = nil
    end
  end
end
function fs.copy(source, destination)
  source, destination = normalize(source), normalize(destination)
  if files[source] == nil then error("source missing") end
  files[destination] = files[source]
end

local nativeFs = {}
for name, value in pairs(fs) do nativeFs[name] = value end

local saved = {}
local serial = 0
local function serialize(value)
  serial = serial + 1
  local id = "db:" .. serial
  saved[id] = clone(value)
  return id
end
local function unserialize(value, default) return clone(saved[value] or default or {}) end
local shell = {
  dir = function() return "/work" end,
  resolve = function(path) return fs.combine("/work", path) end
}
local manager = module.new({
  fs = fs,
  shell = shell,
  path = "/work/links.db",
  readFile = function(path) return files[path] end,
  serialize = serialize,
  unserialize = unserialize
})
local passed = 0
local function check(condition, message)
  assert(condition, message)
  passed = passed + 1
end

local links = manager.links
links["/work/alias"] = "/work/target"
links["/work/shortcut"] = "/work/source.txt"
links["/work/delete-me"] = "/work/source.txt"
links["/work/fail-delete"] = "/work/source.txt"
manager.save()

check(shell.resolve("alias") == "/work/target", "shell.resolve did not follow link")
check(shell.resolve("alias/sub") == "/work/target/sub", "link path suffix did not resolve")
check(manager.resolveTarget("/work/alias", "/work/alias") == nil,
  "link creation allowed a direct cycle")

links["/work/long"] = "/work/target"
links["/work/long/sub"] = "/work/source-dir"
check(manager.resolveLinkPath("/work/long/sub") == "/work/source-dir",
  "longest matching link prefix was not selected")

links["/work/cycle-a"] = "/work/cycle-b"
links["/work/cycle-b"] = "/work/cycle-a"
check(manager.resolveLinkPath("/work/cycle-a") == nil, "link resolution did not stop a cycle")

fs.move("/work/alias", "/work/renamed")
check(links["/work/renamed"] == "/work/target" and links["/work/alias"] == nil,
  "moving a link did not move link metadata")
check(shell.resolve("renamed") == "/work/target", "moved link no longer resolves")

links["/work/target-shortcut"] = "/work/target/sub"
fs.move("/work/target", "/work/moved-target")
check(links["/work/target-shortcut"] == "/work/moved-target/sub",
  "moving a link target did not update stored targets")
check(shell.resolve("target-shortcut") == "/work/moved-target/sub",
  "link to moved target does not resolve")

directories["/work/delete-tree"] = true
files["/work/delete-tree/file"] = "file"
links["/work/delete-tree/link"] = "/work/source.txt"
fs.delete("/work/delete-tree")
check(links["/work/delete-tree/link"] == nil, "deleting a directory retained child link metadata")

failDelete = "/work/fail-delete"
local deleteOk = pcall(fs.delete, failDelete)
check(not deleteOk and links["/work/fail-delete"] == "/work/source.txt",
  "failed native deletion removed link metadata")
failDelete = nil

-- Moving a directory must relocate both the symlink and its target.
directories["/work/move-tree"] = true
files["/work/move-tree/target.txt"] = "nested"
files["/work/move-tree/link"] = ""
links["/work/move-tree/link"] = "/work/move-tree/target.txt"
check(manager.save(), "could not save links before moving a directory")
fs.move("/work/move-tree", "/work/moved-tree")
check(links["/work/moved-tree/link"] == "/work/moved-tree/target.txt",
  "moving a directory did not relocate both link name and target")
check(shell.resolve("moved-tree/link") == "/work/moved-tree/target.txt",
  "relocated nested link no longer resolves")

-- Metadata must roll back when the native filesystem move fails.
directories["/work/fail-move"] = true
files["/work/fail-move/item.txt"] = "item"
links["/work/fail-move/link"] = "/work/source.txt"
check(manager.save(), "could not save links before injected move failure")
failMove = "/work/fail-move"
local moveOk = pcall(fs.move, "/work/fail-move", "/work/fail-move-destination")
failMove = nil
check(not moveOk, "injected native move failure was ignored")
check(links["/work/fail-move/link"] == "/work/source.txt"
  and links["/work/fail-move-destination/link"] == nil,
  "failed native move did not restore in-memory link names")

-- A failed database write must keep the previous database and in-memory map.
local savedDatabase = files["/work/links.db"]
failOpenPath = "/work/links.db.tmp"
local saveOk = manager.save({ ["/work/new-link"] = "/work/source.txt" })
failOpenPath = nil
check(saveOk == false, "database open failure was reported as success")
check(files["/work/links.db"] == savedDatabase,
  "database open failure changed the last valid database")

failWritePath = "/work/links.db.tmp"
local writeOk = manager.save({ ["/work/new-link"] = "/work/source.txt" })
failWritePath = nil
check(writeOk == false, "database write failure was reported as success")
check(files["/work/links.db"] == savedDatabase,
  "database write failure damaged the last valid database")

local linkedFs = manager.makeLinkedFS()
check(linkedFs.exists("/work/renamed") == true, "linked filesystem did not resolve link for exists")
check(linkedFs.open("/work/renamed/sub", "r") == nil,
  "linked filesystem unexpectedly opened an absent target")

local restoredManager = module.new({
  fs = fs, shell = { dir = shell.dir, resolve = function(path) return fs.combine("/work", path) end },
  path = "/work/links.db", readFile = function(path) return files[path] end,
  serialize = serialize, unserialize = unserialize
})
check(restoredManager.links["/work/renamed"] == "/work/target"
  or restoredManager.links["/work/renamed"] == "/work/moved-target",
  "saved link database could not be loaded")

-- On startup, a backup is restored when the primary database is missing.
files["/work/links.db.bak"] = files["/work/links.db"]
files["/work/links.db"] = nil
local recoveryFs = {}
for name, value in pairs(nativeFs) do recoveryFs[name] = value end
local recoveredManager = module.new({
  fs = recoveryFs,
  shell = { dir = shell.dir, resolve = function(path) return fs.combine("/work", path) end },
  path = "/work/links.db",
  readFile = function(path) return files[path] end,
  serialize = serialize,
  unserialize = unserialize
})
check(recoveredManager.recoveryError == nil, "database backup recovery reported an error")
check(files["/work/links.db"] ~= nil and files["/work/links.db.bak"] == nil,
  "database backup was not restored")
check(recoveredManager.links["/work/fail-move/link"] == "/work/source.txt",
  "recovered database did not preserve rolled-back link metadata")

print(("Link manager tests passed: %d"):format(passed))
