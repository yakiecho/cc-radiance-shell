local parser = dofile("radiance-shell/core/parser.lua")
local passed = 0
local function check(condition, message)
  assert(condition, message)
  passed = passed + 1
end

local tokens = assert(parser.lex('echo "hello world"; false && echo no || echo yes'))
check(#tokens == 10, "lexer token count changed")
check(tokens[1].kind == "word" and tokens[1].raw == "echo", "first command token is wrong")
check(tokens[2].kind == "word" and tokens[2].raw == '"hello world"', "quoted token was split")
check(tokens[3].kind == "sep", "statement separator was not tokenized")
check(tokens[5].kind == "op" and tokens[5].value == "&&", "logical AND was not tokenized")

local ast = assert(parser.parse('echo "hello world"; false && echo no || echo yes'))
check(#ast == 2, "statement list length is wrong")
check(ast[1].kind == "chain" and ast[1].parts[1].words[1] == "echo",
  "simple command AST is wrong")
check(ast[2].kind == "chain" and #ast[2].parts == 3, "AND/OR chain AST is wrong")

local conditional = assert(parser.parse("if test 1 -gt 2; then echo no; elif test 2 -gt 1; then echo yes; else echo bad; fi"))
check(conditional[1].parts[1].kind == "if", "if/elif/else AST is wrong")
check(#conditional[1].parts[1].branches == 2, "elif branch was not parsed")
check(conditional[1].parts[1].elseBody ~= nil, "else branch was not parsed")

local loop = assert(parser.parse("for value in one two; do echo $value; done"))
check(loop[1].parts[1].kind == "for" and #loop[1].parts[1].values == 2,
  "for-loop AST is wrong")
local whileLoop = assert(parser.parse("while true; do break; done"))
check(whileLoop[1].parts[1].kind == "while", "while-loop AST is wrong")
local fn = assert(parser.parse("greet() { echo hi; }"))
check(fn[1].parts[1].kind == "function" and fn[1].parts[1].name == "greet",
  "function declaration AST is wrong")
local redirect = assert(parser.parse("echo text >> output.txt"))
check(redirect[1].parts[1].redirect.mode == ">>"
  and redirect[1].parts[1].redirect.target == "output.txt", "redirection AST is wrong")

local malformed, malformedError, malformedIncomplete = parser.parse("echo 'unfinished")
check(malformed == nil and malformedError == "incomplete" and malformedIncomplete == true,
  "unclosed quote should be treated as incomplete input")
local badRedirect, badError, badIncomplete = parser.parse("echo hi >")
check(badRedirect == nil and badError ~= nil and badIncomplete == true,
  "missing redirection target should be incomplete")
local badSyntax, syntaxError, syntaxIncomplete = parser.parse("echo hi > one > two")
check(badSyntax == nil and syntaxError ~= nil and syntaxIncomplete == false,
  "duplicate redirection should be rejected as syntax error")

print(("Parser tests passed: %d"):format(passed))
