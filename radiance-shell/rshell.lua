local VERSION = "1.8.6"

-- files && dirs
local APP_DIR = "/usr/lib/radiance-shell"
local CONFIG_PATH = APP_DIR .. "/config.cfg"
local HISTORY_DIR = APP_DIR .. "/history"
local HISTORY_PATH = HISTORY_DIR .. "/history"
local LUA_HISTORY = HISTORY_DIR .. "/lua_history"
local CLIPBOARD = HISTORY_DIR .. "/clipboard"
local DEFAULT_PATH = shell.path()

-- ta archive local vars
local taByte, taChar, taSub, taConcat = string.byte, string.char, string.sub, table.concat
local taBand, taBor, taLshift, taRshift = bit32.band, bit32.bor, bit32.lshift, bit32.rshift
local TA_FILE_ARCHIVE_MAGIC = "\0TINYARC\1"
local TA_WINDOW_SIZE = 4096
local TA_MAX_DISTANCE = 4098
local TA_MAX_MATCH = 18
local TA_OUTPUT_BLOCK = 256

-- other stuff
local clipboard = ""
local suppressClipboardSave = false
local luaReplIsActive = false
local killBuffer = ""
local rememberOutput
local extDepth = 0
local extDisplayCapture = 0
local runExtProgram
local runScriptOrProgram
local captureExtOutput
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
  aliases = { ll = "ls", la = "ls -a", cls = "clear", [".."] = "cd .." },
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
  local h = fs.open(path, "r")
  if not h then return nil end
  local value = h.readAll()
  h.close()
  return value
end

local function writeFile(path, value)
  local h = fs.open(path, "w")
  if not h then return false end
  h.write(value)
  h.close()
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
  if not suppressClipboardSave then
    return writeFile(CLIPBOARD, clipboard)
  end
  return true
end

local function serialise(value)
  return textutils.serialize(value, { allow_repetitions = true })
end

local function unserialise(value, fallback)
  if not value then return fallback end
  local ok, result = pcall(textutils.unserialize, value)
  if ok and type(result) == "table" then return result end
  return fallback
end

clipboard = readFile(CLIPBOARD) or ""

ensure(APP_DIR); ensure(HISTORY_DIR)


local FILE_TIMES_PATH = APP_DIR .. "/file_times"
local LINKS_PATH = APP_DIR .. "/links.db"
local FILE_TIMES_KEY = fs.combine("/", FILE_TIMES_PATH)
local LINKS_KEY = fs.combine("/", LINKS_PATH)
local nativeFsOpen = fs.open
local nativeShellResolve = shell.resolve
local fileTimes = unserialise(readFile(FILE_TIMES_PATH), {})
local links = unserialise(readFile(LINKS_PATH), {})
local function pathKey(path) return fs.combine("/", path) end
local function nowMilliseconds()
  return os.epoch and os.epoch("utc") or math.floor(os.clock() * 1000)
end
local function saveTable(path, value)
  local handle = nativeFsOpen(path, "w")
  if not handle then return false end
  handle.write(serialise(value))
  handle.close()
  return true
end
local function saveFileTimes()
  return saveTable(FILE_TIMES_PATH, fileTimes)
end
local function saveLinks()
  return saveTable(LINKS_PATH, links)
end
local function markFileTime(path, existed)
  local key = pathKey(path)
  if key == FILE_TIMES_KEY or key == LINKS_KEY then return end
  local item = fileTimes[key] or {}
  local now = nowMilliseconds()
  if not existed and not item.created then item.created = now end
  item.modified = now
  fileTimes[key] = item
  saveFileTimes()
