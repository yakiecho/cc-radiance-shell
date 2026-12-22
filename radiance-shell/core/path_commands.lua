local function new(options)
  options = options or {}
  local fs = assert(options.fs, "path commands: fs is required")
  local shell = assert(options.shell, "path commands: shell is required")
  local printLine = options.print or print
  local out = options.out or function(_, message) printLine(message) end
  local formatBytes = options.formatBytes or function(bytes) return tostring(bytes) .. " bytes" end

  local function usage(message)
    out(colors and colors.yellow or 1, "Usage: " .. message)
  end

  local function trimTrailingSlashes(path)
    path = tostring(path or "")
    while #path > 1 and path:sub(-1) == "/" do
      path = path:sub(1, -2)
    end
    return path
  end

  local function baseName(path)
    path = trimTrailingSlashes(path)
    if path == "" or path:match("^/+$") then return "/" end
    return path:match("([^/]+)$") or "/"
  end

  local function dirName(path)
    path = trimTrailingSlashes(path)
    if path == "" or path:match("^/+$") then return "/" end
    local directory = path:match("^(.*)/[^/]*$")
    if not directory then return "." end
    directory = trimTrailingSlashes(directory)
    return directory == "" and "/" or directory
  end

  local function basename(args)
    local first = args[2] == "--" and 3 or 2
    local count = #args - first + 1
    if count < 1 or count > 2 then
      usage("basename <path> [suffix]")
      return 2
    end
    local result = baseName(args[first])
    local suffix = args[first + 1]
    if suffix and suffix ~= "" and suffix ~= result and result:sub(-#suffix) == suffix then
      result = result:sub(1, #result - #suffix)
    end
    printLine(result)
    return 0
  end

  local function dirname(args)
    local first = args[2] == "--" and 3 or 2
    if first > #args then
      usage("dirname <path>...")
      return 2
    end
    for index = first, #args do printLine(dirName(args[index])) end
    return 0
  end

  local function resolvePath(path)
    local resolved = shell.resolve(path)
    if not resolved then return nil end
    return fs.combine("/", resolved)
  end

  local function tree(args)
    if #args > 2 then
      usage("tree [path]")
      return 2
    end
    local rootName = args[2] or "."
    local root = resolvePath(rootName)
    if not root or not fs.exists(root) then
      out(colors and colors.red or 1, "tree: path not found: " .. rootName)
      return 1
    end
    printLine(rootName)
    if not fs.isDir(root) then return 0 end

    local ancestors, failed = {}, false
    local function walk(displayPath, prefix, depth)
      if depth > 64 then
        out(colors and colors.yellow or 1, "tree: maximum depth reached at " .. displayPath)
        return
      end
      local actualPath = resolvePath(displayPath)
      if not actualPath or not fs.exists(actualPath) or not fs.isDir(actualPath) then return end
      if ancestors[actualPath] then
        out(colors and colors.yellow or 1, "tree: directory cycle skipped: " .. displayPath)
        return
      end
      ancestors[actualPath] = true
      local ok, entries = pcall(fs.list, actualPath)
      if not ok or type(entries) ~= "table" then
        out(colors and colors.red or 1, "tree: cannot read directory: " .. displayPath)
        failed = true
        ancestors[actualPath] = nil
        return
      end
      table.sort(entries)
      for index, name in ipairs(entries) do
        local last = index == #entries
        local childDisplay = fs.combine(displayPath, name)
        local childPath = resolvePath(childDisplay) or fs.combine(actualPath, name)
        local isDirectory = fs.exists(childPath) and fs.isDir(childPath)
        printLine(prefix .. (last and "`-- " or "|-- ") .. name .. (isDirectory and "/" or ""))
        if isDirectory then walk(childDisplay, prefix .. (last and "    " or "|   "), depth + 1) end
      end
      ancestors[actualPath] = nil
    end
    walk(root, "", 0)
    return failed and 1 or 0
  end

  local function du(args)
    local human, all, summarize = false, false, false
    local operands, parseOptions = {}, true
    for index = 2, #args do
      local value = args[index]
      if parseOptions and value == "--" then
        parseOptions = false
      elseif parseOptions and value:sub(1, 2) == "--" then
        if value == "--human-readable" then human = true
        elseif value == "--all" then all = true
        elseif value == "--summarize" then summarize = true
        else
          usage("du [-h] [-a] [-s] [--human-readable] [--all] [--summarize] [path ...]")
          return 2
        end
      elseif parseOptions and value:sub(1, 1) == "-" and value ~= "-" then
        for flag in value:sub(2):gmatch(".") do
          if flag == "h" then human = true
          elseif flag == "a" then all = true
          elseif flag == "s" then summarize = true
          else
            usage("du [-h] [-a] [-s] [--human-readable] [--all] [--summarize] [path ...]")
            return 2
          end
        end
      else
        operands[#operands + 1] = value
      end
    end
    if #operands == 0 then operands[1] = "." end

    local failed = false
    local function displaySize(bytes, path)
      printLine(formatBytes(bytes, human) .. "	" .. path)
    end

    for _, name in ipairs(operands) do
      local root = resolvePath(name)
      if not root or not fs.exists(root) then
        out(colors and colors.red or 1, "du: path not found: " .. name)
        failed = true
      else
        local ancestors = {}
        local function measure(displayPath, depth, isRoot)
          if depth > 64 then
            out(colors and colors.yellow or 1, "du: maximum depth reached at " .. displayPath)
            failed = true
            return 0
          end
          local actualPath = resolvePath(displayPath)
          if not actualPath or not fs.exists(actualPath) then
            out(colors and colors.red or 1, "du: path not found: " .. displayPath)
            failed = true
            return 0
          end
          if not fs.isDir(actualPath) then
            local ok, size = pcall(fs.getSize, actualPath)
            if not ok or type(size) ~= "number" then
              out(colors and colors.red or 1, "du: cannot read file size: " .. displayPath)
              failed = true
              return 0
            end
            if (all or isRoot) and not summarize then displaySize(size, displayPath) end
            return size
          end
          if ancestors[actualPath] then
            out(colors and colors.yellow or 1, "du: directory cycle skipped: " .. displayPath)
            return 0
          end
          ancestors[actualPath] = true
          local ok, entries = pcall(fs.list, actualPath)
          if not ok or type(entries) ~= "table" then
            out(colors and colors.red or 1, "du: cannot read directory: " .. displayPath)
            failed = true
            ancestors[actualPath] = nil
            return 0
          end
          table.sort(entries)
          local total = 0
          for _, entry in ipairs(entries) do
            total = total + measure(fs.combine(displayPath, entry), depth + 1, false)
          end
          ancestors[actualPath] = nil
          if not summarize then displaySize(total, displayPath) end
          return total
        end
        local total = measure(root, 0, true)
        if summarize then displaySize(total, name) end
      end
    end
    return failed and 1 or 0
  end

  return { basename = basename, dirname = dirname, tree = tree, du = du }
end

return { new = new }
