local nativeSleep = os.sleep
os.sleep = function() end

local TinyArc = dofile("radiance-shell/archive/tinyarc.lua")
local function rejects(data, expected)
  local ok, err = pcall(TinyArc.decompress, data)
  assert(not ok, "invalid archive was accepted")
  assert(tostring(err):find(expected, 1, true), tostring(err))
end

local bytes = {}
for value = 0, 255 do bytes[#bytes + 1] = string.char(value) end
local source = table.concat(bytes) .. string.rep("\0abcabcabc\255", 128)
assert(TinyArc.decompress(TinyArc.compress(source)) == source, "binary round trip failed")
assert(TinyArc.decompress(TinyArc.compress("")) == "", "empty archive round trip failed")

local zeroData = "\0\0\0\0"
assert(TinyArc.decompress(TinyArc.compress(zeroData)) == zeroData, "zero-byte round trip failed")

local maxDistanceSource = string.rep("A", TinyArc.maxDistance)
local maxDistanceMarker = string.char(0, 255, 240)
assert(TinyArc.decompress(maxDistanceSource .. maxDistanceMarker)
  == string.rep("A", TinyArc.maxDistance + 3), "maximum back-reference distance failed")

rejects(string.char(0, 1), "truncated match marker")
rejects(string.char(0, 0, 16), "invalid back-reference")

local exactLimit = "A" .. string.rep(string.char(0, 0, 31), 116508) .. string.rep("B", 7)
local exactOutput = TinyArc.decompress(exactLimit)
assert(#exactOutput == TinyArc.maxOutput, "exact 2 MiB output was rejected or truncated")

local overLimit = "A" .. string.rep(string.char(0, 0, 31), 116509)
rejects(overLimit, "2 MiB safety limit")

assert(TinyArc.windowSize == 4096, "unexpected TinyArc window size")
assert(TinyArc.maxDistance == 4095, "unexpected TinyArc maximum distance")
assert(TinyArc.maxOutput == 2097152, "unexpected TinyArc output limit")

os.sleep = nativeSleep
print("TinyArc Lua tests passed.")
