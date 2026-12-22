local function new(options)
  options = options or {}
  local fs = assert(options.fs, "storage commands: fs is required")
  local shell = assert(options.shell, "storage commands: shell is required")
  local storage = assert(options.storage, "storage commands: storage is required")
  local formatBytes = assert(options.formatBytes, "storage commands: formatBytes is required")
  local out = assert(options.out, "storage commands: out is required")
  local print = options.print or print
  local usage = assert(options.usage, "storage commands: usage is required")
  local isProtectedPath = assert(options.isProtectedPath, "storage commands: path guard is required")
  local pathWithin = assert(options.pathWithin, "storage commands: path comparison is required")
  local APP_DIR = options.appDir or "/usr/lib/radiance-shell"
  local os = options.os or os
  local disk = options.disk
  local colors = options.colors or colors

  local storageRoots = storage.storageRoots
  local storageInfo = storage.storageInfo
  local diskSides = storage.diskSides
  local diskValue = storage.diskValue

local function run(args)
  local action = args[2] or "list"
  local function validDiskSide(side)
    if type(side) ~= "string" then return false end
    for _, candidate in ipairs(diskSides()) do
      if candidate == side then return true end
    end
    return false
  end

  if action == "list" then
    if args[3] then usage("dk list"); return 2 end
    local roots = storageRoots()
    if #roots == 0 then print("Mounted storage devices not found."); return 0 end
    for _, path in ipairs(roots) do
      local driveOk, drive = pcall(fs.getDrive, path)
      local readOnlyOk, readOnly = pcall(fs.isReadOnly, path)
      print(path .. " [" .. tostring(driveOk and drive or "none") .. "]"
        .. (readOnlyOk and readOnly and " (read-only)" or ""))
      local capacityOk, capacity = pcall(fs.getCapacity, path)
      local freeOk, free = pcall(fs.getFreeSpace, path)
      if capacityOk and type(capacity) == "number" and freeOk and type(free) == "number" then
        local used = math.max(0, capacity - free)
        print("  " .. formatBytes(used, true) .. " used / "
          .. formatBytes(capacity, true) .. " total, " .. formatBytes(free, true) .. " free")
      else
        local capacityText = capacityOk and type(capacity) == "number"
          and formatBytes(capacity, true) or "none"
        local freeText = freeOk and (type(free) == "number" and formatBytes(free, true) or tostring(free))
          or "none"
        print("  Capacity: " .. capacityText .. ", free: " .. freeText)
      end
    end
    return 0
  elseif action == "info" or action == "space" then
    if args[4] then usage("dk " .. action .. " [path]"); return 2 end
    local path = shell.resolve(args[3] or shell.dir())
    if path == "" then path = "/" end
    if not path then out(colors.red, "Invalid storage path."); return 1 end
    return storageInfo(path) and 0 or 1
  elseif action == "test" then
    if args[5] then usage("dk test [path] [bytes: 1..65536]"); return 2 end
    local path = shell.resolve(args[3] or "/")
    if path == "" then path = "/" end
    if not path then out(colors.red, "Invalid storage path."); return 1 end
    local bytes = args[4] == nil and 256 or tonumber(args[4])
    if not bytes or bytes < 1 or bytes > 65536 or bytes ~= math.floor(bytes) then
      usage("dk test [path] [bytes: 1..65536]")
      return 2
    end
    if not fs.exists(path) then out(colors.red, "Path not found: " .. path); return 1 end
    local directory = fs.isDir(path) and path or fs.getDir(path)
    if directory == "" then directory = "/" end
    if isProtectedPath(directory) then
      out(colors.red, "Storage test: refusing to write in a protected path: " .. directory)
      return 1
    end
    if not fs.exists(directory) or not fs.isDir(directory) then
      out(colors.red, "Not a directory: " .. directory)
      return 1
    end
    local readOnlyOk, readOnly = pcall(fs.isReadOnly, directory)
    if not readOnlyOk or readOnly then
      out(colors.red, "Storage is read-only: " .. directory)
      return 1
    end
    local freeOk, free = pcall(fs.getFreeSpace, directory)
    if freeOk and type(free) == "number" and free < bytes then
      out(colors.red, "Not enough free space for a " .. bytes .. "-byte test.")
      return 1
    end

    local nonce = math.floor((os.epoch and os.epoch("utc") or os.clock() * 1000))
      .. "-" .. os.getComputerID()
    local testFile = fs.combine(directory, ".radiance-dk-test-" .. nonce)
    if isProtectedPath(testFile) then
      out(colors.red, "Storage test: refusing to write in a protected path: " .. testFile)
      return 1
    end
    local suffix = 0
    while fs.exists(testFile) do
      suffix = suffix + 1
      testFile = fs.combine(directory, ".radiance-dk-test-" .. nonce .. "-" .. suffix)
    end

    local payload = string.rep("R", bytes)
    local writeOk, writeError = pcall(function()
      local handle, err = fs.open(testFile, "w")
      if not handle then error(err or "unable to open test file") end
      local ok, errWrite = pcall(handle.write, payload)
      local closeOk, closeError = pcall(handle.close)
      if not ok then error(errWrite) end
      if not closeOk then error(closeError) end
    end)
    if not writeOk then
      if fs.exists(testFile) then pcall(fs.delete, testFile) end
      out(colors.red, "Write test failed: " .. tostring(writeError))
      return 1
    end
    print("Write test: PASS (" .. bytes .. " bytes)")

    local verifyOk, verified = pcall(function()
      local handle, err = fs.open(testFile, "r")
      if not handle then error(err or "unable to reopen test file") end
      local ok, value = pcall(handle.readAll)
      local closeOk, closeError = pcall(handle.close)
      if not ok then error(value) end
      if not closeOk then error(closeError) end
      return value == payload
    end)
    local removedOk, removedError = pcall(fs.delete, testFile)
    if not verifyOk or not verified then
      out(colors.red, "Read/verify test failed: " .. tostring(verifyOk and "data mismatch" or verified))
      if fs.exists(testFile) then pcall(fs.delete, testFile) end
      return 1
    end
    print("Read/verify test: PASS")
    if not removedOk or fs.exists(testFile) then
      out(colors.red, "Cleanup failed: " .. tostring(removedError or "test file remains"))
      return 1
    end
    print("Cleanup: PASS")
    return 0

  elseif action == "format" then
    local target = args[3]
    if not target then
      usage("dk format <mount-path> --yes")
      return 2
    end
    if args[4] ~= "--yes" or args[5] ~= nil then
      out(colors.yellow, "This operation deletes all files on the selected mounted filesystem.")
      usage("dk format <mount-path> --yes")
      return 2
    end

    local path = shell.resolve(target)
    if path == "" then path = "/" end
    if not path or not fs.exists(path) or not fs.isDir(path) then
      out(colors.red, "Format target must be an existing mounted directory.")
      return 1
    end

    local rootOk, isDriveRoot = pcall(fs.isDriveRoot, path)
    if not rootOk or not isDriveRoot then
      out(colors.red, "Format target is not a mount root: " .. path)
      return 1
    end

    local driveOk, drive = pcall(fs.getDrive, path)
    if not driveOk or type(drive) ~= "string" then
      out(colors.red, "Cannot identify the target filesystem.")
      return 1
    end
    if path == "/" or drive == "hdd" or drive == "rom" then
      out(colors.red, "Refusing to format the system filesystem or ROM.")
      return 1
    end

    if pathWithin(APP_DIR, path) or pathWithin(path, APP_DIR) then
      out(colors.red, "Refusing to format a filesystem containing or mounted inside Radiance Shell.")
      return 1
    end

    local readOnlyOk, readOnly = pcall(fs.isReadOnly, path)
    if not readOnlyOk or readOnly then
      out(colors.red, "Storage is read-only: " .. path)
      return 1
    end

    local removedFiles, removedDirectories, skippedMounts = 0, 0, 0
    local function clearDirectory(directory)
      local entries = fs.list(directory)
      for _, name in ipairs(entries) do
        local child = fs.combine(directory, name)
        local mountOk, isNestedMount = pcall(fs.isDriveRoot, child)
        if not mountOk then
          error("Cannot inspect mount state: " .. child, 0)
        elseif isNestedMount then
          skippedMounts = skippedMounts + 1
        else
          local childReadOnlyOk, childReadOnly = pcall(fs.isReadOnly, child)
          if not childReadOnlyOk then
            error("Cannot inspect read-only state: " .. child, 0)
          elseif childReadOnly then
            skippedMounts = skippedMounts + 1
          elseif fs.isDir(child) then
            clearDirectory(child)
            local listOk, remaining = pcall(fs.list, child)
            if listOk and type(remaining) == "table" and #remaining == 0 then
              fs.delete(child)
              removedDirectories = removedDirectories + 1
            else
              skippedMounts = skippedMounts + 1
            end
          else
            fs.delete(child)
            removedFiles = removedFiles + 1
          end
        end
      end
    end

    local clearOk, clearError = pcall(clearDirectory, path)
    if not clearOk then
      out(colors.red, "Format stopped after a filesystem error: " .. tostring(clearError))
      return 1
    end

    print("Contents cleared: " .. path .. " [" .. drive .. "]")
    print("Removed: " .. removedFiles .. " files, " .. removedDirectories .. " directories.")
    if skippedMounts > 0 then
      print("Skipped nested or read-only mounts: " .. skippedMounts .. ".")
    end
    print("CC:Tweaked exposes no low-level format API; the mount was emptied, not re-created.")
    return 0
  elseif action == "media" then
    local requestedSide = args[3]
    if args[4] or (requestedSide and not validDiskSide(requestedSide)) then
      usage("dk media [side]")
      return 2
    end
    if not disk or type(disk.isPresent) ~= "function" then
      out(colors.red, "Disk drive API is unavailable.")
      return 1
    end
    local found = false
    for _, side in ipairs(diskSides()) do
      if not requestedSide or requestedSide == side then
        local ok, present = pcall(disk.isPresent, side)
        if ok and present then
          found = true
          local hasData = diskValue("hasData", side) == true
          local hasAudio = diskValue("hasAudio", side) == true
          local mount = diskValue("getMountPath", side)
          local label = diskValue("getLabel", side)
          print(side .. ": present"
            .. (hasData and ", data" or "")
            .. (hasAudio and ", audio" or "")
            .. (mount and ", mounted at " .. mount or "")
            .. (label and ", label " .. label or ""))
        end
      end
    end
    if not found then print("No removable media found.") end
    return 0
  elseif action == "eject" then
    local side = args[3]
    if not side or args[4] or not validDiskSide(side) then usage("dk eject <side>"); return 2 end
    if not disk or type(disk.eject) ~= "function" then
      out(colors.red, "Disk drive API is unavailable.")
      return 1
    end
    local ok, err = pcall(disk.eject, side)
    if not ok then out(colors.red, "Eject failed: " .. tostring(err)); return 1 end
    print("Eject requested for " .. side .. ".")
    return 0
  elseif action == "label" then
    local side = args[3]
    if not side or not validDiskSide(side) then usage("dk label <side> [label]"); return 2 end
    if not disk then out(colors.red, "Disk drive API is unavailable."); return 1 end
    if args[4] then
      if type(disk.setLabel) ~= "function" then
        out(colors.red, "Changing disk labels is unavailable.")
        return 1
      end
      local value = table.concat(args, " ", 4)
      local ok, err = pcall(disk.setLabel, side, value)
      if not ok then out(colors.red, "Label update failed: " .. tostring(err)); return 1 end
      print("Disk label updated.")
    else
      if type(disk.getLabel) ~= "function" then
        out(colors.red, "Reading disk labels is unavailable.")
        return 1
      end
      local ok, value = pcall(disk.getLabel, side)
      if not ok then out(colors.red, value); return 1 end
      print(value or "(no label)")
    end
    return 0
  end

  usage("dk [list|info|space|test|format|media|eject|label] [path|side] [value]")
  return 2
end

  return { run = run }
end

return { new = new }
