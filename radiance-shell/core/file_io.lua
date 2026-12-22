local function new(fs)
  assert(type(fs) == "table", "file io: fs is required")
  assert(type(fs.open) == "function", "file io: fs.open is required")
  assert(type(fs.exists) == "function", "file io: fs.exists is required")

  local function readText(path, maxBytes)
    local existsOk, exists = pcall(fs.exists, path)
    if not existsOk then return nil, exists end
    if not exists then return nil end

    if maxBytes ~= nil then
      maxBytes = tonumber(maxBytes)
      if not maxBytes or maxBytes < 0 then return nil, "invalid file size limit" end
      local sizeOk, size = pcall(fs.getSize, path)
      if not sizeOk then return nil, size end
      if type(size) ~= "number" then return nil, "could not determine file size" end
      if size > maxBytes then
        return nil, ("file exceeds %d-byte limit"):format(maxBytes)
      end
    end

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

  local function writeText(path, value, maxBytes)
    if maxBytes ~= nil then
      maxBytes = tonumber(maxBytes)
      if not maxBytes or maxBytes < 0 then return false, "invalid file size limit" end
      if #tostring(value or "") > maxBytes then
        return false, ("file exceeds %d-byte limit"):format(maxBytes)
      end
    end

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
