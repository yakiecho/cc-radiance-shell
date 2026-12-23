local Expansion = dofile("radiance-shell/core/expansion.lua")
local variables = {
  NAME = "radiance",
  USER = "root",
  ["?"] = "7",
  ["#"] = "1",
  ["@"] = "first",
  ["*"] = "first",
  ["1"] = "first"
}
local captured = {}
local function expand(value)
  return Expansion.new({
    evaluateArithmetic = function(expression)
      if expression == "1 + 2" then return 3 end
      if expression == "1 + (2 * 3)" then return 7 end
      error("invalid arithmetic expression: " .. expression)
    end,
    captureCommand = function(source)
      captured[#captured + 1] = source
      if source == "printf hello" then return "hello\n\n" end
      if source == "nested (value)" then return "nested-result\n" end
      return ""
    end,
    getShellVariable = function(name) return variables[name] or "" end
  })(value)
end

local function check(condition, message)
  assert(condition, message)
end

check(expand("plain") == "plain", "plain word changed")
check(expand("'$NAME'") == "$NAME", "single quotes did not suppress expansion")
check(expand('"$NAME"') == "radiance", "double-quoted variable did not expand")
check(expand("$NAME") == "radiance", "unquoted variable did not expand")
check(expand("hello\\ world") == "hello world", "escaped whitespace changed expansion")
check(expand("%USER%") == "root", "percent variable did not expand")
check(expand("%?") == "7", "special variable did not expand")
check(expand("%? %USER%") == "7 root", "special variable before a named variable did not expand")
check(expand("%#") == "1", "argument-count variable did not expand")
check(expand("%@") == "first", "argument-list variable did not expand")
check(expand("%*") == "first", "joined-argument variable did not expand")
check(expand("%1") == "first", "percent positional variable did not expand")
check(expand("$1") == "first", "dollar positional variable did not expand")
check(expand("$((1 + 2))") == "3", "arithmetic expansion failed")
check(expand("$((" .. "1 + (2 * 3)" .. "))") == "7",
  "arithmetic expansion with nested parentheses failed")
check(expand("$(printf hello)") == "hello", "command substitution did not trim trailing newlines")
check(expand("$(nested (value))") == "nested-result", "nested command substitution failed")
check(captured[#captured] == "nested (value)", "command substitution passed an invalid source")

local quotedEscaped = expand("'single quote'")
check(quotedEscaped == "single quote", "single-quoted text changed")
local unclosedArithmetic = pcall(expand, "$((")
check(not unclosedArithmetic, "unclosed arithmetic expansion was accepted")
local unclosedCommand = pcall(expand, "$(echo")
check(not unclosedCommand, "unclosed command substitution was accepted")

local unavailable = Expansion.new({
  evaluateArithmetic = function() return 1 end,
  captureCommand = function() error("Command substitution is unavailable.", 0) end,
  getShellVariable = function() return "" end
})
check(not pcall(unavailable, "$(echo test)"),
  "unavailable command substitution was not reported")

print("Expansion tests passed.")
