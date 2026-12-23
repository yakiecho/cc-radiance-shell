local function new(options)
  options = options or {}
  local evaluateArithmetic = assert(options.evaluateArithmetic,
    "expansion: evaluateArithmetic is required")
  local captureCommand = assert(options.captureCommand,
    "expansion: captureCommand is required")
  local getShellVariable = assert(options.getShellVariable,
    "expansion: getShellVariable is required")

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
        local name = raw:sub(i + 1, i + 1)
        local special = name == "?" or name == "#" or name == "@" or name == "*"
          or name:match("^%d$") ~= nil

        if special then
          append(getShellVariable(name))
          i = i + (raw:sub(i + 2, i + 2) == "%" and 3 or 2)
        else
          local close = raw:find("%", i + 1, true)
          if close then
            local variable = raw:sub(i + 1, close - 1)
            if variable:match("^[%w_?@#*]+$") then
              append(getShellVariable(variable))
              i = close + 1
            else
              append(ch)
              i = i + 1
            end
          else
            append(ch)
            i = i + 1
          end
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
  return expandWord
end

return { new = new }
