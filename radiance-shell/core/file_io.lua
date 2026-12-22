local function new(fs)
  assert(type(fs) == "table", "file io: fs is required")
  assert(type(fs.open) == "function", "file io: fs.open is required")
  assert(type(fs.exists) == "function", "file io: fs.exists is required")

  local function readText(path)
    local existsOk, exists = pcall(fs.exists, path)
    if not existsOk then return nil, exists end
    if not exists then return nil end

    local opened, handle, openError = pcall(fs.open, path, "r")
    if not opened then return nil, handle end
    if not handle then return nil, openError end

    local readOk, value = pcall(handle.readAll)
    local closeOk, closeError = pcall(handle.close)
    if not readOk then return nil, value end
    if not closeOk then return nil, closeError end
    if type(value) ~= "string" then return nil, "invalid file contents" end
    return value
  end

  local function writeText(path, value)
    local opened, handle, openError = pcall(fs.open, path, "w")
    if not opened then return false, handle end
    if not handle then return false, openError end

    local writeOk, writeError = pcall(handle.write, value)
    local closeOk, closeError = pcall(handle.close)
    if not writeOk then return false, writeError end
    if not closeOk then return false, closeError end
    return true
  end

  return {
    readText = readText,
    writeText = writeText
  }
end

return { new = new }
