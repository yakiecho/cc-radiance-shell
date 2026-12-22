local module = dofile("radiance-shell/core/file_utils.lua")
local contents = {
  ["/files/lines.txt"] = "first\nsecond\n",
  ["/files/empty.txt"] = "",
  ["/files/no-final-newline.txt"] = "one\ntwo"
}
local shell = {
  resolve = function(path)
    if path == "invalid" then return nil end
    return path:sub(1, 1) == "/" and path or "/files/" .. path
  end
}
local utils = module.new({
  shell = shell,
  readFile = function(path) return contents[path] end
})
local passed = 0
local function check(condition, message)
  assert(condition, message)
  passed = passed + 1
end

local lines = utils.readLines("lines.txt")
check(#lines == 2 and lines[1] == "first" and lines[2] == "second",
  "readLines did not remove the final newline")
check(#utils.readLines("empty.txt") == 0, "readLines did not handle an empty file")
lines = utils.readLines("no-final-newline.txt")
check(#lines == 2 and lines[2] == "two", "readLines dropped a line without final newline")
check(utils.readLines("missing.txt") == nil, "readLines accepted a missing file")
check(utils.readLines("invalid") == nil, "readLines accepted an invalid shell path")

check(utils.globMatch("report.txt", "rep*.txt"), "globMatch wildcard star failed")
check(utils.globMatch("report1.txt", "report?.txt"), "globMatch wildcard question failed")
check(not utils.globMatch("report.txt", "report?.txt"), "globMatch question matched empty character")
check(utils.globMatch("A+B.txt", "A+B.txt"), "globMatch did not escape Lua pattern characters")
check(not utils.globMatch("AAB.txt", "A+B.txt"), "globMatch treated plus as a pattern operator")
check(utils.globMatch("ReadMe.MD", "readme.md", true), "globMatch case-insensitive mode failed")
check(not utils.globMatch("ReadMe.MD", "readme.md"), "globMatch unexpectedly ignored case")

check(utils.formatBytes(512, false) == "512 bytes", "formatBytes raw format failed")
check(utils.formatBytes(512, true) == "512 B", "formatBytes byte format failed")
check(utils.formatBytes(1536, true) == "1.50 KiB", "formatBytes KiB format failed")
check(utils.formatBytes(1048576, true) == "1.00 MiB", "formatBytes MiB format failed")
check(utils.formatBytes(1073741824, true) == "1.00 GiB", "formatBytes GiB format failed")

print(("File utility tests passed: %d"):format(passed))
