local function normalize(entries, options)
  options = options or {}
  if type(entries) ~= "table" then return {} end

  local maxEntries = math.max(0, math.floor(tonumber(options.maxEntries) or 100))
  local maxLineLength = math.max(1, math.floor(tonumber(options.maxLineLength) or 65536))
  local maxBytes = math.max(0, math.floor(tonumber(options.maxBytes) or 262144))

  local reversed = {}
  local totalBytes = 0

  for index = #entries, 1, -1 do
    local entry = entries[index]
    if type(entry) == "string" and #entry <= maxLineLength
      and #reversed < maxEntries and totalBytes + #entry <= maxBytes then
      reversed[#reversed + 1] = entry
      totalBytes = totalBytes + #entry
    end
  end

  local result = {}
  for index = #reversed, 1, -1 do
    result[#result + 1] = reversed[index]
  end
  return result
end

return { normalize = normalize }
