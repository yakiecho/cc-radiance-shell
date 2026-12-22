local function new(options)
  options = options or {}
  local fs = assert(options.fs, "links: fs is required")
  local shell = assert(options.shell, "links: shell is required")
  local databasePath = assert(options.path, "links: database path is required")
  local readFile = assert(options.readFile, "links: readFile is required")
  local serialize = assert(options.serialize, "links: serialize is required")
  local unserialize = assert(options.unserialize, "links: unserialize is required")

  local nativeFsOpen = fs.open
  local nativeFsExists = fs.exists
  local nativeFsDelete = fs.delete
  local nativeFsMove = fs.move
  local nativeShellResolve = shell.resolve
  local temporaryPath = databasePath .. ".tmp"
  local backupPath = databasePath .. ".bak"

  local function existsNative(path)
    local ok, exists = pcall(nativeFsExists, path)
    if not ok then return nil, exists end
    return exists == true
  end

  local function deleteNative(path)
    local exists, existsError = existsNative(path)
    if exists == nil then return false, existsError end
    if not exists then return true end

    local ok, deleteError = pcall(nativeFsDelete, path)
    if not ok then return false, deleteError end

    local stillExists, checkError = existsNative(path)
    if stillExists == nil then return false, checkError end
    if stillExists then return false, "delete did not remove " .. path end
    return true
  end

  local function moveNative(source, destination)
    local ok, moveError = pcall(nativeFsMove, source, destination)
    if not ok then return false, moveError end

    local sourceExists, sourceError = existsNative(source)
    local destinationExists, destinationError = existsNative(destination)
    if sourceExists == nil or destinationExists == nil then
      return false, sourceError or destinationError
    end
    if sourceExists or not destinationExists then
      return false, "move did not complete"
    end
    return true
  end

  local function recoverDatabase()
    local databaseExists, databaseError = existsNative(databasePath)
    local backupExists, backupError = existsNative(backupPath)
    if databaseExists == nil or backupExists == nil then
      return false, databaseError or backupError
    end

    if backupExists then
      if databaseExists then
        local removed, removeError = deleteNative(backupPath)
        if not removed then return false, removeError end
      else
        local restored, restoreError = moveNative(backupPath, databasePath)
        if not restored then return false, restoreError end
      end
    end

    local temporaryExists, temporaryError = existsNative(temporaryPath)
    if temporaryExists == nil then return false, temporaryError end
    if temporaryExists then
      local removed, removeError = deleteNative(temporaryPath)
      if not removed then return false, removeError end
    end
    return true
  end

  local recoveryOk, recoveryError = recoverDatabase()
  local loaded, initialLinks = pcall(unserialize, readFile(databasePath), {})
  if not loaded or type(initialLinks) ~= "table" then initialLinks = {} end
  local links = initialLinks

  local function pathKey(path)
    return fs.combine("/", path)
  end

  local function pathWithin(path, parent)
    path, parent = pathKey(path), pathKey(parent)
    if parent == "/" then return path:sub(1, 1) == "/" end
    return path == parent or path:sub(1, #parent + 1) == parent .. "/"
  end

  local function copyLinks(source)
    local copy = {}
    for name, target in pairs(source or links) do copy[name] = target end
    return copy
  end

  local function replaceLinks(replacement)
    for name in pairs(links) do links[name] = nil end
    for name, target in pairs(replacement) do links[name] = target end
  end

  local function saveLinks(candidate)
    local recoverySucceeded, recoveryError = recoverDatabase()
    if not recoverySucceeded then return false, recoveryError end

    local encodeOk, encoded = pcall(serialize, candidate or links)
    if not encodeOk then return false, encoded end
    if type(encoded) ~= "string" then return false, "serializer did not return a string" end

    local opened, handle, openError = pcall(nativeFsOpen, temporaryPath, "w")
    if not opened then return false, handle end
    if not handle then return false, openError end

    local writeOk, writeError = pcall(handle.write, encoded)
    local closeOk, closeError = pcall(handle.close)
    if not writeOk or writeError == false or not closeOk then
      deleteNative(temporaryPath)
      return false, writeError or closeError
    end

    local temporaryExists, temporaryError = existsNative(temporaryPath)
    if temporaryExists == nil or not temporaryExists then
      deleteNative(temporaryPath)
      return false, temporaryError or "temporary database file was not created"
    end

    local databaseExists, databaseError = existsNative(databasePath)
    if databaseExists == nil then
      deleteNative(temporaryPath)
      return false, databaseError
    end

    local backupCreated = false
    if databaseExists then
      local moved, moveError = moveNative(databasePath, backupPath)
      if not moved then
        deleteNative(temporaryPath)
        return false, moveError
      end
      backupCreated = true
    end

    local replaced, replaceError = moveNative(temporaryPath, databasePath)
    if not replaced then
      if backupCreated then
        local currentExists = existsNative(databasePath)
        if currentExists then deleteNative(databasePath) end
        local restored, restoreError = moveNative(backupPath, databasePath)
        if not restored then
          return false, tostring(replaceError) .. "; could not restore previous database: " .. tostring(restoreError)
        end
      end
      deleteNative(temporaryPath)
      return false, replaceError
    end

    if backupCreated then deleteNative(backupPath) end
    return true
  end

  local normalizedLinks = {}
  for name, target in pairs(links) do
    if type(name) == "string" and type(target) == "string" then
      normalizedLinks[pathKey(name)] = pathKey(target)
    end
  end
  replaceLinks(normalizedLinks)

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

  local function resolveLinkPath(path)
    return resolveLinkedPath(path)
  end

  local function rawShellPath(path)
    return pathKey(nativeShellResolve(path))
  end

  local function resolveLinkTarget(path, newLink)
    return resolveLinkedPath(path, newLink)
  end

  shell.resolve = function(path)
    return resolveLinkPath(nativeShellResolve(path))
  end

  fs.delete = function(path)
    local key = pathKey(path)
    local candidate = copyLinks()
    local changed = false

    for name in pairs(candidate) do
      if name == key or name:sub(1, #key + 1) == key .. "/" then
        candidate[name] = nil
        changed = true
      end
    end

    if changed then
      local saved, saveError = saveLinks(candidate)
      if not saved then error("links: could not update database: " .. tostring(saveError), 0) end
    end

    local result = table.pack(pcall(nativeFsDelete, path))
    if not result[1] then
      if changed then
        local restored, restoreError = saveLinks(links)
        if not restored then
          error(tostring(result[2]) .. "; link database rollback failed: " .. tostring(restoreError), 0)
        end
      end
      error(result[2], 0)
    end

    if changed then replaceLinks(candidate) end
    return table.unpack(result, 2, result.n)
  end

  fs.move = function(source, destination)
    local sourcePath, destinationPath = pathKey(source), pathKey(destination)
    local candidate = {}
    local changed = false

    local function relocate(path)
      if not pathWithin(path, sourcePath) then return path end
      if sourcePath == "/" then return pathKey(destinationPath .. path) end
      return pathKey(destinationPath .. path:sub(#sourcePath + 1))
    end

    for name, target in pairs(links) do
      local movedName = relocate(name)
      local movedTarget = relocate(target)
      candidate[movedName] = movedTarget
      if movedName ~= name or movedTarget ~= target then changed = true end
    end

    if changed then
      local saved, saveError = saveLinks(candidate)
      if not saved then error("links: could not update database: " .. tostring(saveError), 0) end
    end

    local result = table.pack(pcall(nativeFsMove, source, destination))
    if not result[1] then
      if changed then
        local restored, restoreError = saveLinks(links)
        if not restored then
          error(tostring(result[2]) .. "; link database rollback failed: " .. tostring(restoreError), 0)
        end
      end
      error(result[2], 0)
    end

    if changed then replaceLinks(candidate) end
    return table.unpack(result, 2, result.n)
  end

  local function makeLinkedFS()
    local wrapped = {}
    for name, value in pairs(fs) do wrapped[name] = value end
    local function resolvePath(path)
      return resolveLinkPath(path) or pathKey(path)
    end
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
    links = links,
    pathKey = pathKey,
    pathWithin = pathWithin,
    save = saveLinks,
    recoveryError = recoveryOk and nil or recoveryError,
    resolveLinkedPath = resolveLinkedPath,
    resolveLinkPath = resolveLinkPath,
    rawShellPath = rawShellPath,
    resolveTarget = resolveLinkTarget,
    makeLinkedFS = makeLinkedFS
  }
end

return { new = new }
