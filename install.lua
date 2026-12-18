local VERSION = "5.3.0"
local API = "https://api.github.com/repos/yakiecho/cc-radiance-shell"
local RAW = "https://raw.githubusercontent.com/yakiecho/cc-radiance-shell/"
local APP_DIR = "/usr/lib/radiance-shell"
local BACKUP_DIR = APP_DIR .. "/backup"
local BACKUP_STARTUP = BACKUP_DIR .. "/startup_original.lua"
local STARTUP = "/startup.lua"
local STARTUP_STATE = BACKUP_DIR .. "/startup-existed"
local STAGE = APP_DIR .. "/.install-stage"

local STARTUP_MARKER = "local RADIANCE_SHELL_BOOTSTRAP = true"
local RESTORE_MARKER = "local RADIANCE_SHELL_RESTORE_POINT = true\n"

local STARTUP_TEMPLATE = [[local RADIANCE_SHELL_BOOTSTRAP = true
local init = "/usr/lib/radiance-shell/init.lua"

if fs.exists(init) then
  shell.run(init)
end

local RADIANCE_SHELL_RESTORE_POINT = true
%s
]]

local FILES = {
  { source = "radiance-shell/rshell.lua", name = "rshell.lua" },
  { source = "radiance-shell/init.lua", name = "init.lua" },
  { source = "radiance-shell/tests/selftest.lua", name = "tests/selftest.lua" },
  { source = "install.lua", name = "install.lua" },
}

local function ensure(path)
  if path == "" or path == "/" or fs.exists(path) then return end
  ensure(fs.getDir(path))
  fs.makeDir(path)
end

local function readFile(path)
  if not fs.exists(path) then return nil end
  local h = fs.open(path, "r")
  if not h then return nil end
  local value = h.readAll()
  h.close()
  return value
end

local function writeFile(path, value)
  ensure(fs.getDir(path))
  local h, err = fs.open(path, "w")
  if not h then error(err or ("Cannot open " .. path), 0) end
  h.write(value)
  h.close()
end

local function addAppToPath()
  if not shell or type(shell.path) ~= "function" or type(shell.setPath) ~= "function" then
    return
  end

  local path = shell.path() or ""
  for entry in path:gmatch("[^:]+") do
    if entry == APP_DIR then return end
  end
  shell.setPath(path == "" and APP_DIR or (path .. ":" .. APP_DIR))
end

local function request(url, label)
  local response, err = http.get(url)
  if not response then
    error("Download failed for " .. tostring(label or url) .. ": " .. tostring(err), 0)
  end

  local code = response.getResponseCode and response.getResponseCode() or 200
  local ok, body = pcall(response.readAll)
  pcall(response.close)

  if not ok then error("Could not read " .. tostring(label or url) .. ": " .. tostring(body), 0) end
  if code < 200 or code >= 300 then error("HTTP " .. code .. " for " .. tostring(label or url), 0) end
  if type(body) ~= "string" or body == "" then error("Empty response: " .. tostring(label or url), 0) end
  return body
end

local function requestJson(url, label)
  local ok, value = pcall(textutils.unserializeJSON, request(url, label))
  if not ok or type(value) ~= "table" then
    error("Invalid JSON response: " .. tostring(label or url), 0)
  end
  return value
end

local function resolveRelease()
  local commit = requestJson(API .. "/commits/main", "repository commit")
  local treeSha = commit.commit and commit.commit.tree and commit.commit.tree.sha

  if type(commit.sha) ~= "string" or type(treeSha) ~= "string" then
    error("GitHub returned an invalid commit response.", 0)
  end

  local tree = requestJson(API .. "/git/trees/" .. treeSha .. "?recursive=1", "repository tree")
  if type(tree.tree) ~= "table" or tree.truncated then
    error("GitHub returned an incomplete repository tree.", 0)
  end

  local sizes = {}
  for _, entry in ipairs(tree.tree) do
    if entry.type == "blob" then
      for _, file in ipairs(FILES) do
        if entry.path == file.source then sizes[file.source] = tonumber(entry.size) end
      end
    end
  end

  for _, file in ipairs(FILES) do
    if not sizes[file.source] or sizes[file.source] <= 0 then
      error("Required file is missing: " .. file.source, 0)
    end
  end

  return commit.sha, sizes
