local History = dofile("radiance-shell/core/history.lua")
local function check(condition, message)
  assert(condition, message)
end

local source = {
  "older",
  "123456789",
  false,
  "middle",
  "recent"
}
local trimmed = History.normalize(source, {
  maxEntries = 3,
  maxLineLength = 8,
  maxBytes = 12
})
check(#trimmed == 2, "history entry, line or byte limits were not enforced")
check(trimmed[1] == "middle" and trimmed[2] == "recent",
  "history normalization did not retain the newest valid entries")

check(#History.normalize({ "one", "two" }, { maxEntries = 0 }) == 0,
  "zero history limit was not respected")
check(#History.normalize("invalid") == 0, "non-table history was accepted")
check(#History.normalize({ [1] = "ok", [3] = "sparse" }) <= 2,
  "sparse history table was not handled")
print("History tests passed.")
