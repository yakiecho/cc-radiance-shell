local function new(options)
  options = options or {}
  local expandWord = assert(options.expandWord, "executor: expandWord is required")
  local shellVariables = assert(options.shellVariables, "executor: shellVariables is required")
  local shell = assert(options.shell, "executor: shell is required")
  local split = assert(options.split, "executor: split is required")
  local getLastStatus = assert(options.getLastStatus, "executor: getLastStatus is required")
  local setLastStatus = assert(options.setLastStatus, "executor: setLastStatus is required")
  local getExitRequested = assert(options.getExitRequested, "executor: getExitRequested is required")
  local setExitRequested = assert(options.setExitRequested, "executor: setExitRequested is required")
  local getShellArguments = assert(options.getShellArguments, "executor: getShellArguments is required")
  local setShellArguments = assert(options.setShellArguments, "executor: setShellArguments is required")
  local getCommandEnv = assert(options.getCommandEnv, "executor: getCommandEnv is required")
  local setCommandEnv = assert(options.setCommandEnv, "executor: setCommandEnv is required")
  local getCaptureState = assert(options.getCaptureState, "executor: getCaptureState is required")
  local setCaptureState = assert(options.setCaptureState, "executor: setCaptureState is required")
  local config = assert(options.config, "executor: config is required")
  local out = assert(options.out, "executor: out is required")
  local colors = assert(options.colors, "executor: colors is required")
  local shellFunctions = assert(options.shellFunctions, "executor: shellFunctions is required")
  local commands = assert(options.commands, "executor: commands is required")
  local resolveExecutable = assert(options.resolveExecutable, "executor: resolveExecutable is required")
  local runShellProgram = assert(options.runShellProgram, "executor: runShellProgram is required")
  local fs = assert(options.fs, "executor: fs is required")
  local isProtectedPath = assert(options.isProtectedPath, "executor: isProtectedPath is required")

  local executeNodes
  local function normalizeExitStatus(value)
    if type(value) ~= "number" then
      return value == false and 1 or 0
    end
    if value ~= value or value == math.huge or value == -math.huge then
      return 1
    end
    return math.floor(value) % 256
  end
  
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
      status, flow = tonumber(args[2]) or getLastStatus(), "return"
    elseif name == "exit" then
      setExitRequested(true)
      status, flow = tonumber(args[2]) or getLastStatus(), "exit"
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
        local oldArguments = getShellArguments()
        local newArguments = { [0] = oldArguments[0] or "rshell" }
        for i = 2, #args do newArguments[#newArguments + 1] = args[i] end
        setShellArguments(newArguments)
        local ok, result, resultFlow = pcall(executeNodes, shellFunctions[name])
        setShellArguments(oldArguments)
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
          local previousEnvironment = getCommandEnv()
          local childVariables = {}
          for key, value in pairs(previousEnvironment) do childVariables[key] = value end
          for key, value in pairs(assignments) do childVariables[key] = value end
          setCommandEnv(childVariables)
          local ok, result = pcall(runShellProgram, resolved, { table.unpack(args, 2) })
          setCommandEnv(previousEnvironment)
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
    return normalizeExitStatus(status), flow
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
  
    local previousCapture, previousSink, previousSinkError = getCaptureState()
    setCaptureState({}, function(value) handle.write(value) end, nil)
    local ran, status, flow = pcall(executeSimpleRaw, { words = node.words })
    local _, _, sinkError = getCaptureState()
    setCaptureState(previousCapture, previousSink, previousSinkError)
  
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
      setLastStatus(status)
      if flow then return status, flow end
      for i = 2, #node.parts do
        local part = node.parts[i]
        if (part.operator == "&&" and status == 0) or (part.operator == "||" and status ~= 0) then
          status, flow = executeNode(part.command)
          setLastStatus(status)
        end
        if flow then return status, flow end
      end
      return status
    end
    if node.kind == "if" then
      for _, branch in ipairs(node.branches) do
        local status = executeNode(branch.condition)
        setLastStatus(status)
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
        if getExitRequested() then return status, "exit" end
      end
      return loopStatus
    end
    if node.kind == "while" then
      local loopStatus = 0
      for _ = 1, 10000 do
        local conditionStatus = executeNode(node.condition)
        setLastStatus(conditionStatus)
        if conditionStatus ~= 0 then return loopStatus end
        local status, flow = executeNodes(node.body)
        loopStatus = status
        if flow == "break" then return status end
        if flow and flow ~= "continue" then return status, flow end
        if getExitRequested() then return status, "exit" end
      end
      out(colors.yellow, "Loop stopped after 10000 iterations.")
      return 1
    end
    return 0
  end
  
  executeNodes = function(nodes)
    local status = getLastStatus()
    for _, node in ipairs(nodes) do
      local flow
      status, flow = executeNode(node)
      setLastStatus(status)
      if flow then return status, flow end
      if getExitRequested() then return status, "exit" end
    end
    return status
  end
  return {
    normalizeExitStatus = normalizeExitStatus,
    executeSimpleRaw = executeSimpleRaw,
    executeSimple = executeSimple,
    executeNode = executeNode,
    executeNodes = executeNodes
  }
end

return { new = new }