end
local function clearFileTimes(path)
  local key = pathKey(path)
  local changed = false
  for name in pairs(fileTimes) do
    if name == key or name:sub(1, #key + 1) == key .. "/" then
      fileTimes[name] = nil
      changed = true
    end
  end
  if changed then saveFileTimes() end
end
local function moveFileTimes(source, destination)
  source, destination = pathKey(source), pathKey(destination)
  local moved = {}
  for name, value in pairs(fileTimes) do
    if name == source or name:sub(1, #source + 1) == source .. "/" then
      moved[destination .. name:sub(#source + 1)] = value
      fileTimes[name] = nil
    end
  end
  for name, value in pairs(moved) do fileTimes[name] = value end
  if next(moved) then saveFileTimes() end
end
local function formatFileTime(value)
  if type(value) ~= "number" then return "unknown" end
  local ok, result = pcall(os.date, "%Y-%m-%d %H:%M:%S", math.floor(value / 1000))
  return ok and result or tostring(value)
end
local normalizedLinks = {}
for name, target in pairs(links) do
  if type(name) == "string" and type(target) == "string" then
    normalizedLinks[pathKey(name)] = pathKey(target)
  end
end
links = normalizedLinks
local function resolveLinkPath(path)
  local resolved = pathKey(path)
  for _ = 1, 16 do
    local match, target
    for name, value in pairs(links) do
      if (resolved == name or resolved:sub(1, #name + 1) == name .. "/")
        and (not match or #name > #match) then
        match, target = name, value
      end
    end
    if not match then return resolved end
    resolved = pathKey(target .. resolved:sub(#match + 1))
  end
  return nil
end
local function rawShellPath(path)
  return pathKey(nativeShellResolve(path))
end
local function resolveLinkTarget(path, newLink)
  local resolved = pathKey(path)
  for _ = 1, 16 do
    if resolved == newLink or resolved:sub(1, #newLink + 1) == newLink .. "/" then
      return nil
    end
    local match, target
    for name, value in pairs(links) do
      if (resolved == name or resolved:sub(1, #name + 1) == name .. "/")
        and (not match or #name > #match) then
        match, target = name, value
      end
    end
    if not match then return resolved end
    resolved = pathKey(target .. resolved:sub(#match + 1))
  end
  return nil
end
shell.resolve = function(path)
  return resolveLinkPath(nativeShellResolve(path))
end
local nativeFsMakeDir, nativeFsDelete = fs.makeDir, fs.delete
local nativeFsMove, nativeFsCopy = fs.move, fs.copy
fs.open = function(path, mode)
  local existed = fs.exists(path)
  local handle, err = nativeFsOpen(path, mode)
  if handle and type(mode) == "string" and (mode:find("w", 1, true) or mode:find("a", 1, true)) then
    markFileTime(path, existed)
  end
  return handle, err
end
fs.makeDir = function(path)
  local existed = fs.exists(path)
  local result = table.pack(nativeFsMakeDir(path))
  if not existed and fs.exists(path) then markFileTime(path, false) end
  return table.unpack(result, 1, result.n)
end
fs.delete = function(path)
  local key = pathKey(path)
  local result = table.pack(nativeFsDelete(path))
  clearFileTimes(key)
  local changed = false
  for name in pairs(links) do
    if name == key or name:sub(1, #key + 1) == key .. "/" then
      links[name] = nil
      changed = true
    end
  end
  if changed then saveLinks() end
  return table.unpack(result, 1, result.n)
end
fs.move = function(source, destination)
  local from, to = pathKey(source), pathKey(destination)
  local result = table.pack(nativeFsMove(source, destination))
  moveFileTimes(from, to)
  local moved, changed = {}, false
  for name, target in pairs(links) do
    if name == from or name:sub(1, #from + 1) == from .. "/" then
      moved[to .. name:sub(#from + 1)] = target
      links[name] = nil
      changed = true
    elseif target == from or target:sub(1, #from + 1) == from .. "/" then
      links[name] = to .. target:sub(#from + 1)
      changed = true
    end
  end
  for name, target in pairs(moved) do links[name] = target end
  if changed then saveLinks() end
  return table.unpack(result, 1, result.n)
end
fs.copy = function(source, destination)
  local existed = fs.exists(destination)
  local result = table.pack(nativeFsCopy(source, destination))
  if fs.exists(destination) then markFileTime(destination, existed) end
  return table.unpack(result, 1, result.n)
end
local function makeLinkedFS()
  local wrapped = {}
  for name, value in pairs(fs) do wrapped[name] = value end
  local function resolvePath(path)
    local result = resolveLinkPath(path)
    return result or pathKey(path)
  end
  for _, name in ipairs({ "open", "exists", "isDir", "getSize", "getFreeSpace",
    "getDrive", "getCapacity", "isReadOnly", "isDriveRoot", "list", "makeDir", "delete" }) do
    local native = fs[name]
    if type(native) == "function" then
      wrapped[name] = function(path, ...)
        return native(resolvePath(path), ...)
      end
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

local storedConfig = readFile(CONFIG_PATH)
local config = unserialise(storedConfig, defaults)

if type(config.env) == "table" and type(config.env.PATH) == "string" then
  shell.setPath(config.env.PATH)
end
for k, v in pairs(defaults) do if config[k] == nil then config[k] = v end end
if type(config.aliases) ~= "table" then config.aliases = defaults.aliases end
if type(config.env) ~= "table" then config.env = defaults.env end
if not storedConfig then writeFile(CONFIG_PATH, serialise(config)) end

local colours = term.isColor and term.isColor()
local function paint(c)
  if config.colour and colours then term.setTextColor(c) end
end
local function reset() if colours then term.setTextColor(colors.white); term.setBackgroundColor(colors.black) end end
local function out(c, value)
  paint(c); print(value); reset()
end
local function split(line)
  local args, ima, quote, escaped = {}, "", nil, false
  for i = 1, #line do
    local ch = line:sub(i, i)
    if escaped then ima = ima .. ch; escaped = false
    elseif ch == "\\" and quote ~= "'" then escaped = true
    elseif quote then
      if ch == quote then quote = nil else ima = ima .. ch end
    elseif ch == "'" or ch == '"' then quote = ch
    elseif ch:match("%s") then
      if #ima > 0 then args[#args + 1] = ima; ima = "" end
    else ima = ima .. ch end
  end
  if escaped then ima = ima .. "\\" end
  if quote then return nil, "err" end
  if #ima > 0 then args[#args + 1] = ima end
  return args
end

local function saveConfig()
  if subshellDepth > 0 then return true end
  return writeFile(CONFIG_PATH, serialise(config))
end

local history = unserialise(readFile(HISTORY_PATH), {})
local function saveHistory()
  while #history > (tonumber(config.historyLimit) or 100) do table.remove(history, 1) end
  writeFile(HISTORY_PATH, serialise(history))
end

local function getComputerName()
  if os.getComputerLabel then return os.getComputerLabel() or tostring(os.getComputerID()) end
  return tostring(os.getComputerID())
end

local function prompt()
  if pendingScript ~= "" then return "> " end
  local p = tostring(config.prompt or defaults.cmdprompt)
  p = p:gsub("%%user%%", tostring(getShellVariable("USER")))
  p = p:gsub("%%computer%%", getComputerName())
  p = p:gsub("%%dir%%", function() return shell.dir() end)
  p = p:gsub("%%user([^%w_])", function(suffix)
    return tostring(getShellVariable("USER")) .. suffix
  end)
  p = p:gsub("%%user$", tostring(getShellVariable("USER")))
  p = p:gsub("%%computer([^%w_])", function(suffix)
    return getComputerName() .. suffix
  end)
  p = p:gsub("%%computer$", getComputerName())
  p = p:gsub("%%dir([^%w_])", function(suffix)
    return shell.dir() .. suffix
  end)
  p = p:gsub("%%dir$", shell.dir())
  p = p:gsub("%%([%w_]+)%%", function(name)
    return getShellVariable(name)
  end)
  return p
end

local commands = {}
local function command(name, description, fn)
  commands[name] = { description = description, run = fn }
end

local function usage(text) out(colors and colors.yellow or 1, "Usage: " .. text) end
local function getPrograms()
  local programs = {}
  local path = shell.path()
  for dir in path:gmatch("[^:]+") do
    if fs.exists(dir) and fs.isDir(dir) then
      for _, name in ipairs(fs.list(dir)) do
        local full = fs.combine(dir, name)
        if not fs.isDir(full) then
          local item = name:gsub("%.lua$", "")
          programs[item] = true
        end
      end
    end
  end
  return programs
end

local function readLines(path)
  local value = readFile(shell.resolve(path))
  if value == nil then return nil end
  local lines = {}
  if value == "" then return lines end

  for line in (value .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
  if #lines > 1 and lines[#lines] == "" then table.remove(lines) end
  return lines
end

local function requirePath(args, usageText)
  if not args[2] or args[2] == "" then usage(usageText); return nil end
  return shell.resolve(args[2])
end

local function globMatch(value, pattern, ignoreCase)
  value, pattern = tostring(value), tostring(pattern)
  if ignoreCase then value, pattern = value:lower(), pattern:lower() end
  local luaPattern = "^"
  for i = 1, #pattern do
    local ch = pattern:sub(i, i)
    if ch == "*" then luaPattern = luaPattern .. ".*"
    elseif ch == "?" then luaPattern = luaPattern .. "."
    elseif ch:match("[%^%$%(%)%%%.%[%]%+%-]") then luaPattern = luaPattern .. "%" .. ch
    else luaPattern = luaPattern .. ch end
  end
  return value:match(luaPattern .. "$") ~= nil
end

local function formatBytes(bytes, human)
  if not human then return tostring(bytes) .. " bytes" end
  local memSNames = { "B", "KiB", "MiB", "GiB" } -- no more needed ... right?
  local value, unit = bytes, 1
  while value >= 1024 and unit < #memSNames do value, unit = value / 1024, unit + 1 end
  if unit == 1 then return string.format("%d %s", value, memSNames[unit]) end
  return string.format("%.2f %s", value, memSNames[unit])
end

-- help only for Radiance Shell commands

local commandHelp = {
  find = {
    usage = "find [path] [-name|-iname pattern] [-type f|d] [-maxdepth n]",
    description = "Search recursively. Supports * and ? wildcards.",
    examples = { "find . -name *.lua", "find /rom -type d", "find . -iname readme* -maxdepth 3" }
  },
  cp = {
    usage = "cp [-r] [-n] [-v] SOURCE... DESTINATION",
    description = "Copy files and directories. Use -r for recursive copies, -n to skip existing files and -v to print copied paths.",
    examples = { "cp file.txt backup.txt", "cp -r project backup", "cp -r -n project /disk", "cp -v a.txt b.txt archive/" }
  },
  dk = {
    usage = "dk [list|info|space|test|format|media|eject|label] [path|side] [value]",
    description = "Manage mounted storage and removable disks. Format clears a writable non-system mount after --yes confirmation.",
    examples = { "dk list", "dk info /disk", "dk space /", "dk test /disk 1024", "dk format /disk --yes", "dk media", "dk eject left", "dk label left Backup" }
  },
  ta = {
    usage = "ta pack <file|dir> <archive.ta> | ta unpack <archive.ta> <dir>",
    description = "Pack a single file or a directory tree into a TinyArc archive, or safely unpack one.",
    examples = { "ta pack notes.txt notes.ta", "ta pack project project.ta", "ta unpack notes.ta restored" }
  },
  du = {
    usage = "du [-h] [-a] [-s] [path ...]",
    description = "Calculate file and directory sizes. -h uses readable units, -a includes files, -s prints only each requested path total.",
    examples = { "du -h .", "du -a -h /rom", "du -s -h /" }
  },
  stat = {
    usage = "stat <path>",
    description = "Show type, size, read-only state and drive.",
    examples = { "stat startup.lua", "stat /rom" }
  },
  less = {
    usage = "less [-N] <file>",
    description = "View a text file page by page.",
    examples = { "less startup.lua", "less -N system.log" }
  },
  paste = {
    usage = "paste [-s] [-d delimiter] <file>...",
    description = "Merge files line by line with tab separators, or with -s.",
    examples = { "paste names.txt scores.txt", "paste -d , a.csv b.csv", "paste -s -d , values.txt" }
  },
  mktemp = {
    usage = "mktemp [-d] [template]",
    description = "Create a unique temporary file, or a directory with -d. Templates use XXXXXX format.",
    examples = { "mktemp", "mktemp /tmp/session.XXXXXX", "mktemp -d /tmp/work.XXXXXX" }
  },
  file = {
    usage = "file <path>...",
    description = "Identify files by common signatures, text content and file extension.",
    examples = { "file startup.lua", "file image.png archive.ta" }
  },
  hexdump = {
    usage = "hexdump [-C] [-s offset] [-n length] <file>",
    description = "Display file bytes as hex values and printable ASCII.",
    examples = { "hexdump -C image.dat", "hexdump -s 16 -n 64 data.bin" }
  },
  links = {
    usage = "links [-u] [-n] <file>...",
    description = "Extract URLs from text or HTML files. -u removes duplicates and -n shows line numbers.",
    examples = { "links index.html", "links -u -n notes.txt" }
  },
  bg = {
    usage = "bg",
    description = "Launch another Radiance Shell as multishell window.",
    examples = { "bg" }
  },
  fg = {
    usage = "fg [tab-id]",
    description = "Switch to a background Radiance Shell tab.",
    examples = { "fg", "fg 3" }
  },
}

command("help", "Show the command help", function(args)
  local topic = args[2]
  if topic and commands[topic] then
    local info = commandHelp[topic]
    out(colors and colors.cyan or 1, topic .. " - " .. commands[topic].description)
    if info then
      print("Usage: " .. info.usage)
      print(info.description)
      print("Examples:")
      for _, example in ipairs(info.examples) do print("  " .. example) end
    else
      print("Run 'man " .. topic .. "' for additional information.")
    end
    return
  elseif topic then
    local path = shell.resolveProgram(topic)
    if path then
      print(topic .. " - is external CraftOS program")
      print("Arguments and options are documented by that program.")
    else
      out(colors and colors.red or 1, "No help for: " .. topic)
    end
    return
  end

  out(colors and colors.cyan or 1, "Radiance Shell " .. VERSION .. " | Command reference")
  print("Usage: help [command]")
  print("Use help <command> for syntax, options and examples.")
  print("")

  local groups = {
    { "Navigation and files", { "pwd", "cd", "ls", "find", "tree", "stat", "du", "mkdir", "rmdir", "touch", "mktemp", "file", "hexdump", "strings", "ln", "unlink", "cp", "mv", "rm" } },
    { "Text processing", { "cat", "less", "paste", "links", "head", "tail", "grep", "wc", "sort", "uniq", "cut", "diff", "comm", "bc", "echo", "printf" } },
    { "Shell and configuration", { "help", "man", "history", "alias", "unalias", "export", "unset", "env", "clip", "which", "config", "bg", "fg" } },
    { "System", { "whoami", "version", "sysinfo", "label", "uptime", "date", "sleep", "dk", "ps", "kill", "test", "[", "true", "false", "selftest" } },
    { "Development", { "edit", "nano", "lua", "seq", "ta", "cls"} }
  }

  for _, group in ipairs(groups) do
    out(colors and colors.lightBlue or 1, "[" .. group[1] .. "]")
    for _, name in ipairs(group[2]) do
      if commands[name] then print(("  %-12s %s"):format(name, commands[name].description)) end
    end
    print("")
  end
end)

command("version", "Display Radiance Shell and CraftOS versions", function()
  print("Radiance Shell " .. VERSION)
  print("CraftOS " .. tostring(os.version()))
end)

local function clearTerminal()
  scrollback = {}
  term.clear()
  term.setCursorPos(1, 1)
  return 0
end
command("cls", "Clear the terminal", clearTerminal)
command("pwd", "Print the current directory", function() print("/" .. shell.dir()) end)
command("cd", "Change directory", function(args)
  local target = args[2] or "/"
  local switching = target == "-"
  if switching then
    target = previousDirectory
    if target == "" then target = "/" end
  end
  local resolved = shell.resolve(target)
  if not resolved then out(colors and colors.red or 1, "Directory not found: " .. target); return 1 end
  local old = absoluteShellDir()
  local ok, err = pcall(shell.setDir, resolved)
  if not ok then out(colors and colors.red or 1, err); return 1 end
  previousDirectory = old
  if switching then print("/" .. shell.dir()) end
  return 0
end)
command("ls", "List files and directories", function(args)

  local target = args[2] or "."
  local path = shell.resolve(target)
  if not path or not fs.exists(path) then out(colors and colors.red or 1, "No such path: " .. target); return end
  if not fs.isDir(path) then print(fs.getName(path)); return end
  local items = fs.list(path)
  table.sort(items)
  for _, item in ipairs(items) do
    local full = fs.combine(path, item)
    if fs.isDir(full) then paint(colors and colors.lightBlue or 1); print(item .. "/"); reset()
    else print(item) end
  end
end)

command("echo", "Print text", function(args) print(table.concat(args, " ", 2)) end)
command("whoami", "Display the current user", function() print("root") end)
command("history", "Show command history", function()
  for i, item in ipairs(history) do print(("%3d  %s"):format(i, item)) end
end)
command("alias", "List or define command aliases", function(args)
  if not args[2] then
    for k, v in pairs(config.aliases) do print(k .. " = " .. v) end
  elseif not args[3] then
    print(config.aliases[args[2]] or "Alias not found")
  else
    local value = table.concat(args, " ", 3)
    config.aliases[args[2]] = value
    saveConfig()
    print("Alias saved.")
  end
end)
command("unalias", "Remove an alias", function(args)
  if not args[2] then usage("unalias <name>"); return end
  config.aliases[args[2]] = nil; saveConfig()
end)
command("export", "Export shell variables to child programs", function(args)
  if not args[2] then
    local names = {}
    for key in pairs(config.env) do names[#names + 1] = key end
    table.sort(names)
    for _, key in ipairs(names) do print(key .. "=" .. tostring(config.env[key])) end
    return
  end

  local pending = {}
  for i = 2, #args do
    local key, value = args[i]:match("^([%w_]+)=(.*)$")
    if key then
      pending[key] = value
    else
      key = args[i]
      if shellVariables[key] ~= nil then
        pending[key] = tostring(shellVariables[key])
      elseif config.env[key] ~= nil then
        pending[key] = config.env[key]
      elseif key == "PATH" or key == "PWD" or key == "OLDPWD" or key == "HOME"
        or key == "USER" or key == "HOSTNAME" then
        pending[key] = getShellVariable(key)
      else
        usage("export NAME=value")
        return
      end
    end
  end

  for key, value in pairs(pending) do
    config.env[key] = value
    shellVariables[key] = nil
    if key == "PATH" then shell.setPath(value) end
  end
  saveConfig()
end)
command("unset", "Remove an environment or shell variable", function(args)
  if not args[2] then usage("unset <name>"); return 2 end
  shellVariables[args[2]] = nil
  config.env[args[2]] = nil
  if args[2] == "PATH" then shell.setPath(DEFAULT_PATH) end
  saveConfig()
end)
command("sysinfo", "Show computer and resource information", function()
  print("Computer: " .. getComputerName() .. " (#" .. os.getComputerID() .. ")")
  print("CraftOS: " .. tostring(os.version()))
  print("Free memory: " .. tostring(math.floor((computer and computer.freeMemory and computer.freeMemory() or 0) / 1024)) .. " KiB")
  if turtle then print("Device: Turtle") elseif pocket then print("Device: Pocket computer") else print("Device: Computer") end
  if disk then
    for _, side in ipairs(redstone.getSides()) do
      if disk.isPresent(side) then print("Disk: " .. side .. " / " .. tostring(disk.getMountPath(side))) end
    end
  end
end)
command("label", "Get or set the computer label", function(args)
  if not args[2] then print(os.getComputerLabel() or "(not set)")
  else os.setComputerLabel(table.concat(args, " ", 2)) end
end)
command("uptime", "Show time since boot", function()
  local s = math.floor(os.clock())
  print(("%d days, %02d:%02d:%02d"):format(math.floor(s/86400), math.floor(s/3600)%24, math.floor(s/60)%60, s%60))
end)
local function storageRoots()
  local roots, seen = {}, {}
  local function add(path)
    path = fs.combine("/", path)
    if not seen[path] then
      local ok, isRoot = pcall(fs.isDriveRoot, path)
      if ok and isRoot then
        seen[path] = true
        roots[#roots + 1] = path
      end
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
    out(colors.red, "Path not found: " .. path)
    return false
  end

  local driveOk, drive = pcall(fs.getDrive, path)
  local capacityOk, capacity = pcall(fs.getCapacity, path)
  local freeOk, free = pcall(fs.getFreeSpace, path)
  local readOnlyOk, readOnly = pcall(fs.isReadOnly, path)

  print("Path: " .. path)
  print("Drive: " .. tostring(driveOk and drive or "unknown"))
  print("Read-only: " .. (readOnlyOk and tostring(readOnly) or "unknown"))
  if capacityOk and type(capacity) == "number" then
    print("Capacity: " .. formatBytes(capacity, true) .. " (" .. capacity .. " bytes)")
  else
    print("Capacity: unavailable")
  end
  if freeOk and type(free) == "number" then
    print("Free: " .. formatBytes(free, true) .. " (" .. free .. " bytes)")
    if capacityOk and type(capacity) == "number" then
      local used = math.max(0, capacity - free)
      local percent = capacity > 0 and used / capacity * 100 or 0
      print("Used: " .. formatBytes(used, true) .. " (" .. used .. " bytes)")
      print(("Usage: %.1f%%"):format(percent))
    end
  else
    print("Free: " .. (freeOk and tostring(free) or "unavailable"))
  end
  return true
end

local function diskSides()
  local names, seen = {}, {}
  local function add(name)
    if type(name) == "string" and not seen[name] then
      seen[name] = true
      names[#names + 1] = name
    end
  end

  if peripheral and type(peripheral.getNames) == "function" then
    local ok, attached = pcall(peripheral.getNames)
    if ok and type(attached) == "table" then
      for _, name in ipairs(attached) do
        local isDrive = false
        if type(peripheral.hasType) == "function" then
          local hasTypeOk, hasType = pcall(peripheral.hasType, name, "drive")
          isDrive = hasTypeOk and hasType == true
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
    if ok and type(sides) == "table" then
      for _, side in ipairs(sides) do add(side) end
    end
  end
  table.sort(names)
  return names
end

local function diskValue(method, side)
  if not disk or type(disk[method]) ~= "function" then return nil end
  local ok, value = pcall(disk[method], side)
  return ok and value or nil
end

local function taYieldIfNeeded(index, interval)
  if index % interval == 0 and os and type(os.sleep) == "function" then
    os.sleep(0)
  end
end

local function taCompress(data)
  local out, pending, pendingLength = {}, {}, 0
  local i, n = 1, #data

  local function append(value)
    pending[#pending + 1] = value
    pendingLength = pendingLength + #value
    if pendingLength >= TA_OUTPUT_BLOCK then
      out[#out + 1] = taConcat(pending)
      pending, pendingLength = {}, 0
    end
  end

  while i <= n do
    local bestLen, bestDist = 0, 0
    local maxDist = math.min(i - 1, TA_MAX_DISTANCE)
    local maxLen = math.min(n - i + 1, TA_MAX_MATCH)

    if maxLen >= 3 and maxDist > 0 then
      local target = taSub(data, i, i + 2)
      local searchStart = i - maxDist
      local pos = data:find(target, searchStart, true)

      while pos and pos < i do
        local len = 3
        while len < maxLen and taByte(data, pos + len) == taByte(data, i + len) do
          len = len + 1
        end

        if len > bestLen then
          bestLen, bestDist = len, i - pos
          if bestLen == maxLen then break end
        end

        pos = data:find(target, pos + 1, true)
      end
    end

    if bestLen >= 3 then
      local code = taBor(taLshift(bestDist, 4), bestLen - 3)
      append(taChar(0, taBand(taRshift(code, 8), 0xFF), taBand(code, 0xFF)))
      i = i + bestLen
    else
      local value = taByte(data, i)
      if value == 0 then
        append("\0\0\0")
      else
        append(taChar(value))
      end
      i = i + 1
    end

    taYieldIfNeeded(i, 4096)
  end

  if pendingLength > 0 then out[#out + 1] = taConcat(pending) end
  return taConcat(out)
end

local function taDecompress(data)
  local out, window = {}, {}
  local pending, pendingCount = {}, 0
  local i, n, outLen = 1, #data, 0

  local function emit(value)
    outLen = outLen + 1
    window[((outLen - 1) % TA_WINDOW_SIZE) + 1] = value

    pendingCount = pendingCount + 1
    pending[pendingCount] = value
    if pendingCount >= TA_OUTPUT_BLOCK then
      out[#out + 1] = taConcat(pending)
      pending, pendingCount = {}, 0
    end
  end

  while i <= n do
    local value = taByte(data, i)

    if value == 0 then
      if i + 2 > n then
        error("Corrupt archive: truncated match marker.", 0)
      end

      local high, low = taByte(data, i + 1), taByte(data, i + 2)
      local code = taBor(taLshift(high, 8), low)

      if code == 0 then
        emit("\0")
      else
        local distance = taRshift(code, 4)
        local length = taBand(code, 0x0F) + 3

        if distance < 1 or distance > TA_MAX_DISTANCE or distance > outLen then
          error("Corrupt archive: invalid back-reference.", 0)
        end

        for _ = 1, length do
          local sourcePosition = outLen - distance + 1
          local sourceIndex = ((sourcePosition - 1) % TA_WINDOW_SIZE) + 1
          local character = window[sourceIndex]
          if character == nil then
            error("Corrupt archive: missing back-reference data.", 0)
          end
          emit(character)
        end
      end

      i = i + 3
    else
      emit(taChar(value))
      i = i + 1
    end

    taYieldIfNeeded(i, 8192)
  end

  if pendingCount > 0 then out[#out + 1] = taConcat(pending) end
  return taConcat(out)
end

local function taResolvePath(path)
  local resolved
  if shell and type(shell.resolve) == "function" then
    resolved = shell.resolve(path)
  else
    resolved = fs.combine(shell and shell.dir and shell.dir() or "/", path)
  end
  return resolved == "" and "/" or resolved
end

local function taReadBinary(path)
  local handle, openError = fs.open(path, "rb")
  if not handle then error("Cannot open " .. path .. ": " .. tostring(openError), 0) end

  local readOk, value = pcall(handle.readAll)
  local closeOk, closeError = pcall(handle.close)
  if not readOk then error("Cannot read " .. path .. ": " .. tostring(value), 0) end
  if not closeOk then error("Cannot close " .. path .. ": " .. tostring(closeError), 0) end
  if type(value) ~= "string" then error("Invalid file contents: " .. path, 0) end
  return value
end

local function taWriteBinary(path, value)
  local handle, openError = fs.open(path, "wb")
  if not handle then error("Cannot create " .. path .. ": " .. tostring(openError), 0) end

  local writeOk, writeError = pcall(handle.write, value)
  local closeOk, closeError = pcall(handle.close)
  if not writeOk then error("Cannot write " .. path .. ": " .. tostring(writeError), 0) end
  if not closeOk then error("Cannot close " .. path .. ": " .. tostring(closeError), 0) end
end

local function taCollect(directory)
  local result = {}
  local entries = fs.list(directory)
  table.sort(entries)

  for _, name in ipairs(entries) do
    local path = fs.combine(directory, name)
    if fs.isDir(path) then
      result[name] = taCollect(path)
    else
      result[name] = taReadBinary(path)
    end
  end

  return result
end

local function taValidateName(name)
  if type(name) ~= "string" or name == "" or name == "." or name == ".."
    or name:find("/", 1, true) or name:find("\\", 1, true)
    or name:find(":", 1, true) or name:find("%z") then
    error("Unsafe archive entry name: " .. tostring(name), 0)
  end
end

local function taValidateTree(tree, depth)
  if type(tree) ~= "table" then error("Invalid archive: expected a directory tree.", 0) end
  if depth > 64 then error("Invalid archive: directory nesting is too deep.", 0) end

  for name, value in pairs(tree) do
    taValidateName(name)
    if type(value) == "table" then
      taValidateTree(value, depth + 1)
    elseif type(value) ~= "string" then
      error("Invalid archive entry: " .. name, 0)
    end
  end
end

local function taExtract(tree, directory)
  fs.makeDir(directory)

  for name, value in pairs(tree) do
    local path = fs.combine(directory, name)
    if type(value) == "table" then
      taExtract(value, path)
    else
      taWriteBinary(path, value)
    end
  end
end


local function runTinyArc(args)
  local mode, source, destination = args[2], args[3], args[4]
  local ok, status = pcall(function()
    if mode == "pack" and source and destination and not args[5] then
      local inputPath = taResolvePath(source)
      local outputPath = taResolvePath(destination)
      if not fs.exists(inputPath) then
        error("Source not found: " .. tostring(source), 0)
      end
      if fs.exists(outputPath) and fs.isDir(outputPath) then
        error("Archive destination is a directory: " .. tostring(destination), 0)
      end

      local raw
      if fs.isDir(inputPath) then
        local prefix = inputPath == "/" and "/" or (inputPath .. "/")
        if outputPath == inputPath or outputPath:sub(1, #prefix) == prefix then
          error("Archive output must be outside the source directory.", 0)
        end
        raw = textutils.serialize(taCollect(inputPath), { compact = true })
        if type(raw) ~= "string" then error("Could not serialize directory data.", 0) end
      else
        if inputPath == outputPath then
          error("Archive output cannot overwrite its source file.", 0)
        end
        local name = fs.getName(inputPath)
        taValidateName(name)
        local payload = textutils.serialize({
          name = name,
          data = taReadBinary(inputPath)
        }, { compact = true })
        if type(payload) ~= "string" then error("Could not serialize file data.", 0) end
        raw = TA_FILE_ARCHIVE_MAGIC .. payload
      end

      local packed = taCompress(raw)
      ensure(fs.getDir(outputPath))
      taWriteBinary(outputPath, packed)
      print(#raw .. " -> " .. #packed .. " B")
      return 0
    elseif mode == "unpack" and source and destination and not args[5] then
      local inputPath = taResolvePath(source)
      local outputPath = taResolvePath(destination)
      if not fs.exists(inputPath) or fs.isDir(inputPath) then
        error("Archive file not found: " .. tostring(source), 0)
      end
      if fs.exists(outputPath) and not fs.isDir(outputPath) then
        error("Destination exists and is not a directory: " .. tostring(destination), 0)
      end

      local raw = taDecompress(taReadBinary(inputPath))
      if raw:sub(1, #TA_FILE_ARCHIVE_MAGIC) == TA_FILE_ARCHIVE_MAGIC then
        local decoded, payload = pcall(textutils.unserialize, raw:sub(#TA_FILE_ARCHIVE_MAGIC + 1))
        if not decoded or type(payload) ~= "table"
          or type(payload.name) ~= "string" or type(payload.data) ~= "string" then
          error("Invalid archive: cannot decode file data.", 0)
        end
        taValidateName(payload.name)
        ensure(outputPath)
        taWriteBinary(fs.combine(outputPath, payload.name), payload.data)
        print("OK: " .. payload.name)
        return 0
      end

      local decoded, tree = pcall(textutils.unserialize, raw)
      if not decoded or type(tree) ~= "table" then
        error("Invalid archive: cannot decode directory data.", 0)
      end
      taValidateTree(tree, 0)
      taExtract(tree, outputPath)
      print("OK")
      return 0
    end
    usage("ta pack <file|dir> <archive.ta> | ta unpack <archive.ta> <dir>")
    return 2
  end)
  if not ok then
    out(colors.red, "ta: " .. tostring(status))
    return 1
  end
  return tonumber(status) or 0
end

command("ta", "Pack/extract TinyArc archives", runTinyArc)

command("dk", "List/test storage devices", function(args)
  local action = args[2] or "list"
  if action == "list" then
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
    local path = shell.resolve(args[3] or shell.dir())
    if path == "" then path = "/" end
    if not path then out(colors.red, "Invalid storage path."); return 1 end
    return storageInfo(path) and 0 or 1
  elseif action == "test" then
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

    local nonce = tostring(math.floor((os.epoch and os.epoch("utc") or os.clock() * 1000)))
      .. "-" .. tostring(os.getComputerID())
    local testFile = fs.combine(directory, ".radiance-dk-test-" .. nonce)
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

    local function pathWithin(candidate, parent)
      if candidate == parent then return true end
      if parent == "/" then return candidate:sub(1, 1) == "/" end
      return candidate:sub(1, #parent + 1) == parent .. "/"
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
    if not disk or type(disk.isPresent) ~= "function" then
      out(colors.red, "Disk drive API is unavailable.")
      return 1
    end
    local requestedSide = args[3]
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
    if not side then usage("dk eject <side>"); return 2 end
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
    if not side then usage("dk label <side> [label]"); return 2 end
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
      if not ok then out(colors.red, tostring(value)); return 1 end
      print(tostring(value or "(no label)"))
    end
    return 0
  end

  usage("dk [list|info|space|test|format|media|eject|label] [path|side] [value]")
  return 2
end)
command("mkdir", "Create a directory", function(args)
  if not args[2] then usage("mkdir <path>"); return 2 end
  local path = shell.resolve(args[2])
  if fs.exists(path) then
    out(colors.red, "mkdir: " .. args[2] .. ": already exists")
    return 1
  end

  local ok, err = pcall(fs.makeDir, path)
  if not ok or not fs.exists(path) or not fs.isDir(path) then
    out(colors.red, "mkdir: " .. args[2] .. ": " .. tostring(err or "creation failed"))
    return 1
  end
  return 0
end)
command("rm", "Remove a file or directory", function(args)
  if not args[2] then usage("rm <path>"); return end
  local rawPath = rawShellPath(args[2])
  if links[rawPath] then
    links[rawPath] = nil
    saveLinks()
    if fs.exists(rawPath) then fs.delete(rawPath) end
    return 0
  end
  local path = shell.resolve(args[2]) or fs.combine(shell.dir(), args[2])
  if path == "/" or path == APP_DIR or path == "/usr" or path == "/etc" or path == "/var" or path == "/boot" or path == "/startup.lua" then
    out(colors and colors.red or 1, "Refusing to remove a protected path."); return
  end
  if fs.exists(path) then fs.delete(path) else out(colors and colors.red or 1, "Path not found.") end
end)
command("clip", "Show, set, clear or log the internal clipboard", function(args)
  if args[2] == "log" then
    if clipboard == "" then
      out(colors.yellow, "Clipboard is empty.")
      return 1
    end

    local path = shell.resolve("clipboard.log")
    local ok, handle, err = pcall(fs.open, path, "a")
    if not ok or not handle then
      out(colors.red, "clip: cannot open clipboard.log: " .. tostring(ok and err or handle))
      return 1
    end

    local writeOk, writeErr = pcall(function()
      handle.write(clipboard)
      if clipboard:sub(-1) ~= "\n" then handle.write("\n") end
    end)
    local closeOk, closeErr = pcall(handle.close)
    if not writeOk or not closeOk then
      out(colors.red, "clip: cannot write clipboard.log: " .. tostring(writeErr or closeErr))
      return 1
    end

    print("Clipboard appended to " .. path)
    return 0
  elseif args[2] == "clear" then
    setClipboard("")
    killBuffer = ""
    print("Clipboard cleared.")
  elseif args[2] == "set" then
    setClipboard(table.concat(args, " ", 3))
    killBuffer = clipboard
    print("Clipboard updated.")
  elseif args[2] == nil then
    if clipboard == "" then print("Clipboard is empty.") else print(clipboard) end
  else
    usage("clip [set <text>|clear|log]")
    return 2
  end
end)
local function isPathInside(path, parent)
  path = fs.combine("/", path)
  parent = fs.combine("/", parent)
  if parent == "/" then return true end
  return path == parent or path:sub(1, #parent + 1) == parent .. "/"
end

local function copyPath(source, destination, noClobber, verbose)
  if fs.isDir(source) then
    if fs.exists(destination) and not fs.isDir(destination) then
      error("destination is not a directory: " .. destination)
    end
    if not fs.exists(destination) then fs.makeDir(destination) end
    local entries = fs.list(source)
    table.sort(entries)
    for _, name in ipairs(entries) do
      copyPath(fs.combine(source, name), fs.combine(destination, name), noClobber, verbose)
    end
    if verbose then print(source .. " -> " .. destination) end
    return
  end

  if fs.exists(destination) then
    if fs.isDir(destination) then error("destination is a directory: " .. destination) end
    if noClobber then
      if verbose then print("Skipped existing file: " .. destination) end
      return
    end
    fs.delete(destination)
  end
  fs.copy(source, destination)
  if verbose then print(source .. " -> " .. destination) end
end

command("cp", "Copy files and directories", function(args)
  local recursive, noClobber, verbose = false, false, false
  local operands, parseOptions = {}, true
  for i = 2, #args do
    local value = args[i]
    if parseOptions and value == "--" then
      parseOptions = false
    elseif parseOptions and (value == "-r" or value == "-R" or value == "--recursive") then
      recursive = true
    elseif parseOptions and (value == "-n" or value == "--no-clobber") then
      noClobber = true
    elseif parseOptions and (value == "-v" or value == "--verbose") then
      verbose = true
    elseif parseOptions and value:sub(1, 1) == "-" then
      usage("cp [-r] [-n] [-v] SOURCE... DESTINATION")
      return 2
    else
      operands[#operands + 1] = value
    end
  end

  if #operands < 2 then usage("cp [-r] [-n] [-v] SOURCE... DESTINATION"); return 2 end
  local destinationArg = operands[#operands]
  local destinationRoot = shell.resolve(destinationArg)
  if not destinationRoot then out(colors.red, "Invalid destination: " .. destinationArg); return 1 end
  destinationRoot = fs.combine("/", destinationRoot)
  local multiple = #operands > 2
  if multiple and (not fs.exists(destinationRoot) or not fs.isDir(destinationRoot)) then
    out(colors.red, "Destination must be an existing directory when copying multiple sources.")
    return 1
  end

  for index = 1, #operands - 1 do
    local sourceArg = operands[index]
    local source = shell.resolve(sourceArg)
    if not source or not fs.exists(source) then
      out(colors.red, "Source not found: " .. sourceArg)
      return 1
    end
    source = fs.combine("/", source)
    local isDirectory = fs.isDir(source)
    if isDirectory and not recursive then
      out(colors.red, "cp: " .. sourceArg .. ": is a directory (use -r).")
      return 1
    end

    local target = destinationRoot
    if fs.exists(destinationRoot) and fs.isDir(destinationRoot) then
      target = fs.combine(destinationRoot, fs.getName(source))
    end
    target = fs.combine("/", target)

    if source == target then
      out(colors.red, "Source and destination are the same path.")
      return 1
    end
    if isDirectory and isPathInside(target, source) then
      out(colors.red, "Cannot copy a directory into itself.")
      return 1
    end

    local parent = fs.getDir(target)
    if parent == "" then parent = "/" end
    if not fs.exists(parent) or not fs.isDir(parent) then
      out(colors.red, "Destination directory does not exist: " .. parent)
      return 1
    end
    if noClobber and fs.exists(target)
      and not (isDirectory and fs.isDir(target)) then
      if verbose then print("Skipped existing path: " .. target) end
    else
      local ok, err = pcall(copyPath, source, target, noClobber, verbose)
      if not ok then
        out(colors.red, "Copy failed: " .. tostring(err))
        return 1
      end
    end
  end
  return 0
end)
command("mv", "Move a file or directory", function(args)
  if not args[3] then usage("mv <source> <destination>"); return end
  local src = shell.resolve(args[2]) or fs.combine(shell.dir(), args[2])
  if not fs.exists(src) then out(colors and colors.red or 1, "Source not found."); return end
  fs.move(src, shell.resolve(args[3]))
end)

command("ln", "Create a shell symbolic link", function(args)
  local index = args[2] == "-s" and 3 or 2
  if not args[index + 1] then usage("ln [-s] <target> <link>"); return 2 end
  local target, link = rawShellPath(args[index]), rawShellPath(args[index + 1])
  if links[link] or fs.exists(link) then
    out(colors.red, "ln: destination already exists")
    return 1
  end
  local parent = fs.getDir(link)
  if parent ~= "" and (not fs.exists(parent) or not fs.isDir(parent)) then
    out(colors.red, "ln: parent directory does not exist")
    return 1
  end
  local resolvedTarget = resolveLinkTarget(target, link)
  if not resolvedTarget then out(colors.red, "ln: link cycle"); return 1 end
  if fs.exists(resolvedTarget) and fs.isDir(resolvedTarget) then
    fs.makeDir(link)
  else
    local handle, err = fs.open(link, "w")
    if not handle then out(colors.red, "ln: " .. tostring(err)); return 1 end
    handle.close()
  end
  links[link] = resolvedTarget
  saveLinks()
  return 0
end)

command("unlink", "Remove a symbolic link", function(args)
  if not args[2] then usage("unlink <link>..."); return 2 end
  local failed = false
  for i = 2, #args do
    local path = rawShellPath(args[i])
    if not links[path] then
      out(colors.red, "unlink: not a symbolic link: " .. args[i])
      failed = true
    else
      links[path] = nil
      saveLinks()
      if fs.exists(path) then fs.delete(path) end
    end
  end
  return failed and 1 or 0
end)

command("cat", "Print a text file", function(args)
  if not args[2] then usage("cat <file>"); return 2 end
  local failed = false
  for i = 2, #args do
    local path = shell.resolve(args[i])
    local value = path and readFile(path)
    if value == nil then
      out(colors.red, "Unable to read file: " .. tostring(args[i]))
      failed = true
    else
      write(value)
      if value:sub(-1) ~= "\n" then print() end
    end
  end
  return failed and 1 or 0
end)

command("less", "View a text file page by page", function(args)
  local lineNumbers, file = false, nil
  for i = 2, #args do
    if args[i] == "-N" or args[i] == "--LINE-NUMBERS" then lineNumbers = true
    elseif args[i] == "--" then
      file = args[i + 1]
      break
    elseif args[i]:sub(1, 1) == "-" then
      usage("less [-N] <file>")
      return 2
    elseif not file then file = args[i]
    else usage("less [-N] <file>"); return 2 end
  end
  if not file then usage("less [-N] <file>"); return 2 end
  local path = shell.resolve(file)
  if not path or not fs.exists(path) or fs.isDir(path) then
    out(colors.red, "less: cannot read " .. tostring(file))
    return 1
  end
  local handle, openError = fs.open(path, "rb")
  if not handle then out(colors.red, "less: " .. tostring(openError)); return 1 end

  local offsets = {}
  while true do
    local positionOk, position, positionError = pcall(handle.seek, "cur", 0)
    if not positionOk or position == nil then
      pcall(handle.close)
      out(colors.red, "less: cannot index file: " .. tostring(positionOk and positionError or position))
      return 1
    end
    local readOk, line = pcall(handle.readLine)
    if not readOk then
      pcall(handle.close)
      out(colors.red, "less: read failed: " .. tostring(line))
      return 1
    end
    if line == nil then break end
    offsets[#offsets + 1] = position
  end

  local function readLineAt(index)
    local seekOk, position, seekError = pcall(handle.seek, "set", offsets[index])
    if not seekOk or position == nil then return nil, seekOk and seekError or position end
    local readOk, line = pcall(handle.readLine)
    if not readOk then return nil, line end
    return (line or ""):gsub("\r$", "")
  end

  if outputCapture then
    for i = 1, #offsets do
      local line, readError = readLineAt(i)
      if line == nil then
        pcall(handle.close)
        out(colors.red, "less: read failed: " .. tostring(readError))
        return 1
      end
      write((lineNumbers and (("%6d  "):format(i)) or "") .. line .. "\n")
    end
    local closeOk, closeError = pcall(handle.close)
    if not closeOk then out(colors.red, "less: close failed: " .. tostring(closeError)); return 1 end
    return 0
  end

  local width, height = term.getSize()
  local pageHeight = math.max(1, height - 1)
  local offset = 1
  local oldText = term.getTextColor()
  local oldBackground = term.getBackgroundColor()
  local oldBlink = term.getCursorBlink and term.getCursorBlink() or false
  local closed = false

  local function closePager()
    if not closed then
      closed = true
      pcall(handle.close)
    end
    term.setTextColor(oldText)
    term.setBackgroundColor(oldBackground)
    term.setCursorBlink(oldBlink)
    term.clear()
    term.setCursorPos(1, 1)
  end

  local function render()
    width, height = term.getSize()
    pageHeight = math.max(1, height - 1)
    offset = math.max(1, math.min(offset, math.max(1, #offsets - pageHeight + 1)))
    term.setCursorBlink(false)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    for row = 1, pageHeight do
      term.setCursorPos(1, row)
      local index = offset + row - 1
      local text = ""
      if offsets[index] then
        local line, readError = readLineAt(index)
        if line == nil then
          closePager()
          out(colors.red, "less: read failed: " .. tostring(readError))
          return false
        end
        text = line
        if lineNumbers then text = ("%6d  "):format(index) .. text end
      end
      term.write(text:sub(1, width))
    end
    term.setCursorPos(1, height)
    term.setBackgroundColor(colors.gray)
    term.setTextColor(colors.black)
    local last = math.min(#offsets, offset + pageHeight - 1)
    local status = ("%s  %d-%d/%d  q:quit"):format(fs.getName(path), #offsets == 0 and 0 or offset, last, #offsets)
    term.write((status:sub(1, width) .. string.rep(" ", width)):sub(1, width))
    term.setBackgroundColor(oldBackground)
    term.setTextColor(oldText)
    return true
  end

  while true do
    if not render() then return 1 end
    local event, valueKey = os.pullEvent()
    if event == "char" and valueKey == "q" then closePager(); return 0
    elseif event == "key" then
      if valueKey == keys.q or valueKey == keys.escape then closePager(); return 0
      elseif valueKey == keys.down or valueKey == keys.enter then offset = math.min(math.max(1, #offsets - pageHeight + 1), offset + 1)
      elseif valueKey == keys.up then offset = math.max(1, offset - 1)
      elseif valueKey == keys.pageDown or valueKey == keys.space then offset = math.min(math.max(1, #offsets - pageHeight + 1), offset + pageHeight)
      elseif valueKey == keys.pageUp or valueKey == keys.b then offset = math.max(1, offset - pageHeight)
      elseif valueKey == keys.home then offset = 1
      elseif valueKey == keys["end"] then offset = math.max(1, #offsets - pageHeight + 1)
      end
    end
  end
end)


command("strings", "Print printable strings from a file", function(args)
  local minimum, path, i = 4, nil, 2
  while i <= #args do
    if args[i] == "-n" or args[i] == "--bytes" then
      minimum = tonumber(args[i + 1])
      if not minimum or minimum < 1 or minimum ~= math.floor(minimum) then
        usage("strings [-n length] <file>")
        return 2
      end
      i = i + 1
    elseif args[i]:sub(1, 1) == "-" then
      usage("strings [-n length] <file>")
      return 2
    else
      path = args[i]
    end
    i = i + 1
  end
  if not path then usage("strings [-n length] <file>"); return 2 end
  local resolved = shell.resolve(path)
  if not resolved or not fs.exists(resolved) or fs.isDir(resolved) then
    out(colors.red, "strings: cannot read " .. path)
    return 1
  end
  local handle, err = fs.open(resolved, "rb")
  if not handle then out(colors.red, "strings: " .. tostring(err)); return 1 end
  local chars, length = {}, 0
  local function flush()
    if length >= minimum then print(table.concat(chars)) end
    chars, length = {}, 0
  end
  while true do
    local chunk = handle.read(4096)
    if not chunk or chunk == "" then break end
    for j = 1, #chunk do
      local byte = chunk:byte(j)
      if (byte >= 32 and byte <= 126) or byte == 9 then
        chars[#chars + 1] = string.char(byte)
        length = length + 1
      else
        flush()
      end
    end
  end
  handle.close()
  flush()
  return 0
end)

command("file", "Identify file types", function(args)
  if not args[2] then usage("file <path>..."); return 2 end

  local signatures = {
    {"\137PNG\r\n\26\n", "PNG image"},
    {"\255\216\255", "JPEG image"},
    {"GIF87a", "GIF image"},
    {"GIF89a", "GIF image"},
    {"BM", "BMP image"},
    {"%PDF-", "PDF document"},
    {"\127ELF", "ELF executable"},
    {"MZ", "Windows executable"},
    {"\27Lua", "Lua bytecode"},
    {"SQLite format 3\0", "SQLite database"},
    {"OggS", "Ogg media"},
    {"fLaC", "FLAC audio"},
    {"ID3", "MP3 audio"}
  }

  local ccApi = {
    "peripheral%.", "redstone%.", "rednet%.", "turtle%.",
    "term%.", "fs%.", "shell%.", "textutils%.",
    "paintutils%.", "multishell%."
  }

  local mcCommands = {
    execute=true, say=true, summon=true, setblock=true,
    fill=true, give=true, tp=true, teleport=true,
    scoreboard=true, data=true, ["function"]=true,
    tellraw=true, particle=true, playsound=true,
    effect=true, gamerule=true, loot=true, tag=true
  }

  local function detect(data, size)
    for _, sig in ipairs(signatures) do
      if data:sub(1, #sig[1]) == sig[1] then return sig[2] end
    end

    if data:sub(1, 2) == "\31\139" then return "GZIP archive" end

    if data:sub(1, 4) == "RIFF" then
      local f = data:sub(9, 12)
      if f == "WEBP" then return "WebP image" end
      if f == "WAVE" then return "WAV audio" end
      if f == "AVI " then return "AVI video" end
    end

    if data:sub(5, 8) == "ftyp" then return "MP4 media" end

    if data:sub(1, 4) == "PK\003\004"
      or data:sub(1, 4) == "PK\005\006"
      or data:sub(1, 4) == "PK\007\008" then
      if data:find("word/document.xml", 1, true) then return "Word document" end
      if data:find("xl/workbook.xml", 1, true) then return "Excel document" end
      if data:find("ppt/presentation.xml", 1, true) then return "PowerPoint document" end
      return "ZIP archive"
    end

    if size >= 8192 and size % 4096 == 0 then
      local sectors, valid = size / 4096, 0
      for i = 1, math.min(1024, #data / 4) do
        local p = (i - 1) * 4 + 1
        local a, b, c, d = data:byte(p, p + 3)
        local offset = a * 65536 + b * 256 + c
        if offset > 0 then
          if offset >= 2 and d > 0 and offset + d <= sectors then
            valid = valid + 1
          else
            return nil
          end
        end
      end
      if valid > 0 then return "Minecraft Anvil region" end
    end

    if data:byte(1) == 10 then
      local n = (data:byte(2) or 0) * 256 + (data:byte(3) or 0)
      local p = 4 + n
      local tag = data:byte(p)
      if p <= #data and tag and tag <= 12 then
        return "Minecraft NBT data"
      end
    end

    local width, rows, nfp = nil, 0, true
    for line in data:gmatch("[^\r\n]+") do
      if not line:match("^%x+$") or (width and #line ~= width) then
        nfp = false
        break
      end
      width, rows = #line, rows + 1
    end
    if nfp and rows >= 2 and width >= 2 then
      return "CC:Tweaked NFP image"
    end

    local lower = data:lower()

    if lower:match("^%s*<!doctype%s+html") or lower:match("<html[%s>]") then
      return "HTML document"
    end

    if lower:match("^%s*<%?xml") then
      if lower:find("<svg[%s>]", 1) then return "SVG image" end
      return "XML document"
    end

    local decoder = textutils.unserializeJSON or textutils.unserialiseJSON
    if decoder then
      local ok, value = pcall(decoder, data)
      if ok and value ~= nil then
        if lower:find('"pack_format"', 1, true)
          and lower:find('"pack"', 1, true) then
          return "Minecraft pack metadata"
        end
        return "JSON data"
      end
    end

    local ok, chunk = pcall(load, data)
    if ok and chunk then
      for _, pattern in ipairs(ccApi) do
        if lower:find(pattern) then return "CC:Tweaked Lua source" end
      end
      return "Lua source"
    end

    local matches = 0
    for line in lower:gmatch("[^\r\n]+") do
      local cmd = line:match("^%s*/?([%a_]+)%s")
      if cmd and mcCommands[cmd] then matches = matches + 1 end
    end
    if matches > 0 then return "Minecraft function" end

    local controls = 0
    for i = 1, #data do
      local b = data:byte(i)
      if b == 0 or (b < 32 and b ~= 9 and b ~= 10 and b ~= 13) then
        controls = controls + 1
      end
    end

    if data:find("\0", 1, true) or controls > #data * 0.01 then
      return "Binary data"
    end

    if data:match("^#!") then return "Script" end
    return "Text data"
  end

  local failed = false

  for i = 2, #args do
    local name = args[i]
    local path = shell.resolve(name)

    if not path or not fs.exists(path) then
      out(colors.red, "file: cannot open " .. tostring(name))
      failed = true
    elseif fs.isDir(path) then
      print(name .. ": directory")
    else
      local data, err = readBinaryFile(path, 8192)
      local ok, size = pcall(fs.getSize, path)

      if not data or not ok then
        out(colors.red, "file: " .. tostring(err or "read error"))
        failed = true
      elseif size == 0 then
        print(name .. ": empty")
      else
        print(name .. ": " .. (detect(data, size) or "unknown data"))
      end
    end
  end
  return failed and 1 or 0
end)

command("hexdump", "Display hexadecimal file contents", function(args)
  local skip, limit, files = 0, nil, {}
  local index = 2
  while index <= #args do
    local option = args[index]
    if option == "-C" or option == "--canonical" then
    elseif option == "-s" or option == "--skip" then
      skip = tonumber(args[index + 1])
      if not skip or skip < 0 or skip ~= math.floor(skip) then usage("hexdump [-C] [-s offset] [-n length] <file>"); return 2 end
      index = index + 1
    elseif option == "-n" or option == "--length" then
      limit = tonumber(args[index + 1])
      if not limit or limit < 0 or limit ~= math.floor(limit) then usage("hexdump [-C] [-s offset] [-n length] <file>"); return 2 end
      index = index + 1
    elseif option == "--" then
      for j = index + 1, #args do files[#files + 1] = args[j] end
      break
    elseif option:sub(1, 1) == "-" then
      usage("hexdump [-C] [-s offset] [-n length] <file>")
      return 2
    else files[#files + 1] = option end
    index = index + 1
  end
  if #files == 0 then usage("hexdump [-C] [-s offset] [-n length] <file>"); return 2 end

  local failed = false
  for _, name in ipairs(files) do
    local path = shell.resolve(name)
    if not path or not fs.exists(path) or fs.isDir(path) then
      out(colors.red, "hexdump: cannot read " .. tostring(name))
      failed = true
    else
      local sizeOk, fileSize = pcall(fs.getSize, path)
      if not sizeOk or type(fileSize) ~= "number" then
        out(colors.red, "hexdump: cannot determine file size for " .. name)
        failed = true
      else
        local startOffset = math.min(skip, fileSize)
        local handle, openError = fs.open(path, "rb")
        if not handle then
          out(colors.red, "hexdump: " .. tostring(openError or ("cannot open " .. name)))
          failed = true
        else
          local seekOk, position, seekError = pcall(handle.seek, "set", startOffset)
          if not seekOk or position == nil then
            pcall(handle.close)
            out(colors.red, "hexdump: cannot seek " .. name .. ": " .. tostring(seekOk and seekError or position))
            failed = true
          else
            if #files > 1 then print(name .. ":") end
            local offset = startOffset
            local remaining = limit
            local readFailed = false
            while remaining == nil or remaining > 0 do
              local okRead, block = pcall(handle.read, 16)
              if not okRead then
                out(colors.red, "hexdump: read failed: " .. tostring(block))
                readFailed = true
                break
              end
              if type(block) ~= "string" or block == "" then break end
              if remaining and #block > remaining then block = block:sub(1, remaining) end

              local hex, ascii = {}, {}
              for column = 1, 16 do
                local byte = block:byte(column)
                if byte then
                  hex[#hex + 1] = ("%02x"):format(byte)
                  ascii[#ascii + 1] = (byte >= 32 and byte <= 126) and string.char(byte) or "."
                else
                  hex[#hex + 1] = "  "
                end
                if column == 8 then hex[#hex + 1] = "" end
              end
              print(("%08x  %-49s  |%s|"):format(offset, table.concat(hex, " "), table.concat(ascii)))
              offset = offset + #block
              if remaining then remaining = remaining - #block end
              if #block < 16 then break end
            end
            local closeOk, closeError = pcall(handle.close)
            if not closeOk then
              out(colors.red, "hexdump: cannot close file: " .. tostring(closeError))
              failed = true
            end
            print(("%08x"):format(offset))
            if readFailed then failed = true end
          end
        end
      end
    end
  end
  return failed and 1 or 0
end)

command("links", "Extract HTTP and HTTPS URLs from a file", function(args)
  local unique, lineNumbers, files = false, false, {}
  local index = 2
  while index <= #args do
    if args[index] == "-u" or args[index] == "--unique" then unique = true
    elseif args[index] == "-n" or args[index] == "--line-number" then lineNumbers = true
    elseif args[index] == "--" then
      for j = index + 1, #args do files[#files + 1] = args[j] end
      break
    elseif args[index]:sub(1, 1) == "-" then usage("links [-u] [-n] <file>..."); return 2
    else files[#files + 1] = args[index] end
    index = index + 1
  end
  if #files == 0 then usage("links [-u] [-n] <file>..."); return 2 end

  local seen, failed = {}, false
  for _, name in ipairs(files) do
    local path = shell.resolve(name)
    local handle, openError
    if path and fs.exists(path) and not fs.isDir(path) then
      handle, openError = fs.open(path, "r")
    end
    if not handle then
      out(colors.red, "links: cannot read " .. tostring(name) .. ": " .. tostring(openError or "file not found"))
      failed = true
    else
      local lineNumber = 0
      while true do
        local readOk, line = pcall(handle.readLine)
        if not readOk then
          out(colors.red, "links: read failed: " .. tostring(line))
          failed = true
          break
        end
        if line == nil then break end
        lineNumber = lineNumber + 1
        for url in line:gmatch("https?://[^%s\\\"'<>]+") do
          while #url > 0 do
            local last = url:sub(-1)
            if last == "." or last == "," or last == ";" or last == ":" or last == "!"
              or last == ")" or last == "]" or last == "}" or last == ">" or last == '"' or last == "'" then
              url = url:sub(1, -2)
            else break end
          end
          if url ~= "" and (not unique or not seen[url]) then
            local prefix = #files > 1 and (name .. ":") or ""
            if lineNumbers then prefix = prefix .. lineNumber .. ":" end
            print(prefix .. url)
            seen[url] = true
          end
        end
      end
      local closeOk, closeError = pcall(handle.close)
      if not closeOk then
        out(colors.red, "links: close failed: " .. tostring(closeError))
        failed = true
      end
    end
  end
  return failed and 1 or 0
end)

command("edit", "Open the CraftOS editor", function(args)
  if not args[2] then usage("edit <file>"); return 2 end
  local editor = shell.resolveProgram("edit")
  if not editor then out(colors.red, "CraftOS editor was not found."); return 127 end
  return runExtProgram(editor, { shell.resolve(args[2]) })
end)
local function prettyValue(value, depth, seen)
  local kind = type(value)
  if kind == "string" then return string.format("%q", value) end
  if kind ~= "table" then return tostring(value) end
  if seen[value] then return "<cycle>" end
  if depth >= 5 then return "{...}" end

  seen[value] = true
  local keysList = {}
  for key in pairs(value) do keysList[#keysList + 1] = key end
  table.sort(keysList, function(a, b)
    if type(a) == type(b) then return tostring(a) < tostring(b) end
    return type(a) < type(b)
  end)

  if #keysList == 0 then
    seen[value] = nil
    return "{}"
  end

  local parts = { "{" }
  local limit = math.min(#keysList, 40)
  for i = 1, limit do
    local key = keysList[i]
    local keyText = type(key) == "string" and key:match("^[%a_][%w_]*$") and key
      or "[" .. prettyValue(key, depth + 1, seen) .. "]"
    parts[#parts + 1] = string.rep(" ", (depth + 1) * 2)
      .. keyText .. " = " .. prettyValue(value[key], depth + 1, seen) .. ","
  end
  if #keysList > limit then parts[#parts + 1] = string.rep(" ", (depth + 1) * 2) .. "...," end
  parts[#parts + 1] = string.rep(" ", depth * 2) .. "}"
  seen[value] = nil
  return table.concat(parts, "\n")
end

local function luaComplete(text, env)
  if textutils.complete then
    local ok, result = pcall(textutils.complete, text, env)
    if ok and type(result) == "table" then return result end
  end

  local prefix = text:match("([%a_][%w_]*)$")
  if not prefix then return {} end
  local options = {}
  for key in pairs(env) do
    key = tostring(key)
    if key:sub(1, #prefix) == prefix and #key > #prefix then
      options[#options + 1] = key:sub(#prefix + 1)
    end
  end
  return options
end

command("lua", "Start the Lua REPL", function()
  local env = setmetatable({
    shell = shell,
    fs = makeLinkedFS(),
    term = term,
    peripheral = peripheral,
    _ = nil
  }, { __index = _G })

  for key, value in pairs(config.env) do env[key] = value end
  for key, value in pairs(shellVariables) do env[key] = value end
  for key, value in pairs(commandEnv) do env[key] = value end
  env.PATH = commandEnv.PATH or shellVariables.PATH or config.env.PATH or shell.path()
  env.PWD = commandEnv.PWD or shellVariables.PWD or config.env.PWD or shell.dir()
  env.OLDPWD = commandEnv.OLDPWD or shellVariables.OLDPWD or config.env.OLDPWD or previousDirectory
  env.HOME = commandEnv.HOME or shellVariables.HOME or config.env.HOME or "/"
  env.USER = commandEnv.USER or shellVariables.USER or config.env.USER or config.user
  env.HOSTNAME = commandEnv.HOSTNAME or shellVariables.HOSTNAME or config.env.HOSTNAME or getComputerName()
  env._G = env

  local nativeRequire = require
  local replPackage = {}
  if package then
    for key, value in pairs(package) do replPackage[key] = value end
    replPackage.path = fs.combine("/", shell.dir(), "?.lua") .. ";"
      .. fs.combine("/", shell.dir(), "?", "init.lua") .. ";"
      .. tostring(package.path or "?.lua")
  else
    replPackage.path = fs.combine("/", shell.dir(), "?.lua") .. ";"
      .. fs.combine("/", shell.dir(), "?", "init.lua")
  end
  replPackage.loaded = {}
  env.package = replPackage
  env.require = function(moduleName)
    if type(moduleName) ~= "string" then
      error("bad argument #1 to 'require' (string expected)", 2)
    end
    local cached = replPackage.loaded[moduleName]
    if cached ~= nil then return cached end
    local modulePath = moduleName:gsub("%.", "/")
    replPackage.loaded[moduleName] = true
    for template in replPackage.path:gmatch("[^;]+") do
      local candidate = template:gsub("%?", function() return modulePath end)
      candidate = fs.combine("/", candidate)
      if fs.exists(candidate) and not fs.isDir(candidate) then
        local chunk, loadError = loadfile(candidate, "t", env)
        if not chunk then replPackage.loaded[moduleName] = nil; error(loadError, 2) end
        local ok, result = pcall(chunk, moduleName)
        if not ok then replPackage.loaded[moduleName] = nil; error(result, 2) end
        if result ~= nil then replPackage.loaded[moduleName] = result end
        return replPackage.loaded[moduleName]
      end
    end
    local ok, result = pcall(nativeRequire, moduleName)
    if not ok then replPackage.loaded[moduleName] = nil; error(result, 2) end
    replPackage.loaded[moduleName] = result
    return result
  end

  local luaHistory = unserialise(readFile(LUA_HISTORY), {})
  local source = ""
  local function compile(input)
    local expression, expressionError = load("return " .. input, "=lua", "t", env)
    if expression then return expression, true end
    local statement, statementError = load(input, "=lua", "t", env)
    if statement then return statement, false end
    local err = statementError or expressionError
    return nil, false, err, tostring(err):find("<eof>", 1, true) ~= nil
  end
  local function saveLuaHistory()
    while #luaHistory > (tonumber(config.historyLimit) or 100) do table.remove(luaHistory, 1) end
    writeFile(LUA_HISTORY, serialise(luaHistory))
  end
  local function runRepl()
    while true do
      local replPrompt = source == "" and "lua> " or "...> "
      paint(colors.purple)
      write(replPrompt)
      reset()
      local line = readLineTerminal(nil, luaHistory, function(text)
        return luaComplete(text, env)
      end, nil, "lua", replPrompt)
      if line == nil or (source == "" and (line == "exit" or line == "quit")) then break end
      if line ~= "" then
        source = source == "" and line or (source .. "\n" .. line)
        local chunk, isExpression, err, incomplete = compile(source)
        if not (not chunk and incomplete) then
          luaHistory[#luaHistory + 1] = source
          saveLuaHistory()
        end
        if not chunk and incomplete then
        elseif not chunk then
          out(colors.red, tostring(err))
          source = ""
        else
          local result = table.pack(xpcall(chunk, function(message)
            return debug and debug.traceback and debug.traceback(tostring(message), 2) or tostring(message)
          end))
          if not result[1] then
            out(colors.red, tostring(result[2]))
          elseif isExpression then
            for i = 2, result.n do
              env._ = result[i]
              if result[i] ~= nil then print(prettyValue(result[i], 0, {})) end
            end
          end
          source = ""
        end
      end
    end
  end
  local previousReplState = luaReplIsActive
  luaReplIsActive = true
  local ok, err = xpcall(runRepl, function(message)
    return debug and debug.traceback and debug.traceback(tostring(message), 2) or tostring(message)
  end)
  luaReplIsActive = previousReplState
  if not ok then out(colors.red, tostring(err)); return 1 end
  return 0
end)
command("bg", "Launch another Radiance Shell as multishell tab", function(args)
  if args[2] then usage("bg"); return end
  if not multishell or type(multishell.launch) ~= "function" then
    out(colors and colors.red or 1, "Require an advanced computer with Multishell.")
    return
  end
  local tab = multishell.launch(_ENV, APP_DIR .. "/rshell.lua")
  if not tab then out(colors and colors.red or 1, "Could not launch Radiance Shell."); return end
  if multishell.setTitle then multishell.setTitle(tab, "Radiance Shell") end
  print("Radiance Shell started in background tab #" .. tostring(tab) .. ".")
end)

command("fg", "Focus a background Radiance Shell tab", function(args)
  if not multishell or type(multishell.setFocus) ~= "function" or type(multishell.getTabs) ~= "function" then
    out(colors and colors.red or 1, "Foreground tab switching requires Multishell.")
    return
  end
  local tabs = multishell.getTabs()
  local target = tonumber(args[2])
  local current = multishell.getCurrent and multishell.getCurrent()
  if not target then
    for i = #tabs, 1, -1 do
      local tab = tabs[i]
      if tab ~= current and multishell.getTitle(tab) == "Radiance Shell" then
        target = tab
        break
      end
    end
  end
  if not target then
    usage("fg [tab-id]")
    return
  end
  local exists = false
  for _, tab in ipairs(tabs) do if tab == target then exists = true; break end end
  if not exists then out(colors and colors.red or 1, "Multishell tab not found: " .. tostring(target)); return end
  multishell.setFocus(target)
end)

command("ps", "List running CraftOS processes", function()
  print("CraftOS does not expose a process table. Use multishell.getTabs() when available.")
  if multishell and multishell.getTabs then
    for _, tab in ipairs(multishell.getTabs()) do print(("#%s %s"):format(tab, tostring(multishell.getTitle(tab) or "untitled"))) end
  else print("Multishell is unavailable.") end
end)
command("kill", "Terminate a multishell tab by ID", function(args)
  local id = tonumber(args[2])
  if not id then usage("kill <tab-id>"); return end
  if multishell and multishell.getTabs then
    for _, tab in ipairs(multishell.getTabs()) do
      if tab == id then multishell.terminate(tab); return end
    end
  end
  out(colors and colors.red or 1, "Tab not found or multishell unavailable.")
end)
command("nano", "Open the terminal text editor", function(args)
  if not args[2] then usage("nano <file>"); return 2 end
  local editor = shell.resolveProgram("edit")
  if not editor then out(colors.red, "CraftOS editor was not found."); return 127 end
  return runExtProgram(editor, { shell.resolve(args[2]) })
end)

command("mktemp", "Create a unique temporary file or directory", function(args)
  local directoryMode, template = false, nil
  local index = 2
  while index <= #args do
    local value = args[index]
    if value == "-d" or value == "--directory" then directoryMode = true
    elseif value == "--" then template = args[index + 1]; break
    elseif value:sub(1, 1) == "-" then usage("mktemp [-d] [template]"); return 2
    elseif not template then template = value
    else usage("mktemp [-d] [template]"); return 2 end
    index = index + 1
  end

  local usingDefault = template == nil
  if usingDefault then
    local tempRoot = getShellVariable("TMPDIR")
    if tempRoot == "" then tempRoot = "/tmp" end
    template = fs.combine(tempRoot, "tmp.XXXXXXXX")
  end
  if not template:find("XXX", 1, true) then template = template .. ".XXXXXXXX" end
  local resolved = shell.resolve(template)
  if not resolved then out(colors.red, "mktemp: invalid template"); return 1 end
  local parent = fs.getDir(resolved)
  if parent == "" then parent = "/" end
  if usingDefault and not fs.exists(parent) then
    local made, makeError = pcall(fs.makeDir, parent)
    if not made then out(colors.red, "mktemp: " .. tostring(makeError)); return 1 end
  end
  if not fs.exists(parent) or not fs.isDir(parent) then
    out(colors.red, "mktemp: parent directory does not exist: " .. parent)
    return 1
  end
  if fs.isReadOnly(parent) then out(colors.red, "mktemp: parent directory is read-only"); return 1 end

  local clock = os.epoch and os.epoch("utc") or math.floor(os.clock() * 1000)
  local computer = os.getComputerID and os.getComputerID() or 0
  for attempt = 1, 1000 do
    local seed = tostring(clock) .. tostring(computer) .. tostring(attempt)
    local offset = 0
    local candidate = resolved:gsub("X", function()
      offset = offset + 1
      return seed:sub(((offset - 1) % #seed) + 1, ((offset - 1) % #seed) + 1)
    end)
    if not fs.exists(candidate) then
      local ok, err
      if directoryMode then
        ok, err = pcall(fs.makeDir, candidate)
      else
        local handle, openError = fs.open(candidate, "w")
        if handle then
          local closeOk, closeError = pcall(handle.close)
          ok, err = closeOk, closeError
        else
          ok, err = false, openError
        end
      end
      if ok then print(candidate); return 0 end
      if not fs.exists(candidate) then
        out(colors.red, "mktemp: " .. tostring(err or "could not create temporary path"))
        return 1
      end
    end
  end
  out(colors.red, "mktemp: unable to allocate a unique path")
  return 1
end)

command("touch", "Create a file or update its timestamp", function(args)
  local path = requirePath(args, "touch <file>")
  if not path then return end
  if fs.exists(path) and fs.isDir(path) then out(colors.red, "Is a directory."); return 1 end
  local existed = fs.exists(path)
  if not existed then
    local h, err = fs.open(path, "w")
    if not h then out(colors.red, err or "Unable to create file."); return 1 end
    h.close()
  end
  markFileTime(path, existed)
  return 0
end)

command("head", "Show the first lines of a file", function(args)
  local path = requirePath(args, "head [-n count] <file>")
  if not path then return end
  local count, file = 10, args[2]
  if file == "-n" then count = tonumber(args[3]) or 10; file = args[4]
  elseif args[2] == "-n" then count = tonumber(args[3]) or 10; file = args[4] end
  if not file then usage("head [-n count] <file>"); return end
  local lines = readLines(file)
  if not lines then out(colors.red, "Cannot read file: " .. file); return end
  for i = 1, math.min(#lines, math.max(0, count)) do print(lines[i]) end
end)

command("tail", "Show the last lines of a file", function(args)
  local count, file = 10, args[2]
  if args[2] == "-n" then count = tonumber(args[3]) or 10; file = args[4] end
  if not file then usage("tail [-n count] <file>"); return 2 end
  local lines = readLines(file)
  if not lines then out(colors.red, "Cannot read file: " .. file); return 1 end
  for i = math.max(1, #lines - math.max(0, count) + 1), #lines do print(lines[i]) end
end)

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
  if not args[2] then usage("wc <file>"); return end
  for i = 2, #args do
    local value = readFile(shell.resolve(args[i]))
    if value == nil then out(colors.red, "Cannot read: " .. args[i])
    else
      local _, lineCount = value:gsub("\n", "")
      local wordCount = 0
      for _ in value:gmatch("%S+") do wordCount = wordCount + 1 end
      print(("%7d %7d %7d %s"):format(lineCount, wordCount, #value, args[i]))
    end
  end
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
  if not pattern or not args[index + 1] then usage("grep [-i] [-n] <text> <file>"); return end
  for fileIndex = index + 1, #args do
    local file = args[fileIndex]
    local lines = readLines(file)
    if not lines then out(colors.red, "Cannot read: " .. file)
    else
      for lineNo, line in ipairs(lines) do
        local haystack, needle = line, pattern
        if ignoreCase then haystack, needle = line:lower(), pattern:lower() end
        if haystack:find(needle, 1, true) then
          print((showLine and (lineNo .. ":") or "") .. line)
        end
      end
    end
  end
end)

command("find", "Find files by name, type or depth", function(args)
  local root, namePattern, entryType, maxDepth = ".", nil, nil, math.huge
  local i = 2
  if args[i] and args[i]:sub(1, 1) ~= "-" then root = args[i]; i = i + 1 end
  if args[i] and args[i]:sub(1, 1) ~= "-" then namePattern = args[i]; i = i + 1 end

  while i <= #args do
    local option = args[i]
    if option == "-name" or option == "-iname" then
      namePattern = args[i + 1]
      if not namePattern then usage("find [path] [-name|-iname pattern] [-type f|d] [-maxdepth n]"); return end
      if option == "-iname" then namePattern = namePattern:lower(); args._ignoreCase = true end
      i = i + 2
    elseif option == "-type" then
      entryType = args[i + 1]
      if entryType ~= "f" and entryType ~= "d" then usage("find [path] [-name|-iname pattern] [-type f|d] [-maxdepth n]"); return end
      i = i + 2
    elseif option == "-maxdepth" then
      maxDepth = tonumber(args[i + 1])
      if not maxDepth or maxDepth < 0 then usage("find [path] [-name|-iname pattern] [-type f|d] [-maxdepth n]"); return end
      i = i + 2
    else
      usage("find [path] [-name|-iname pattern] [-type f|d] [-maxdepth n]")
      return
    end
  end

  local base = shell.resolve(root)
  if not base or not fs.exists(base) then
    out(colors.red, "Path not found: " .. root)
    return
  end

  local function matches(path, name, isDir)
    if entryType == "f" and isDir then return false end
    if entryType == "d" and not isDir then return false end
    if not namePattern then return true end
    return globMatch(name, namePattern, args._ignoreCase)
  end

  local function walk(dir, depth)
    local ok, entries = pcall(fs.list, dir)
    if not ok then out(colors.red, "Cannot read directory: " .. dir); return end
    table.sort(entries)
    for _, name in ipairs(entries) do
      local path = fs.combine(dir, name)
      local isDir = fs.isDir(path)
      if matches(path, name, isDir) then print(path) end
      if isDir and depth < maxDepth then walk(path, depth + 1) end
    end
  end

  if not fs.isDir(base) then
    if matches(base, fs.getName(base), false) then print(base) end
    return
  end
  if matches(base, fs.getName(base), true) then print(base) end
  if maxDepth > 0 then walk(base, 1) end
end)

command("tree", "Display a directory tree", function(args)
  local root = shell.resolve(args[2] or ".")
  if not fs.exists(root) or not fs.isDir(root) then out(colors.red, "Directory not found."); return end
  print(root)
  local function walk(dir, prefix)
    local entries = fs.list(dir)
    table.sort(entries)
    for i, name in ipairs(entries) do
      local last = i == #entries
      print(prefix .. (last and "\\-- " or "|-- ") .. name .. (fs.isDir(fs.combine(dir, name)) and "/" or ""))
      if fs.isDir(fs.combine(dir, name)) then walk(fs.combine(dir, name), prefix .. (last and "    " or "|   ")) end
    end
  end
  walk(root, "")
end)

command("du", "Estimate file and directory sizes", function(args)
  local human, all, summary = false, false, false
  local paths, i = {}, 2
  while i <= #args do
    local arg = args[i]
    if arg == "-h" or arg == "--human-readable" then human = true
    elseif arg == "-a" or arg == "--all" then all = true
    elseif arg == "-s" or arg == "--summarize" then summary = true
    elseif arg == "--" then
      for j = i + 1, #args do paths[#paths + 1] = args[j] end
      break
    elseif arg:sub(1, 1) == "-" then
      usage("du [-h] [-a] [-s] [path ...]")
      return 2
    else
      paths[#paths + 1] = arg
    end
    i = i + 1
  end

  if #paths == 0 then paths[1] = "." end
  local failed = false
  local function size(path, depth)
    if not fs.isDir(path) then
      local bytes = fs.getSize(path)
      if all or depth == 0 then print(formatBytes(bytes, human) .. "	" .. path) end
      return bytes
    end

    local total = 0
    local ok, entries = pcall(fs.list, path)
    if not ok then
      out(colors.red, "Cannot read directory: " .. path)
      failed = true
      return 0
    end
    table.sort(entries)
    for _, name in ipairs(entries) do
      total = total + size(fs.combine(path, name), depth + 1)
    end
    if not summary or depth == 0 then
      print(formatBytes(total, human) .. "	" .. path)
    end
    return total
  end

  for _, item in ipairs(paths) do
    local path = shell.resolve(item)
    if not path or not fs.exists(path) then
      out(colors.red, "Path not found: " .. item)
      failed = true
    else
      size(path, 0)
    end
  end
  return failed and 1 or 0
end)

command("stat", "Show detailed file or directory information", function(args)
  local path = requirePath(args, "stat <path>")
  if not path then return end
  if not fs.exists(path) then out(colors.red, "Path not found: " .. path); return end

  local isDir = fs.isDir(path)
  local bytes, files, directories = 0, 0, 0
  local function measure(dir)
    local ok, entries = pcall(fs.list, dir)
    if not ok then return end
    for _, name in ipairs(entries) do
      local child = fs.combine(dir, name)
      if fs.isDir(child) then
        directories = directories + 1
        measure(child)
      else
        files = files + 1
        bytes = bytes + fs.getSize(child)
      end
    end
  end

  if isDir then measure(path)
  else
    bytes = fs.getSize(path)
    files = 1
  end

  print("  File: " .. path)
  print("  Type: " .. (isDir and "directory" or "regular file"))
  print("  Size: " .. formatBytes(bytes, true) .. " (" .. bytes .. " bytes)")
  if isDir then
    print("  Entries: " .. (files + directories))
    print("  Files: " .. files)
    print("  Directories: " .. directories)
  end
  local rawPath = rawShellPath(args[2])
  local timeInfo = links[rawPath] and fileTimes[rawPath] or fileTimes[pathKey(path)]
  print("  Created: " .. formatFileTime(timeInfo and timeInfo.created))
  print("  Modified: " .. formatFileTime(timeInfo and timeInfo.modified))
  if links[rawPath] then print("  Link: " .. links[rawPath]) end
  print("  Read-only: " .. tostring(fs.isReadOnly(path)))
  print("  Drive: " .. tostring(fs.getDrive(path)))
end)

command("rmdir", "Remove an empty directory", function(args)
  local path = requirePath(args, "rmdir <directory>")
  if not path then return end
  if not fs.exists(path) or not fs.isDir(path) then out(colors.red, "Directory not found."); return end
  if #fs.list(path) > 0 then out(colors.red, "Directory is not empty."); return end
  fs.delete(path)
end)

command("which", "Locate a command in the CraftOS path", function(args)
  if not args[2] then usage("which <command>"); return end
  if commands[args[2]] then print("Radiance builtin: " .. args[2]); return end
  local path = shell.resolveProgram(args[2])
  if path then print(path) else out(colors.red, "Command not found: " .. args[2]) end
end)

command("date", "Display the in-game date and time", function()
  print(os.date("%Y-%m-%d %H:%M:%S"))
end)

command("sleep", "Wait for a number of seconds", function(args)
  local seconds = tonumber(args[2])
  if not seconds or seconds < 0 then usage("sleep <seconds>"); return end
  os.sleep(seconds)
end)

command("seq", "Print a sequence of integers", function(args)
  local first, last, step
  if not args[2] then usage("seq <last> | seq <first> <last> [step]"); return end
  if args[3] then first, last, step = tonumber(args[2]), tonumber(args[3]), tonumber(args[4]) or 1
  else first, last, step = 1, tonumber(args[2]), 1 end
  if not first or not last or step == 0 then usage("seq <last> | seq <first> <last> [step]"); return end
  if (last - first) * step < 0 then return end
  local value, count = first, 0
  while (step > 0 and value <= last) or (step < 0 and value >= last) do
    print(value); value = value + step; count = count + 1
    if count >= 1000 then out(colors.yellow, "Output limited to 1000 lines."); break end
  end
end)

command("sort", "Sort lines in a text file", function(args)
  if not args[2] then usage("sort <file>"); return end
  local lines = readLines(args[2])
  if not lines then out(colors.red, "Cannot read file."); return end
  table.sort(lines)
  for _, line in ipairs(lines) do print(line) end
end)

command("uniq", "Remove adjacent duplicate lines", function(args)
  if not args[2] then usage("uniq <file>"); return end
  local lines = readLines(args[2])
  if not lines then out(colors.red, "Cannot read file."); return end
  local previous
  for _, line in ipairs(lines) do if line ~= previous then print(line); previous = line end end
end)

command("cut", "Extract a delimited field from each line", function(args)
  if args[2] ~= "-d" or not args[3] or args[4] ~= "-f" or not args[5] or not args[6] then
    usage("cut -d <delimiter> -f <field-number> <file>"); return
  end
  local delimiter, field, file = args[3], tonumber(args[5]), args[6]
  if #delimiter ~= 1 or not field or field < 1 then usage("cut -d <char> -f <number> <file>"); return end
  local lines = readLines(file)
  if not lines then out(colors.red, "Cannot read file."); return end
  for _, line in ipairs(lines) do
    local index, start = 1, 1
    while true do
      local position = line:find(delimiter, start, true)
      if index == field then
        print(position and line:sub(start, position - 1) or line:sub(start))
        break
      end
      if not position then break end
      start = position + #delimiter
      index = index + 1
    end
  end
end)

command("diff", "Compare two text files", function(args)
  if not args[3] then usage("diff <file1> <file2>"); return end
  local left, right = readLines(args[2]), readLines(args[3])
  if not left or not right then out(colors.red, "Unable to read one of the files."); return end
  local count = math.max(#left, #right)
  local changes = 0
  for i = 1, count do
    if left[i] ~= right[i] then
      if left[i] then out(colors.red, "- " .. left[i]) end
      if right[i] then out(colors.green, "+ " .. right[i]) end
      changes = changes + 1
    end
  end
  if changes == 0 then print("Files are identical.") end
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
  if ok then write(result) else out(colors.red, result) end
end)

command("man", "Show command help", function(args)
  if not args[2] then usage("man <command>"); return end
  if commands[args[2]] then
    print(args[2] .. " - " .. commands[args[2]].description)
    print("Use 'help " .. args[2] .. "' for the short description.")
  else
    local path = shell.resolveProgram(args[2])
    if path then print(args[2] .. " is an external CraftOS program: " .. path)
    else out(colors.red, "No manual entry for " .. args[2]) end
  end
end)
command("config", "View or edit shell settings", function(args)
  if args[2] == "reset" then
    config = textutils.unserialize(serialise(defaults))
    shell.setPath(DEFAULT_PATH)
    shellVariables = {}
    saveConfig()
    print("Defaults restored.")
  elseif args[2] == "show" or not args[2] then
    print(textutils.serialize(config, { compact = false }))
  else
    usage("config [show|reset]")
  end
end)
complete = function(text)
  local options, seen = {}, {}
  local tokens = {}
  for token in text:gmatch("%S+") do tokens[#tokens + 1] = token end

  local trailingSpace = text:match("%s$") ~= nil
  local current = trailingSpace and "" or (tokens[#tokens] or "")
  local argIndex = trailingSpace and (#tokens + 1) or #tokens
  local commandName = tokens[1]

  local function addSuffix(suffix)
    if type(suffix) ~= "string" or suffix == "" or seen[suffix] then return end
    seen[suffix] = true
    options[#options + 1] = suffix
  end

  local function add(candidate)
    if type(candidate) ~= "string" or candidate:sub(1, #current) ~= current then return end
    addSuffix(candidate:sub(#current + 1))
  end

  local function addKeys(source)
    for name in pairs(source or {}) do add(tostring(name)) end
  end

  local function resolveCompletionPath(path)
    if path:sub(1, 1) == "/" then return fs.combine("/", path) end
    return fs.combine(shell.dir(), path)
  end

  local function addPaths(dirsOnly)
    local typedDir = current:match("^(.*[/])") or ""
    local namePrefix = current:sub(#typedDir + 1)
    local lookupDir = typedDir == "" and "." or typedDir
    local resolved = resolveCompletionPath(lookupDir)
    if not fs.exists(resolved) or not fs.isDir(resolved) then return end

    local ok, entries = pcall(fs.list, resolved)
    if not ok or type(entries) ~= "table" then return end
    for _, entry in ipairs(entries) do
      local full = fs.combine(resolved, entry)
      local isDir = fs.isDir(full)
      if (not dirsOnly or isDir) and entry:sub(1, #namePrefix) == namePrefix then
        add(typedDir .. entry .. (isDir and "/" or ""))
      end
    end
  end

  local percentVariable = current:match("^%%[%w_]*$")
  local dollarVariable = current:match("^%$[%w_?@#]*$")
  local braceVariable = current:match("^%${[%w_]*$")
  if percentVariable or dollarVariable or braceVariable then
    local prefix = percentVariable and "%" or (braceVariable and "${" or "$")
    local suffix = percentVariable and "%" or (braceVariable and "}" or "")
    local function addVariable(name)
      add(prefix .. tostring(name) .. suffix)
    end
    for name in pairs(config.env) do addVariable(name) end
    for name in pairs(shellVariables) do addVariable(name) end
    for name in pairs(commandEnv) do addVariable(name) end
    for _, name in ipairs({ "PATH", "PWD", "OLDPWD", "oldpwd", "HOME", "USER", "HOSTNAME" }) do addVariable(name) end
  elseif argIndex <= 1 then
    addKeys(commands)
    addKeys(config.aliases)
    local ok, programs = pcall(getPrograms)
    if ok then addKeys(programs) end
  elseif commandName == "help" and argIndex == 2 then
    addKeys(commands)
  elseif commandName == "fg" and argIndex == 2 then
    if multishell and multishell.getTabs then
      for _, tab in ipairs(multishell.getTabs()) do add(tostring(tab)) end
    end
  elseif commandName == "cd" and argIndex == 2 then
    addPaths(true)
    add("..")
    add("/")
  elseif commandName == "ls" and argIndex == 2 then
    addPaths(false)
  elseif commandName == "mkdir" and argIndex == 2 then
    addPaths(true)
  elseif commandName == "du" then
    if argIndex == 2 then
      add("-h"); add("-a"); add("-s"); add("--human-readable"); add("--all"); add("--summarize")
    else
      addPaths(false)
    end
  elseif commandName == "dk" then
    if argIndex == 2 then
      for _, item in ipairs({ "list", "info", "space", "test", "format", "media", "eject", "label" }) do add(item) end
    elseif tokens[2] == "format" and argIndex == 3 then
      addPaths(true)
    elseif tokens[2] == "format" and argIndex == 4 then
      add("--yes")
    elseif tokens[2] == "info" or tokens[2] == "space" or tokens[2] == "test" then
      addPaths(false)
    elseif tokens[2] == "media" or tokens[2] == "eject" or tokens[2] == "label" then
      for _, side in ipairs(diskSides()) do add(side) end
    end
  elseif commandName == "ta" then
    if argIndex == 2 then
      add("pack")
      add("unpack")
    elseif argIndex == 3 and tokens[2] == "pack" then
      addPaths(false)
    elseif argIndex == 3 and tokens[2] == "unpack" then
      addPaths(false)
    elseif argIndex == 4 then
      addPaths(false)
    end
  elseif commandName == "cp" and argIndex == 2 then
    add("-r"); add("-R"); add("-n"); add("-v"); add("--recursive"); add("--no-clobber"); add("--verbose")
    addPaths(false)
  elseif (commandName == "cp" and argIndex >= 3)
      or (commandName == "mv" and (argIndex == 2 or argIndex == 3))
      or (commandName == "rm" and argIndex == 2)
      or ((commandName == "cat" or commandName == "edit" or commandName == "nano"
        or commandName == "touch" or commandName == "head" or commandName == "tail"
        or commandName == "wc" or commandName == "sort" or commandName == "uniq"
        or commandName == "stat" or commandName == "tree"
        or commandName == "rmdir" or commandName == "diff" or commandName == "cut"
        or commandName == "grep" or commandName == "strings" or commandName == "comm"
        or commandName == "unlink") and argIndex >= 2) then
    addPaths(false)
  elseif commandName == "find" and argIndex == 2 then
    addPaths(true)
  elseif commandName == "unalias" and argIndex == 2 then
    addKeys(config.aliases)
  elseif commandName == "alias" and argIndex == 2 then
    addKeys(config.aliases)
  elseif commandName == "export" and argIndex == 2 then
    for key in pairs(config.env) do add(key .. "=") end
    for key in pairs(shellVariables) do add(key .. "=") end
  elseif commandName == "unset" and argIndex == 2 then
    addKeys(config.env)
    addKeys(shellVariables)
  elseif commandName == "paste" or commandName == "less" or commandName == "file"
      or commandName == "hexdump" or commandName == "links" then
    if commandName == "paste" and argIndex == 2 then
      add("-s"); add("-d"); add("--")
      addPaths(false)
    elseif commandName == "paste" and tokens[argIndex - 1] == "-d" then
      add(","); add("|"); add(":")
    else
      if commandName == "hexdump" and argIndex == 2 then
        add("-C"); add("-s"); add("-n")
      elseif commandName == "links" and argIndex == 2 then
        add("-u"); add("-n")
      elseif commandName == "less" and argIndex == 2 then
        add("-N")
      end
      addPaths(false)
    end
  elseif commandName == "mktemp" and argIndex == 2 then
    add("-d")
    addPaths(false)
  elseif commandName == "kill" and argIndex == 2 then
    if multishell and multishell.getTabs then
      for _, tab in ipairs(multishell.getTabs()) do add(tostring(tab)) end
    end
  elseif commandName == "ln" then
    if argIndex == 2 then add("-s"); addPaths(false)
    else addPaths(false) end
  elseif commandName == "config" and argIndex == 2 then
    add("show")
    add("reset")
  elseif commandName == "clip" and argIndex == 2 then
    add("set")
    add("clear")
    add("log")
  elseif commandName and not commands[commandName] then

    if type(shell.complete) == "function" then
      local ok, nativeOptions = pcall(shell.complete, text)
      if ok and type(nativeOptions) == "table" then
        for _, suffix in ipairs(nativeOptions) do addSuffix(suffix) end
      end
    end
  end

  table.sort(options)
  return options
end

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

  local appDir = fs.getDir(programPath)
  local nativeRequire = require
  local childPackage = {}
  if package then
    for key, value in pairs(package) do childPackage[key] = value end
    childPackage.path = fs.combine(appDir, "?.lua") .. ";"
      .. fs.combine(appDir, "?", "init.lua") .. ";"
      .. tostring(package.path or "?.lua")
  else
    childPackage.path = fs.combine(appDir, "?.lua") .. ";"
      .. fs.combine(appDir, "?", "init.lua")
  end
  childPackage.loaded = {}
  env.package = childPackage
  env.require = function(moduleName)
    if type(moduleName) ~= "string" then error("bad argument #1 to 'require' (string expected)", 2) end
    local cached = childPackage.loaded[moduleName]
    if cached ~= nil then return cached end
    local modulePath = moduleName:gsub("%.", "/")
    childPackage.loaded[moduleName] = true
    for template in childPackage.path:gmatch("[^;]+") do
      local candidate = template:gsub("%?", function() return modulePath end)
      candidate = fs.combine("/", candidate)
      if fs.exists(candidate) and not fs.isDir(candidate) then
        local chunk, loadError = loadfile(candidate, "t", env)
        if not chunk then childPackage.loaded[moduleName] = nil; error(loadError, 2) end
        local ok, result = pcall(chunk, moduleName)
        if not ok then childPackage.loaded[moduleName] = nil; error(result, 2) end
        if result ~= nil then childPackage.loaded[moduleName] = result end
        return childPackage.loaded[moduleName]
      end
    end
    local ok, result = pcall(nativeRequire, moduleName)
    if not ok then childPackage.loaded[moduleName] = nil; error(result, 2) end
    childPackage.loaded[moduleName] = result
    return result
  end

  env._G = env
  return setmetatable(env, { __index = _G })
end

runExtProgram = function(path, args)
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
          if amount > 0 then captureExtOutput(display, math.min(amount, height)) end
          return nativeScroll(amount)
        end
      end

      term.redirect(display)
      redirected = true
      if outputCapture then
        extDisplayCapture = extDisplayCapture + 1
        captureDisplayActive = true
      end
    end

    local env = childEnvironment(display, previous, path, args)
    extDepth = extDepth + 1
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

  if captureStarted then extDepth = math.max(0, extDepth - 1) end
  if display then pcall(captureExtOutput, display) end
  if captureDisplayActive then extDisplayCapture = math.max(0, extDisplayCapture - 1) end
  if redirected then pcall(term.redirect, previous) end
  if display and display.setVisible then pcall(display.setVisible, false) end

  if not ok then
    if err == processStopSignal then
      out(colors.yellow, "Process stopped by Ctrl+Z.")
      return 148
    end
    out(colors.red, tostring(err))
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

local function evaluateArithmetic(expression)
  expression = expression:gsub("%%(.-)%%", function(name)
    return tostring(tonumber(getShellVariable(name)) or 0)
  end)
  expression = expression:gsub("%$([%a_][%w_]*)", function(name)
    return tostring(tonumber(getShellVariable(name)) or 0)
  end)

  local safeMath = {
    abs = math.abs, ceil = math.ceil, floor = math.floor,
    max = math.max, min = math.min, sqrt = math.sqrt,
    modf = math.modf
  }
  local arithmeticEnv = { math = safeMath }
  for key, value in pairs(config.env) do
    if key:match("^[%a_][%w_]*$") and tonumber(value) ~= nil then arithmeticEnv[key] = tonumber(value) end
  end
  for key, value in pairs(shellVariables) do
    if key:match("^[%a_][%w_]*$") and tonumber(value) ~= nil then arithmeticEnv[key] = tonumber(value) end
  end
  for key, value in pairs(commandEnv) do
    if key:match("^[%a_][%w_]*$") and tonumber(value) ~= nil then arithmeticEnv[key] = tonumber(value) end
  end
  local chunk, err = load("return (" .. expression .. ")", "=arithmetic", "t", arithmeticEnv)
  if not chunk then error("Invalid arithmetic expression: " .. tostring(err), 0) end
  local ok, value = pcall(chunk)
  if not ok then error("Arithmetic error: " .. tostring(value), 0) end
  if type(value) ~= "number" and type(value) ~= "boolean" then
    error("Arithmetic expression must return a number or boolean.", 0)
  end
  return tostring(value)
end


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

local parseShell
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

local function lexShell(source)
  local tokens, word = {}, {}
  local quote, substitutionQuote, i, substitutionDepth = nil, nil, 1, 0
  local substitutionEscaped, parameterExpansion = false, false
  local function flush()
    if #word > 0 then
      tokens[#tokens + 1] = { kind = "word", raw = table.concat(word) }
      word = {}
    end
  end
  local function separator()
    if tokens[#tokens] == nil or tokens[#tokens].kind ~= "sep" then
      tokens[#tokens + 1] = { kind = "sep" }
    end
  end

  while i <= #source do
    local ch, nextChar = source:sub(i, i), source:sub(i + 1, i + 1)
    if substitutionDepth > 0 then
      word[#word + 1] = ch
      if substitutionEscaped then
        substitutionEscaped = false
      elseif ch == "\\" and substitutionQuote ~= "'" then
        substitutionEscaped = true
      elseif substitutionQuote then
        if ch == substitutionQuote then substitutionQuote = nil end
      elseif ch == "'" or ch == '"' then
        substitutionQuote = ch
      elseif ch == "(" then
        substitutionDepth = substitutionDepth + 1
      elseif ch == ")" then
        substitutionDepth = substitutionDepth - 1
      end
      i = i + 1
    elseif parameterExpansion then
      word[#word + 1] = ch
      if ch == "}" then parameterExpansion = false end
      i = i + 1
    elseif quote then
      word[#word + 1] = ch
      if ch == "\\" and quote ~= "'" and i < #source then
        word[#word + 1] = nextChar
        i = i + 2
      else
        if ch == quote then quote = nil end
        i = i + 1
      end
    elseif ch == "'" or ch == '"' then
      quote = ch
      word[#word + 1] = ch
      i = i + 1
    elseif ch == "\\" and i < #source then
      word[#word + 1] = ch
      word[#word + 1] = nextChar
      i = i + 2
    elseif ch == "$" and nextChar == "{" then
      word[#word + 1] = "$"
      word[#word + 1] = "{"
      parameterExpansion = true
      i = i + 2
    elseif ch == "$" and nextChar == "(" then
      word[#word + 1] = "$"
      word[#word + 1] = "("
      substitutionDepth = 1
      substitutionQuote = nil
      substitutionEscaped = false
      i = i + 2
    elseif ch == "#" and #word == 0 then
      while i <= #source and source:sub(i, i) ~= "\n" do i = i + 1 end
    elseif ch == ">" then
      flush()
      local redirect = nextChar == ">" and ">>" or ">"
      tokens[#tokens + 1] = { kind = "redirect", value = redirect }
      i = i + #redirect
    elseif ch == "\n" or ch == ";" then
      flush()
      separator()
      i = i + 1
    elseif ch:match("%s") then
      flush()
      i = i + 1
    elseif (ch == "&" and nextChar == "&") or (ch == "|" and nextChar == "|") then
      flush()
      tokens[#tokens + 1] = { kind = "op", value = ch .. nextChar }
      i = i + 2
    elseif ch == "{" or ch == "}" then
      flush()
      tokens[#tokens + 1] = { kind = "brace", value = ch }
      i = i + 1
    elseif ch == "(" and table.concat(word):match("^[%a_][%w_]*$") and nextChar == ")" then
      flush()
      tokens[#tokens + 1] = { kind = "paren", value = "(" }
      tokens[#tokens + 1] = { kind = "paren", value = ")" }
      i = i + 2
    else
      word[#word + 1] = ch
      i = i + 1
    end
  end

  flush()
  if quote or substitutionDepth > 0 or parameterExpansion then return nil, "incomplete" end
  while tokens[#tokens] and tokens[#tokens].kind == "sep" do table.remove(tokens) end
  return tokens
end

parseShell = function(source)
  local tokens, lexError = lexShell(source)
  if not tokens then return nil, lexError, true end
  local position = 1
  local function peek() return tokens[position] end
  local function isWord(value)
    local token = peek()
    return token and token.kind == "word" and token.raw == value
  end
  local function skipSeparators()
    while peek() and peek().kind == "sep" do position = position + 1 end
  end

  local parseList, parseAndOr, parseCommand

  parseList = function(stops)
    local nodes = {}
    skipSeparators()
    while position <= #tokens do
      local token = peek()
      if token.kind == "word" and stops[token.raw] then break end
      if token.kind == "brace" and token.value == "}" and stops["}"] then break end

      local node, err, incomplete = parseAndOr(stops)
      if not node then return nil, err, incomplete end
      nodes[#nodes + 1] = node

      token = peek()
      if token and token.kind == "sep" then
        skipSeparators()
      elseif token and token.kind == "word" and stops[token.raw] then
        break
      elseif token and token.kind == "brace" and token.value == "}" and stops["}"] then
        break
      elseif token then
        return nil, "Unexpected token: " .. tostring(token.raw or token.value or token.kind), false
      end
    end
    return nodes
  end

  parseCommand = function(stops)
    local token = peek()
    if not token then return nil, "incomplete", true end

    if token.kind == "word" and token.raw == "if" then
      position = position + 1
      local condition, err, incomplete = parseAndOr({ ["then"] = true })
      if not condition then return nil, err, incomplete end
      skipSeparators()
      if not isWord("then") then return nil, "Expected 'then'.", position > #tokens end
      position = position + 1

      local branches = {}
      local body
      body, err, incomplete = parseList({ ["elif"] = true, ["else"] = true, ["fi"] = true })
      if not body then return nil, err, incomplete end
      branches[#branches + 1] = { condition = condition, body = body }

      while isWord("elif") do
        position = position + 1
        local nextCondition
        nextCondition, err, incomplete = parseAndOr({ ["then"] = true })
        if not nextCondition then return nil, err, incomplete end
        skipSeparators()
        if not isWord("then") then return nil, "Expected 'then' after elif.", position > #tokens end
        position = position + 1
        local nextBody
        nextBody, err, incomplete = parseList({ ["elif"] = true, ["else"] = true, ["fi"] = true })
        if not nextBody then return nil, err, incomplete end
        branches[#branches + 1] = { condition = nextCondition, body = nextBody }
      end

      local elseBody
      if isWord("else") then
        position = position + 1
        elseBody, err, incomplete = parseList({ ["fi"] = true })
        if not elseBody then return nil, err, incomplete end
      end
      skipSeparators()
      if not isWord("fi") then return nil, "Expected 'fi'.", position > #tokens end
      position = position + 1
      return { kind = "if", branches = branches, elseBody = elseBody }
    end

    if token.kind == "word" and token.raw == "while" then
      position = position + 1
      local condition, err, incomplete = parseAndOr({ ["do"] = true })
      if not condition then return nil, err, incomplete end
      skipSeparators()
      if not isWord("do") then return nil, "Expected 'do'.", position > #tokens end
      position = position + 1
      local body
      body, err, incomplete = parseList({ ["done"] = true })
      if not body then return nil, err, incomplete end
      skipSeparators()
      if not isWord("done") then return nil, "Expected 'done'.", position > #tokens end
      position = position + 1
      return { kind = "while", condition = condition, body = body }
    end

    if token.kind == "word" and token.raw == "for" then
      position = position + 1
      local name = peek()
      if not name or name.kind ~= "word" then return nil, "Expected loop variable after for.", position > #tokens end
      position = position + 1
      if not isWord("in") then return nil, "Expected 'in' after loop variable.", position > #tokens end
      position = position + 1
      local values = {}
      while peek() and peek().kind ~= "sep" and not isWord("do") do
        local item = peek()
        if item.kind ~= "word" then return nil, "Invalid for-loop value.", false end
        values[#values + 1] = item.raw
        position = position + 1
      end
      skipSeparators()
      if not isWord("do") then return nil, "Expected 'do'.", position > #tokens end
      position = position + 1
      local body, err, incomplete = parseList({ ["done"] = true })
      if not body then return nil, err, incomplete end
      skipSeparators()
      if not isWord("done") then return nil, "Expected 'done'.", position > #tokens end
      position = position + 1
      return { kind = "for", name = name.raw, values = values, body = body }
    end

    if token.kind == "word" and token.raw == "function" then
      position = position + 1
      local name = peek()
      if not name or name.kind ~= "word" then return nil, "Expected function name.", position > #tokens end
      position = position + 1
      if peek() and peek().kind == "paren" and peek().value == "(" then
        position = position + 1
        if not peek() or peek().kind ~= "paren" or peek().value ~= ")" then
          return nil, "Expected ')' in function declaration.", position > #tokens
        end
        position = position + 1
      end
      skipSeparators()
      if not peek() or peek().kind ~= "brace" or peek().value ~= "{" then
        return nil, "Expected '{' after function name.", position > #tokens
      end
      position = position + 1
      local body, err, incomplete = parseList({ ["}"] = true })
      if not body then return nil, err, incomplete end
      if not peek() or peek().kind ~= "brace" or peek().value ~= "}" then return nil, "Expected '}'.", true end
      position = position + 1
      return { kind = "function", name = name.raw, body = body }
    end

    if token.kind == "word" and tokens[position + 1]
      and tokens[position + 1].kind == "paren"
      and tokens[position + 2] and tokens[position + 2].kind == "paren"
      and tokens[position + 3] and tokens[position + 3].kind == "brace"
      and tokens[position + 3].value == "{" then
      local name = token.raw
      position = position + 4
      local body, err, incomplete = parseList({ ["}"] = true })
      if not body then return nil, err, incomplete end
      if not peek() or peek().kind ~= "brace" or peek().value ~= "}" then return nil, "Expected '}'.", true end
      position = position + 1
      return { kind = "function", name = name, body = body }
    end

    if token.kind == "brace" and token.value == "{" then
      position = position + 1
      local body, err, incomplete = parseList({ ["}"] = true })
      if not body then return nil, err, incomplete end
      if not peek() or peek().kind ~= "brace" or peek().value ~= "}" then return nil, "Expected '}'.", true end
      position = position + 1
      return { kind = "group", body = body }
    end

    local words, redirect = {}, nil
    while peek() do
      local current = peek()
      if current.kind == "redirect" then
        if redirect then return nil, "Only one output redirection is supported per command.", false end
        local mode = current.value
        position = position + 1
        local target = peek()
        if not target or target.kind ~= "word" then
          return nil, "Expected a file path after '" .. mode .. "'.", target == nil
        end
        redirect = { mode = mode, target = target.raw }
        position = position + 1
      elseif current.kind == "sep" or current.kind == "op" or current.kind == "brace" then
        break
      elseif current.kind == "word" and (current.raw == "then" or current.raw == "do"
        or current.raw == "else" or current.raw == "elif" or current.raw == "fi"
        or current.raw == "done") then
        break
      elseif current.kind ~= "word" then
        return nil, "Unexpected token in command.", false
      else
        words[#words + 1] = current.raw
        position = position + 1
      end
    end

    if #words == 0 then return nil, "Expected command.", false end
    return { kind = "simple", words = words, redirect = redirect }
  end

  parseAndOr = function(stops)
    local first, err, incomplete = parseCommand(stops)
    if not first then return nil, err, incomplete end
    local chain = { first }
    while peek() and peek().kind == "op" do
      local op = peek().value
      position = position + 1
      local nextCommand
      nextCommand, err, incomplete = parseCommand(stops)
      if not nextCommand then return nil, err, incomplete end
      chain[#chain + 1] = { operator = op, command = nextCommand }
    end
    return { kind = "chain", parts = chain }
  end

  local ast, err, incomplete = parseList({})
  if not ast then return nil, err, incomplete end
  if position <= #tokens then
    skipSeparators()
    if position <= #tokens then return nil, "Unexpected trailing token.", false end
  end
  return ast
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

command("selftest", "Run the separate in-game test suite", function(args)
  local options = { verbose = false, logPath = APP_DIR .. "/selftest.log" }
  local index = 2
  while index <= #args do
    if args[index] == "--help" or args[index] == "-h" then
      print("Usage: selftest [--verbose] [--log path]")
      print("Test module: " .. APP_DIR .. "/tests/selftest.lua")
      print("Default log: " .. options.logPath)
      return 0
    elseif args[index] == "--verbose" or args[index] == "-v" then
      options.verbose = true
    elseif args[index] == "--log" then
      if not args[index + 1] then usage("selftest [--verbose] [--log path]"); return 2 end
      options.logPath = shell.resolve(args[index + 1])
      if not options.logPath then out(colors.red, "Invalid log path."); return 2 end
      index = index + 1
    else
      usage("selftest [--verbose] [--log path]")
      return 2
    end
    index = index + 1
  end

  local testPath = APP_DIR .. "/tests/selftest.lua"
  if not fs.exists(testPath) or fs.isDir(testPath) then
    out(colors.red, "Self-test module is missing: " .. testPath)
    return 1
  end

  local function cloneTable(value)
    local copy = {}
    for key, item in pairs(value or {}) do copy[key] = item end
    return copy
  end

  local state = {
    dir = shell.dir(),
    path = shell.path(),
    config = unserialise(serialise(config), defaults),
    shellVariables = unserialise(serialise(shellVariables), {}),
    commandEnvironment = unserialise(serialise(commandEnv), {}),
    shellFunctions = cloneTable(shellFunctions),
    shellArguments = cloneTable(shellArguments),
    lastStatus = lastStatus,
    pendingScript = pendingScript,
    exitRequested = exitRequested,
    clipboard = clipboard,
    killBuffer = killBuffer,
    scrollback = unserialise(serialise(scrollback), {}),
    suppressClipboardPersistence = suppressClipboardSave,
    subshellDepth = subshellDepth,
  }

  local function restoreState()
    shell.setDir(state.dir)
    shell.setPath(state.path)
    config = state.config
    shellVariables = state.shellVariables
    commandEnv = state.commandEnvironment
    shellFunctions = state.shellFunctions
    shellArguments = state.shellArguments
    lastStatus = state.lastStatus
    pendingScript = state.pendingScript
    exitRequested = state.exitRequested
    clipboard = state.clipboard
    killBuffer = state.killBuffer
    scrollback = state.scrollback
    suppressClipboardSave = state.suppressClipboardPersistence
    subshellDepth = state.subshellDepth
  end

  local api = {
    VERSION = VERSION,
    APP_DIR = APP_DIR,
    fs = fs,
    shell = shell,
    os = os,
    disk = disk,
    commands = commands,
    readFile = readFile,
    writeFile = writeFile,
    ensure = ensure,
    runLine = runLine,
    complete = complete,
    getShellVariable = getShellVariable,
    getClipboard = function() return clipboard end,
    setClipboard = setClipboard,
    clipboardPath = CLIPBOARD,
    persistClipboard = function(value)
      local previous = suppressClipboardSave
      suppressClipboardSave = false
      local ok, result = pcall(setClipboard, value)
      suppressClipboardSave = previous
      if not ok then error(result, 2) end
      return result
    end,
    diskSides = diskSides,
    snapshot = function() return state end,
    restore = function() restoreState() end,
    invoke = function(name, ...)
      local entry = commands[name]
      if not entry or type(entry.run) ~= "function" then
        error("command is not registered: " .. tostring(name), 2)
      end
      local values = { name }
      for n = 1, select("#", ...) do values[#values + 1] = select(n, ...) end
      return entry.run(values)
    end,
    capture = function(callback)
      local previousCapture = outputCapture
      local previousSink = outputCaptureSink
      local previousSinkError = outputCaptureSinkError
      local buffer = {}
      outputCapture = buffer
      outputCaptureSink = nil
      outputCaptureSinkError = nil
      local result = table.pack(pcall(callback))
      outputCapture = previousCapture
      outputCaptureSink = previousSink
      outputCaptureSinkError = previousSinkError
      local captured = table.concat(buffer)
      if captured ~= "" and (previousCapture or previousSink) then
        appendCapturedOutput(captured)
      end
      return result[1], result[2], captured
    end,
    saveLog = function(path, value)
      local parent = fs.getDir(path)
      if parent == "" then parent = "/" end
      ensure(parent)
      local handle, openError = fs.open(path, "w")
      if not handle then error(openError or "cannot open log file") end
      local writeOk, writeError = pcall(handle.write, value)
      local closeOk, closeError = pcall(handle.close)
      if not writeOk then error(writeError) end
      if not closeOk then error(closeError) end
    end,
  }

  subshellDepth = subshellDepth + 1
  suppressClipboardSave = true

  local testEnvironment = setmetatable({ RADIANCE_SELFTEST_API = api }, { __index = _G })
  local testChunk, loadError = loadfile(testPath, "t", testEnvironment)
  if not testChunk then
    restoreState()
    out(colors.red, "Cannot load self-test module: " .. tostring(loadError))
    return 1
  end

  local loaded, runner = pcall(testChunk)
  if not loaded or type(runner) ~= "function" then
    restoreState()
    out(colors.red, "Invalid self-test module: " .. tostring(runner))
    return 1
  end

  local ran, result = xpcall(function()
    return runner(options)
  end, function(message)
    return debug and debug.traceback and debug.traceback(tostring(message), 2) or tostring(message)
  end)

  local restoreOk, restoreError = pcall(restoreState)
  if not ran then
    out(colors.red, "Self-test runner failed: " .. tostring(result))
    return 1
  end
  if not restoreOk then
    out(colors.red, "Could not restore shell state after tests: " .. tostring(restoreError))
    return 1
  end
  if type(result) ~= "table" then
    out(colors.red, "Self-test module returned an invalid result.")
    return 1
  end

  local lines = {
    "Radiance Shell self-test",
    "Version: " .. VERSION,
    "Date: " .. os.date("%Y-%m-%d %H:%M:%S"),
    "Log: " .. options.logPath,
    "",
  }
  for _, line in ipairs(result.lines or {}) do lines[#lines + 1] = line end
  lines[#lines + 1] = ""
  lines[#lines + 1] = result.summary or "Self-test completed."

  local logOk, logError = pcall(api.saveLog, options.logPath, table.concat(lines, "\n") .. "\n")
  if not logOk then
    out(colors.red, "Self-test log could not be written: " .. tostring(logError))
    return 1
  end

  print(result.summary or "Self-test completed.")
  print("Log saved to " .. options.logPath)
  if options.verbose then
    for _, line in ipairs(result.lines or {}) do print(line) end
  end
  return (tonumber(result.failed) or 0) > 0 and 1 or 0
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
        out(colors.red, tostring(aliasError))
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
        out(colors.red, tostring(result))
        status = 1
      else
        status, flow = result, resultFlow
      end
      if flow == "return" then flow = nil end
    elseif status == 0 and commands[name] then
      local ok, result = pcall(commands[name].run, args)
      if not ok then
        out(colors.red, tostring(result))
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
        local ok, result = pcall(runScriptOrProgram, resolved, { table.unpack(args, 2) })
        commandEnv = previousEnvironment
        if not ok then
          out(colors.red, tostring(result))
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
    out(colors.red, tostring(status))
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
  config = unserialise(serialise(oldConfig), defaults)
  subshellDepth = oldSubshellDepth + 1

  local ok, err = pcall(function()
    local ast, parseError, incomplete = parseShell(source)
    if ast then executeNodes(ast)
    elseif not incomplete then out(colors.red, tostring(parseError)) end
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
    out(colors.red, incomplete and "Incomplete shell script." or tostring(err))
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
  config = unserialise(serialise(oldConfig), defaults)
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
    out(colors.red, tostring(status))
    return 1
  end
  return tonumber(status) or 0
end

runScriptOrProgram = function(path, args)
  local handle = fs.open(path, "r")
  local firstLine = handle and handle.readLine() or ""
  if handle then handle.close() end

  if firstLine:sub(1, 2) == "#!" then
    local interpreter = split(firstLine:sub(3)) or {}
    if #interpreter == 0 then
      out(colors.red, "Invalid shebang in " .. path)
      return false
    end

    if fs.getName(interpreter[1]) == "env" then
      table.remove(interpreter, 1)
      if interpreter[1] == "-S" then table.remove(interpreter, 1) end
    end
    local name = interpreter[1]
    if not name then
      out(colors.red, "Invalid shebang in " .. path)
      return false
    end

    if fs.getName(name):lower() == "rshell" or fs.getName(name):lower() == "sh" then
      local content = readFile(path) or ""
      return runShellScript(content:gsub("^[^\n]*\n", "", 1), args, path)
    end

    local interpreterPath = name:sub(1, 1) == "/" and name or shell.resolveProgram(name)
    if not interpreterPath then
      out(colors.red, "Shebang interpreter not found: " .. name)
      return false
    end

    local content = readFile(path) or ""
    if fs.getName(interpreterPath):lower():find("lua", 1, true) then
      local luaProgram = interpreterPath
      if not fs.exists(luaProgram) and fs.exists("/rom/programs/lua.lua") then
        luaProgram = "/rom/programs/lua.lua"
      end
      local parameters = { path }
      for _, value in ipairs(args or {}) do parameters[#parameters + 1] = value end
      return runExtProgram(luaProgram, parameters)
    end

    local parameters = { path }
    for _, value in ipairs(args or {}) do parameters[#parameters + 1] = value end
    return runExtProgram(interpreterPath, parameters)
  end

  if path:lower():match("%.sh$") or path:lower():match("%.shell$") then
    return runShellScript(readFile(path) or "", args, path)
  end
  return runExtProgram(path, args)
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
    out(colors.red, tostring(err))
    lastStatus = 2
    return lastStatus
  end

  pendingScript = ""
  local ok, status, flow = pcall(executeNodes, ast)
  if not ok then
    out(colors.red, tostring(status))
    lastStatus = 1
  else
    if flow == "exit" then exitRequested = true end
    lastStatus = status or 0
  end
  return lastStatus
end

scrollback = {}
local suggestionPanelVisible = false
local SCROLLBACK_LIMIT = 500
local nativePrint, nativeWrite = print, write

local function currentColours()
  local okText, textColour = pcall(term.getTextColor)
  local okBack, backColour = pcall(term.getBackgroundColor)
  return okText and textColour or colors.white, okBack and backColour or colors.black
end

local function appendSegment(line, value, textColour, backColour)
  if value == "" then return end
  local last = line[#line]
  if last and last.textColour == textColour and last.backColour == backColour then
    last.text = last.text .. value
  else
    line[#line + 1] = {
      text = value,
      textColour = textColour,
      backColour = backColour
    }
  end
end

local function trimScrollback()
  while #scrollback > SCROLLBACK_LIMIT do
    table.remove(scrollback, 1)
  end
end

captureExtOutput = function(display, count)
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
        local fg = tonumber(foreground:sub(x, x), 16)
        local bg = tonumber(background:sub(x, x), 16)
        appendSegment(line, text:sub(x, x), 2 ^ (fg or 15), 2 ^ (bg or 0))
      end
      scrollback[#scrollback + 1] = line
      added = true
    end
  end

  if added and not count then scrollback[#scrollback + 1] = {} end
  trimScrollback()
end

rememberOutput = function(value, textColour, backColour)
  value = tostring(value or "")
  textColour, backColour = textColour or colors.white, backColour or colors.black
  if #scrollback == 0 then scrollback[1] = {} end

  local width = term.getSize()
  local used = 0
  local current = scrollback[#scrollback]
  for _, segment in ipairs(current) do used = used + #segment.text end

  local chunk = {}
  local function flush()
    if #chunk > 0 then
      appendSegment(current, table.concat(chunk), textColour, backColour)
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
    if extDisplayCapture > 0 then
      return nativeWrite(value)
    end
    appendCapturedOutput(value)
    return
  end
  if extDepth == 0 and not suppressWriteCapture then
    local textColour, backColour = currentColours()
    rememberOutput(value, textColour, backColour)
  end
  return nativeWrite(value)
end

_G.print = function(...)
  if outputCapture then
    if extDisplayCapture > 0 then
      return nativePrint(...)
    end
    local values = {}
    for i = 1, select("#", ...) do
      values[i] = tostring(select(i, ...))
    end
    appendCapturedOutput(table.concat(values, "\t") .. "\n")
    return
  end
  if extDepth == 0 then
    local values = {}
    for i = 1, select("#", ...) do
      values[i] = tostring(select(i, ...))
    end
    local textColour, backColour = currentColours()
    rememberOutput(
      table.concat(values, "\t") .. "\n",
      textColour,
      backColour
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
  local a, b = selection.anchor, selection.finish
  if a.line > b.line or (a.line == b.line and a.column > b.column) then a, b = b, a end
  if lineIndex < a.line or lineIndex > b.line then return false end
  if a.line == b.line then return lineIndex == a.line and column >= a.column and column <= b.column end
  if lineIndex == a.line then return column >= a.column end
  if lineIndex == b.line then return column <= b.column end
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
        term.setTextColor(segment.textColour or colors.white)
        term.setBackgroundColor(segment.backColour or colors.black)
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

  local function variableColour(name)
    local special = name == "USER" or name == "PATH" or name == "PWD"
      or name == "HOME" or name == "HOSTNAME" or name == "?"
      or name == "#" or name == "@" or name == "*"
    local defined = config.env[name] ~= nil or shellVariables[name] ~= nil
      or commandEnv[name] ~= nil or special
    return defined and colors.cyan or colors.yellow
  end

  local function markVariable(first, last, name)
    local colour = variableColour(name)
    for n = first, last do styles[n] = colour end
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
      local colour = keywords[word] and colors.cyan or colors.white
      if word == "true" or word == "false" or word == "nil" then colour = colors.yellow end
      for n = j, i - 1 do styles[n] = colour end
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
  local ok, normalBackground = pcall(term.getBackgroundColor)
  if not ok then normalBackground = colors.black end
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

  local matchCount = suggestions and #suggestions or 0
  local counter = "[" .. tostring(matchCount) .. "]"
  if #counter >= width then
    counter = width > 1 and tostring(matchCount):sub(- (width - 1)) or ""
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

readLineTerminal = function(replaceChar, commandHistory, completion, default, syntax, scrollPrompt)
  local startX, startY = term.getCursorPos()
  local width = term.getSize()
  local input = default or ""
  local cursor = #input
  local historyIndex = #(commandHistory or {}) + 1
  local suggestions = {}
  local suggestionIndex = 1
  local inputSelection
  local suppressAltChar
  local ctrlDown, altDown, shiftDown = false, false, false
  local mask = type(replaceChar) == "string" and replaceChar:sub(1, 1) or nil

  local function complete()
    if type(completion) ~= "function" then suggestions = {}; return end
    local ok, result = pcall(completion, input)
    suggestions = ok and type(result) == "table" and result or {}
    table.sort(suggestions)
    suggestionIndex = 1
  end

  local scrollOffset, scrollDirty = 0, true

  local function render()
    if syntax == "lua" and scrollPrompt and scrollDirty then
      local screenWidth, screenHeight = term.getSize()
      local contentHeight = math.max(1, screenHeight - 1)
      local historyEnd = math.max(0, #scrollback - 1)
      local maxOffset = math.max(0, historyEnd - contentHeight)
      scrollOffset = math.max(0, math.min(maxOffset, scrollOffset))
      local last = math.max(0, historyEnd - scrollOffset)
      local first = math.max(1, last - contentHeight + 1)
      term.setBackgroundColor(colors.black)
      term.setTextColor(colors.white)
      term.clear()
      local row = 1
      for lineIndex = first, last do
        if row > contentHeight then break end
        term.setCursorPos(1, row)
        drawStoredLine(scrollback[lineIndex], screenWidth, lineIndex, nil)
        row = row + 1
      end
      startX = math.min(screenWidth, #scrollPrompt + 1)
      startY = screenHeight
      term.setCursorPos(1, startY)
      term.setBackgroundColor(colors.black)
      term.setTextColor(colors.purple)
      term.write(scrollPrompt)
      term.setTextColor(colors.white)
      scrollDirty = false
    end
    width = term.getSize()
    local available = math.max(1, width - startX + 1)
    local scroll = math.max(0, cursor - available + 1)
    local text = input:sub(scroll + 1, scroll + available)
    term.setCursorPos(startX, startY)
    term.setTextColor(colors.white)
    term.write(string.rep(" ", available))
    term.setCursorPos(startX, startY)
    if mask then
      drawStyledInput(input, scroll + 1, scroll + #text, nil, mask, inputSelection)
    else
      local styles = syntax == "lua" and luaInputStyles(input) or nil
      drawStyledInput(input, scroll + 1, scroll + #text, styles, nil, inputSelection)
    end
    local x = math.min(width, startX + cursor - scroll)
    if not mask and cursor == #input and #suggestions > 0 and x < width then
      term.setCursorPos(x, startY)
      term.setTextColor(colors.gray)
      term.write(suggestions[suggestionIndex]:sub(1, width - x + 1))
    end
    term.setCursorPos(x, startY)
    term.setTextColor(colors.white)
    term.setCursorBlink(true)
  end

  local function update(value, position)
    if syntax == "lua" and scrollPrompt and scrollOffset > 0 then
      scrollOffset = 0
      scrollDirty = true
    end
    input = value
    cursor = position == nil and #input or math.max(0, math.min(#input, position))
    inputSelection = nil
    complete()
    render()
  end

  local function insert(value)
    if type(value) ~= "string" or value == "" then return end
    local first, last = cursor, cursor
    if inputSelection then
      first = math.min(inputSelection.anchor, inputSelection.finish)
      last = math.max(inputSelection.anchor, inputSelection.finish)
    end
    update(input:sub(1, first) .. value .. input:sub(last + 1), first + #value)
  end

  local function moveCursor(position, extend)
    position = math.max(0, math.min(#input, position))
    if extend then
      if not inputSelection then inputSelection = { anchor = cursor, finish = position }
      else inputSelection.finish = position end
      cursor = position
      render()
    else
      inputSelection = nil
      update(input, position)
    end
  end

  local function removeSelection()
    if not inputSelection then return false end
    local first = math.min(inputSelection.anchor, inputSelection.finish)
    local last = math.max(inputSelection.anchor, inputSelection.finish)
    if first == last then inputSelection = nil; return false end
    update(input:sub(1, first) .. input:sub(last + 1), first)
    return true
  end

  complete()
  render()

  while true do
    local event, a = os.pullEvent()
    if event == "mouse_scroll" and syntax == "lua" and scrollPrompt then
      local _, screenHeight = term.getSize()
      local contentHeight = math.max(1, screenHeight - 1)
      local maxOffset = math.max(0, #scrollback - 1 - contentHeight)
      scrollOffset = math.max(0, math.min(maxOffset, scrollOffset - a * 3))
      scrollDirty = true
      render()
    elseif event == "term_resize" and syntax == "lua" and scrollPrompt then
      scrollDirty = true
      render()
    elseif event == "char" then
      if suppressAltChar == a then
        suppressAltChar = nil
      elseif not altDown then
        insert(a)
      end
    elseif event == "paste" then
      insert(a)
    elseif event == "key_up" then
      if a == keys.leftCtrl or a == keys.rightCtrl then ctrlDown = false end
      if a == keys.leftAlt or a == keys.rightAlt then altDown = false end
      if a == keys.leftShift or a == keys.rightShift then shiftDown = false end
    elseif event == "key" then
      if suppressAltChar then suppressAltChar = nil end
      if syntax == "lua" and scrollPrompt and a == keys.pageUp then
        local _, screenHeight = term.getSize()
        local contentHeight = math.max(1, screenHeight - 1)
        local maxOffset = math.max(0, #scrollback - 1 - contentHeight)
        scrollOffset = math.min(maxOffset, scrollOffset + math.max(1, contentHeight - 1))
        scrollDirty = true
        render()
      elseif syntax == "lua" and scrollPrompt and a == keys.pageDown then
        local _, screenHeight = term.getSize()
        local contentHeight = math.max(1, screenHeight - 1)
        scrollOffset = math.max(0, scrollOffset - math.max(1, contentHeight - 1))
        scrollDirty = true
        render()
      end
      if a == keys.leftCtrl or a == keys.rightCtrl then
        ctrlDown = true
      elseif a == keys.leftAlt or a == keys.rightAlt then
        altDown = true
      elseif a == keys.leftShift or a == keys.rightShift then
        shiftDown = true
      elseif ctrlDown and shiftDown and a == keys.v then
        insert(clipboard)
      elseif ctrlDown and a == keys.c then
        if inputSelection then
          local first = math.min(inputSelection.anchor, inputSelection.finish)
          local last = math.max(inputSelection.anchor, inputSelection.finish)
          if first < last then
            setClipboard(input:sub(first + 1, last))
            killBuffer = clipboard
          end
          render()
        end
      elseif shiftDown and a == keys.left then
        moveCursor(cursor - 1, true)
      elseif shiftDown and a == keys.right then
        moveCursor(cursor + 1, true)
      elseif ctrlDown and a == keys.left then
        local p = cursor
        while p > 0 and input:sub(p, p):match("%s") do p = p - 1 end
        while p > 0 and not input:sub(p, p):match("%s") do p = p - 1 end
        update(input, p)
      elseif ctrlDown and a == keys.right then
        local p = cursor + 1
        while p <= #input and not input:sub(p, p):match("%s") do p = p + 1 end
        while p <= #input and input:sub(p, p):match("%s") do p = p + 1 end
        update(input, p - 1)
      elseif ctrlDown and a == keys.a then
        update(input, 0)
      elseif ctrlDown and a == keys.e then
        update(input, #input)
      elseif ctrlDown and a == keys.u then
        killBuffer = input:sub(1, cursor)
        update(input:sub(cursor + 1), 0)
      elseif ctrlDown and a == keys.k then
        killBuffer = input:sub(cursor + 1)
        update(input:sub(1, cursor), cursor)
      elseif ctrlDown and a == keys.w then
        local first = cursor
        while first > 0 and input:sub(first, first):match("%s") do first = first - 1 end
        while first > 0 and not input:sub(first, first):match("%s") do first = first - 1 end
        killBuffer = input:sub(first + 1, cursor)
        update(input:sub(1, first) .. input:sub(cursor + 1), first)
      elseif ctrlDown and a == keys.y then
        insert(killBuffer)
      elseif ctrlDown and a == keys.t then
        if cursor > 0 and cursor < #input then
          update(input:sub(1, cursor - 1) .. input:sub(cursor + 1, cursor + 1)
            .. input:sub(cursor, cursor) .. input:sub(cursor + 2), cursor + 1)
        end
      elseif ctrlDown and a == keys.d then
        if input == "" then
          term.setCursorBlink(false)
          return nil
        end
        if cursor < #input then update(input:sub(1, cursor) .. input:sub(cursor + 2), cursor) end
      elseif altDown and a == keys.b then
        suppressAltChar = "b"
        local p = cursor
        while p > 0 and input:sub(p, p):match("%s") do p = p - 1 end
        while p > 0 and not input:sub(p, p):match("%s") do p = p - 1 end
        update(input, p)
      elseif altDown and a == keys.f then
        suppressAltChar = "f"
        local p = cursor + 1
        while p <= #input and not input:sub(p, p):match("%s") do p = p + 1 end
        while p <= #input and input:sub(p, p):match("%s") do p = p + 1 end
        update(input, p - 1)
      elseif a == keys.left then
        if cursor > 0 then moveCursor(cursor - 1, false) end
      elseif a == keys.right then
        if cursor < #input then moveCursor(cursor + 1, false)
        elseif #suggestions > 0 then insert(suggestions[suggestionIndex]) end
      elseif a == keys.home then
        update(input, 0)
      elseif a == keys["end"] then
        update(input, #input)
      elseif a == keys.backspace then
        if not removeSelection() and cursor > 0 then update(input:sub(1, cursor - 1) .. input:sub(cursor + 1), cursor - 1) end
      elseif a == keys.delete then
        if not removeSelection() and cursor < #input then update(input:sub(1, cursor) .. input:sub(cursor + 2), cursor) end
      elseif a == keys.up then
        if commandHistory and historyIndex > 1 then
          historyIndex = historyIndex - 1
          update(commandHistory[historyIndex] or "")
        end
      elseif a == keys.down then
        if commandHistory and historyIndex < #commandHistory then
          historyIndex = historyIndex + 1
          update(commandHistory[historyIndex] or "")
        else
          historyIndex = #(commandHistory or {}) + 1
          update("")
        end
      elseif a == keys.tab then
        if #suggestions > 0 then insert(suggestions[suggestionIndex]) end
      elseif ctrlDown and a == keys.n then
        if #suggestions > 0 then
          suggestionIndex = suggestionIndex % #suggestions + 1
          render()
        end
      elseif ctrlDown and a == keys.p then
        if #suggestions > 0 then
          suggestionIndex = (suggestionIndex - 2) % #suggestions + 1
          render()
        end
      elseif a == keys.enter then
        if syntax == "lua" and scrollPrompt and scrollOffset > 0 then
          scrollOffset = 0
          scrollDirty = true
          render()
        end
        term.setCursorBlink(false)
        term.setCursorPos(math.min(width, startX + math.min(cursor, math.max(0, width - startX))), startY)
        print()
        return input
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
  local _, height = term.getSize()
  local suggestions, selection = nil, nil
  local inputSelection
  local suppressAltChar
  local suggestionIndex = 1

  local function refreshSuggestions()
    local ok, options = pcall(completion or function() return {} end, input)
    if not ok or type(options) ~= "table" then options = {} end
    table.sort(options)
    suggestions = #options > 0 and options or nil
    suggestionIndex = 1
  end

  local function redraw()
    drawScrollback(offset, promptText, input, cursor, suggestions, suggestionIndex, selection, inputSelection)
  end

  local function update(value, position)
    input = value
    cursor = position == nil and #input or math.max(0, math.min(#input, position))
    inputSelection = nil
    offset = 0
    refreshSuggestions()
    redraw()
  end

  local function insert(value)
    if type(value) ~= "string" or value == "" then return end
    local first, last = cursor, cursor
    if inputSelection then
      first = math.min(inputSelection.anchor, inputSelection.finish)
      last = math.max(inputSelection.anchor, inputSelection.finish)
    end
    update(input:sub(1, first) .. value .. input:sub(last + 1), first + #value)
  end

  local function moveCursor(position, extend)
    position = math.max(0, math.min(#input, position))
    if extend then
      selection = nil
      if not inputSelection then inputSelection = { anchor = cursor, finish = position }
      else inputSelection.finish = position end
      cursor = position
      redraw()
    else
      inputSelection = nil
      update(input, position)
    end
  end

  local function removeInputSelection()
    if not inputSelection then return false end
    local first = math.min(inputSelection.anchor, inputSelection.finish)
    local last = math.max(inputSelection.anchor, inputSelection.finish)
    if first == last then inputSelection = nil; return false end
    update(input:sub(1, first) .. input:sub(last + 1), first)
    return true
  end

  local function copySelection()
    if inputSelection then
      local first = math.min(inputSelection.anchor, inputSelection.finish)
      local last = math.max(inputSelection.anchor, inputSelection.finish)
      if first < last then
        setClipboard(input:sub(first + 1, last))
        killBuffer = clipboard
        return true
      end
    end
    if not selection or not selection.anchor or not selection.finish then return false end
    local first, last = selection.anchor, selection.finish
    if first.line > last.line or (first.line == last.line and first.column > last.column) then
      first, last = last, first
    end
    if first.line == last.line and first.column == last.column then return false end

    local parts = {}
    for index = first.line, last.line do
      local chunks = {}
      for _, segment in ipairs(scrollback[index] or {}) do chunks[#chunks + 1] = segment.text end
      local value = table.concat(chunks)
      parts[#parts + 1] = value:sub(
        index == first.line and first.column or 1,
        index == last.line and last.column or #value
      )
    end
    setClipboard(table.concat(parts, "\n"))
    killBuffer = clipboard
    return true
  end

  refreshSuggestions()
  redraw()

  local ctrlDown, altDown, shiftDown = false, false, false
  while true do
    local event, a, b, c = os.pullEvent()
    if event == "mouse_click" and (a == 1 or a == 2) then
      inputSelection = nil
      local _, screenHeight = term.getSize()
      local contentHeight = math.max(0, screenHeight - 1)
      if b >= 1 and b <= term.getSize() and c >= 1 and c <= contentHeight then
        local last = math.max(1, #scrollback - offset)
        local first = math.max(1, last - contentHeight + 1)
        local lineIndex = first + c - 1
        local line = scrollback[lineIndex]
        if line then
          if a == 1 then
            selection = { anchor = { line = lineIndex, column = b }, finish = { line = lineIndex, column = b } }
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
    elseif event == "mouse_drag" and a == 1 then
      local _, screenHeight = term.getSize()
      local contentHeight = math.max(0, screenHeight - 1)
      if selection and c >= 1 and c <= contentHeight then
        local last = math.max(1, #scrollback - offset)
        local first = math.max(1, last - contentHeight + 1)
        selection.finish = {
          line = math.max(first, math.min(last, first + c - 1)),
          column = math.max(1, math.min(term.getSize(), b))
        }
        redraw()
      end
    elseif event == "mouse_up" and a == 1 then
      redraw()
    elseif event == "mouse_scroll" then
      offset = math.max(0, math.min(math.max(0, #scrollback - math.max(1, height - 1)), offset - a * 3))
      redraw()
    elseif event == "term_resize" then
      local _, newHeight = term.getSize()
      height = newHeight
      offset = math.min(offset, math.max(0, #scrollback - math.max(1, height - 1)))
      redraw()
    elseif event == "char" then
      if suppressAltChar == a then
        suppressAltChar = nil
      elseif not altDown then
        insert(a)
      end
    elseif event == "paste" then
      insert(a)
    elseif event == "key_up" then
      if a == keys.leftCtrl or a == keys.rightCtrl then ctrlDown = false end
      if a == keys.leftAlt or a == keys.rightAlt then altDown = false end
      if a == keys.leftShift or a == keys.rightShift then shiftDown = false end
    elseif event == "key" then
      if suppressAltChar then suppressAltChar = nil end
      if a == keys.leftCtrl or a == keys.rightCtrl then
        ctrlDown = true
      elseif a == keys.leftAlt or a == keys.rightAlt then
        altDown = true
      elseif a == keys.leftShift or a == keys.rightShift then
        shiftDown = true
      elseif ctrlDown and shiftDown and a == keys.v then
        insert(clipboard)
      elseif ctrlDown and a == keys.c then
        if copySelection() then redraw() end
      elseif shiftDown and a == keys.left then
        moveCursor(cursor - 1, true)
      elseif shiftDown and a == keys.right then
        moveCursor(cursor + 1, true)
      elseif ctrlDown and a == keys.left then
        local p = cursor
        while p > 0 and input:sub(p, p):match("%s") do p = p - 1 end
        while p > 0 and not input:sub(p, p):match("%s") do p = p - 1 end
        update(input, p)
      elseif ctrlDown and a == keys.right then
        local p = cursor + 1
        while p <= #input and not input:sub(p, p):match("%s") do p = p + 1 end
        while p <= #input and input:sub(p, p):match("%s") do p = p + 1 end
        update(input, p - 1)
      elseif ctrlDown and a == keys.a then
        update(input, 0)
      elseif ctrlDown and a == keys.e then
        update(input, #input)
      elseif ctrlDown and a == keys.u then
        killBuffer = input:sub(1, cursor)
        update(input:sub(cursor + 1), 0)
      elseif ctrlDown and a == keys.k then
        killBuffer = input:sub(cursor + 1)
        update(input:sub(1, cursor), cursor)
      elseif ctrlDown and a == keys.w then
        local p = cursor
        while p > 0 and input:sub(p, p):match("%s") do p = p - 1 end
        while p > 0 and not input:sub(p, p):match("%s") do p = p - 1 end
        killBuffer = input:sub(p + 1, cursor)
        update(input:sub(1, p) .. input:sub(cursor + 1), p)
      elseif ctrlDown and a == keys.y then
        insert(killBuffer)
      elseif ctrlDown and a == keys.t then
        if cursor > 0 and cursor < #input then
          update(input:sub(1, cursor - 1) .. input:sub(cursor + 1, cursor + 1)
            .. input:sub(cursor, cursor) .. input:sub(cursor + 2), cursor + 1)
        end
      elseif ctrlDown and a == keys.d then
        if input == "" then return nil end
        if cursor < #input then update(input:sub(1, cursor) .. input:sub(cursor + 2), cursor) end
      elseif altDown and a == keys.b then
        suppressAltChar = "b"
        local p = cursor
        while p > 0 and input:sub(p, p):match("%s") do p = p - 1 end
        while p > 0 and not input:sub(p, p):match("%s") do p = p - 1 end
        update(input, p)
      elseif altDown and a == keys.f then
        suppressAltChar = "f"
        local p = cursor + 1
        while p <= #input and not input:sub(p, p):match("%s") do p = p + 1 end
        while p <= #input and input:sub(p, p):match("%s") do p = p + 1 end
        update(input, p - 1)
      elseif a == keys.left then
        if suggestions and #suggestions > 1 then
          suggestionIndex = (suggestionIndex - 2) % #suggestions + 1
          redraw()
        elseif cursor > 0 then
          moveCursor(cursor - 1, false)
        end
      elseif a == keys.right then
        if suggestions and #suggestions > 1 then
          suggestionIndex = suggestionIndex % #suggestions + 1
          redraw()
        elseif cursor < #input then
          moveCursor(cursor + 1, false)
        elseif suggestions then
          insert(suggestions[suggestionIndex])
        end
      elseif ctrlDown and a == keys.n then
        if suggestions then
          suggestionIndex = suggestionIndex % #suggestions + 1
          redraw()
        end
      elseif ctrlDown and a == keys.p then
        suggestionPanelVisible = not suggestionPanelVisible
        redraw()
      elseif a == keys.home then
        update(input, 0)
      elseif a == keys["end"] then
        update(input, #input)
      elseif a == keys.backspace then
        if not removeInputSelection() and cursor > 0 then update(input:sub(1, cursor - 1) .. input:sub(cursor + 1), cursor - 1) end
      elseif a == keys.delete then
        if not removeInputSelection() and cursor < #input then update(input:sub(1, cursor) .. input:sub(cursor + 2), cursor) end
      elseif a == keys.up then
        if historyIndex > 1 then
          historyIndex = historyIndex - 1
          update(commandHistory[historyIndex] or "")
        end
      elseif a == keys.down then
        if historyIndex < #commandHistory then historyIndex = historyIndex + 1
        else historyIndex = #commandHistory + 1 end
        update(commandHistory[historyIndex] or "")
      elseif a == keys.tab then
        if suggestions then insert(suggestions[suggestionIndex]) end
      elseif a == keys.enter then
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
