local function new(options)
  options = options or {}
  local fs = assert(options.fs, "links: fs is required")
  local shell = assert(options.shell, "links: shell is required")
  local databasePath = assert(options.path, "links: database path is required")
  local readFile = assert(options.readFile, "links: readFile is required")
  local serialize = assert(options.serialize, "links: serialize is required")
  local unserialize = assert(options.unserialize, "links: unserialize is required")

  local nativeFsOpen, nativeShellResolve = fs.open, shell.resolve
  local links = unserialize(readFile(databasePath), {})

  local function pathKey(path) return fs.combine("/", path) end
  local function pathWithin(path, parent)
    path, parent = pathKey(path), pathKey(parent)
    if parent == "/" then return path:sub(1, 1) == "/" end
    return path == parent or path:sub(1, #parent + 1) == parent .. "/"
  end
  local function saveLinks()
    local handle = nativeFsOpen(databasePath, "w")
    if not handle then return false end
    handle.write(serialize(links))
    handle.close()
    return true
  end

  local normalizedLinks = {}
  for name, target in pairs(links) do
    if type(name) == "string" and type(target) == "string" then
      normalizedLinks[pathKey(name)] = pathKey(target)
    end
  end
  links = normalizedLinks

  local function resolveLinkedPath(path, forbiddenPath)
    local resolved = pathKey(path)
    for _ = 1, 16 do
      if forbiddenPath and (resolved == forbiddenPath
        or resolved:sub(1, #forbiddenPath + 1) == forbiddenPath .. "/") then return nil end
      local match, target
      for name, value in pairs(links) do
        if (resolved == name or resolved:sub(1, #name + 1) == name .. "/")
          and (not match or #name > #match) then match, target = name, value end
      end
      if not match then return resolved end
      resolved = pathKey(target .. resolved:sub(#match + 1))
    end
    return nil
  end
  local function resolveLinkPath(path) return resolveLinkedPath(path) end
  local function rawShellPath(path) return pathKey(nativeShellResolve(path)) end
  local function resolveLinkTarget(path, newLink) return resolveLinkedPath(path, newLink) end

  shell.resolve = function(path) return resolveLinkPath(nativeShellResolve(path)) end

  local nativeFsDelete, nativeFsMove = fs.delete, fs.move
  fs.delete = function(path)
    local key = pathKey(path)
    local result = table.pack(nativeFsDelete(path))
    local changed = false
    for name in pairs(links) do
      if name == key or name:sub(1, #key + 1) == key .. "/" then links[name] = nil; changed = true end
    end
    if changed then saveLinks() end
    return table.unpack(result, 1, result.n)
  end
  fs.move = function(source, destination)
    local sourcePath, destinationPath = pathKey(source), pathKey(destination)
    local result = table.pack(nativeFsMove(source, destination))
    local moved, changed = {}, false
    for name, target in pairs(links) do
      if name == sourcePath or name:sub(1, #sourcePath + 1) == sourcePath .. "/" then
        moved[destinationPath .. name:sub(#sourcePath + 1)] = target
        links[name], changed = nil, true
      elseif target == sourcePath or target:sub(1, #sourcePath + 1) == sourcePath .. "/" then
        links[name], changed = destinationPath .. target:sub(#sourcePath + 1), true
      end
    end
    for name, target in pairs(moved) do links[name] = target end
    if changed then saveLinks() end
    return table.unpack(result, 1, result.n)
  end

  local function makeLinkedFS()
    local wrapped = {}
    for name, value in pairs(fs) do wrapped[name] = value end
    local function resolvePath(path) return resolveLinkPath(path) or pathKey(path) end
    for _, name in ipairs({ "open", "exists", "isDir", "getSize", "getFreeSpace",
      "getDrive", "getCapacity", "isReadOnly", "isDriveRoot", "list", "makeDir", "delete" }) do
      local native = fs[name]
      if type(native) == "function" then
        wrapped[name] = function(path, ...) return native(resolvePath(path), ...) end
      end
    end
    wrapped.move = function(source, destination)
      return fs.move(resolvePath(source), resolvePath(destination))
    end
    wrapped.copy = function(source, destination)
      return fs.copy(resolvePath(source), resolvePath(destination))
    end
    return wrapped
  end

  return {
    links = links, pathKey = pathKey, pathWithin = pathWithin, save = saveLinks,
    resolveLinkedPath = resolveLinkedPath, resolveLinkPath = resolveLinkPath,
    rawShellPath = rawShellPath, resolveTarget = resolveLinkTarget, makeLinkedFS = makeLinkedFS
  }
end

return { new = new }
