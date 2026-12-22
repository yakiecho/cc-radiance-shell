local module = dofile("radiance-shell/core/completion.lua")
local files = {
  ["/"] = { "bin", "dir", "file.txt" },
  ["/bin"] = { "hello.lua", "utility" },
  ["/dir"] = { "nested" }
}
local extraFiles = {}
local directories = { ["/"] = true, ["/bin"] = true, ["/dir"] = true, ["/dir/nested"] = true }
local fs = {
  combine = function(base, path)
    local joined = (base == "/" and "" or base) .. "/" .. tostring(path)
    local parts = {}
    for part in joined:gmatch("[^/]+") do
      if part == ".." then table.remove(parts)
      elseif part ~= "." and part ~= "" then parts[#parts + 1] = part end
    end
    return "/" .. table.concat(parts, "/")
  end,
  exists = function(path) return files[path] ~= nil or directories[path] == true end,
  isDir = function(path) return directories[path] == true end,
  list = function(path)
    local result = {}
    for _, name in ipairs(files[path] or {}) do result[#result + 1] = name end
    for name in pairs(extraFiles[path] or {}) do result[#result + 1] = name end
    return result
  end
}
local shell = {
  path = function() return "/bin" end,
  dir = function() return "/" end,
  complete = function() return { "native", "other" } end
}
local commands = { echo = {}, ls = {}, cp = {}, cd = {}, ta = {}, dk = {}, help = {}, future_builtin = {} }
local config = {
  env = { HOME = "/", PATH = "/bin" },
  aliases = { la = "ls -a", man = "help", nano = "edit", l = "la", loop = "loop" }
}
local shellVariables = { SELFTEST_NAME = "test" }
local commandEnv = {}
local completion = module.new({
  fs = fs, shell = shell, commands = commands,
  getConfig = function() return config end,
  getShellVariables = function() return shellVariables end,
  getCommandEnv = function() return commandEnv end,
  diskSides = function() return { "left" } end,
  multishell = { getTabs = function() return { 1, 2 } end }
})
local passed = 0
local function check(condition, message)
  assert(condition, message)
  passed = passed + 1
end
local function joined(input) return table.concat(completion(input), "|") end
local commandsResult = joined("")
check(commandsResult:find("echo", 1, true) ~= nil, "command completion omitted built-ins")
check(joined("future_builtin "):find("file.txt", 1, true) ~= nil,
  "new built-in commands did not receive generic path completion")
check(joined("la "):find("file.txt", 1, true) ~= nil,
  "alias completion did not use the expanded ls command")
check(joined("man "):find("dk", 1, true) ~= nil,
  "alias completion did not use the expanded help command")
check(joined("nano "):find("file.txt", 1, true) ~= nil,
  "editor alias did not complete file paths")
check(joined("l "):find("file.txt", 1, true) ~= nil,
  "chained alias completion did not expand its target")
check(joined("loop "):find("file.txt", 1, true) == nil,
  "self-referencing alias did not stop safely")
check(commandsResult:find("la", 1, true) ~= nil, "command completion omitted aliases")
check(commandsResult:find("hello", 1, true) ~= nil, "command completion omitted executable programs")
local ta = joined("ta ")
check(ta:find("pack", 1, true) ~= nil and ta:find("unpack", 1, true) ~= nil, "TinyArc completion failed")
check(joined("dk "):find("format", 1, true) ~= nil, "disk command completion failed")
check(joined("dk media "):find("left", 1, true) ~= nil, "disk side completion failed")
check(joined("fg "):find("1", 1, true) ~= nil, "Multishell tab completion failed")
local cd = joined("cd ")
check(cd:find("dir/", 1, true) ~= nil, "directory-only completion omitted directory")
check(not cd:find("file.txt", 1, true), "directory-only completion returned a file")
check(joined("cp file "):find("dir/", 1, true) ~= nil, "file argument completion failed")
check(joined("cp -"):find("-r", 1, true) ~= nil, "cp option completion failed")
check(joined("mkdir -"):find("-p", 1, true) ~= nil,
  "mkdir option completion failed")
check(joined("rm -"):find("-r", 1, true) ~= nil
  and joined("rm -"):find("-f", 1, true) ~= nil, "rm option completion failed")
check(joined("mv -"):find("-n", 1, true) ~= nil
  and joined("mv -"):find("-v", 1, true) ~= nil, "mv option completion failed")
check(joined("tail "):find("-n", 1, true) ~= nil
  and joined("tail "):find("file.txt", 1, true) ~= nil, "tail option/path completion failed")
check(joined("tail -n "):find("file.txt", 1, true) == nil
  and joined("tail -n "):find("10", 1, true) ~= nil,
  "tail did not offer line counts instead of paths")
check(joined("head -n "):find("5", 1, true) ~= nil
  and joined("head -n "):find("file.txt", 1, true) == nil,
  "head did not offer line counts instead of paths")
check(joined("find . -type "):find("f", 1, true) ~= nil
  and joined("find . -type "):find("d", 1, true) ~= nil,
  "find did not complete -type values")
check(joined("find . -maxdepth "):find("2", 1, true) ~= nil,
  "find did not complete -maxdepth values")
check(joined("tail -n 2 "):find("file.txt", 1, true) ~= nil,
  "tail did not complete its file argument")
check(joined("grep pattern "):find("file.txt", 1, true) ~= nil,
  "grep did not complete file arguments")
check(joined("grep -i "):find("file.txt", 1, true) == nil,
  "grep suggested files where a pattern is expected")
check(joined("grep -i pattern "):find("file.txt", 1, true) ~= nil,
  "grep did not complete files after an option and pattern")
check(joined("basename "):find("file.txt", 1, true) ~= nil,
  "basename path completion failed")
check(joined("cut -d , -f 1 "):find("file.txt", 1, true) ~= nil,
  "cut file argument completion failed")
check(joined("cut -d , -f "):find("2", 1, true) ~= nil,
  "cut field completion failed")
check(joined("test -f "):find("file.txt", 1, true) ~= nil,
  "test path completion failed")
check(joined("which "):find("echo", 1, true) ~= nil,
  "which command completion failed")
check(joined("$HO"):find("ME", 1, true) ~= nil, "environment variable completion failed")
check(joined("%SELF"):find("TEST_NAME%", 1, true) ~= nil, "percent variable completion failed")
check(joined("${HO"):find("ME}", 1, true) ~= nil, "braced variable completion failed")
check(joined("unknown "):find("native", 1, true) ~= nil, "native shell completion fallback failed")
shellVariables = { FRESH_VARIABLE = "fresh" }
check(joined("$FRESH"):find("_VARIABLE", 1, true) ~= nil, "completion did not observe updated variables")

for index = 1, 600 do
  extraFiles["/"] = extraFiles["/"] or {}
  extraFiles["/"]["item" .. string.format("%04d", index)] = true
end
local bounded = completion("future_builtin item")
check(#bounded == 256, "path completion result limit was not enforced")
check(#completion(string.rep("x", 4097)) == 0,
  "completion accepted an oversized input line")
check(#completion({}) == 0, "completion accepted a non-string input")
print(("Completion tests passed: %d"):format(passed))
