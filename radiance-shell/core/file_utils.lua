local function new(options)
  options = options or {}
  local shell = assert(options.shell, "file utils: shell is required")
  local readFile = assert(options.readFile, "file utils: readFile is required")

  local function readLines(path)
    local resolved = shell.resolve(path)
    if not resolved then return nil end
    local value = readFile(resolved)
    if value == nil then return nil end
    local lines = {}
    if value == "" then return lines end

    for line in (value .. "\n"):gmatch("(.-)\n") do
      lines[#lines + 1] = line
    end
    if #lines > 1 and lines[#lines] == "" then table.remove(lines) end
    return lines
  end

  local function globMatch(value, pattern, ignoreCase)
    value, pattern = tostring(value), tostring(pattern)
    if ignoreCase then value, pattern = value:lower(), pattern:lower() end
    local luaPattern = "^"
    for index = 1, #pattern do
      local character = pattern:sub(index, index)
      if character == "*" then
        luaPattern = luaPattern .. ".*"
      elseif character == "?" then
        luaPattern = luaPattern .. "."
      elseif character:match("[%^%$%(%)%%%.%[%]%+%-]") then
        luaPattern = luaPattern .. "%" .. character
      else
        luaPattern = luaPattern .. character
      end
    end
    return value:match(luaPattern .. "$") ~= nil
  end

  local function formatBytes(bytes, human)
    if not human then return bytes .. " bytes" end
    local units = { "B", "KiB", "MiB", "GiB" }
    local value, unit = bytes, 1
    while value >= 1024 and unit < #units do
      value, unit = value / 1024, unit + 1
    end
    if unit == 1 then return string.format("%d %s", value, units[unit]) end
    return string.format("%.2f %s", value, units[unit])
  end

  return {
    readLines = readLines,
    globMatch = globMatch,
    formatBytes = formatBytes
  }
end

return { new = new }
