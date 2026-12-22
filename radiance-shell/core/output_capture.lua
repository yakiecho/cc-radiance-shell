local function new(limit)
  limit = tonumber(limit) or 1024 * 1024
  assert(limit > 0 and limit % 1 == 0, "output capture limit must be a positive integer")

  local chunks = {}
  local size = 0
  local errorMessage = nil

  local function append(value)
    if errorMessage then return false, errorMessage end
    value = tostring(value or "")

    local remaining = limit - size
    if #value > remaining then
      if remaining > 0 then
        chunks[#chunks + 1] = value:sub(1, remaining)
        size = limit
      end
      errorMessage = ("captured output exceeds %d-byte limit"):format(limit)
      return false, errorMessage
    end

    if value ~= "" then
      chunks[#chunks + 1] = value
      size = size + #value
    end
    return true
  end

  return {
    append = function(_, value) return append(value) end,
    getText = function() return table.concat(chunks) end,
    getSize = function() return size end,
    getError = function() return errorMessage end
  }
end

return { new = new }
