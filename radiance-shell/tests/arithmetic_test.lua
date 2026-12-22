local module = dofile("radiance-shell/core/arithmetic.lua")
local configEnv = { BASE = "10", TEXT = "hello" }
local shellVariables = { VALUE = "5" }
local commandEnv = { EXTRA = "2" }
local variableValues = { VALUE = "5" }
local evaluate = module.new({
  getShellVariable = function(name) return variableValues[name] end,
  getEnvironments = function() return configEnv, shellVariables, commandEnv end
})
local passed = 0
local function check(condition, message)
  assert(condition, message)
  passed = passed + 1
end
check(evaluate("1 + 2 * 3") == "7", "operator precedence failed")
check(evaluate("BASE + VALUE + EXTRA") == "17", "environment lookup failed")
check(evaluate("$VALUE + %VALUE%") == "10", "shell variable substitution failed")
local squareRoot = evaluate("math.sqrt(81)")
check(squareRoot == "9" or squareRoot == "9.0", "safe math function failed")
check(evaluate("BASE > 2") == "true", "boolean expression failed")
local ok = pcall(evaluate, "os.execute('bad')")
check(not ok, "arithmetic environment exposed unsafe globals")
ok = pcall(evaluate, "load('return 1')")
check(not ok, "arithmetic environment exposed load")
ok = pcall(evaluate, "1 +")
check(not ok, "invalid expression was accepted")
ok = pcall(evaluate, "'text'")
check(not ok, "non-numeric result was accepted")
configEnv.BASE = "20"
check(evaluate("BASE + 1") == "21", "arithmetic module used stale environment values")
print(("Arithmetic tests passed: %d"):format(passed))
