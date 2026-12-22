local function new(options)
  options = options or {}
  local getShellVariable = assert(options.getShellVariable, "arithmetic: getShellVariable is required")
  local getEnvironments = assert(options.getEnvironments, "arithmetic: getEnvironments is required")
  local safeMath = {
    abs = math.abs, ceil = math.ceil, floor = math.floor,
    max = math.max, min = math.min, sqrt = math.sqrt, modf = math.modf
  }

  local function evaluate(expression)
    if type(expression) ~= "string" then error("Arithmetic expression must be a string.", 0) end
    expression = expression:gsub("%%(.-)%%", function(name)
      return tostring(tonumber(getShellVariable(name)) or 0)
    end)
    expression = expression:gsub("%$([%a_][%w_]*)", function(name)
      return tostring(tonumber(getShellVariable(name)) or 0)
    end)

    local configEnv, shellVariables, commandEnv = getEnvironments()
    local arithmeticEnv = { math = safeMath }
    for _, values in ipairs({ configEnv or {}, shellVariables or {}, commandEnv or {} }) do
      for key, value in pairs(values) do
        if type(key) == "string" and key:match("^[%a_][%w_]*$") and tonumber(value) ~= nil then
          arithmeticEnv[key] = tonumber(value)
        end
      end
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

  return evaluate
end

return { new = new }
