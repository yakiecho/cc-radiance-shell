local function new(options)
  options = options or {}
  local fs = assert(options.fs, "completion: fs is required")
  local shell = assert(options.shell, "completion: shell is required")
  local commands = assert(options.commands, "completion: commands are required")
  local getConfig = assert(options.getConfig, "completion: getConfig is required")
  local getShellVariables = assert(options.getShellVariables, "completion: getShellVariables is required")
  local getCommandEnv = assert(options.getCommandEnv, "completion: getCommandEnv is required")
  local diskSides = options.diskSides or function() return {} end
  local multishell = options.multishell

  local function getPrograms()
    local programs = {}
    local path = shell.path()
    for dir in path:gmatch("[^:]+") do
      if fs.exists(dir) and fs.isDir(dir) then
        for _, name in ipairs(fs.list(dir)) do
          local full = fs.combine(dir, name)
          if not fs.isDir(full) then programs[name:gsub("%.lua$", "")] = true end
        end
      end
    end
    return programs
  end

  local function complete(text)
    local config = getConfig()
    local shellVariables = getShellVariables()
    local commandEnv = getCommandEnv()
    local optionsList, seen, tokens = {}, {}, {}
    for token in text:gmatch("%S+") do tokens[#tokens + 1] = token end

    local trailingSpace = text:match("%s$") ~= nil
    local current = trailingSpace and "" or (tokens[#tokens] or "")
    local argIndex = trailingSpace and (#tokens + 1) or #tokens
    local commandName = tokens[1]

    local function addSuffix(suffix)
      if type(suffix) ~= "string" or suffix == "" or seen[suffix] then return end
      seen[suffix] = true
      optionsList[#optionsList + 1] = suffix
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
    local braceVariable = current:match("^%\${[%w_]*$")
    if percentVariable or dollarVariable or braceVariable then
      local prefix = percentVariable and "%" or (braceVariable and "${" or "$")
      local suffix = percentVariable and "%" or (braceVariable and "}" or "")
      local function addVariable(name) add(prefix .. tostring(name) .. suffix) end
      for name in pairs(config.env) do addVariable(name) end
      for name in pairs(shellVariables) do addVariable(name) end
      for name in pairs(commandEnv) do addVariable(name) end
      for _, name in ipairs({ "PATH", "PWD", "OLDPWD", "oldpwd", "HOME", "USER", "HOSTNAME" }) do addVariable(name) end
    elseif argIndex <= 1 then
      addKeys(commands)
      addKeys(config.aliases)
      local ok, programs = pcall(getPrograms)
      if ok then addKeys(programs) end
    elseif (commandName == "help" or commandName == "man") and argIndex == 2 then
      addKeys(commands)
    elseif commandName == "fg" and argIndex == 2 then
      if multishell and multishell.getTabs then
        for _, tab in ipairs(multishell.getTabs()) do add(tostring(tab)) end
      end
    elseif commandName == "cd" and argIndex == 2 then
      addPaths(true); add(".."); add("/")
    elseif commandName == "ls" or commandName == "la" then
      if current:sub(1, 1) == "-" and argIndex <= 3 then add("-a"); add("--all") end
      if argIndex <= 3 and current:sub(1, 1) ~= "-" then addPaths(false) end
    elseif commandName == "mkdir" and argIndex == 2 then
      addPaths(true)
    elseif commandName == "du" then
      if argIndex == 2 then
        add("-h"); add("-a"); add("-s"); add("--human-readable"); add("--all"); add("--summarize")
      else addPaths(false) end
    elseif commandName == "dk" then
      if argIndex == 2 then
        for _, item in ipairs({ "list", "info", "space", "test", "format", "media", "eject", "label" }) do add(item) end
      elseif tokens[2] == "format" and argIndex == 3 then addPaths(true)
      elseif tokens[2] == "format" and argIndex == 4 then add("--yes")
      elseif tokens[2] == "info" or tokens[2] == "space" or tokens[2] == "test" then addPaths(false)
      elseif tokens[2] == "media" or tokens[2] == "eject" or tokens[2] == "label" then
        for _, side in ipairs(diskSides()) do add(side) end
      end
    elseif commandName == "ta" then
      if argIndex == 2 then add("pack"); add("unpack")
      elseif argIndex == 3 and (tokens[2] == "pack" or tokens[2] == "unpack") then addPaths(false)
      elseif argIndex == 4 then addPaths(false) end
    elseif commandName == "cp" and argIndex == 2 then
      add("-r"); add("-R"); add("-n"); add("-v"); add("--recursive"); add("--no-clobber"); add("--verbose")
      addPaths(false)
    elseif commandName == "head" and argIndex == 2 then
      add("-n"); addPaths(false)
    elseif (commandName == "cp" and argIndex >= 3)
        or (commandName == "mv" and (argIndex == 2 or argIndex == 3))
        or (commandName == "rm" and argIndex == 2)
        or ((commandName == "cat" or commandName == "edit" or commandName == "nano"
          or commandName == "touch" or commandName == "head" or commandName == "tail"
          or commandName == "wc" or commandName == "sort" or commandName == "uniq"
          or commandName == "stat" or commandName == "tree" or commandName == "rmdir"
          or commandName == "diff" or commandName == "cut" or commandName == "grep"
          or commandName == "strings" or commandName == "comm" or commandName == "unlink")
          and argIndex >= 2) then addPaths(false)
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
      addKeys(config.env); addKeys(shellVariables)
    elseif commandName == "paste" or commandName == "less" or commandName == "file"
        or commandName == "hexdump" or commandName == "links" then
      if commandName == "paste" and argIndex == 2 then
        add("-s"); add("-d"); add("--"); addPaths(false)
      elseif commandName == "paste" and tokens[argIndex - 1] == "-d" then
        add(","); add("|"); add(":")
      else
        if commandName == "hexdump" and argIndex == 2 then add("-C"); add("-s"); add("-n")
        elseif commandName == "links" and argIndex == 2 then add("-u"); add("-n")
        elseif commandName == "less" and argIndex == 2 then add("-N") end
        addPaths(false)
      end
    elseif commandName == "mktemp" and argIndex == 2 then
      add("-d"); addPaths(false)
    elseif commandName == "kill" and argIndex == 2 then
      if multishell and multishell.getTabs then
        for _, tab in ipairs(multishell.getTabs()) do add(tostring(tab)) end
      end
    elseif commandName == "ln" then
      if argIndex == 2 then add("-s"); addPaths(false) else addPaths(false) end
    elseif commandName == "config" and argIndex == 2 then
      add("show"); add("reset")
    elseif commandName == "clip" and argIndex == 2 then
      add("set"); add("clear"); add("log")
    elseif commandName and not commands[commandName] then
      if type(shell.complete) == "function" then
        local ok, nativeOptions = pcall(shell.complete, text)
        if ok and type(nativeOptions) == "table" then
          for _, suffix in ipairs(nativeOptions) do addSuffix(suffix) end
        end
      end
    end

    table.sort(optionsList)
    return optionsList
  end

  return complete
end

return { new = new }
