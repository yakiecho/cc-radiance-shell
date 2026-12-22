local function new(options)
  options = options or {}
  local fs = assert(options.fs, "stream commands: fs is required")
  local shell = assert(options.shell, "stream commands: shell is required")
  local printLine = options.print or print
  local out = options.out or function(_, message) printLine(message) end
  local function usage(name) out(colors and colors.yellow or 1, "Usage: " .. name) end

  local function parseArguments(args, name)
    local count, file = 10, nil
    if args[2] == "-n" then
      count, file = tonumber(args[3]), args[4]
      if not count or count < 0 or count % 1 ~= 0 or args[5] ~= nil then
        usage(name .. " [-n count] <file>")
        return nil, nil, 2
      end
    elseif args[2] == "--" then
      file = args[3]
      if not file or args[4] ~= nil then
        usage(name .. " [-n count] <file>")
        return nil, nil, 2
      end
    else
      file = args[2]
      if args[3] ~= nil or (file and file:sub(1, 1) == "-") then
        usage(name .. " [-n count] <file>")
        return nil, nil, 2
      end
    end

    if not file or file == "" then
      usage(name .. " [-n count] <file>")
      return nil, nil, 2
    end
    return count, file, 0
  end

  local function openTextFile(name, commandName)
    local path = shell.resolve(name)
    if not path or not fs.exists(path) or fs.isDir(path) then
      out(colors and colors.red or 1, commandName .. ": cannot read " .. tostring(name))
      return nil
    end

    local ok, handle, err = pcall(fs.open, path, "r")
    if not ok or not handle then
      out(colors and colors.red or 1, commandName .. ": cannot open " .. tostring(name)
        .. ": " .. tostring(ok and err or handle))
      return nil
    end
    if type(handle.readLine) ~= "function" or type(handle.close) ~= "function" then
      pcall(handle.close)
      out(colors and colors.red or 1, commandName .. ": invalid file handle")
      return nil
    end
    return handle
  end

  local function closeTextFile(handle, commandName, name)
    local ok, err = pcall(handle.close)
    if not ok then
      out(colors and colors.red or 1, commandName .. ": close failed for " .. tostring(name)
        .. ": " .. tostring(err))
      return false
    end
    return true
  end

  local function head(args)
    local count, name, argumentStatus = parseArguments(args, "head")
    if argumentStatus ~= 0 then return argumentStatus end

    local handle = openTextFile(name, "head")
    if not handle then return 1 end

    local failed = false
    for _ = 1, count do
      local ok, line = pcall(handle.readLine)
      if not ok then
        out(colors and colors.red or 1, "head: read failed: " .. tostring(line))
        failed = true
        break
      end
      if line == nil then break end
      printLine(line)
    end

    if not closeTextFile(handle, "head", name) then failed = true end
    return failed and 1 or 0
  end

  local function tail(args)
    local count, name, argumentStatus = parseArguments(args, "tail")
    if argumentStatus ~= 0 then return argumentStatus end

    local handle = openTextFile(name, "tail")
    if not handle then return 1 end

    local buffer, stored, nextIndex = {}, 0, 1
    local failed = false
    if count > 0 then
      while true do
        local ok, line = pcall(handle.readLine)
        if not ok then
          out(colors and colors.red or 1, "tail: read failed: " .. tostring(line))
          failed = true
          break
        end
        if line == nil then break end
        buffer[nextIndex] = line
        stored = math.min(stored + 1, count)
        nextIndex = nextIndex % count + 1
      end
    end

    if not closeTextFile(handle, "tail", name) then failed = true end
    if failed then return 1 end

    local firstIndex = stored == count and nextIndex or 1
    for offset = 0, stored - 1 do
      local index = (firstIndex + offset - 1) % count + 1
      printLine(buffer[index])
    end
    return 0
  end

  return { head = head, tail = tail }
end

return { new = new }
