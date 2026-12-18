local APP_DIR = "/usr/lib/radiance-shell"
local RSHELL = APP_DIR .. "/rshell.lua"

local function addAppToPath()
  if type(shell.path) ~= "function" or type(shell.setPath) ~= "function" then
    return
  end

  local current = shell.path() or ""
  for entry in current:gmatch("[^:]+") do
    if entry == APP_DIR then return end
  end

  shell.setPath(current == "" and APP_DIR or (current .. ":" .. APP_DIR))
end

local function launchShell()
  if not fs.exists(RSHELL) then
    printError("Radiance Shell is missing: " .. RSHELL)
    return false
  end

  if multishell and type(multishell.launch) == "function" then
    local ok, tab = pcall(multishell.launch, _ENV, RSHELL)
    if ok and tab then
      if multishell.setTitle then
        pcall(multishell.setTitle, tab, "Radiance Shell")
      end
      if multishell.setFocus then
        pcall(multishell.setFocus, tab)
      end
      return true
    end
  end

  return shell.run(RSHELL)
end

local nativePullEventRaw = os.pullEventRaw
local ctrlDown = false
local ctrlKey = nil
local shortcutHeld = false
local launching = false

os.pullEventRaw = function(filter)
  while true do
    local eventData = table.pack(nativePullEventRaw())
    local event = eventData[1]
    local key = eventData[2]

    if event == "key" then
      if key == keys.leftCtrl or key == keys.rightCtrl then
        ctrlDown = true
        ctrlKey = key
      elseif key == keys.r and ctrlDown and not shortcutHeld then
        shortcutHeld = true

        if ctrlKey then
          os.queueEvent("key_up", ctrlKey)
          ctrlDown = false
          ctrlKey = nil
        end

        if not launching then
          launching = true
          local ok, err = pcall(launchShell)
          launching = false
          if not ok then
            printError("Could not start Radiance Shell: " .. tostring(err))
          end
        end

        eventData[1] = nil
      end
    elseif event == "key_up" then
      if key == keys.leftCtrl or key == keys.rightCtrl then
        ctrlDown = false
        ctrlKey = nil
        shortcutHeld = false
      elseif key == keys.r then
        shortcutHeld = false
      end
    end

    if eventData[1] and (filter == nil or eventData[1] == filter) then
      return table.unpack(eventData, 1, eventData.n)
    end
  end
end

addAppToPath()

if not fs.exists(RSHELL) then
  printError("Radiance Shell is missing: " .. RSHELL)
  return
end

shell.run(RSHELL)

while true do
  os.pullEvent()
end
