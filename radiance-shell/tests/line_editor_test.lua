local module = dofile("radiance-shell/core/line_editor.lua")
local values = {
  leftCtrl = "leftCtrl", rightCtrl = "rightCtrl", leftAlt = "leftAlt", rightAlt = "rightAlt",
  leftShift = "leftShift", rightShift = "rightShift", v = "v", c = "c", left = "left",
  right = "right", a = "a", e = "e", u = "u", k = "k", w = "w", y = "y", t = "t",
  d = "d", backspace = "backspace", delete = "delete", up = "up", down = "down",
  tab = "tab", n = "n", p = "p"
}
local clipboard, killBuffer = "clipboard", ""
local editor = module.new({
  keys = values,
  getClipboard = function() return clipboard end,
  getKillBuffer = function() return killBuffer end,
  setKillBuffer = function(value) killBuffer = value end
})
local passed = 0
local function check(condition, message)
  assert(condition, message)
  passed = passed + 1
end

local inserted, cursor = editor.insertLineText("hello", 2, nil, "X")
check(inserted == "heXllo" and cursor == 3, "insertLineText failed")
inserted, cursor = editor.insertLineText("hello", 2, { anchor = 1, finish = 4 }, "X")
check(inserted == "hXo" and cursor == 2, "insertLineText selection replace failed")
check(editor.insertLineText("hello", 2, nil, "") == nil, "empty insertion should be ignored")

local removed, removeCursor = editor.removeLineSelection("hello", { anchor = 1, finish = 4 })
check(removed == "ho" and removeCursor == 1, "removeLineSelection failed")
check(editor.removeLineSelection("hello", { anchor = 2, finish = 2 }) == nil,
  "zero-length selection should not be removed")
check(editor.clampLineCursor("hello", -1) == 0, "cursor lower bound failed")
check(editor.clampLineCursor("hello", 99) == 5, "cursor upper bound failed")

local cleared, redrawn = false, false
local position, selection = editor.extendLineSelection(2, nil, 4,
  function() cleared = true end, function() redrawn = true end)
check(position == 4 and selection.anchor == 2 and selection.finish == 4 and cleared and redrawn,
  "extendLineSelection failed")
check(editor.getInputSelectionText("hello", { anchor = 1, finish = 4 }) == "ell",
  "getInputSelectionText failed")
check(editor.getInputSelectionText("hello", { anchor = 3, finish = 3 }) == nil,
  "empty input selection should return nil")
local scrollback = {
  { { text = "abc" }, { text = "X" } },
  { { text = "def" } }
}
local selected = editor.getScrollbackSelectionText({
  anchor = { line = 1, column = 2 },
  finish = { line = 2, column = 2 }
}, scrollback)
check(selected == "bcX\nde", "getScrollbackSelectionText failed: " .. tostring(selected))
check(table.concat(editor.getLineSuggestions(function() return { "zeta", "alpha" } end, ""), ",")
  == "alpha,zeta", "getLineSuggestions did not sort candidates")
check(#editor.getLineSuggestions(function() error("completion error") end, "") == 0,
  "getLineSuggestions did not handle completion failure")

local insertedEvents = {}
local function insertEvent(value) insertedEvents[#insertedEvents + 1] = value end
local ctrl, alt, shift, suppress = editor.handleLineEditorInputEvent(
  "key", values.leftCtrl, false, false, false, nil, insertEvent)
check(ctrl and not alt and not shift, "modifier key down failed")
ctrl, alt, shift, suppress = editor.handleLineEditorInputEvent(
  "key_up", values.leftCtrl, ctrl, alt, shift, suppress, insertEvent)
check(not ctrl, "modifier key up failed")
ctrl, alt, shift, suppress = editor.handleLineEditorInputEvent(
  "char", "x", false, false, false, nil, insertEvent)
check(insertedEvents[1] == "x", "character input failed")
ctrl, alt, shift, suppress = editor.handleLineEditorInputEvent(
  "paste", "pasted", false, false, false, nil, insertEvent)
check(insertedEvents[2] == "pasted", "paste input failed")
ctrl, alt, shift, suppress = editor.handleLineEditorInputEvent(
  "char", "x", false, true, false, nil, insertEvent)
check(#insertedEvents == 2, "Alt character should not be inserted")

local state = { input = "hello world", cursor = 11 }
state.update = function(value, at) state.input, state.cursor = value, at end
state.insert = function(value)
  local valueText, at = editor.insertLineText(state.input, state.cursor, nil, value)
  if valueText then state.update(valueText, at) end
end
state.removeSelection = function() return false end
state.copySelection = function() return false end
state.redraw = function() end
state.moveCursor = function(at) state.cursor = at end
state.historyUp = function() end
state.historyDown = function() end
state.acceptSuggestion = function() end
state.nextSuggestion = function() end
state.previousSuggestion = function() end

check(editor.handleCommonLineEditorKey(values.w, true, false, false, state),
  "Ctrl+W should be handled")
check(state.input == "hello " and killBuffer == "world", "Ctrl+W word deletion failed")
check(editor.handleCommonLineEditorKey(values.y, true, false, false, state),
  "Ctrl+Y should be handled")
check(state.input == "hello world", "Ctrl+Y yank failed")
check(editor.handleCommonLineEditorKey(values.v, true, false, true, state),
  "Ctrl+Shift+V should be handled")
check(state.input == "hello worldclipboard", "clipboard paste failed")
state.input, state.cursor = "abc", 0
check(editor.handleCommonLineEditorKey(values.d, true, false, false, state) == "exit",
  "Ctrl+D on an empty input should signal exit")
check(editor.handleCommonLineEditorKey(values.left, false, false, false, state) == false,
  "unmapped key should not be handled")

print(("Line editor tests passed: %d"):format(passed))
