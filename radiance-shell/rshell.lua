local VERSION = "1.8.6"

local APP_DIR = "/usr/lib/radiance-shell"
local CONFIG_PATH = APP_DIR .. "/config.cfg"
local HISTORY_DIR = APP_DIR .. "/history"
local HISTORY_PATH = HISTORY_DIR .. "/history"
local LUA_HISTORY = HISTORY_DIR .. "/lua_history"
local CLIPBOARD = HISTORY_DIR .. "/clipboard"
local DEFAULT_PATH = shell.path()

-- TinyArc compression helpers
local stringByte, stringChar, stringSub, tableConcat = string.byte, string.char, string.sub, table.concat
local TinyArc = dofile(APP_DIR .. "/archive/tinyarc.lua")
local TA_FILE_ARCHIVE_MAGIC = TinyArc.magic
local taCompress, taDecompress = TinyArc.compress, TinyArc.decompress

local clipboard = ""
local killBuffer = ""
local rememberOutput
local externalProgramDepth = 0
local externalDisplayCaptureDepth = 0
local runExternalProgram
local runShellProgram
local captureExternalOutput
local readLineTerminal
local shellVariables = {}
local shellFunctions = {}
local shellArguments = { [0] = "rshell" }
local commandEnv = {}
local function absoluteShellDir()
  local dir = shell.dir()
  if dir == "" then return "/" end
  return dir:sub(1, 1) == "/" and dir or ("/" .. dir)
end
local previousDirectory = absoluteShellDir()
local processStopSignal = {}
local lastStatus = 0
local pendingScript = ""
local exitRequested = false
local outputCapture = nil
local outputCaptureSink = nil
local outputCaptureSinkError = nil
local getShellVariable
local runLine
local complete
local subshellDepth = 0
local scrollback = {}

local defaults = {
  cmdprompt = "%user@%computer:%dir% ",
  user = "root",
  colour = true,
  showWelcome = true,
  aliases = { ll = "ls", la = "ls -a", cls = "clear", [".."] = "cd ..", man = "help", nano = "edit" },
  env = { EDITOR = "edit", PAGER = "more" },
  historyLimit = 100,
}

