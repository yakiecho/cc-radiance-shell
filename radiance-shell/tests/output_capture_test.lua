local module = dofile("radiance-shell/core/output_capture.lua")
local passed = 0
local function check(condition, message)
  assert(condition, message)
  passed = passed + 1
end

local buffer = module.new(8)
check(buffer:append("1234"), "first append failed")
check(buffer:append("5678"), "exact limit append failed")
check(buffer:getSize() == 8 and buffer:getText() == "12345678",
  "buffer did not retain the exact configured limit")
local ok, err = buffer:append("9")
check(not ok and err:find("8-byte", 1, true), "overflow was not rejected")
check(buffer:getSize() == 8 and buffer:getText() == "12345678",
  "overflow changed the retained buffer")
check(not buffer:append("more"), "buffer accepted output after overflow")

local empty = module.new(4)
check(empty:getText() == "" and empty:getSize() == 0, "new buffer is not empty")
check(empty:append(""), "empty append failed")
check(empty:append("abcd"), "buffer rejected an exact boundary")

local default = module.new()
check(default:getSize() == 0, "default buffer did not initialize")
local invalid = pcall(module.new, 0)
check(not invalid, "zero output limit was accepted")
print(("Output capture tests passed: %d"):format(passed))
