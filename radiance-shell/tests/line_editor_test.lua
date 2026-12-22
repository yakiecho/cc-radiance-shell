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

local limitedEditor = module.new({
  keys = values,
  getClipboard = function() return clipboard end,
  getKillBuffer = function() return killBuffer end,
  setKillBuffer = function(value) killBuffer = value end,
  maxInputLength = 8
})
local withinLimit = limitedEditor.insertLineText("123456", 6, nil, "78")
check(withinLimit == "12345678", "input editor rejected the exact line limit")
local tooLong, unchangedCursor, limitError = limitedEditor.insertLineText("123456", 6, nil, "789")
check(tooLong == nil and unchangedCursor == 6 and limitError:find("64 KiB", 1, true),
  "input editor accepted a line longer than its configured limit")
local replacing = limitedEditor.insertLineText("12345678", 8,
  { anchor = 0, finish = 4 }, "abcdefgh")
check(replacing == "abcdefgh5678", "selection replacement did not account for removed text")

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
state.moveCursor = function(at, extend) state.cursor, state.extend = at, extend end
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
state.input, state.cursor = "", 0
check(editor.handleCommonLineEditorKey(values.d, true, false, false, state) == "exit",
  "Ctrl+D on an empty input should signal exit")
check(editor.handleCommonLineEditorKey(values.left, false, false, false, state) == false,
  "unmapped key should not be handled")

local horizontal = { moved = nil, inserted = nil, redraws = 0 }
horizontal.moveCursor = function(at, extend)
  horizontal.moved = at
  horizontal.extended = extend
end
horizontal.insert = function(value) horizontal.inserted = value end
horizontal.redraw = function() horizontal.redraws = horizontal.redraws + 1 end

local nextIndex, handled = editor.handleHorizontalLineEditorKey(
  values.left, { "alpha", "beta", "gamma" }, 2, 4, 10, horizontal)
check(handled and nextIndex == 1 and horizontal.redraws == 1,
  "left arrow did not select the previous suggestion")
nextIndex, handled = editor.handleHorizontalLineEditorKey(
  values.right, { "alpha", "beta", "gamma" }, 2, 4, 10, horizontal)
check(handled and nextIndex == 3 and horizontal.redraws == 2,
  "right arrow did not select the next suggestion")
nextIndex, handled = editor.handleHorizontalLineEditorKey(
  values.left, { "only" }, 4, 4, 10, horizontal)
check(handled and horizontal.moved == 3 and horizontal.extended == false,
  "left arrow did not move the cursor with one suggestion")
nextIndex, handled = editor.handleHorizontalLineEditorKey(
  values.right, { "only" }, 1, 4, 10, horizontal)
check(handled and horizontal.moved == 5,
  "right arrow did not move the cursor with one suggestion")
nextIndex, handled = editor.handleHorizontalLineEditorKey(
  values.right, { "only" }, 1, 10, 10, horizontal)
check(handled and horizontal.inserted == "only",
  "right arrow did not accept a suggestion at end of input")
nextIndex, handled = editor.handleHorizontalLineEditorKey(
  values.left, {}, 1, 0, 10, horizontal)
check(handled and nextIndex == 1 and horizontal.moved == 5,
  "left arrow changed cursor at the start of input")
local _, unknownHandled = editor.handleHorizontalLineEditorKey(
  "unknown", {}, 1, 0, 10, horizontal)
check(not unknownHandled, "unknown horizontal key was handled")

state.input, state.cursor = "hello world", 11
editor.handleCommonLineEditorKey(values.left, true, false, false, state)
check(state.cursor == 6, "Ctrl+Left did not move to the previous word")
state.input, state.cursor = "hello world", 0
editor.handleCommonLineEditorKey(values.right, true, false, false, state)
check(state.cursor == 6, "Ctrl+Right did not move to the next word")

state.input, state.cursor = "hello world", 5
editor.handleCommonLineEditorKey(values.a, true, false, false, state)
check(state.cursor == 0, "Ctrl+A did not move to the start")
editor.handleCommonLineEditorKey(values.e, true, false, false, state)
check(state.cursor == #state.input, "Ctrl+E did not move to the end")

state.input, state.cursor = "hello world", 5
editor.handleCommonLineEditorKey(values.u, true, false, false, state)
check(state.input == " world" and killBuffer == "hello", "Ctrl+U did not cut to the start")
state.input, state.cursor = "hello world", 5
editor.handleCommonLineEditorKey(values.k, true, false, false, state)
check(state.input == "hello" and killBuffer == " world", "Ctrl+K did not cut to the end")

state.input, state.cursor = "hello world", 11
editor.handleCommonLineEditorKey(values.w, true, false, false, state)
check(state.input == "hello " and killBuffer == "world", "Ctrl+W did not cut the previous word")
editor.handleCommonLineEditorKey(values.y, true, false, false, state)
check(state.input == "hello world", "Ctrl+Y did not restore the kill buffer")

state.input, state.cursor = "hello", 2
editor.handleCommonLineEditorKey(values.right, false, false, true, state)
check(state.cursor == 3 and state.extend == true, "Shift+Right did not extend selection")
state.input, state.cursor = "hello", 2
editor.handleCommonLineEditorKey(values.t, true, false, false, state)
check(state.input == "hlelo" and state.cursor == 3, "Ctrl+T did not transpose adjacent characters")
state.input, state.cursor = "hello", 2
editor.handleCommonLineEditorKey(values.backspace, false, false, false, state)
check(state.input == "hllo" and state.cursor == 1, "Backspace did not delete the previous character")
state.input, state.cursor = "hello", 2
editor.handleCommonLineEditorKey(values.delete, false, false, false, state)
check(state.input == "helo" and state.cursor == 2, "Delete did not remove the next character")

local keyCalls = { up = 0, down = 0, tab = 0, next = 0, previous = 0, copy = 0 }
state.historyUp = function() keyCalls.up = keyCalls.up + 1 end
state.historyDown = function() keyCalls.down = keyCalls.down + 1 end
state.acceptSuggestion = function() keyCalls.tab = keyCalls.tab + 1 end
state.nextSuggestion = function() keyCalls.next = keyCalls.next + 1 end
state.previousSuggestion = function() keyCalls.previous = keyCalls.previous + 1 end
state.copySelection = function() keyCalls.copy = keyCalls.copy + 1; return true end
state.redraw = function() end
check(editor.handleCommonLineEditorKey(values.up, false, false, false, state), "Up key was not handled")
check(editor.handleCommonLineEditorKey(values.down, false, false, false, state), "Down key was not handled")
check(editor.handleCommonLineEditorKey(values.tab, false, false, false, state), "Tab key was not handled")
check(editor.handleCommonLineEditorKey(values.n, true, false, false, state), "Ctrl+N was not handled")
check(editor.handleCommonLineEditorKey(values.p, true, false, false, state), "Ctrl+P was not handled")
check(editor.handleCommonLineEditorKey(values.c, true, false, false, state), "Ctrl+C was not handled")
check(keyCalls.up == 1 and keyCalls.down == 1 and keyCalls.tab == 1
  and keyCalls.next == 1 and keyCalls.previous == 1 and keyCalls.copy == 1,
  "history, completion or copy shortcuts were not dispatched")

print(("Line editor tests passed: %d"):format(passed))
