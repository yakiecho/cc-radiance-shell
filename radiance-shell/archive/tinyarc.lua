-- TinyArc codec shared by the shell runtime.
local stringByte, stringChar, stringSub, tableConcat = string.byte, string.char, string.sub, table.concat
local bitAnd, bitOr, bitShiftLeft, bitShiftRight = bit32.band, bit32.bor, bit32.lshift, bit32.rshift
local TA_WINDOW_SIZE = 4096
local TA_MAX_DISTANCE = 4095
local TA_MAX_MATCH = 18
local TA_OUTPUT_BLOCK = 256
local TA_MAX_OUTPUT = 2097152
local TA_FILE_ARCHIVE_MAGIC = "\0TINYARC\1"

-- TinyArc archive format
local function taYieldIfNeeded(index, interval)
  if index % interval == 0 then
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
      out[#out + 1] = tableConcat(pending)
      pending, pendingLength = {}, 0
    end
  end

  while i <= n do
    local bestLen, bestDist = 0, 0
    local maxDist = math.min(i - 1, TA_MAX_DISTANCE)
    local maxLen = math.min(n - i + 1, TA_MAX_MATCH)

    if maxLen >= 3 and maxDist > 0 then
      local target = stringSub(data, i, i + 2)
      local searchStart = i - maxDist
      local pos = data:find(target, searchStart, true)

      while pos and pos < i do
        local len = 3
        while len < maxLen and stringByte(data, pos + len) == stringByte(data, i + len) do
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
      local code = bitOr(bitShiftLeft(bestDist, 4), bestLen - 3)
      append(stringChar(0, bitAnd(bitShiftRight(code, 8), 0xFF), bitAnd(code, 0xFF)))
      i = i + bestLen
    else
      local value = stringByte(data, i)
      if value == 0 then
        append("\0\0\0")
      else
        append(stringChar(value))
      end
      i = i + 1
    end

    taYieldIfNeeded(i, 4096)
  end

  if pendingLength > 0 then out[#out + 1] = tableConcat(pending) end
  return tableConcat(out)
end

local function taDecompress(data)
  local out, window = {}, {}
  local pending, pendingCount = {}, 0
  local i, n, outLen = 1, #data, 0

  local function emit(value)
    outLen = outLen + 1
    if outLen > TA_MAX_OUTPUT then
      error("Archive expands beyond the 2 MiB safety limit.", 0)
    end
    window[((outLen - 1) % TA_WINDOW_SIZE) + 1] = value

    pendingCount = pendingCount + 1
    pending[pendingCount] = value
    if pendingCount >= TA_OUTPUT_BLOCK then
      out[#out + 1] = tableConcat(pending)
      pending, pendingCount = {}, 0
    end
  end

  while i <= n do
    local value = stringByte(data, i)

    if value == 0 then
      if i + 2 > n then
        error("Corrupt archive: truncated match marker.", 0)
      end

      local high, low = stringByte(data, i + 1), stringByte(data, i + 2)
      local code = bitOr(bitShiftLeft(high, 8), low)

      if code == 0 then
        emit("\0")
      else
        local distance = bitShiftRight(code, 4)
        local length = bitAnd(code, 0x0F) + 3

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
      emit(stringChar(value))
      i = i + 1
    end

    taYieldIfNeeded(i, 8192)
  end

  if pendingCount > 0 then out[#out + 1] = tableConcat(pending) end
  return tableConcat(out)
end


return {
  magic = TA_FILE_ARCHIVE_MAGIC,
  compress = taCompress,
  decompress = taDecompress,
  windowSize = TA_WINDOW_SIZE,
  maxDistance = TA_MAX_DISTANCE,
  maxOutput = TA_MAX_OUTPUT,
}