end

local function downloadRelease(commitSha, sizes)
  if fs.exists(STAGE) then fs.delete(STAGE) end
  ensure(STAGE)

  for _, file in ipairs(FILES) do
    print("Downloading " .. file.source .. "...")
    local body = request(RAW .. commitSha .. "/" .. file.source, file.source)

    if #body ~= sizes[file.source] then
      error("Size mismatch for " .. file.source .. ".", 0)
    end

    writeFile(fs.combine(STAGE, file.name), body)
  end
end

local function installFiles()
  local currentStartup = readFile(STARTUP)
  local alreadyInstalled = currentStartup
    and currentStartup:find(STARTUP_MARKER, 1, true) ~= nil

  ensure(BACKUP_DIR)

  if not fs.exists(STARTUP_STATE) then
    if currentStartup ~= nil then
      fs.copy(STARTUP, BACKUP_STARTUP)
    end
    writeFile(STARTUP_STATE, currentStartup ~= nil and "1" or "0")
  end

  for _, file in ipairs(FILES) do
    local staged = fs.combine(STAGE, file.name)
    local target = fs.combine(APP_DIR, file.name)

    if not fs.exists(staged) then
      error("Staged file is missing: " .. file.name, 0)
    end

    if fs.exists(target) then fs.delete(target) end
    ensure(fs.getDir(target))
    fs.move(staged, target)
  end

  if not alreadyInstalled then
    writeFile(STARTUP, string.format(STARTUP_TEMPLATE, currentStartup or ""))
  end
end

local function install()
  if not http or not http.get then
    error("HTTP API unavailable. Enable HTTP in CC:Tweaked settings.", 0)
  end

  print("Radiance Shell installer " .. VERSION)
  local commitSha, sizes = resolveRelease()

  ensure(APP_DIR)
  local ok, err = pcall(function()
    downloadRelease(commitSha, sizes)
    installFiles()
  end)

  if fs.exists(STAGE) then fs.delete(STAGE) end
  if not ok then error(err, 0) end

  addAppToPath()
  print("Radiance Shell installed. Just reboot.")
end

local function uninstall()
  local previousStartup = readFile(STARTUP_STATE)
  local currentStartup = readFile(STARTUP)
  local keepBackup = false

  if currentStartup and currentStartup:find(STARTUP_MARKER, 1, true) then
    local _, markerEnd = currentStartup:find(RESTORE_MARKER, 1, true)

    if markerEnd then
      local original = currentStartup:sub(markerEnd + 1)
      if previousStartup == "1" then
        writeFile(STARTUP, original)
      else
        fs.delete(STARTUP)
      end
    else
      keepBackup = true
    end
  elseif not currentStartup and previousStartup == "1" and fs.exists(BACKUP_STARTUP) then
    fs.copy(BACKUP_STARTUP, STARTUP)
  elseif currentStartup and previousStartup == "1" then
    keepBackup = true
  end

  for _, file in ipairs(FILES) do
    local target = fs.combine(APP_DIR, file.name)
    if fs.exists(target) then fs.delete(target) end
  end

  if fs.exists(STAGE) then fs.delete(STAGE) end
  if not keepBackup and fs.exists(BACKUP_DIR) then fs.delete(BACKUP_DIR) end

  print("Radiance Shell removed.")
end

local mode = ...
local ok, err = pcall(function()
  if mode == "uninstall" then uninstall() else install() end
end)

if not ok then printError("Installer failed: " .. tostring(err)) end
