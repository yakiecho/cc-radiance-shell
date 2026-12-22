local function new(options)
  options = options or {}
  local keys = assert(options.keys, "line editor: keys are required")
  local getClipboard = assert(options.getClipboard, "line editor: getClipboard is required")
  local getKillBuffer = assert(options.getKillBuffer, "line editor: getKillBuffer is required")
  local setKillBuffer = assert(options.setKillBuffer, "line editor: setKillBuffer is required")
  local maxInputLength = math.floor(tonumber(options.maxInputLength) or 65536)
  assert(maxInputLength > 0, "line editor: maxInputLength must be positive")

  local function insertLineText(input, cursor, selection, value)
    if type(value) ~= "string" or value == "" then return nil end
    local first, last = cursor, cursor
    if selection then
      first = math.min(selection.anchor, selection.finish)
      last = math.max(selection.anchor, selection.finish)
    end

    local nextLength = #input - (last - first) + #value
    if nextLength > maxInputLength then
      return nil, cursor, "Input line exceeds the 64 KiB limit."
    end

    return input:sub(1, first) .. value .. input:sub(last + 1), first + #value
  end

  local function removeLineSelection(input, selection)
    if not selection then return nil end
    local first = math.min(selection.anchor, selection.finish)
    local last = math.max(selection.anchor, selection.finish)
    if first == last then return nil end
    return input:sub(1, first) .. input:sub(last + 1), first
  end

  local function clampLineCursor(input, position)
    return math.max(0, math.min(#input, position))
  end

  local function extendLineSelection(cursor, selection, position, clearOutputSelection, redraw)
    clearOutputSelection()
    if not selection then
      selection = { anchor = cursor, finish = position }
    else
      selection.finish = position
    end
    redraw()
    return position, selection
  end

  local function getInputSelectionText(input, selection)
    if not selection then return nil end
    local first = math.min(selection.anchor, selection.finish)
    local last = math.max(selection.anchor, selection.finish)
    if first >= last then return nil end
    return input:sub(first + 1, last)
  end

  local function getScrollbackSelectionText(selection, scrollback)
    if not selection or not selection.anchor or not selection.finish then return nil end
    local first, last = selection.anchor, selection.finish
    if first.line > last.line or (first.line == last.line and first.column > last.column) then
      first, last = last, first
    end
    if first.line == last.line and first.column == last.column then return nil end

    local parts = {}
    for index = first.line, last.line do
      local chunks = {}
      for _, segment in ipairs(scrollback[index] or {}) do
        chunks[#chunks + 1] = segment.text
      end
      local value = table.concat(chunks)
      parts[#parts + 1] = value:sub(
        index == first.line and first.column or 1,
        index == last.line and last.column or #value
      )
    end
    return table.concat(parts, "\n")
  end

  local function getLineSuggestions(completion, input)
    if type(completion) ~= "function" then return {} end
    local ok, options = pcall(completion, input)
    if not ok or type(options) ~= "table" then return {} end
    table.sort(options)
    return options
  end

  local function handleLineEditorInputEvent(event, value, ctrlDown, altDown, shiftDown, suppressAltChar, insert)
    if event == "char" then
      if suppressAltChar == value then
        suppressAltChar = nil
      elseif not altDown then
        insert(value)
      end
    elseif event == "paste" then
      insert(value)
    elseif event == "key_up" then
      if value == keys.leftCtrl or value == keys.rightCtrl then ctrlDown = false end
      if value == keys.leftAlt or value == keys.rightAlt then altDown = false end
      if value == keys.leftShift or value == keys.rightShift then shiftDown = false end
    elseif event == "key" then
      suppressAltChar = nil
      if value == keys.leftCtrl or value == keys.rightCtrl then
        ctrlDown = true
      elseif value == keys.leftAlt or value == keys.rightAlt then
        altDown = true
      elseif value == keys.leftShift or value == keys.rightShift then
        shiftDown = true
      end
    end
    return ctrlDown, altDown, shiftDown, suppressAltChar
  end

  local function handleCommonLineEditorKey(key, ctrlDown, altDown, shiftDown, editor)
    local input, cursor = editor.input, editor.cursor
    local update, insert = editor.update, editor.insert

    if ctrlDown and shiftDown and key == keys.v then
      insert(getClipboard())
    elseif ctrlDown and key == keys.c then
      if editor.copySelection() then editor.redraw() end
    elseif shiftDown and key == keys.left then
      editor.moveCursor(cursor - 1, true)
    elseif shiftDown and key == keys.right then
      editor.moveCursor(cursor + 1, true)
    elseif ctrlDown and key == keys.left then
      local position = cursor
      while position > 0 and input:sub(position, position):match("%s") do position = position - 1 end
      while position > 0 and not input:sub(position, position):match("%s") do position = position - 1 end
      update(input, position)
    elseif ctrlDown and key == keys.right then
      local position = cursor + 1
      while position <= #input and not input:sub(position, position):match("%s") do position = position + 1 end
      while position <= #input and input:sub(position, position):match("%s") do position = position + 1 end
      update(input, position - 1)
    elseif ctrlDown and key == keys.a then
      update(input, 0)
    elseif ctrlDown and key == keys.e then
      update(input, #input)
    elseif ctrlDown and key == keys.u then
      setKillBuffer(input:sub(1, cursor))
      update(input:sub(cursor + 1), 0)
    elseif ctrlDown and key == keys.k then
      setKillBuffer(input:sub(cursor + 1))
      update(input:sub(1, cursor), cursor)
    elseif ctrlDown and key == keys.w then
      local first = cursor
      while first > 0 and input:sub(first, first):match("%s") do first = first - 1 end
      while first > 0 and not input:sub(first, first):match("%s") do first = first - 1 end
      setKillBuffer(input:sub(first + 1, cursor))
      update(input:sub(1, first) .. input:sub(cursor + 1), first)
    elseif ctrlDown and key == keys.y then
      insert(getKillBuffer())
    elseif ctrlDown and key == keys.t then
      if cursor > 0 and cursor < #input then
        update(input:sub(1, cursor - 1) .. input:sub(cursor + 1, cursor + 1)
          .. input:sub(cursor, cursor) .. input:sub(cursor + 2), cursor + 1)
      end
    elseif ctrlDown and key == keys.d then
      if input == "" then return "exit" end
      if cursor < #input then update(input:sub(1, cursor) .. input:sub(cursor + 2), cursor) end
    elseif key == keys.backspace then
      if not editor.removeSelection() and cursor > 0 then
        update(input:sub(1, cursor - 1) .. input:sub(cursor + 1), cursor - 1)
      end
    elseif key == keys.delete then
      if not editor.removeSelection() and cursor < #input then
        update(input:sub(1, cursor) .. input:sub(cursor + 2), cursor)
      end
    elseif key == keys.up then
      editor.historyUp()
    elseif key == keys.down then
      editor.historyDown()
    elseif key == keys.tab then
      editor.acceptSuggestion()
    elseif ctrlDown and key == keys.n then
      editor.nextSuggestion()
    elseif ctrlDown and key == keys.p then
      editor.previousSuggestion()
    else
      return false
    end
    return true
  end

  local function handleHorizontalLineEditorKey(key, suggestions, suggestionIndex, cursor, inputLength, editor)
    local count = type(suggestions) == "table" and #suggestions or 0

    if key == keys.left then
      if count > 1 then
        suggestionIndex = (suggestionIndex - 2) % count + 1
        editor.redraw()
      elseif cursor > 0 then
        editor.moveCursor(cursor - 1, false)
      end
      return suggestionIndex, true
    elseif key == keys.right then
      if count > 1 then
        suggestionIndex = suggestionIndex % count + 1
        editor.redraw()
      elseif cursor < inputLength then
        editor.moveCursor(cursor + 1, false)
      elseif count > 0 then
        editor.insert(suggestions[suggestionIndex or 1])
      end
      return suggestionIndex, true
    end

    return suggestionIndex, false
  end

  return {
    maxInputLength = maxInputLength,
    insertLineText = insertLineText,
    removeLineSelection = removeLineSelection,
    clampLineCursor = clampLineCursor,
    extendLineSelection = extendLineSelection,
    getInputSelectionText = getInputSelectionText,
    getScrollbackSelectionText = getScrollbackSelectionText,
    getLineSuggestions = getLineSuggestions,
    handleLineEditorInputEvent = handleLineEditorInputEvent,
    handleCommonLineEditorKey = handleCommonLineEditorKey,
    handleHorizontalLineEditorKey = handleHorizontalLineEditorKey
  }
end

return { new = new }