local function appendCapturedOutput(value)
  value = tostring(value or "")
  if outputCaptureSink then
    if outputCaptureSinkError then return false end
    local ok, err = pcall(outputCaptureSink, value)
    if not ok then outputCaptureSinkError = err; return false end
    return true
  end
  if outputCapture then
    outputCapture[#outputCapture + 1] = value
    return true
  end
  return false
end

local function ensure(path)
  if path == "" or path == "/" or fs.exists(path) then return end
  ensure(fs.getDir(path))
  fs.makeDir(path)
end

local function readFile(path)
  if not fs.exists(path) then return nil end
  local handle = fs.open(path, "r")
  if not handle then return nil end
  local value = handle.readAll()
  handle.close()
  return value
end

local function writeFile(path, value)
  local handle = fs.open(path, "w")
  if not handle then return false end
  handle.write(value)
  handle.close()
  return true
end

local function readBinaryFile(path, limit)
  local handle, openError = fs.open(path, "rb")
  if not handle then return nil, openError end
  local ok, value
  if limit then ok, value = pcall(handle.read, limit)
  else ok, value = pcall(handle.readAll) end
  local closeOk, closeError = pcall(handle.close)
  if not ok then return nil, value end
  if not closeOk then return nil, closeError end
  if value == nil then value = "" end
  if type(value) ~= "string" then return nil, "invalid" end
  return value
end

local function setClipboard(value)
  clipboard = tostring(value or "")
  return writeFile(CLIPBOARD, clipboard)
end

local function serialize(value)
  return textutils.serialize(value, { allow_repetitions = true })
end

local function unserialize(value, fallback)
  if not value then return fallback end
  local ok, result = pcall(textutils.unserialize, value)
  if ok and type(result) == "table" then return result end
  return fallback
end

clipboard = readFile(CLIPBOARD) or ""

ensure(APP_DIR); ensure(HISTORY_DIR)


-- Symbolic links
local LinkManager = dofile(APP_DIR .. "/core/links.lua")
local linkManager = LinkManager.new({
  fs = fs,
  shell = shell,
  path = APP_DIR .. "/links.db",
  readFile = readFile,
  serialize = serialize,
  unserialize = unserialize
})
local links = linkManager.links
local pathKey = linkManager.pathKey
local pathWithin = linkManager.pathWithin
local saveLinks = linkManager.save
local resolveLinkedPath = linkManager.resolveLinkedPath
local resolveLinkPath = linkManager.resolveLinkPath
local rawShellPath = linkManager.rawShellPath
local resolveLinkTarget = linkManager.resolveTarget
local makeLinkedFS = linkManager.makeLinkedFS

local protectedRoots = { "/usr", "/etc", "/var", "/boot", "/startup.lua", APP_DIR }
local function isProtectedPath(path)
  if type(path) ~= "string" then return true end
  path = pathKey(path)
  if path == "/" then return true end
  for _, root in ipairs(protectedRoots) do
    if pathWithin(path, root) then return true end
  end
  return false
end

local storedConfig = readFile(CONFIG_PATH)
local config = unserialize(storedConfig, defaults)

if type(config.env) == "table" and type(config.env.PATH) == "string" then
  shell.setPath(config.env.PATH)
end
for k, v in pairs(defaults) do if config[k] == nil then config[k] = v end end
if type(config.aliases) ~= "table" then config.aliases = defaults.aliases end
if type(config.env) ~= "table" then config.env = defaults.env end
if config.aliasDefaultsVersion ~= 1 then
  if config.aliases.man == nil then config.aliases.man = "help" end
  if config.aliases.nano == nil then config.aliases.nano = "edit" end
  config.aliasDefaultsVersion = 1
  writeFile(CONFIG_PATH, serialize(config))
end
if not storedConfig then writeFile(CONFIG_PATH, serialize(config)) end

local hasColors = term.isColor and term.isColor()
local function paint(color)
  if config.colour and hasColors then term.setTextColor(color) end
end
local function reset()
  if hasColors then
    term.setTextColor(colors.white)
    term.setBackgroundColor(colors.black)
  end
end
local function out(color, value)
  paint(color)
  print(value)
  reset()
end
local function split(line)
  local args, word = {}, {}
  local quote
  local escaped = false

  local function flushWord()
    if #word > 0 then
      args[#args + 1] = tableConcat(word)
      word = {}
    end
  end

  for i = 1, #line do
    local char = line:sub(i, i)
    if escaped then
      word[#word + 1] = char
      escaped = false
    elseif char == "\\" and quote ~= "'" then
      escaped = true
    elseif quote then
      if char == quote then quote = nil
      else word[#word + 1] = char end
    elseif char == "'" or char == '"' then
      quote = char
    elseif char:match("%s") then
      flushWord()
    else
      word[#word + 1] = char
    end
  end

  if escaped then word[#word + 1] = "\\" end
  if quote then return nil, "err" end
  flushWord()
  return args
end

local function saveConfig()
  if subshellDepth > 0 then return true end
  return writeFile(CONFIG_PATH, serialize(config))
end

local history = unserialize(readFile(HISTORY_PATH), {})
local function saveHistory()
  while #history > (tonumber(config.historyLimit) or 100) do table.remove(history, 1) end
  writeFile(HISTORY_PATH, serialize(history))
end

local function getComputerName()
  if os.getComputerLabel then return os.getComputerLabel() or tostring(os.getComputerID()) end
  return tostring(os.getComputerID())
end

local function prompt()
  if pendingScript ~= "" then return "> " end
  local promptValue = tostring(config.prompt or defaults.cmdprompt)
  promptValue = promptValue:gsub("%%user%%", getShellVariable("USER"))
  promptValue = promptValue:gsub("%%computer%%", getComputerName())
  promptValue = promptValue:gsub("%%dir%%", function() return shell.dir() end)
  promptValue = promptValue:gsub("%%user([^%w_])", function(suffix)
    return getShellVariable("USER") .. suffix
  end)
  promptValue = promptValue:gsub("%%user$", getShellVariable("USER"))
  promptValue = promptValue:gsub("%%computer([^%w_])", function(suffix)
    return getComputerName() .. suffix
  end)
  promptValue = promptValue:gsub("%%computer$", getComputerName())
  promptValue = promptValue:gsub("%%dir([^%w_])", function(suffix)
    return shell.dir() .. suffix
  end)
  promptValue = promptValue:gsub("%%dir$", shell.dir())
  promptValue = promptValue:gsub("%%([%w_]+)%%", function(name)
    return getShellVariable(name)
  end)
  return promptValue
end

-- Built-in commands
local commands = {}
local function command(name, description, handler)
  commands[name] = { description = description, run = handler }
end

local function usage(text) out(colors and colors.yellow or 1, "Usage: " .. text) end
local FileUtilsModule = dofile(APP_DIR .. "/core/file_utils.lua")
local FileUtils = FileUtilsModule.new({ shell = shell, readFile = readFile })
local readLines = FileUtils.readLines
local globMatch = FileUtils.globMatch
local formatBytes = FileUtils.formatBytes

local PathCommandsModule = dofile(APP_DIR .. "/core/path_commands.lua")
local PathCommands = PathCommandsModule.new({
  fs = fs,
  shell = shell,
  formatBytes = formatBytes,
  out = out,
  print = print
})
command("basename", "Print the final component of a path", PathCommands.basename)
command("dirname", "Print the directory component of a path", PathCommands.dirname)
command("tree", "List a directory tree", PathCommands.tree)
command("du", "Estimate file and directory sizes", PathCommands.du)

local StreamCommandsModule = dofile(APP_DIR .. "/core/stream_commands.lua")
local StreamCommands = StreamCommandsModule.new({
  fs = fs,
  shell = shell,
  out = out,
  print = print
})
command("paste", "Merge file contents line by line or serially", function(args)
  local delimiter, serial, files = "\t", false, {}
  local index = 2
  while index <= #args do
    local value = args[index]
    if value == "-s" or value == "--serial" then serial = true
    elseif value == "-d" or value == "--delimiters" then
      if not args[index + 1] then usage("paste [-s] [-d delimiter] <file>..."); return 2 end
      delimiter = args[index + 1]
      index = index + 1
    elseif value == "--" then
      for j = index + 1, #args do files[#files + 1] = args[j] end
      break
    elseif value:sub(1, 1) == "-" then usage("paste [-s] [-d delimiter] <file>..."); return 2
    else files[#files + 1] = value end
    index = index + 1
  end
  if #files == 0 then usage("paste [-s] [-d delimiter] <file>..."); return 2 end

  local contents, failed = {}, false
  for _, name in ipairs(files) do
    local lines = readLines(name)
    if not lines then
      out(colors.red, "paste: cannot read " .. name)
      failed = true
      contents[#contents + 1] = {}
    else contents[#contents + 1] = lines end
  end

  if serial then
    for _, lines in ipairs(contents) do print(table.concat(lines, delimiter)) end
  else
    local rows = 0
    for _, lines in ipairs(contents) do rows = math.max(rows, #lines) end
    for row = 1, rows do
      local fields = {}
      for column, lines in ipairs(contents) do fields[column] = lines[row] or "" end
      print(table.concat(fields, delimiter))
    end
  end
  return failed and 1 or 0
end)

command("wc", "Count lines, words and bytes", function(args)
  if not args[2] then usage("wc <file>"); return 2 end
  local failed = false
  for i = 2, #args do
    local path = shell.resolve(args[i])
    local value = path and readFile(path)
    if value == nil then
      out(colors.red, "Cannot read: " .. args[i])
      failed = true
    else
      local _, lineCount = value:gsub("\n", "")
      local wordCount = 0
      for _ in value:gmatch("%S+") do wordCount = wordCount + 1 end
      print(("%7d %7d %7d %s"):format(lineCount, wordCount, #value, args[i]))
    end
  end
  return failed and 1 or 0
end)

command("grep", "Search text in files", function(args)
  local ignoreCase, showLine, index = false, false, 2
  while args[index] and args[index]:sub(1, 1) == "-" do
    if args[index] == "-i" then ignoreCase = true
    elseif args[index] == "-n" then showLine = true
    elseif args[index] == "-in" or args[index] == "-ni" then ignoreCase, showLine = true, true
    else break end
    index = index + 1
  end
  local pattern = args[index]
  if not pattern or not args[index + 1] then usage("grep [-i] [-n] <text> <file>"); return 2 end
  local matched, failed = false, false
  for fileIndex = index + 1, #args do
    local file = args[fileIndex]
    local lines = readLines(file)
    if not lines then
      out(colors.red, "Cannot read: " .. file)
      failed = true
    else
      for lineNo, line in ipairs(lines) do
        local haystack, needle = line, pattern
        if ignoreCase then haystack, needle = line:lower(), pattern:lower() end
        if haystack:find(needle, 1, true) then
          matched = true
          print((showLine and (lineNo .. ":") or "") .. line)
        end
      end
    end
  end
  if failed then return 2 end
  return matched and 0 or 1
end)

command("find", "Find files by name, type or depth", function(args)
  local root, namePattern, entryType, maxDepth = ".", nil, nil, math.huge
  local ignoreCase, index = false, 2
  if args[index] and args[index]:sub(1, 1) ~= "-" then root = args[index]; index = index + 1 end
  if args[index] and args[index]:sub(1, 1) ~= "-" then namePattern = args[index]; index = index + 1 end

  while index <= #args do
    local option = args[index]
    if option == "-name" or option == "-iname" then
      namePattern = args[index + 1]
      if not namePattern then usage("find [path] [-name|-iname pattern] [-type f|d] [-maxdepth n]"); return 2 end
      ignoreCase = option == "-iname"
      index = index + 2
    elseif option == "-type" then
      entryType = args[index + 1]
      if entryType ~= "f" and entryType ~= "d" then usage("find [path] [-name|-iname pattern] [-type f|d] [-maxdepth n]"); return 2 end
      index = index + 2
    elseif option == "-maxdepth" then
      maxDepth = tonumber(args[index + 1])
      if not maxDepth or maxDepth < 0 then usage("find [path] [-name|-iname pattern] [-type f|d] [-maxdepth n]"); return 2 end
      index = index + 2
    else
      usage("find [path] [-name|-iname pattern] [-type f|d] [-maxdepth n]")
      return 2
    end
  end

  local base = shell.resolve(root)
  if not base or not fs.exists(base) then
    out(colors.red, "Path not found: " .. root)
    return 1
  end
  local function matches(name, isDirectory)
    if entryType == "f" and isDirectory then return false end
    if entryType == "d" and not isDirectory then return false end
    if not namePattern then return true end
    return globMatch(name, namePattern, ignoreCase)
  end

  local failed = false
  local function walk(directory, depth)
    local ok, entries = pcall(fs.list, directory)
    if not ok or type(entries) ~= "table" then
      out(colors.red, "Cannot read directory: " .. directory)
      failed = true
      return
    end
    table.sort(entries)
    for _, name in ipairs(entries) do
      local path = fs.combine(directory, name)
      local isDirectory = fs.isDir(path)
      if matches(name, isDirectory) then print(path) end
      if isDirectory and depth < maxDepth then walk(path, depth + 1) end
    end
  end

  if not fs.isDir(base) then
    if matches(fs.getName(base), false) then print(base) end
    return 0
  end
  if matches(fs.getName(base), true) then print(base) end
  if maxDepth > 0 then walk(base, 1) end
  return failed and 1 or 0
end)

command("stat", "Show detailed file or directory information", function(args)
  local path = requirePath(args, "stat <path>")
  if not path then return 2 end
  if not fs.exists(path) then out(colors.red, "Path not found: " .. path); return 1 end

  local isDirectory = fs.isDir(path)
  local bytes, fileCount, directoryCount = 0, 0, 0
  local failed = false
  local function measure(directory)
    local ok, entries = pcall(fs.list, directory)
    if not ok or type(entries) ~= "table" then
      out(colors.red, "Cannot read directory: " .. directory)
      failed = true
      return
    end
    for _, name in ipairs(entries) do
      local child = fs.combine(directory, name)
      if fs.isDir(child) then
        directoryCount = directoryCount + 1
        measure(child)
      else
        local sizeOk, size = pcall(fs.getSize, child)
        if sizeOk and type(size) == "number" then
          fileCount = fileCount + 1
          bytes = bytes + size
        else
          out(colors.red, "Cannot read file size: " .. child)
          failed = true
        end
      end
    end
  end

  if isDirectory then
    measure(path)
  else
    local sizeOk, size = pcall(fs.getSize, path)
    if not sizeOk or type(size) ~= "number" then
      out(colors.red, "Cannot read file size: " .. path)
      return 1
    end
    bytes, fileCount = size, 1
  end

  print("  File: " .. path)
  print("  Type: " .. (isDirectory and "directory" or "regular file"))
  print("  Size: " .. formatBytes(bytes, true) .. " (" .. bytes .. " bytes)")
  if isDirectory then
    print("  Entries: " .. (fileCount + directoryCount))
    print("  Files: " .. fileCount)
    print("  Directories: " .. directoryCount)
  end
  local rawPath = rawShellPath(args[2])
  if links[rawPath] then print("  Link: " .. links[rawPath]) end
  local readOnlyOk, readOnly = pcall(fs.isReadOnly, path)
  local driveOk, drive = pcall(fs.getDrive, path)
  print("  Read-only: " .. (readOnlyOk and tostring(readOnly) or "unknown"))
  print("  Drive: " .. (driveOk and tostring(drive) or "unknown"))
  return failed and 1 or 0
end)

command("rmdir", "Remove an empty directory", function(args)
  if not args[2] or args[2] == "" then
    usage("rmdir <directory>")
    return 2
  end

  local rawPath = rawShellPath(args[2])
  if links[rawPath] then
    out(colors.red, "rmdir: refusing to follow a symbolic link: " .. args[2])
    return 1
  end

  local path = shell.resolve(args[2])
  if not path then
    out(colors.red, "rmdir: invalid path: " .. args[2])
    return 1
  end
  if isProtectedPath(path) then
    out(colors.red, "rmdir: refusing to remove a protected path: " .. path)
    return 1
  end
  if not fs.exists(path) or not fs.isDir(path) then
    out(colors.red, "rmdir: directory not found: " .. path)
    return 1
  end
  if #fs.list(path) > 0 then
    out(colors.red, "rmdir: directory is not empty: " .. path)
    return 1
  end
  local ok, err = pcall(fs.delete, path)
  if not ok then
    out(colors.red, "rmdir: " .. tostring(err))
    return 1
  end
  return 0
end)

command("which", "Locate a command in the CraftOS path", function(args)
  if not args[2] then usage("which <command>"); return 2 end
  if commands[args[2]] then print("Radiance builtin: " .. args[2]); return 0 end
  local path = shell.resolveProgram(args[2])
  if path then print(path); return 0 end
  out(colors.red, "Command not found: " .. args[2])
  return 1
end)

command("date", "Display the in-game date and time", function(args)
  if args[2] then usage("date"); return 2 end
  print(os.date("%Y-%m-%d %H:%M:%S"))
  return 0
end)

command("sleep", "Wait for a number of seconds", function(args)
  local seconds = tonumber(args[2])
  if not seconds or seconds < 0 then usage("sleep <seconds>"); return 2 end
  os.sleep(seconds)
  return 0
end)

command("seq", "Print a sequence of integers", function(args)
  local first, last, step
  if not args[2] or #args > 4 then
    usage("seq <last> | seq <first> <last> [step]")
    return 2
  end
  if args[3] then
    first, last = tonumber(args[2]), tonumber(args[3])
    step = args[4] == nil and 1 or tonumber(args[4])
  else
    first, last, step = 1, tonumber(args[2]), 1
  end
  if not first or not last or not step or step == 0 then
    usage("seq <last> | seq <first> <last> [step]")
    return 2
  end
  if (last - first) * step < 0 then return 0 end
  local value, count = first, 0
  while (step > 0 and value <= last) or (step < 0 and value >= last) do
    print(value); value = value + step; count = count + 1
    if count >= 1000 then out(colors.yellow, "Output limited to 1000 lines."); break end
  end
  return 0
end)

command("sort", "Sort lines in a text file", function(args)
  if not args[2] or args[3] then usage("sort <file>"); return 2 end
  local lines = readLines(args[2])
  if not lines then out(colors.red, "Cannot read file."); return 1 end
  table.sort(lines)
  for _, line in ipairs(lines) do print(line) end
  return 0
end)

command("uniq", "Remove adjacent duplicate lines", function(args)
  if not args[2] or args[3] then usage("uniq <file>"); return 2 end
  local lines = readLines(args[2])
  if not lines then out(colors.red, "Cannot read file."); return 1 end
  local previous
  for _, line in ipairs(lines) do
    if line ~= previous then print(line); previous = line end
  end
  return 0
end)

command("cut", "Extract a delimited field from each line", function(args)
  if args[2] ~= "-d" or not args[3] or args[4] ~= "-f"
    or not args[5] or not args[6] or args[7] then
    usage("cut -d <delimiter> -f <field-number> <file>")
    return 2
  end
  local delimiter, field, file = args[3], tonumber(args[5]), args[6]
  if #delimiter ~= 1 or not field or field < 1 or field % 1 ~= 0 then
    usage("cut -d <char> -f <number> <file>")
    return 2
  end
  local lines = readLines(file)
  if not lines then out(colors.red, "Cannot read file."); return 1 end
  for _, line in ipairs(lines) do
    local fieldIndex, start = 1, 1
    while true do
      local position = line:find(delimiter, start, true)
      if fieldIndex == field then
        print(position and line:sub(start, position - 1) or line:sub(start))
        break
      end
      if not position then break end
      start = position + #delimiter
      fieldIndex = fieldIndex + 1
    end
  end
  return 0
end)

command("diff", "Compare two text files", function(args)
  if not args[3] or args[4] then usage("diff <file1> <file2>"); return 2 end
  local left, right = readLines(args[2]), readLines(args[3])
  if not left or not right then out(colors.red, "Unable to read one of the files."); return 2 end
  local count, changed = math.max(#left, #right), false
  for index = 1, count do
    if left[index] ~= right[index] then
      if left[index] then out(colors.red, "- " .. left[index]) end
      if right[index] then out(colors.green, "+ " .. right[index]) end
      changed = true
    end
  end
  if not changed then print("Files are identical.") end
  return changed and 1 or 0
end)

command("comm", "Compare two sorted files", function(args)
  local suppress = { [1] = false, [2] = false, [3] = false }
  local files = {}
  for i = 2, #args do
    local value = args[i]
    if value:match("^%-[123]+$") then
      for digit in value:sub(2):gmatch(".") do suppress[tonumber(digit)] = true end
    elseif value == "--" then
      for j = i + 1, #args do files[#files + 1] = args[j] end
      break
    elseif value:sub(1, 1) == "-" then
      usage("comm [-123] <file1> <file2>")
      return 2
    else
      files[#files + 1] = value
    end
  end
  if #files ~= 2 then usage("comm [-123] <file1> <file2>"); return 2 end
  local left, right = readLines(files[1]), readLines(files[2])
  if not left or not right then out(colors.red, "comm: unable to read input"); return 1 end
  table.sort(left)
  table.sort(right)
  local i, j = 1, 1
  local function emit(column, value)
    if suppress[column] then return end
    local prefix = ""
    if column >= 2 and not suppress[1] then prefix = prefix .. "\t" end
    if column == 3 and not suppress[2] then prefix = prefix .. "\t" end
    print(prefix .. value)
  end
  while i <= #left or j <= #right do
    if i > #left then
      emit(2, right[j])
      j = j + 1
    elseif j > #right then
      emit(1, left[i])
      i = i + 1
    elseif left[i] < right[j] then
      emit(1, left[i])
      i = i + 1
    elseif left[i] > right[j] then
      emit(2, right[j])
      j = j + 1
    else
      emit(3, left[i])
      i, j = i + 1, j + 1
    end
  end
  return 0
end)

command("printf", "Print formatted text", function(args)
  local format = args[2] or ""
  local values = {}
  for i = 3, #args do values[#values + 1] = args[i] end
  format = format:gsub("\\n", "\n"):gsub("\\t", "\t"):gsub("\\\\", "\\")
  local ok, result = pcall(string.format, format, table.unpack(values))
  if not ok then
    out(colors.red, result)
    return 1
  end
  write(result)
  return 0
end)

command("config", "View or edit shell settings", function(args)
  if args[3] ~= nil then usage("config [show|reset]"); return 2 end
  if args[2] == "reset" then
    config = textutils.unserialize(serialize(defaults))
    shell.setPath(DEFAULT_PATH)
    shellVariables = {}
    saveConfig()
    print("Defaults restored.")
    return 0
  elseif args[2] == "show" or not args[2] then
    print(textutils.serialize(config, { compact = false }))
    return 0
  else
    usage("config [show|reset]")
    return 2
  end
end)
local CompletionModule = dofile(APP_DIR .. "/core/completion.lua")
complete = CompletionModule.new({
  fs = fs,
  shell = shell,
  commands = commands,
  getConfig = function() return config end,
  getShellVariables = function() return shellVariables end,
  getCommandEnv = function() return commandEnv end,
  diskSides = diskSides,
  multishell = multishell
})

local function resolveExecutable(name)

  local candidates = { name }
  if not name:match("%.lua$") then candidates[#candidates + 1] = name .. ".lua" end

  for _, candidate in ipairs(candidates) do
    local path = shell.resolve(candidate)
    if path and fs.exists(path) and not fs.isDir(path) then
      return path
    end
  end

  return shell.resolveProgram(name)
end

local nativePullEventRaw = os.pullEventRaw

local function childEnvironment(display, parent, programPath, programArgs)
  local env = {}
  for key, value in pairs(config.env) do env[key] = value end
  for key, value in pairs(commandEnv) do env[key] = value end
  env.PATH = commandEnv.PATH or shell.path()
  env.PWD = commandEnv.PWD or env.PWD or shell.dir()
  env.OLDPWD = commandEnv.OLDPWD or previousDirectory
  env.HOME = env.HOME or "/"
  env.USER = env.USER or config.user
  env.HOSTNAME = env.HOSTNAME or getComputerName()
  env.shell = shell
  env.fs = makeLinkedFS()
  env.multishell = multishell
  env.arg = { [0] = programPath }
  for i, value in ipairs(programArgs or {}) do env.arg[i] = value end

  local childOs = {}
  for key, value in pairs(os) do childOs[key] = value end

  local ctrlDown = false
  local function pullEventRaw(filter)
    while true do
      local event = table.pack(nativePullEventRaw())
      if event[1] == "key" then
        if event[2] == keys.leftCtrl or event[2] == keys.rightCtrl then
          ctrlDown = true
        elseif event[2] == keys.z and ctrlDown then
          error(processStopSignal, 0)
        end
      elseif event[1] == "key_up" and (event[2] == keys.leftCtrl or event[2] == keys.rightCtrl) then
        ctrlDown = false
      end
      if event[1] == "term_resize" and display and display.reposition then
        local width, height = parent.getSize()
        pcall(display.reposition, 1, 1, width, height)
      end
      if filter == nil or event[1] == filter then
        return table.unpack(event, 1, event.n)
      end
    end
  end

  childOs.pullEventRaw = pullEventRaw
  childOs.pullEvent = function(filter)
    local event = table.pack(pullEventRaw(filter))
    if event[1] == "terminate" then error("Terminated", 2) end
    return table.unpack(event, 1, event.n)
  end
  childOs.sleep = function(seconds)
    local timer = childOs.startTimer(seconds)
    while true do
      local event, id = childOs.pullEvent("timer")
      if id == timer then return end
    end
  end
  env.os = childOs

  configureModuleEnvironment(env, fs.getDir(programPath))
  env._G = env
  return setmetatable(env, { __index = _G })
end

runExternalProgram = function(path, args)
  if type(path) ~= "string" or not fs.exists(path) or fs.isDir(path) then
    out(colors.red, "Program not found: " .. tostring(path))
    return 127
  end

  local previous = term.current()
  local display
  local redirected = false
  local status = 0

  local captureStarted = false
  local captureDisplayActive = false
  local ok, err = xpcall(function()
    if window and window.create then
      local width, height = previous.getSize()
      local visible = outputCapture == nil
      display = window.create(previous, 1, 1, width, height, visible)
      if type(display.setVisible) == "function" then display.setVisible(visible) end

      if type(display.getLine) == "function" and type(display.scroll) == "function" then
        local nativeScroll = display.scroll
        display.scroll = function(amount)
          if amount > 0 then captureExternalOutput(display, math.min(amount, height)) end
          return nativeScroll(amount)
        end
      end

      term.redirect(display)
      redirected = true
      if outputCapture then
        externalDisplayCaptureDepth = externalDisplayCaptureDepth + 1
        captureDisplayActive = true
      end
    end

    local env = childEnvironment(display, previous, path, args)
    externalProgramDepth = externalProgramDepth + 1
    captureStarted = true

    local program, loadError = loadfile(path, "t", env)
    if not program then error(loadError, 0) end

    local results = table.pack(program(table.unpack(args or {})))
    if type(results[1]) == "number" then
      status = results[1]
    elseif results[1] == false then
      status = 1
    end
  end, function(message)
    if message == processStopSignal then return processStopSignal end
    return debug and debug.traceback and debug.traceback(tostring(message), 2) or tostring(message)
  end)

  if captureStarted then externalProgramDepth = math.max(0, externalProgramDepth - 1) end
  if display then pcall(captureExternalOutput, display) end
  if captureDisplayActive then externalDisplayCaptureDepth = math.max(0, externalDisplayCaptureDepth - 1) end
  if redirected then pcall(term.redirect, previous) end
  if display and display.setVisible then pcall(display.setVisible, false) end

  if not ok then
    if err == processStopSignal then
      out(colors.yellow, "Process stopped by Ctrl+Z.")
      return 148
    end
    out(colors.red, err)
    return 1
  end

  return status
end

getShellVariable = function(name)
  if name == "?" then return tostring(lastStatus) end
  if name == "#" then return tostring(#shellArguments) end
  if name == "@" or name == "*" then return table.concat(shellArguments, " ") end
  if name:match("^%d+$") then return tostring(shellArguments[tonumber(name)] or "") end

  local value = commandEnv[name]
  if value == nil then value = shellVariables[name] end
  if value == nil then value = config.env[name] end
  if value ~= nil then return tostring(value) end

  if name == "PWD" then return shell.dir() end
  if name == "OLDPWD" or name == "oldpwd" then return previousDirectory end
  if name == "HOME" then return "/" end
  if name == "USER" then return tostring(config.user) end
  if name == "PATH" then return shell.path() end
  if name == "HOSTNAME" then return getComputerName() end
  return ""
end

local ArithmeticModule = dofile(APP_DIR .. "/core/arithmetic.lua")
local evaluateArithmetic = ArithmeticModule.new({
  getShellVariable = getShellVariable,
  getEnvironments = function()
    return config.env, shellVariables, commandEnv
  end
})


command("bc", "Evaluate an arithmetic expression", function(args)
  if not args[2] then usage("bc <expression>"); return 2 end
  local expression = table.concat(args, " ", 2)
  local ok, result = pcall(evaluateArithmetic, expression)
  if not ok then
    out(colors.red, "bc: " .. tostring(result))
    return 1
  end
  print(result)
  return 0
end)

-- Shell parser and execution
local Parser = dofile(APP_DIR .. "/core/parser.lua")
local parseShell = Parser.parse
local executeNodes
local captureCommand

local function expandWord(raw)
  local result, quote, i = {}, nil, 1
  local function append(value) result[#result + 1] = tostring(value or "") end

  while i <= #raw do
    local ch = raw:sub(i, i)

    if ch == "\\" and quote ~= "'" then
      if i < #raw then append(raw:sub(i + 1, i + 1)); i = i + 2
      else append("\\"); i = i + 1 end
    elseif quote and ch == quote then
      quote = nil
      i = i + 1
    elseif not quote and (ch == "'" or ch == '"') then
      quote = ch
      i = i + 1
    elseif quote ~= "'" and raw:sub(i, i + 2) == "$((" then
      local depth, j = 2, i + 3
      while j <= #raw and depth > 0 do
        local current = raw:sub(j, j)
        if current == "(" then depth = depth + 1
        elseif current == ")" then depth = depth - 1 end
        j = j + 1
      end
      if depth ~= 0 then error("Unclosed arithmetic expansion.", 0) end
      append(evaluateArithmetic(raw:sub(i + 3, j - 3)))
      i = j
    elseif quote ~= "'" and raw:sub(i, i + 1) == "$(" then
      local depth, j, innerQuote = 1, i + 2, nil
      while j <= #raw and depth > 0 do
        local current = raw:sub(j, j)
        if innerQuote then
          if current == innerQuote then innerQuote = nil
          elseif current == "\\" then j = j + 1 end
        elseif current == "\\" then
          j = j + 1
        elseif current == "'" or current == '"' then
          innerQuote = current
        elseif current == "(" then
          depth = depth + 1
        elseif current == ")" then
          depth = depth - 1
        end
        j = j + 1
      end
      if depth ~= 0 then error("Unclosed command substitution.", 0) end
      if not captureCommand then error("Command substitution is unavailable.", 0) end
      append(captureCommand(raw:sub(i + 2, j - 2)):gsub("\n+$", ""))
      i = j
    elseif quote ~= "'" and ch == "%" then
      local close = raw:find("%", i + 1, true)
      if close then
        local name = raw:sub(i + 1, close - 1)
        if name:match("^[%w_?@#]+$") then
          append(getShellVariable(name))
          i = close + 1
        else
          append(ch)
          i = i + 1
        end
      else
        append(ch)
        i = i + 1
      end
    elseif quote ~= "'" and ch == "$" then
      local rest = raw:sub(i + 1)
      local name, length
      if rest:sub(1, 1) == "{" then
        local close = rest:find("}", 2, true)
        if close then name, length = rest:sub(2, close - 1), close + 1 end
      else
        name = rest:match("^([%a_][%w_]*)") or rest:match("^([%d?#@*])")
        if name then length = #name + 1 end
      end
      if name then append(getShellVariable(name)); i = i + length
      else append(ch); i = i + 1 end
    else
      append(ch)
      i = i + 1
    end
  end

  return table.concat(result)
end

local function shellTest(args)
  local values = {}
  for i = 2, #args do values[#values + 1] = args[i] end
  if values[1] == "!" then
    table.remove(values, 1)
    return not shellTest({ "test", table.unpack(values) })
  end
  if #values == 0 then return false end
  if #values == 1 then return values[1] ~= "" end

  if #values == 2 then
    local flag, value = values[1], values[2]
    local path = shell.resolve(value) or fs.combine(shell.dir(), value)
    if flag == "-f" then return fs.exists(path) and not fs.isDir(path) end
    if flag == "-d" then return fs.exists(path) and fs.isDir(path) end
    if flag == "-e" then return fs.exists(path) end
    if flag == "-z" then return value == "" end
    if flag == "-n" then return value ~= "" end
  end

  local left, operator, right = values[1], values[2], values[3]
  if operator == "=" or operator == "==" then return left == right end
  if operator == "!=" then return left ~= right end
  if operator == "-eq" then return tonumber(left) ~= nil and tonumber(left) == tonumber(right) end
  if operator == "-ne" then return tonumber(left) ~= nil and tonumber(left) ~= tonumber(right) end
  if operator == "-lt" then return tonumber(left) ~= nil and tonumber(right) ~= nil and tonumber(left) < tonumber(right) end
  if operator == "-le" then return tonumber(left) ~= nil and tonumber(right) ~= nil and tonumber(left) <= tonumber(right) end
  if operator == "-gt" then return tonumber(left) ~= nil and tonumber(right) ~= nil and tonumber(left) > tonumber(right) end
  if operator == "-ge" then return tonumber(left) ~= nil and tonumber(right) ~= nil and tonumber(left) >= tonumber(right) end
  return false
end

command("test", "Evaluate a test expression", function(args)
  return shellTest(args) and 0 or 1
end)
command("[", "Evaluate a test expression", function(args)
  if args[#args] == "]" then args[#args] = nil end
  return shellTest(args) and 0 or 1
end)
command("true", "Return a successful status", function() return 0 end)
command("false", "Return a failure status", function() return 1 end)
command("env", "Show environment variables", function()
  local names, seen = {}, {}
  local function add(name)
    if not seen[name] then
      seen[name] = true
      names[#names + 1] = name
    end
  end
  for key in pairs(config.env) do add(key) end
  for key in pairs(shellVariables) do add(key) end
  for key in pairs(commandEnv) do add(key) end
  for _, key in ipairs({ "PATH", "PWD", "OLDPWD", "HOME", "USER", "HOSTNAME" }) do add(key) end
  table.sort(names)
  for _, key in ipairs(names) do print(key .. "=" .. getShellVariable(key)) end
end)

local function executeSimpleRaw(node)
  local args, assignments = {}, {}
  local index = 1
  while node.words[index] do
    local key, rawValue = node.words[index]:match("^([%a_][%w_]*)=(.*)$")
    if not key then break end
    assignments[key] = expandWord(rawValue)
    index = index + 1
  end
  for i = index, #node.words do args[#args + 1] = expandWord(node.words[i]) end

  if #args == 0 then
    for key, value in pairs(assignments) do
      shellVariables[key] = value
      if key == "PATH" then shell.setPath(value) end
    end
    return 0
  end

  local saved = {}
  local oldPath = shell.path()
  for key, value in pairs(assignments) do
    saved[key] = shellVariables[key]
    shellVariables[key] = value
    if key == "PATH" then shell.setPath(value) end
  end

  local function restoreAssignments()
    for key in pairs(assignments) do shellVariables[key] = saved[key] end
    if assignments.PATH ~= nil then shell.setPath(oldPath) end
  end

  local name = args[1]
  local status, flow = 0, nil

  if name == "break" then
    flow = "break"
  elseif name == "continue" then
    flow = "continue"
  elseif name == "return" then
    status, flow = tonumber(args[2]) or lastStatus, "return"
  elseif name == "exit" then
    exitRequested = true
    status, flow = tonumber(args[2]) or lastStatus, "exit"
  else
    local alias = config.aliases[name]
    if alias then
      local prefix, aliasError = split(alias)
      if not prefix then
        out(colors.red, aliasError)
        status = 2
      else
        for i = #args, 2, -1 do table.insert(prefix, 2, args[i]) end
        args = prefix
        name = args[1]
      end
    end

    if status == 0 and shellFunctions[name] then
      local oldArguments = shellArguments
      shellArguments = { [0] = oldArguments[0] or "rshell" }
      for i = 2, #args do shellArguments[#shellArguments + 1] = args[i] end
      local ok, result, resultFlow = pcall(executeNodes, shellFunctions[name])
      shellArguments = oldArguments
      if not ok then
        out(colors.red, result)
        status = 1
      else
        status, flow = result, resultFlow
      end
      if flow == "return" then flow = nil end
    elseif status == 0 and commands[name] then
      local ok, result = pcall(commands[name].run, args)
      if not ok then
        out(colors.red, result)
        status = 1
      elseif type(result) == "number" then
        status = result
      elseif result == false then
        status = 1
      end
    elseif status == 0 then
      local resolved = resolveExecutable(name)
      if not resolved then
        out(colors.red, "Program not found: " .. name)
        status = 127
      else
        local previousEnvironment = commandEnv
        local childVariables = {}
        for key, value in pairs(previousEnvironment) do childVariables[key] = value end
        for key, value in pairs(assignments) do childVariables[key] = value end
        commandEnv = childVariables
        local ok, result = pcall(runShellProgram, resolved, { table.unpack(args, 2) })
        commandEnv = previousEnvironment
        if not ok then
          out(colors.red, result)
          status = 1
        else
          status = type(result) == "number" and result or (result and 0 or 1)
        end
      end
    end
  end

  restoreAssignments()
  return status, flow
end

local function executeSimple(node)
  if not node.redirect then return executeSimpleRaw(node) end

  local target = expandWord(node.redirect.target)
  if target == "" then out(colors.red, "Redirection target is empty."); return 2 end
  local path = shell.resolve(target)
  if not path then out(colors.red, "Invalid redirection path: " .. target); return 1 end
  if isProtectedPath(path) then
    out(colors.red, "Refusing to redirect output to a protected path: " .. path)
    return 1
  end
  if fs.exists(path) and fs.isDir(path) then
    out(colors.red, "Redirection target is a directory: " .. path)
    return 1
  end

  local parent = fs.getDir(path)
  if parent == "" then parent = "/" end
  if not fs.exists(parent) or not fs.isDir(parent) then
    out(colors.red, "Redirection parent directory does not exist: " .. parent)
    return 1
  end

  local mode = node.redirect.mode == ">>" and "a" or "w"
  local handle, openError = fs.open(path, mode)
  if not handle then out(colors.red, "Cannot open output file: " .. tostring(openError)); return 1 end

  local previousCapture = outputCapture
  local previousSink = outputCaptureSink
  local previousSinkError = outputCaptureSinkError
  outputCapture = {}
  outputCaptureSink = function(value) handle.write(value) end
  outputCaptureSinkError = nil
  local ran, status, flow = pcall(executeSimpleRaw, { words = node.words })
  local sinkError = outputCaptureSinkError
  outputCapture = previousCapture
  outputCaptureSink = previousSink
  outputCaptureSinkError = previousSinkError

  local closeOk, closeError = pcall(handle.close)
  if not ran then
    out(colors.red, status)
    return 1
  end
  if sinkError then out(colors.red, "Cannot write output file: " .. tostring(sinkError)); return 1 end
  if not closeOk then out(colors.red, "Cannot close output file: " .. tostring(closeError)); return 1 end
  return tonumber(status) or 0, flow
end

local function executeNode(node)
  if node.kind == "simple" then return executeSimple(node) end
  if node.kind == "group" then return executeNodes(node.body) end
  if node.kind == "function" then
    shellFunctions[node.name] = node.body
    return 0
  end
  if node.kind == "chain" then
    local status, flow = executeNode(node.parts[1])
    lastStatus = status
    if flow then return status, flow end
    for i = 2, #node.parts do
      local part = node.parts[i]
      if (part.operator == "&&" and status == 0) or (part.operator == "||" and status ~= 0) then
        status, flow = executeNode(part.command)
        lastStatus = status
      end
      if flow then return status, flow end
    end
    return status
  end
  if node.kind == "if" then
    for _, branch in ipairs(node.branches) do
      local status = executeNode(branch.condition)
      lastStatus = status
      if status == 0 then return executeNodes(branch.body) end
    end
    if node.elseBody then return executeNodes(node.elseBody) end
    return 0
  end
  if node.kind == "for" then
    local loopStatus = 0
    for _, rawValue in ipairs(node.values) do
      shellVariables[node.name] = expandWord(rawValue)
      local status, flow = executeNodes(node.body)
      loopStatus = status
      if flow == "break" then return status end
      if flow and flow ~= "continue" then return status, flow end
      if exitRequested then return status, "exit" end
    end
    return loopStatus
  end
  if node.kind == "while" then
    local loopStatus = 0
    for _ = 1, 10000 do
      local conditionStatus = executeNode(node.condition)
      lastStatus = conditionStatus
      if conditionStatus ~= 0 then return loopStatus end
      local status, flow = executeNodes(node.body)
      loopStatus = status
      if flow == "break" then return status end
      if flow and flow ~= "continue" then return status, flow end
      if exitRequested then return status, "exit" end
    end
    out(colors.yellow, "Loop stopped after 10000 iterations.")
    return 1
  end
  return 0
end

executeNodes = function(nodes)
  local status = lastStatus
  for _, node in ipairs(nodes) do
    local flow
    status, flow = executeNode(node)
    lastStatus = status
    if flow then return status, flow end
    if exitRequested then return status, "exit" end
  end
  return status
end

local function copyTable(source)
  local result = {}
  for key, value in pairs(source) do result[key] = value end
  return result
end

captureCommand = function(source)
  local previousCapture = outputCapture
  local previousSink = outputCaptureSink
  local previousSinkError = outputCaptureSinkError
  local oldVariables = shellVariables
  local oldFunctions = shellFunctions
  local oldConfig = config
  local oldStatus = lastStatus
  local oldExit = exitRequested
  local oldPath = shell.path()
  local oldDir = shell.dir()
  local oldSubshellDepth = subshellDepth
  local oldPreviousDirectory = previousDirectory
  local buffer = {}

  outputCapture = buffer
  outputCaptureSink = nil
  outputCaptureSinkError = nil
  shellVariables = copyTable(oldVariables)
  shellFunctions = copyTable(oldFunctions)
  config = unserialize(serialize(oldConfig), defaults)
  subshellDepth = oldSubshellDepth + 1

  local ok, err = pcall(function()
    local ast, parseError, incomplete = parseShell(source)
    if ast then executeNodes(ast)
    elseif not incomplete then out(colors.red, parseError) end
  end)

  outputCapture = previousCapture
  outputCaptureSink = previousSink
  outputCaptureSinkError = previousSinkError
  shellVariables = oldVariables
  shellFunctions = oldFunctions
  config = oldConfig
  subshellDepth = oldSubshellDepth
  previousDirectory = oldPreviousDirectory
  lastStatus = oldStatus
  exitRequested = oldExit
  pcall(shell.setPath, oldPath)
  pcall(shell.setDir, oldDir)
  if not ok then buffer[#buffer + 1] = tostring(err) .. "\n" end
  return table.concat(buffer)
end

local function runShellScript(source, args, scriptPath)
  local ast, err, incomplete = parseShell(source)
  if not ast then
    out(colors.red, incomplete and "Incomplete shell script." or err)
    return 2
  end

  local oldVariables = shellVariables
  local oldFunctions = shellFunctions
  local oldArguments = shellArguments
  local oldConfig = config
  local oldStatus = lastStatus
  local oldExit = exitRequested
  local oldPath = shell.path()
  local oldDir = shell.dir()
  local oldSubshellDepth = subshellDepth
  local oldPreviousDirectory = previousDirectory

  shellVariables = copyTable(oldVariables)
  shellFunctions = copyTable(oldFunctions)
  shellArguments = copyTable(args or {})
  shellArguments[0] = scriptPath or shellArguments[0]
  config = unserialize(serialize(oldConfig), defaults)
  subshellDepth = oldSubshellDepth + 1
  lastStatus = 0

  local ok, status = pcall(executeNodes, ast)

  shellVariables = oldVariables
  shellFunctions = oldFunctions
  shellArguments = oldArguments
  config = oldConfig
  lastStatus = oldStatus
  exitRequested = oldExit
  subshellDepth = oldSubshellDepth
  previousDirectory = oldPreviousDirectory
  pcall(shell.setPath, oldPath)
  pcall(shell.setDir, oldDir)

  if not ok then
    out(colors.red, status)
    return 1
  end
  return tonumber(status) or 0
end

runShellProgram = function(path, args)
  if path:lower():match("%.sh$") or path:lower():match("%.shell$") then
    return runShellScript(readFile(path) or "", args, path)
  end
  return runExternalProgram(path, args)
end
runLine = function(line)
  local source = pendingScript == "" and line or (pendingScript .. "\n" .. line)
  local ast, err, incomplete = parseShell(source)
  if not ast then
    if incomplete then
      pendingScript = source
      return lastStatus
    end
    pendingScript = ""
    out(colors.red, err)
    lastStatus = 2
    return lastStatus
  end

  pendingScript = ""
  local ok, status, flow = pcall(executeNodes, ast)
  if not ok then
    out(colors.red, status)
    lastStatus = 1
  else
    if flow == "exit" then exitRequested = true end
    lastStatus = status or 0
  end
  return lastStatus
end

-- Terminal output and input editor
scrollback = {}
local suggestionPanelVisible = false
local SCROLLBACK_LIMIT = 500
local nativePrint, nativeWrite = print, write

local function currentColors()
  return term.getTextColor(), term.getBackgroundColor()
end

local function appendSegment(line, value, textColor, backgroundColor)
  if value == "" then return end
  local last = line[#line]
  if last and last.textColor == textColor and last.backgroundColor == backgroundColor then
    last.text = last.text .. value
  else
    line[#line + 1] = {
      text = value,
      textColor = textColor,
      backgroundColor = backgroundColor
    }
  end
end

local function trimScrollback()
  while #scrollback > SCROLLBACK_LIMIT do
    table.remove(scrollback, 1)
  end
end

captureExternalOutput = function(display, count)
  if not display or type(display.getLine) ~= "function" then return end
  local _, height = display.getSize()
  local first = 1
  local last = math.min(height, count or height)
  if outputCapture and not count then
    for y = height, 1, -1 do
      local text = display.getLine(y)
      local finish = #text
      while finish > 0 and text:sub(finish, finish) == " " do finish = finish - 1 end
      if finish > 0 then last = y; break end
    end
  end

  local added = false
  for y = first, last do
    local text, foreground, background = display.getLine(y)
    local finish = #text
    while finish > 0 and text:sub(finish, finish) == " " do finish = finish - 1 end

    if outputCapture then
      appendCapturedOutput((finish > 0 and text:sub(1, finish) or "") .. "\n")
    elseif finish > 0 then
      local line = {}
      for x = 1, finish do
        local foregroundColor = tonumber(foreground:sub(x, x), 16)
        local backgroundColor = tonumber(background:sub(x, x), 16)
        appendSegment(line, text:sub(x, x), 2 ^ (foregroundColor or 15), 2 ^ (backgroundColor or 0))
      end
      scrollback[#scrollback + 1] = line
      added = true
    end
  end

  if added and not count then scrollback[#scrollback + 1] = {} end
  trimScrollback()
end

rememberOutput = function(value, textColor, backgroundColor)
  value = tostring(value or "")
  textColor, backgroundColor = textColor or colors.white, backgroundColor or colors.black
  if #scrollback == 0 then scrollback[1] = {} end

  local width = term.getSize()
  local used = 0
  local current = scrollback[#scrollback]
  for _, segment in ipairs(current) do used = used + #segment.text end

  local chunk = {}
  local function flush()
    if #chunk > 0 then
      appendSegment(current, table.concat(chunk), textColor, backgroundColor)
      chunk = {}
    end
  end

  for i = 1, #value do
    local ch = value:sub(i, i)
    if ch == "\n" then
      flush()
      scrollback[#scrollback + 1] = {}
      current = scrollback[#scrollback]
      used = 0
      trimScrollback()
      current = scrollback[#scrollback]
    elseif ch == "\r" then

    else
      if used >= width then
        flush()
        scrollback[#scrollback + 1] = {}
        current = scrollback[#scrollback]
        used = 0
        trimScrollback()
        current = scrollback[#scrollback]
      end
      chunk[#chunk + 1] = ch
      used = used + 1
    end
  end
  flush()
  trimScrollback()
end

local suppressWriteCapture = false

_G.write = function(value)
  if outputCapture then
    if externalDisplayCaptureDepth > 0 then
      return nativeWrite(value)
    end
    appendCapturedOutput(value)
    return
  end
  if externalProgramDepth == 0 and not suppressWriteCapture then
    local textColor, backgroundColor = currentColors()
    rememberOutput(value, textColor, backgroundColor)
  end
  return nativeWrite(value)
end

_G.print = function(...)
  if outputCapture then
    if externalDisplayCaptureDepth > 0 then
      return nativePrint(...)
    end
    local values = {}
    for i = 1, select("#", ...) do
      values[i] = tostring(select(i, ...))
    end
    appendCapturedOutput(table.concat(values, "\t") .. "\n")
    return
  end
  if externalProgramDepth == 0 then
    local values = {}
    for i = 1, select("#", ...) do
      values[i] = tostring(select(i, ...))
    end
    local textColor, backgroundColor = currentColors()
    rememberOutput(
      table.concat(values, "\t") .. "\n",
      textColor,
      backgroundColor
    )
  end
  suppressWriteCapture = true
  local ok, err = pcall(nativePrint, ...)
  suppressWriteCapture = false
  if not ok then
    error(err, 2)
  end
end

local function selectionContains(selection, lineIndex, column)
  if not selection or not selection.anchor or not selection.finish then return false end
  local anchor, finish = selection.anchor, selection.finish
  if anchor.line > finish.line or (anchor.line == finish.line and anchor.column > finish.column) then anchor, finish = finish, anchor end
  if lineIndex < anchor.line or lineIndex > finish.line then return false end
  if anchor.line == finish.line then return lineIndex == anchor.line and column >= anchor.column and column <= finish.column end
  if lineIndex == anchor.line then return column >= anchor.column end
  if lineIndex == finish.line then return column <= finish.column end
  return true
end

local function drawStoredLine(line, width, lineIndex, selection)
  local column = 1
  for _, segment in ipairs(line or {}) do
    for i = 1, #segment.text do
      if column > width then return end
      if selectionContains(selection, lineIndex, column) then
        term.setTextColor(colors.white)
        term.setBackgroundColor(colors.blue)
      else
        term.setTextColor(segment.textColor or colors.white)
        term.setBackgroundColor(segment.backgroundColor or colors.black)
      end
      term.write(segment.text:sub(i, i))
      column = column + 1
    end
  end
end

local function shellInputStyles(value)
  local styles = {}
  for i = 1, #value do styles[i] = colors.white end

  local quote = nil
  local i = 1

  local function variableColor(name)
    local special = name == "USER" or name == "PATH" or name == "PWD"
      or name == "HOME" or name == "HOSTNAME" or name == "?"
      or name == "#" or name == "@" or name == "*"
    local defined = config.env[name] ~= nil or shellVariables[name] ~= nil
      or commandEnv[name] ~= nil or special
    return defined and colors.cyan or colors.yellow
  end

  local function markVariable(first, last, name)
    local color = variableColor(name)
    for n = first, last do styles[n] = color end
  end

  while i <= #value do
    local ch = value:sub(i, i)

    if quote ~= "'" and ch == "%" then
      local close = value:find("%", i + 1, true)
      if close then
        local name = value:sub(i + 1, close - 1)
        if name:match("^[%w_?@#]+$") then
          markVariable(i, close, name)
          i = close + 1
        else
          if quote then styles[i] = colors.lime end
          i = i + 1
        end
      else
        if quote then styles[i] = colors.lime end
        i = i + 1
      end
    elseif quote ~= "'" and ch == "$" then
      local rest = value:sub(i + 1)
      local name, last
      if rest:sub(1, 1) == "{" then
        local close = rest:find("}", 2, true)
        if close then
          name = rest:sub(2, close - 1)
          last = i + close
        end
      else
        name = rest:match("^([%a_][%w_]*)") or rest:match("^([%d?#@*])")
        if name then last = i + #name end
      end

      if name and name:match("^[%w_?@#]+$") then
        markVariable(i, last, name)
        i = last + 1
      else
        if quote then styles[i] = colors.lime end
        i = i + 1
      end
    elseif quote then
      styles[i] = colors.lime
      if ch == quote then quote = nil end
      i = i + 1
    elseif ch == "'" or ch == '"' then
      quote = ch
      styles[i] = colors.lime
      i = i + 1
    elseif ch == ";" or value:sub(i, i + 1) == "&&" or value:sub(i, i + 1) == "||" then
      styles[i] = colors.yellow
      if value:sub(i, i + 1) == "&&" or value:sub(i, i + 1) == "||" then
        styles[i + 1] = colors.yellow
        i = i + 2
      else
        i = i + 1
      end
    else
      i = i + 1
    end
  end

  return styles
end
local function luaInputStyles(value)
  local styles = {}
  for i = 1, #value do styles[i] = colors.white end

  local keywords = {
    ["and"] = true, ["break"] = true, ["do"] = true, ["else"] = true,
    ["elseif"] = true, ["end"] = true, ["false"] = true, ["for"] = true,
    ["function"] = true, ["if"] = true, ["in"] = true, ["local"] = true,
    ["nil"] = true, ["not"] = true, ["or"] = true, ["repeat"] = true,
    ["return"] = true, ["then"] = true, ["true"] = true, ["until"] = true,
    ["while"] = true
  }

  local i = 1
  while i <= #value do
    local ch = value:sub(i, i)
    if ch == "'" or ch == '"' then
      local quote = ch
      local j = i
      i = i + 1
      while i <= #value do
        local current = value:sub(i, i)
        if current == "\\" then
          i = i + 2
        elseif current == quote then
          i = i + 1
          break
        else
          i = i + 1
        end
      end
      for n = j, math.min(#value, i - 1) do styles[n] = colors.lime end
    elseif value:sub(i, i + 1) == "--" then
      for n = i, #value do styles[n] = colors.gray end
      break
    elseif ch:match("[%a_]") then
      local j = i
      while i <= #value and value:sub(i, i):match("[%w_]") do i = i + 1 end
      local word = value:sub(j, i - 1)
      local color = keywords[word] and colors.cyan or colors.white
      if word == "true" or word == "false" or word == "nil" then color = colors.yellow end
      for n = j, i - 1 do styles[n] = color end
    elseif ch:match("%d") then
      local j = i
      while i <= #value and value:sub(i, i):match("[%w%.]") do i = i + 1 end
      for n = j, i - 1 do styles[n] = colors.yellow end
    else
      i = i + 1
    end
  end
  return styles
end

local function drawStyledInput(value, first, last, styles, mask, selection)
  local selectionFirst, selectionLast
  if selection then
    selectionFirst = math.min(selection.anchor, selection.finish)
    selectionLast = math.max(selection.anchor, selection.finish)
  end
  local normalBackground = term.getBackgroundColor()
  for i = first, last do
    if selectionFirst and i > selectionFirst and i <= selectionLast then
      term.setTextColor(colors.white)
      term.setBackgroundColor(colors.blue)
    else
      term.setTextColor(styles and styles[i] or colors.white)
      term.setBackgroundColor(normalBackground)
    end
    term.write(mask or value:sub(i, i))
  end
  term.setBackgroundColor(normalBackground)
end

local function drawScrollback(offset, promptText, input, cursor, suggestions, suggestionIndex, selection, inputSelection)
  local width, height = term.getSize()
  term.setBackgroundColor(colors.black)
  term.setTextColor(colors.white)
  term.clear()

  local contentHeight = math.max(0, height - 1)
  local hasSuggestions = suggestions and #suggestions > 0
  local showPanel = suggestionPanelVisible and hasSuggestions and width >= 30 and contentHeight >= 4
  local panelWidth = showPanel and math.min(24, math.max(14, math.floor(width * 0.38))) or 0
  local historyWidth = showPanel and math.max(12, width - panelWidth - 1) or width
  local panelX = historyWidth + 2

  local last = math.max(1, #scrollback - offset)
  local first = math.max(1, last - contentHeight + 1)

  local y = 1
  for i = first, last do
    if y > contentHeight then break end
    term.setCursorPos(1, y)
    drawStoredLine(scrollback[i], historyWidth, i, selection)
    y = y + 1
  end

  if showPanel then
    for row = 1, contentHeight do
      term.setCursorPos(historyWidth + 1, row)
      term.setTextColor(colors.gray)
      term.setBackgroundColor(colors.black)
      term.write("|")
      term.setCursorPos(panelX, row)
      term.setTextColor(colors.black)
      term.setBackgroundColor(colors.gray)
      term.write(string.rep(" ", panelWidth))
    end

    local heading = ("Candidates [%d/%d]"):format(
      math.max(1, math.min(#suggestions, suggestionIndex or 1)),
      #suggestions
    )
    term.setCursorPos(panelX, 1)
    term.setTextColor(colors.white)
    term.setBackgroundColor(colors.gray)
    term.write(heading:sub(1, panelWidth))

    local visibleCount = math.max(0, contentHeight - 1)
    local selected = math.max(1, math.min(#suggestions, suggestionIndex or 1))
    local firstSuggestion = math.max(1, math.min(
      selected - math.floor(visibleCount / 2),
      #suggestions - visibleCount + 1
    ))

    for row = 1, visibleCount do
      local index = firstSuggestion + row - 1
      if index > #suggestions then break end
      local candidate = input .. tostring(suggestions[index])
      local selectedRow = index == selected
      term.setCursorPos(panelX, row + 1)
      term.setBackgroundColor(selectedRow and colors.blue or colors.gray)
      term.setTextColor(selectedRow and colors.white or colors.black)
      local marker = selectedRow and "> " or "  "
      local text = marker .. candidate
      term.write(text:sub(1, panelWidth))
    end


  end

  term.setCursorPos(1, height)
  term.setBackgroundColor(colors.black)
  term.setTextColor(colors.lime)

  local matchCount = tostring(suggestions and #suggestions or 0)
  local counter = "[" .. matchCount .. "]"
  if #counter >= width then
    counter = width > 1 and matchCount:sub(- (width - 1)) or ""
  end
  local counterWidth = #counter
  local counterX = width - counterWidth + 1
  local promptLimit = math.max(0, width - counterWidth - 1)
  local shownPrompt = promptText:sub(1, promptLimit)
  term.write(shownPrompt)
  local promptWidth = #shownPrompt
  local available = math.max(0, width - counterWidth - promptWidth - 1)
  local inputOffset = math.max(0, cursor - available + 1)
  local visibleEnd = math.min(#input, inputOffset + available)

  if available > 0 and visibleEnd > inputOffset then
    local styles = shellInputStyles(input)
    drawStyledInput(input, inputOffset + 1, visibleEnd, styles, nil, inputSelection)
  end

  local used = promptWidth + math.max(0, visibleEnd - inputOffset)
  local suffixSpace = math.max(0, width - counterWidth - used - 1)
  if hasSuggestions and cursor == #input and suffixSpace > 0 then
    term.setTextColor(colors.gray)
    term.write(tostring(suggestions[suggestionIndex or 1]):sub(1, suffixSpace))
  end

  if counterWidth > 0 then
    term.setCursorPos(counterX, height)
    term.setTextColor(colors.gray)
    term.setBackgroundColor(colors.black)
    term.write(counter)
  end

  local cursorX = math.min(math.max(1, width - counterWidth), math.max(1, promptWidth + cursor - inputOffset + 1))
  term.setCursorPos(cursorX, height)
  term.setCursorBlink(true)
  term.setTextColor(colors.white)
  term.setBackgroundColor(colors.black)
end

local LineEditorModule = dofile(APP_DIR .. "/core/line_editor.lua")
local LineEditor = LineEditorModule.new({
  keys = keys,
  getClipboard = function() return clipboard end,
  getKillBuffer = function() return killBuffer end,
  setKillBuffer = function(value) killBuffer = value end
})
local insertLineText = LineEditor.insertLineText
local removeLineSelection = LineEditor.removeLineSelection
local clampLineCursor = LineEditor.clampLineCursor
local extendLineSelection = LineEditor.extendLineSelection
local getInputSelectionText = LineEditor.getInputSelectionText
local function getScrollbackSelectionText(selection)
  return LineEditor.getScrollbackSelectionText(selection, scrollback)
end
local getLineSuggestions = LineEditor.getLineSuggestions
local handleLineEditorInputEvent = LineEditor.handleLineEditorInputEvent
local handleCommonLineEditorKey = LineEditor.handleCommonLineEditorKey

readLineTerminal = function(replaceChar, commandHistory, completion, default, syntax, scrollPrompt)
  local startX, startY = term.getCursorPos()
  local width = term.getSize()
  local input = default or ""
  local cursor = #input
  local historyIndex = #(commandHistory or {}) + 1
  local suggestions = {}
  local suggestionIndex = 1
  local inputSelection
  local selection
  local draggingInput, draggingScrollback = false, false
  local inputScroll = 0
  local suppressAltChar
  local ctrlDown, altDown, shiftDown = false, false, false
  local mask = type(replaceChar) == "string" and replaceChar:sub(1, 1) or nil

  local function complete()
    suggestions = getLineSuggestions(completion, input)
    suggestionIndex = 1
  end

  local scrollOffset, scrollDirty = 0, true

  local function render()
    if syntax == "lua" and scrollPrompt then
      local screenWidth, screenHeight = term.getSize()
      local contentHeight = math.max(1, screenHeight - 1)
      local historyEnd = math.max(0, #scrollback - 1)
      local maxOffset = math.max(0, historyEnd - contentHeight)
      scrollOffset = math.max(0, math.min(maxOffset, scrollOffset))

      if scrollDirty then
        local last = math.max(0, historyEnd - scrollOffset)
        local first = math.max(1, last - contentHeight + 1)
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.white)
        term.clear()
        local row = 1
        for lineIndex = first, last do
          if row > contentHeight then break end
          term.setCursorPos(1, row)
          drawStoredLine(scrollback[lineIndex], screenWidth, lineIndex, selection)
          row = row + 1
        end
        scrollDirty = false
      end

      width = screenWidth
      startX = math.min(screenWidth, #scrollPrompt + 1)
      startY = screenHeight

      term.setCursorPos(1, startY)
      term.setBackgroundColor(colors.black)
      term.setTextColor(colors.white)
      term.write(string.rep(" ", screenWidth))
      term.setCursorPos(1, startY)
      term.setTextColor(colors.purple)
      term.write(scrollPrompt:sub(1, screenWidth))
      term.setTextColor(colors.white)
    end

    width = term.getSize()
    local available = math.max(1, width - startX + 1)
    local visibleInput = input:gsub("\n", " ")
    local scroll = math.max(0, cursor - available + 1)
    inputScroll = scroll
    local text = visibleInput:sub(scroll + 1, scroll + available)

    term.setCursorPos(startX, startY)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.write(string.rep(" ", available))
    term.setCursorPos(startX, startY)
    if mask then
      drawStyledInput(visibleInput, scroll + 1, scroll + #text, nil, mask, inputSelection)
    else
      local styles = syntax == "lua" and luaInputStyles(input) or nil
      drawStyledInput(visibleInput, scroll + 1, scroll + #text, styles, nil, inputSelection)
    end

    local x = math.min(width, startX + cursor - scroll)
    if not mask and cursor == #input and #suggestions > 0 and x < width then
      term.setCursorPos(x, startY)
      term.setTextColor(colors.gray)
      term.setBackgroundColor(colors.black)
      term.write(suggestions[suggestionIndex]:sub(1, width - x + 1))
    end
    term.setCursorPos(x, startY)
    term.setTextColor(colors.white)
    term.setBackgroundColor(colors.black)
    term.setCursorBlink(true)
  end

  local function update(value, position)
    if syntax == "lua" and scrollPrompt and scrollOffset > 0 then
      scrollOffset = 0
      scrollDirty = true
    end
    input = value
    cursor = position == nil and #input or clampLineCursor(input, position)
    inputSelection = nil
    if selection then scrollDirty = true end
    selection = nil
    draggingInput, draggingScrollback = false, false
    complete()
    render()
  end

  local function insert(value)
    local updated, position = insertLineText(input, cursor, inputSelection, value)
    if updated ~= nil then update(updated, position) end
  end

  local function moveCursor(position, extend)
    position = clampLineCursor(input, position)
    if extend then
      cursor, inputSelection = extendLineSelection(cursor, inputSelection, position, function()
        if selection then selection = nil; scrollDirty = true end
      end, render)
    else
      inputSelection = nil
      update(input, position)
    end
  end

  local function removeSelection()
    local updated, position = removeLineSelection(input, inputSelection)
    if updated == nil then inputSelection = nil; return false end
    update(updated, position)
    return true
  end

  local function inputPositionAt(x)
    return math.max(0, math.min(#input, inputScroll + x - startX))
  end

  local function scrollbackLineAt(row)
    local _, screenHeight = term.getSize()
    local contentHeight = math.max(1, screenHeight - 1)
    if row < 1 or row > contentHeight then return nil end
    local historyEnd = math.max(0, #scrollback - 1)
    local last = math.max(0, historyEnd - scrollOffset)
    local first = math.max(1, last - contentHeight + 1)
    local lineIndex = first + row - 1
    if lineIndex > last then return nil end
    return lineIndex
  end

  local function copyInputSelection(copyWholeLine)
    local selected = getInputSelectionText(input, inputSelection)
    if selected then
      setClipboard(selected)
      killBuffer = clipboard
      return true
    end
    if copyWholeLine then
      setClipboard(input)
      killBuffer = clipboard
      return true
    end
    return false
  end

  local function copyScrollbackSelection()
    local selected = getScrollbackSelectionText(selection)
    if not selected then return false end
    setClipboard(selected)
    killBuffer = clipboard
    return true
  end

  local function copyReplSelection()
    return copyInputSelection(false) or copyScrollbackSelection()
  end

  local function handleCommonKey(key)
    return handleCommonLineEditorKey(key, ctrlDown, altDown, shiftDown, {
      input = input,
      cursor = cursor,
      update = update,
      insert = insert,
      moveCursor = moveCursor,
      removeSelection = removeSelection,
      copySelection = copyReplSelection,
      redraw = render,
      setSuppressAltChar = function(value) suppressAltChar = value end,
      historyUp = function()
        if commandHistory and historyIndex > 1 then
          historyIndex = historyIndex - 1
          update(commandHistory[historyIndex] or "")
        end
      end,
      historyDown = function()
        if commandHistory and historyIndex < #commandHistory then
          historyIndex = historyIndex + 1
          update(commandHistory[historyIndex] or "")
        else
          historyIndex = #(commandHistory or {}) + 1
          update("")
        end
      end,
      acceptSuggestion = function()
        if #suggestions > 0 then insert(suggestions[suggestionIndex]) end
      end,
      nextSuggestion = function()
        if #suggestions > 0 then
          suggestionIndex = suggestionIndex % #suggestions + 1
          render()
        end
      end,
      previousSuggestion = function()
        if #suggestions > 0 then
          suggestionIndex = (suggestionIndex - 2) % #suggestions + 1
          render()
        end
      end
    })
  end

  complete()
  render()

  while true do
    local event, eventValue, mouseX, mouseY = os.pullEvent()
    if event == "mouse_click" and syntax == "lua" and scrollPrompt and (eventValue == 1 or eventValue == 2) then
      if mouseY == startY and mouseX >= startX and mouseX <= width then
        if eventValue == 1 then
          local position = inputPositionAt(mouseX)
          inputSelection = { anchor = position, finish = position }
          if selection then selection = nil; scrollDirty = true end
          cursor = position
          draggingInput = true
          draggingScrollback = false
          render()
        elseif not copyInputSelection(false) then
          copyInputSelection(true)
          render()
        end
      elseif mouseY < startY then
        local lineIndex = scrollbackLineAt(mouseY)
        if eventValue == 1 and lineIndex then
          selection = {
            anchor = { line = lineIndex, column = math.max(1, mouseX) },
            finish = { line = lineIndex, column = math.max(1, mouseX) }
          }
          inputSelection = nil
          draggingInput = false
          draggingScrollback = true
          scrollDirty = true
          render()
        elseif eventValue == 2 then
          if not copyScrollbackSelection() and lineIndex then
            local chunks = {}
            for _, segment in ipairs(scrollback[lineIndex] or {}) do
              chunks[#chunks + 1] = segment.text
            end
            setClipboard(table.concat(chunks))
            killBuffer = clipboard
          end
          render()
        end
      end
    elseif event == "mouse_drag" and syntax == "lua" and scrollPrompt and eventValue == 1 then
      if draggingInput and mouseY == startY then
        local position = inputPositionAt(mouseX)
        if not inputSelection then inputSelection = { anchor = cursor, finish = position }
        else inputSelection.finish = position end
        cursor = position
        render()
      elseif draggingScrollback and selection then
        local _, screenHeight = term.getSize()
        local contentHeight = math.max(1, screenHeight - 1)
        local row = math.max(1, math.min(contentHeight, mouseY))
        local lineIndex = scrollbackLineAt(row)
        if lineIndex then
          selection.finish = {
            line = lineIndex,
            column = math.max(1, math.min(width, mouseX))
          }
          scrollDirty = true
          render()
        end
      end
    elseif event == "mouse_up" and syntax == "lua" and scrollPrompt and eventValue == 1 then
      draggingInput = false
      draggingScrollback = false
    elseif event == "mouse_scroll" and syntax == "lua" and scrollPrompt then
      local _, screenHeight = term.getSize()
      local contentHeight = math.max(1, screenHeight - 1)
      local maxOffset = math.max(0, #scrollback - 1 - contentHeight)
      scrollOffset = math.max(0, math.min(maxOffset, scrollOffset - eventValue * 3))
      scrollDirty = true
      render()
    elseif event == "term_resize" and syntax == "lua" and scrollPrompt then
      scrollDirty = true
      render()
    elseif event == "char" or event == "paste" or event == "key_up" then
      ctrlDown, altDown, shiftDown, suppressAltChar =
        handleLineEditorInputEvent(event, eventValue, ctrlDown, altDown, shiftDown, suppressAltChar, insert)
    elseif event == "key" then
      ctrlDown, altDown, shiftDown, suppressAltChar =
        handleLineEditorInputEvent(event, eventValue, ctrlDown, altDown, shiftDown, suppressAltChar, insert)
      if syntax == "lua" and scrollPrompt and eventValue == keys.pageUp then
        local _, screenHeight = term.getSize()
        local contentHeight = math.max(1, screenHeight - 1)
        local maxOffset = math.max(0, #scrollback - 1 - contentHeight)
        scrollOffset = math.min(maxOffset, scrollOffset + math.max(1, contentHeight - 1))
        scrollDirty = true
        render()
      elseif syntax == "lua" and scrollPrompt and eventValue == keys.pageDown then
        local _, screenHeight = term.getSize()
        local contentHeight = math.max(1, screenHeight - 1)
        scrollOffset = math.max(0, scrollOffset - math.max(1, contentHeight - 1))
        scrollDirty = true
        render()
      else
        local handled = handleCommonKey(eventValue)
        if handled == "exit" then
          term.setCursorBlink(false)
          return nil
        elseif not handled and eventValue == keys.left then
          if cursor > 0 then moveCursor(cursor - 1, false) end
        elseif not handled and eventValue == keys.right then
          if cursor < #input then moveCursor(cursor + 1, false)
          elseif #suggestions > 0 then insert(suggestions[suggestionIndex]) end
        elseif not handled and eventValue == keys.enter then
          if syntax == "lua" and scrollPrompt and scrollOffset > 0 then
            scrollOffset = 0
            scrollDirty = true
            render()
          end
          term.setCursorBlink(false)
          term.setCursorPos(math.min(width, startX + math.min(cursor, math.max(0, width - startX))), startY)
          if syntax == "lua" and scrollPrompt then
            if input ~= "" then
              rememberOutput(scrollPrompt, colors.purple, colors.black)
              rememberOutput(input:gsub("\n", " ") .. "\n", colors.white, colors.black)
            end
          else
            print()
          end
          return input
        end
      end
    end
  end
end

_G.read = function(replaceChar, commandHistory, completion, default)
  if replaceChar ~= nil and type(replaceChar) ~= "string" then
    error("bad argument #1 (expected string, got " .. type(replaceChar) .. ")", 2)
  end
  if commandHistory ~= nil and type(commandHistory) ~= "table" then
    error("bad argument #2 (expected table, got " .. type(commandHistory) .. ")", 2)
  end
  if completion ~= nil and type(completion) ~= "function" then
    error("bad argument #3 (expected function, got " .. type(completion) .. ")", 2)
  end
  if default ~= nil and type(default) ~= "string" then
    error("bad argument #4 (expected string, got " .. type(default) .. ")", 2)
  end
  return readLineTerminal(replaceChar, commandHistory, completion, default)
end

local function readCommandLine(promptText, commandHistory, completion)
  local input, cursor, historyIndex, offset = "", 0, #commandHistory + 1, 0
  local _, screenHeight = term.getSize()
  local suggestions, selection = nil, nil
  local inputSelection
  local suppressAltChar
  local suggestionIndex = 1

  local function refreshSuggestions()
    local options = getLineSuggestions(completion, input)
    suggestions = #options > 0 and options or nil
    suggestionIndex = 1
  end

  local function redraw()
    drawScrollback(offset, promptText, input, cursor, suggestions, suggestionIndex, selection, inputSelection)
  end

  local function update(value, position)
    input = value
    cursor = position == nil and #input or clampLineCursor(input, position)
    inputSelection = nil
    offset = 0
    refreshSuggestions()
    redraw()
  end

  local function insert(value)
    local updated, position = insertLineText(input, cursor, inputSelection, value)
    if updated ~= nil then update(updated, position) end
  end

  local function moveCursor(position, extend)
    position = clampLineCursor(input, position)
    if extend then
      cursor, inputSelection = extendLineSelection(cursor, inputSelection, position, function()
        selection = nil
      end, redraw)
    else
      inputSelection = nil
      update(input, position)
    end
  end

  local function removeInputSelection()
    local updated, position = removeLineSelection(input, inputSelection)
    if updated == nil then inputSelection = nil; return false end
    update(updated, position)
    return true
  end

  local function copySelection()
    local selected = getInputSelectionText(input, inputSelection)
      or getScrollbackSelectionText(selection)
    if not selected then return false end
    setClipboard(selected)
    killBuffer = clipboard
    return true
  end

  refreshSuggestions()
  redraw()

  local ctrlDown, altDown, shiftDown = false, false, false
  local function handleCommonKey(key)
    return handleCommonLineEditorKey(key, ctrlDown, altDown, shiftDown, {
      input = input,
      cursor = cursor,
      update = update,
      insert = insert,
      moveCursor = moveCursor,
      removeSelection = removeInputSelection,
      copySelection = copySelection,
      redraw = redraw,
      setSuppressAltChar = function(value) suppressAltChar = value end,
      historyUp = function()
        if historyIndex > 1 then
          historyIndex = historyIndex - 1
          update(commandHistory[historyIndex] or "")
        end
      end,
      historyDown = function()
        if historyIndex < #commandHistory then
          historyIndex = historyIndex + 1
        else
          historyIndex = #commandHistory + 1
        end
        update(commandHistory[historyIndex] or "")
      end,
      acceptSuggestion = function()
        if suggestions then insert(suggestions[suggestionIndex]) end
      end,
      nextSuggestion = function()
        if suggestions then
          suggestionIndex = suggestionIndex % #suggestions + 1
          redraw()
        end
      end,
      previousSuggestion = function()
        suggestionPanelVisible = not suggestionPanelVisible
        redraw()
      end
    })
  end

  while true do
    local event, eventValue, mouseX, mouseY = os.pullEvent()
    if event == "mouse_click" and (eventValue == 1 or eventValue == 2) then
      inputSelection = nil
      local _, screenHeight = term.getSize()
      local contentHeight = math.max(0, screenHeight - 1)
      if mouseX >= 1 and mouseX <= term.getSize() and mouseY >= 1 and mouseY <= contentHeight then
        local last = math.max(1, #scrollback - offset)
        local first = math.max(1, last - contentHeight + 1)
        local lineIndex = first + mouseY - 1
        local line = scrollback[lineIndex]
        if line then
          if eventValue == 1 then
            selection = { anchor = { line = lineIndex, column = mouseX }, finish = { line = lineIndex, column = mouseX } }
            redraw()
          else
            if copySelection() then
              out(colors.lime, "Selection copied. Use Ctrl+Y, Ctrl+Shift+V or clip.")
            else
              local chunks = {}
              for _, segment in ipairs(line) do chunks[#chunks + 1] = segment.text end
              setClipboard(table.concat(chunks))
              killBuffer = clipboard
              out(colors.lime, "Console line copied. Use Ctrl+Y, Ctrl+Shift+V or clip.")
            end
            redraw()
          end
        end
      end
    elseif event == "mouse_drag" and eventValue == 1 then
      local _, screenHeight = term.getSize()
      local contentHeight = math.max(0, screenHeight - 1)
      if selection and mouseY >= 1 and mouseY <= contentHeight then
        local last = math.max(1, #scrollback - offset)
        local first = math.max(1, last - contentHeight + 1)
        selection.finish = {
          line = math.max(first, math.min(last, first + mouseY - 1)),
          column = math.max(1, math.min(term.getSize(), mouseX))
        }
        redraw()
      end
    elseif event == "mouse_up" and eventValue == 1 then
      redraw()
    elseif event == "mouse_scroll" then
      offset = math.max(0, math.min(math.max(0, #scrollback - math.max(1, screenHeight - 1)), offset - eventValue * 3))
      redraw()
    elseif event == "term_resize" then
      local _, newHeight = term.getSize()
      screenHeight = newHeight
      offset = math.min(offset, math.max(0, #scrollback - math.max(1, screenHeight - 1)))
      redraw()
    elseif event == "char" or event == "paste" or event == "key_up" then
      ctrlDown, altDown, shiftDown, suppressAltChar =
        handleLineEditorInputEvent(event, eventValue, ctrlDown, altDown, shiftDown, suppressAltChar, insert)
    elseif event == "key" then
      ctrlDown, altDown, shiftDown, suppressAltChar =
        handleLineEditorInputEvent(event, eventValue, ctrlDown, altDown, shiftDown, suppressAltChar, insert)
      local handled = handleCommonKey(eventValue)
        if handled == "exit" then
          term.setCursorBlink(false)
          return nil
        elseif not handled and eventValue == keys.left then
          if suggestions and #suggestions > 1 then
            suggestionIndex = (suggestionIndex - 2) % #suggestions + 1
            redraw()
          elseif cursor > 0 then
            moveCursor(cursor - 1, false)
          end
        elseif not handled and eventValue == keys.right then
          if suggestions and #suggestions > 1 then
            suggestionIndex = suggestionIndex % #suggestions + 1
            redraw()
          elseif cursor < #input then
            moveCursor(cursor + 1, false)
          elseif suggestions then
            insert(suggestions[suggestionIndex])
          end
        elseif not handled and eventValue == keys.enter then
          term.setCursorBlink(false)
          suggestions = nil
          offset = 0
          redraw()
          rememberOutput(promptText, colors.lime, colors.black)
          rememberOutput(input, colors.white, colors.black)
          print()
          return input
        end
      end
    end
  end


local function copyState(value, seen)
  if type(value) ~= "table" then return value end
  seen = seen or {}
  if seen[value] then return seen[value] end
  local result = {}
  seen[value] = result
  for key, item in pairs(value) do
    result[copyState(key, seen)] = copyState(item, seen)
  end
  return result
end

local function createSelfTestApi()
  local api = {
    APP_DIR = APP_DIR,
    VERSION = VERSION,
    fs = fs,
    shell = shell,
    os = os,
    disk = disk,
    commands = commands,
    clipboardPath = CLIPBOARD,
    diskSides = diskSides,
    readFile = readFile,
    writeFile = writeFile,
    getClipboard = function() return clipboard end,
    setClipboard = setClipboard,
    persistClipboard = function(value) return writeFile(CLIPBOARD, tostring(value or "")) end,
    getShellVariable = getShellVariable,
    complete = function(value) return complete(value) end
  }

  api.invoke = function(name, ...)
    local words = { name }
    for index = 1, select("#", ...) do
      words[#words + 1] = select(index, ...)
    end
    local status = executeSimpleRaw({ words = words })
    return tonumber(status) or 0
  end

  api.runLine = function(line)
    return runLine(line)
  end

  api.capture = function(callback)
    if type(callback) ~= "function" then error("capture expects a function", 2) end
    local previousCapture = outputCapture
    local previousSink = outputCaptureSink
    local previousSinkError = outputCaptureSinkError
    local buffer = {}

    outputCapture = buffer
    outputCaptureSink = nil
    outputCaptureSinkError = nil

    local ok, result = pcall(callback)

    outputCapture = previousCapture
    outputCaptureSink = previousSink
    outputCaptureSinkError = previousSinkError
    return ok, result, table.concat(buffer)
  end

  api.snapshot = function()
    return {
      config = copyState(config),
      shellVariables = copyState(shellVariables),
      shellFunctions = copyState(shellFunctions),
      shellArguments = copyState(shellArguments),
      commandEnv = copyState(commandEnv),
      history = copyState(history),
      links = copyState(links),
      shellPath = shell.path(),
      shellDir = shell.dir(),
      previousDirectory = previousDirectory,
      lastStatus = lastStatus,
      exitRequested = exitRequested,
      pendingScript = pendingScript,
      subshellDepth = subshellDepth,
      clipboard = clipboard,
      killBuffer = killBuffer,
      clipboardFileExists = fs.exists(CLIPBOARD),
      clipboardFile = readFile(CLIPBOARD)
    }
  end

  api.restore = function(snapshot)
    if type(snapshot) ~= "table" then error("restore expects a snapshot", 2) end
    config = copyState(snapshot.config or defaults)
    shellVariables = copyState(snapshot.shellVariables or {})
    shellFunctions = copyState(snapshot.shellFunctions or {})
    shellArguments = copyState(snapshot.shellArguments or { [0] = "rshell" })
    commandEnv = copyState(snapshot.commandEnv or {})
    history = copyState(snapshot.history or {})
    for key in pairs(links) do links[key] = nil end
    for key, value in pairs(snapshot.links or {}) do links[key] = value end
    previousDirectory = snapshot.previousDirectory or "/"
    lastStatus = snapshot.lastStatus or 0
    exitRequested = snapshot.exitRequested == true
    pendingScript = snapshot.pendingScript or ""
    subshellDepth = snapshot.subshellDepth or 0
    clipboard = snapshot.clipboard or ""
    killBuffer = snapshot.killBuffer or ""

    pcall(shell.setPath, snapshot.shellPath or DEFAULT_PATH)
    pcall(shell.setDir, snapshot.shellDir or "/")

    if snapshot.clipboardFileExists then
      writeFile(CLIPBOARD, snapshot.clipboardFile or "")
    elseif fs.exists(CLIPBOARD) then
      fs.delete(CLIPBOARD)
    end
    writeFile(CONFIG_PATH, serialize(config))
    saveLinks()
  end

  return api
end

command("selftest", "Run the built-in Radiance Shell test suite", function(args)
  if args[2] ~= nil then usage("selftest"); return 2 end

  local testPath = APP_DIR .. "/tests/selftest.lua"
  local api = createSelfTestApi()
  local testEnvironment = setmetatable({
    RADIANCE_SELFTEST_API = api
  }, { __index = _ENV })

  local chunk, loadError = loadfile(testPath, "t", testEnvironment)
  if not chunk then
    out(colors.red, "selftest: cannot load test suite: " .. tostring(loadError))
    return 1
  end

  local loaded, runner = pcall(chunk)
  if not loaded or type(runner) ~= "function" then
    out(colors.red, "selftest: invalid test suite: " .. tostring(runner))
    return 1
  end

  local ok, result = pcall(runner)
  if not ok then
    out(colors.red, "selftest: test runner failed: " .. tostring(result))
    return 1
  end
  if type(result) ~= "table" or type(result.lines) ~= "table" then
    out(colors.red, "selftest: test suite returned an invalid result")
    return 1
  end

  for _, line in ipairs(result.lines) do print(line) end
  print(result.summary or "Radiance Shell self-test finished.")
  return (tonumber(result.failed) or 0) > 0 and 1 or 0
end)

if multishell and multishell.setTitle and multishell.getCurrent then
  multishell.setTitle(multishell.getCurrent(), "Radiance Shell")
end

if config.showWelcome then
  paint(colors and colors.yellow or 1)
  print("Radiance Shell " .. VERSION)
  reset()
end

while not exitRequested do
  local promptText = prompt()
  local line = readCommandLine(promptText, history, complete)

  if line == nil then break end

  if line ~= "" then
    history[#history + 1] = line
    saveHistory()
    runLine(line)
  end
end