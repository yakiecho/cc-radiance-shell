local MAX_SOURCE_LENGTH = 256 * 1024
local MAX_TOKENS = 16384
local MAX_NESTING = 64

local function lexShell(source)
  if type(source) ~= "string" then return nil, "source must be a string" end
  if #source > MAX_SOURCE_LENGTH then
    return nil, "source exceeds the 256 KiB limit"
  end

  local tokens, word = {}, {}
  local quote, substitutionQuote, i, substitutionDepth = nil, nil, 1, 0
  local substitutionEscaped, parameterExpansion = false, false
  local function flush()
    if #word > 0 then
      tokens[#tokens + 1] = { kind = "word", raw = table.concat(word) }
      word = {}
    end
  end
  local function separator()
    if tokens[#tokens] == nil or tokens[#tokens].kind ~= "sep" then
      tokens[#tokens + 1] = { kind = "sep" }
    end
  end

  while i <= #source do
    local ch, nextChar = source:sub(i, i), source:sub(i + 1, i + 1)
    if substitutionDepth > 0 then
      word[#word + 1] = ch
      if substitutionEscaped then
        substitutionEscaped = false
      elseif ch == "\\" and substitutionQuote ~= "'" then
        substitutionEscaped = true
      elseif substitutionQuote then
        if ch == substitutionQuote then substitutionQuote = nil end
      elseif ch == "'" or ch == '"' then
        substitutionQuote = ch
      elseif ch == "(" then
        substitutionDepth = substitutionDepth + 1
        if substitutionDepth > MAX_NESTING then
          return nil, "command substitution nesting exceeds 64 levels"
        end
      elseif ch == ")" then
        substitutionDepth = substitutionDepth - 1
      end
      i = i + 1
    elseif parameterExpansion then
      word[#word + 1] = ch
      if ch == "}" then parameterExpansion = false end
      i = i + 1
    elseif quote then
      word[#word + 1] = ch
      if ch == "\\" and quote ~= "'" and i < #source then
        word[#word + 1] = nextChar
        i = i + 2
      else
        if ch == quote then quote = nil end
        i = i + 1
      end
    elseif ch == "'" or ch == '"' then
      quote = ch
      word[#word + 1] = ch
      i = i + 1
    elseif ch == "\\" and i < #source then
      word[#word + 1] = ch
      word[#word + 1] = nextChar
      i = i + 2
    elseif ch == "$" and nextChar == "{" then
      word[#word + 1] = "$"
      word[#word + 1] = "{"
      parameterExpansion = true
      i = i + 2
    elseif ch == "$" and nextChar == "(" then
      word[#word + 1] = "$"
      word[#word + 1] = "("
      substitutionDepth = 1
      substitutionQuote = nil
      substitutionEscaped = false
      i = i + 2
    elseif ch == "#" and #word == 0 then
      while i <= #source and source:sub(i, i) ~= "\n" do i = i + 1 end
    elseif ch == ">" then
      flush()
      local redirect = nextChar == ">" and ">>" or ">"
      tokens[#tokens + 1] = { kind = "redirect", value = redirect }
      i = i + #redirect
    elseif ch == "\n" or ch == ";" then
      flush()
      separator()
      i = i + 1
    elseif ch:match("%s") then
      flush()
      i = i + 1
    elseif (ch == "&" and nextChar == "&") or (ch == "|" and nextChar == "|") then
      flush()
      tokens[#tokens + 1] = { kind = "op", value = ch .. nextChar }
      i = i + 2
    elseif ch == "{" or ch == "}" then
      flush()
      tokens[#tokens + 1] = { kind = "brace", value = ch }
      i = i + 1
    elseif ch == "(" and table.concat(word):match("^[%a_][%w_]*$") and nextChar == ")" then
      flush()
      tokens[#tokens + 1] = { kind = "paren", value = "(" }
      tokens[#tokens + 1] = { kind = "paren", value = ")" }
      i = i + 2
    else
      word[#word + 1] = ch
      i = i + 1
    end

    if #tokens > MAX_TOKENS then return nil, "token count exceeds 16384" end
  end

  flush()
  if #tokens > MAX_TOKENS then return nil, "token count exceeds 16384" end
  if quote or substitutionDepth > 0 or parameterExpansion then return nil, "incomplete" end
  while tokens[#tokens] and tokens[#tokens].kind == "sep" do table.remove(tokens) end
  return tokens
end

local function parseShell(source)
  local tokens, lexError = lexShell(source)
  if not tokens then return nil, lexError, lexError == "incomplete" end
  local position = 1
  local function peek() return tokens[position] end
  local function isWord(value)
    local token = peek()
    return token and token.kind == "word" and token.raw == value
  end
  local function skipSeparators()
    while peek() and peek().kind == "sep" do position = position + 1 end
  end

  local parseList, parseAndOr, parseCommand, parseCommandBody
  local parserDepth = 0

  parseList = function(stops)
    local nodes = {}
    skipSeparators()
    while position <= #tokens do
      local token = peek()
      if token.kind == "word" and stops[token.raw] then break end
      if token.kind == "brace" and token.value == "}" and stops["}"] then break end

      local node, err, incomplete = parseAndOr(stops)
      if not node then return nil, err, incomplete end
      nodes[#nodes + 1] = node

      token = peek()
      if token and token.kind == "sep" then
        skipSeparators()
      elseif token and token.kind == "word" and stops[token.raw] then
        break
      elseif token and token.kind == "brace" and token.value == "}" and stops["}"] then
        break
      elseif token then
        return nil, "Unexpected token: " .. tostring(token.raw or token.value or token.kind), false
      end
    end
    return nodes
  end

  parseCommandBody = function(stops)
    local token = peek()
    if not token then return nil, "incomplete", true end

    if token.kind == "word" and token.raw == "if" then
      position = position + 1
      local condition, err, incomplete = parseAndOr({ ["then"] = true })
      if not condition then return nil, err, incomplete end
      skipSeparators()
      if not isWord("then") then return nil, "Expected 'then'.", position > #tokens end
      position = position + 1

      local branches = {}
      local body
      body, err, incomplete = parseList({ ["elif"] = true, ["else"] = true, ["fi"] = true })
      if not body then return nil, err, incomplete end
      branches[#branches + 1] = { condition = condition, body = body }

      while isWord("elif") do
        position = position + 1
        local nextCondition
        nextCondition, err, incomplete = parseAndOr({ ["then"] = true })
        if not nextCondition then return nil, err, incomplete end
        skipSeparators()
        if not isWord("then") then return nil, "Expected 'then' after elif.", position > #tokens end
        position = position + 1
        local nextBody
        nextBody, err, incomplete = parseList({ ["elif"] = true, ["else"] = true, ["fi"] = true })
        if not nextBody then return nil, err, incomplete end
        branches[#branches + 1] = { condition = nextCondition, body = nextBody }
      end

      local elseBody
      if isWord("else") then
        position = position + 1
        elseBody, err, incomplete = parseList({ ["fi"] = true })
        if not elseBody then return nil, err, incomplete end
      end
      skipSeparators()
      if not isWord("fi") then return nil, "Expected 'fi'.", position > #tokens end
      position = position + 1
      return { kind = "if", branches = branches, elseBody = elseBody }
    end

    if token.kind == "word" and token.raw == "while" then
      position = position + 1
      local condition, err, incomplete = parseAndOr({ ["do"] = true })
      if not condition then return nil, err, incomplete end
      skipSeparators()
      if not isWord("do") then return nil, "Expected 'do'.", position > #tokens end
      position = position + 1
      local body
      body, err, incomplete = parseList({ ["done"] = true })
      if not body then return nil, err, incomplete end
      skipSeparators()
      if not isWord("done") then return nil, "Expected 'done'.", position > #tokens end
      position = position + 1
      return { kind = "while", condition = condition, body = body }
    end

    if token.kind == "word" and token.raw == "for" then
      position = position + 1
      local name = peek()
      if not name or name.kind ~= "word" then return nil, "Expected loop variable after for.", position > #tokens end
      position = position + 1
      if not isWord("in") then return nil, "Expected 'in' after loop variable.", position > #tokens end
      position = position + 1
      local values = {}
      while peek() and peek().kind ~= "sep" and not isWord("do") do
        local item = peek()
        if item.kind ~= "word" then return nil, "Invalid for-loop value.", false end
        values[#values + 1] = item.raw
        position = position + 1
      end
      skipSeparators()
      if not isWord("do") then return nil, "Expected 'do'.", position > #tokens end
      position = position + 1
      local body, err, incomplete = parseList({ ["done"] = true })
      if not body then return nil, err, incomplete end
      skipSeparators()
      if not isWord("done") then return nil, "Expected 'done'.", position > #tokens end
      position = position + 1
      return { kind = "for", name = name.raw, values = values, body = body }
    end

    if token.kind == "word" and token.raw == "function" then
      position = position + 1
      local name = peek()
      if not name or name.kind ~= "word" then return nil, "Expected function name.", position > #tokens end
      position = position + 1
      if peek() and peek().kind == "paren" and peek().value == "(" then
        position = position + 1
        if not peek() or peek().kind ~= "paren" or peek().value ~= ")" then
          return nil, "Expected ')' in function declaration.", position > #tokens
        end
        position = position + 1
      end
      skipSeparators()
      if not peek() or peek().kind ~= "brace" or peek().value ~= "{" then
        return nil, "Expected '{' after function name.", position > #tokens
      end
      position = position + 1
      local body, err, incomplete = parseList({ ["}"] = true })
      if not body then return nil, err, incomplete end
      if not peek() or peek().kind ~= "brace" or peek().value ~= "}" then return nil, "Expected '}'.", true end
      position = position + 1
      return { kind = "function", name = name.raw, body = body }
    end

    if token.kind == "word" and tokens[position + 1]
      and tokens[position + 1].kind == "paren"
      and tokens[position + 2] and tokens[position + 2].kind == "paren"
      and tokens[position + 3] and tokens[position + 3].kind == "brace"
      and tokens[position + 3].value == "{" then
      local name = token.raw
      position = position + 4
      local body, err, incomplete = parseList({ ["}"] = true })
      if not body then return nil, err, incomplete end
      if not peek() or peek().kind ~= "brace" or peek().value ~= "}" then return nil, "Expected '}'.", true end
      position = position + 1
      return { kind = "function", name = name, body = body }
    end

    if token.kind == "brace" and token.value == "{" then
      position = position + 1
      local body, err, incomplete = parseList({ ["}"] = true })
      if not body then return nil, err, incomplete end
      if not peek() or peek().kind ~= "brace" or peek().value ~= "}" then return nil, "Expected '}'.", true end
      position = position + 1
      return { kind = "group", body = body }
    end

    local words, redirect = {}, nil
    while peek() do
      local current = peek()
      if current.kind == "redirect" then
        if redirect then return nil, "Only one output redirection is supported per command.", false end
        local mode = current.value
        position = position + 1
        local target = peek()
        if not target or target.kind ~= "word" then
          return nil, "Expected a file path after '" .. mode .. "'.", target == nil
        end
        redirect = { mode = mode, target = target.raw }
        position = position + 1
      elseif current.kind == "sep" or current.kind == "op" or current.kind == "brace" then
        break
      elseif current.kind == "word" and (current.raw == "then" or current.raw == "do"
        or current.raw == "else" or current.raw == "elif" or current.raw == "fi"
        or current.raw == "done") then
        break
      elseif current.kind ~= "word" then
        return nil, "Unexpected token in command.", false
      else
        words[#words + 1] = current.raw
        position = position + 1
      end
    end

    if #words == 0 then return nil, "Expected command.", false end
    return { kind = "simple", words = words, redirect = redirect }
  end

  parseCommand = function(stops)
    if parserDepth >= MAX_NESTING then
      return nil, "shell block nesting exceeds 64 levels", false
    end

    parserDepth = parserDepth + 1
    local ok, node, err, incomplete = pcall(parseCommandBody, stops)
    parserDepth = parserDepth - 1
    if not ok then return nil, tostring(node), false end
    return node, err, incomplete
  end

  parseAndOr = function(stops)
    local first, err, incomplete = parseCommand(stops)
    if not first then return nil, err, incomplete end
    local chain = { first }
    while peek() and peek().kind == "op" do
      local op = peek().value
      position = position + 1
      local nextCommand
      nextCommand, err, incomplete = parseCommand(stops)
      if not nextCommand then return nil, err, incomplete end
      chain[#chain + 1] = { operator = op, command = nextCommand }
    end
    return { kind = "chain", parts = chain }
  end

  local ast, err, incomplete = parseList({})
  if not ast then return nil, err, incomplete end
  if position <= #tokens then
    skipSeparators()
    if position <= #tokens then return nil, "Unexpected trailing token.", false end
  end
  return ast
end

return {
  lex = lexShell,
  parse = parseShell,
  limits = {
    maxSourceLength = MAX_SOURCE_LENGTH,
    maxTokens = MAX_TOKENS,
    maxNesting = MAX_NESTING
  }
}
