local function new(options)
  options = options or {}
  local fs = assert(options.fs, "storage: fs is required")
  local formatBytes = assert(options.formatBytes, "storage: formatBytes is required")
  local out = assert(options.out, "storage: out is required")
  local printLine = options.print or print
  local disk, peripheral, redstone, colors = options.disk, options.peripheral, options.redstone, options.colors

  local function storageRoots()
    local roots, seen = {}, {}
    local function add(path)
      path = fs.combine("/", path)
      if not seen[path] then
        local ok, isRoot = pcall(fs.isDriveRoot, path)
        if ok and isRoot then seen[path] = true; roots[#roots + 1] = path end
      end
    end
    add("/")
    local ok, entries = pcall(fs.list, "/")
    if ok and type(entries) == "table" then
      for _, name in ipairs(entries) do add(fs.combine("/", name)) end
    end
    table.sort(roots)
    return roots
  end

  local function storageInfo(path)
    if not fs.exists(path) then
      out(colors and colors.red or 1, "Path not found: " .. path)
      return false
    end
    local driveOk, drive = pcall(fs.getDrive, path)
    local capacityOk, capacity = pcall(fs.getCapacity, path)
    local freeOk, free = pcall(fs.getFreeSpace, path)
    local readOnlyOk, readOnly = pcall(fs.isReadOnly, path)
    printLine("Path: " .. path)
    printLine("Drive: " .. tostring(driveOk and drive or "unknown"))
    printLine("Read-only: " .. (readOnlyOk and tostring(readOnly) or "unknown"))
    if capacityOk and type(capacity) == "number" then
      printLine("Capacity: " .. formatBytes(capacity, true) .. " (" .. capacity .. " bytes)")
    else
      printLine("Capacity: unavailable")
    end
    if freeOk and type(free) == "number" then
      printLine("Free: " .. formatBytes(free, true) .. " (" .. free .. " bytes)")
      if capacityOk and type(capacity) == "number" then
        local used = math.max(0, capacity - free)
        local percent = capacity > 0 and used / capacity * 100 or 0
        printLine(("Usage: %.1f%%"):format(percent))
        printLine("Used: " .. formatBytes(used, true) .. " (" .. used .. " bytes)")
      end
    else
      printLine("Free: " .. (freeOk and tostring(free) or "unavailable"))
    end
    return true
  end

  local function diskSides()
    local names, seen = {}, {}
    local function add(name)
      if type(name) == "string" and not seen[name] then seen[name] = true; names[#names + 1] = name end
    end
    if peripheral and type(peripheral.getNames) == "function" then
      local ok, attached = pcall(peripheral.getNames)
      if ok and type(attached) == "table" then
        for _, name in ipairs(attached) do
          local isDrive = false
          if type(peripheral.hasType) == "function" then
            local typeOk, hasType = pcall(peripheral.hasType, name, "drive")
            isDrive = typeOk and hasType == true
          elseif type(peripheral.getType) == "function" then
            local typeOk, peripheralType = pcall(peripheral.getType, name)
            isDrive = typeOk and peripheralType == "drive"
          end
          if isDrive then add(name) end
        end
      end
    end
    if #names == 0 and redstone and type(redstone.getSides) == "function" then
      local ok, sides = pcall(redstone.getSides)
      if ok and type(sides) == "table" then for _, side in ipairs(sides) do add(side) end end
    end
    table.sort(names)
    return names
  end

  local function diskValue(method, side)
    if not disk or type(disk[method]) ~= "function" then return nil end
    local ok, value = pcall(disk[method], side)
    return ok and value or nil
  end

  return { storageRoots = storageRoots, storageInfo = storageInfo, diskSides = diskSides, diskValue = diskValue }
end

return { new = new }
