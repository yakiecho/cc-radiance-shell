local VERSION = "5.5.0"
local RAW = "https://raw.githubusercontent.com/yakiecho/cc-radiance-shell/"
local RELEASE_BRANCH = "alpha"
local ARCHIVE_URL = RAW .. RELEASE_BRANCH .. "/rshell.ta"
local UNPACKER_URL = RAW .. RELEASE_BRANCH .. "/rshell-unpack.lua"

local APP_DIR = "/usr/lib/radiance-shell"
local BACKUP_DIR = APP_DIR .. "/backup"
local BACKUP_STARTUP = BACKUP_DIR .. "/startup_original.lua"
local STARTUP = "/startup.lua"
local STARTUP_STATE = BACKUP_DIR .. "/startup-existed"
local STAGE = APP_DIR .. "/.install-stage"
local ARCHIVE_PATH = STAGE .. "/rshell.ta"
local UNPACKER_PATH = STAGE .. "/rshell-unpack.lua"
local EXTRACTED_DIR = STAGE .. "/extracted"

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

local APP_FILES = { "init.lua", "rshell.lua", "archive/tinyarc.lua", "core/file_io.lua", "core/output_capture.lua", "core/history.lua", "core/executor.lua", "core/expansion.lua", "core/parser.lua", "core/links.lua", "core/line_editor.lua", "core/completion.lua", "core/storage.lua", "core/file_utils.lua", "core/arithmetic.lua", "core/path_commands.lua", "core/stream_commands.lua", "core/storage_commands.lua", "core/file_commands.lua" }
local LEGACY_FILES = { "install.lua" }
local LEGACY_DIRECTORIES = { "tests" }

shell.run("set shell.allow_disk-startup false")

local function ensure(path)
  if path == "" or path == "/" or fs.exists(path) then return end
  ensure(fs.getDir(path))
  fs.makeDir(path)
end

local function readFile(path)
  if not fs.exists(path) then return nil end
  local handle = fs.open(path, "r")
  if not handle then return nil end
  local value = handle.readAll()
  handle.close()
  return value
end

local function writeFile(path, value, binary)
  ensure(fs.getDir(path))
  local handle, err = fs.open(path, binary and "wb" or "w")
  if not handle then error(err or ("Cannot open " .. path), 0) end
  handle.write(value)
  handle.close()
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

local function request(url, label, binary)
  local response, err = http.get(url, nil, binary == true)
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

local function downloadDistribution()
  print("Downloading rshell.ta...")
  local archive = request(ARCHIVE_URL, "rshell.ta", true)
  print("Downloading rshell-unpack.lua...")
  local unpacker = request(UNPACKER_URL, "rshell-unpack.lua", false)
  return archive, unpacker
end

local function askYesNo(message, default)
  write(message .. (default and " [Y/n] " or " [y/N] "))
  local answer = (read() or ""):lower():match("^%s*(.-)%s*$")
  if answer == "" then return default end
  return answer == "y" or answer == "yes"
end

local function findWritableDisk()
  if not disk or type(disk.getMountPath) ~= "function"
    or not peripheral or type(peripheral.getNames) ~= "function" then
    return nil
  end

  local ok, names = pcall(peripheral.getNames)
  if not ok or type(names) ~= "table" then return nil end

  for _, side in ipairs(names) do
    local typeOk, peripheralType = pcall(peripheral.getType, side)
    if typeOk and peripheralType == "drive" then
      local mountOk, mount = pcall(disk.getMountPath, side)
      if mountOk and type(mount) == "string" and mount ~= "" then
        local readOnly = false
        if fs.isReadOnly then
          local readOnlyOk, value = pcall(fs.isReadOnly, mount)
          readOnly = not readOnlyOk or value == true
        end
        if not readOnly then return mount end
      end
    end
  end

  return nil
end

local function offerFloppyCopy()
  if not askYesNo("Copy rshell.ta and rshell-unpack.lua to a floppy disk?", false) then
    return nil, nil
  end

  local mount = findWritableDisk()
  if not mount then
    printError("No writable data disk found. Insert a formatted floppy and try again.")
    return nil, nil
  end

  local archive, unpacker = downloadDistribution()
  writeFile(fs.combine(mount, "rshell.ta"), archive, true)
  writeFile(fs.combine(mount, "rshell-unpack.lua"), unpacker, false)
  print("Saved rshell.ta and rshell-unpack.lua to " .. mount)
  return archive, unpacker
end

local function prepareStage(archive, unpacker)
  if fs.exists(STAGE) then fs.delete(STAGE) end
  ensure(STAGE)

  archive = archive or request(ARCHIVE_URL, "rshell.ta", true)
  unpacker = unpacker or request(UNPACKER_URL, "rshell-unpack.lua", false)

  writeFile(ARCHIVE_PATH, archive, true)
  writeFile(UNPACKER_PATH, unpacker, false)

  print("Extracting Radiance Shell...")
  local ok = shell.run(UNPACKER_PATH, ARCHIVE_PATH, EXTRACTED_DIR)
  if not ok then error("Archive extraction failed.", 0) end

  for _, name in ipairs(APP_FILES) do
    local staged = fs.combine(EXTRACTED_DIR, name)
    if not fs.exists(staged) or fs.isDir(staged) then
      error("Extracted file is missing: " .. name, 0)
    end
  end
end

local function installFiles()
  local currentStartup = readFile(STARTUP)
  local alreadyInstalled = currentStartup
    and currentStartup:find(STARTUP_MARKER, 1, true) ~= nil
  local hadStartupState = fs.exists(STARTUP_STATE)
  local fileNames = {}

  for _, name in ipairs(APP_FILES) do fileNames[#fileNames + 1] = name end
  for _, name in ipairs(LEGACY_FILES) do fileNames[#fileNames + 1] = name end

  local previousDir = fs.combine(STAGE, "previous")
  ensure(previousDir)

  -- Preserve all current files before replacing the first one.
  local hadFiles = {}
  for _, name in ipairs(fileNames) do
    local target = fs.combine(APP_DIR, name)
    local backup = fs.combine(previousDir, name)
    hadFiles[name] = fs.exists(target)

    if hadFiles[name] then
      if fs.isDir(target) then
        error("Cannot replace a directory with a runtime file: " .. target, 0)
      end

      ensure(fs.getDir(backup))
      local copied, copyError = pcall(fs.copy, target, backup)
      if not copied or not fs.exists(backup) or fs.isDir(backup) then
        error("Cannot preserve the existing file " .. target .. ": "
          .. tostring(copyError or "backup was not created"), 0)
      end
    end
  end

  local startupWriteAttempted = false

  local installed, installError = pcall(function()
    ensure(BACKUP_DIR)

    if not hadStartupState then
      if currentStartup ~= nil then
        if fs.exists(BACKUP_STARTUP) then fs.delete(BACKUP_STARTUP) end
        local copied, copyError = pcall(fs.copy, STARTUP, BACKUP_STARTUP)
        if not copied or not fs.exists(BACKUP_STARTUP) then
          error("Cannot preserve startup.lua: " .. tostring(copyError or "backup was not created"), 0)
        end
      end

      writeFile(STARTUP_STATE, currentStartup ~= nil and "1" or "0")
    end

    for _, name in ipairs(APP_FILES) do
      local staged = fs.combine(EXTRACTED_DIR, name)
      local target = fs.combine(APP_DIR, name)

      if not fs.exists(staged) or fs.isDir(staged) then
        error("Staged runtime file is missing: " .. name, 0)
      end

      if fs.exists(target) then fs.delete(target) end
      ensure(fs.getDir(target))
      fs.move(staged, target)

      if not fs.exists(target) or fs.isDir(target) then
        error("Runtime file was not installed: " .. name, 0)
      end
    end

    for _, name in ipairs(LEGACY_FILES) do
      local target = fs.combine(APP_DIR, name)
      if fs.exists(target) then fs.delete(target) end
    end

    if not alreadyInstalled then
      startupWriteAttempted = true
      writeFile(STARTUP, string.format(STARTUP_TEMPLATE, currentStartup or ""))
    end
  end)

  if installed then return end

  local rollbackErrors = {}
  local function attemptRollback(label, callback)
    local ok, err = pcall(callback)
    if not ok then rollbackErrors[#rollbackErrors + 1] = label .. ": " .. tostring(err) end
  end

  if startupWriteAttempted then
    attemptRollback("startup.lua", function()
      if currentStartup == nil then
        if fs.exists(STARTUP) then fs.delete(STARTUP) end
      else
        writeFile(STARTUP, currentStartup)
      end
    end)
  end

  for index = #fileNames, 1, -1 do
    local name = fileNames[index]
    local target = fs.combine(APP_DIR, name)
    local backup = fs.combine(previousDir, name)

    attemptRollback(name, function()
      if fs.exists(target) then fs.delete(target) end

      if hadFiles[name] then
        if not fs.exists(backup) or fs.isDir(backup) then
          error("preserved copy is missing: " .. backup)
        end
        ensure(fs.getDir(target))
        fs.move(backup, target)
        if not fs.exists(target) then error("restore did not create " .. target) end
      end
    end)
  end

  if #rollbackErrors == 0 then
    if not hadStartupState and fs.exists(STARTUP_STATE) then
      attemptRollback("startup state", function() fs.delete(STARTUP_STATE) end)
    end
    if not hadStartupState and currentStartup ~= nil and fs.exists(BACKUP_STARTUP) then
      attemptRollback("startup backup", function() fs.delete(BACKUP_STARTUP) end)
    end

    if #rollbackErrors == 0 then
      error("Installation failed; previous files were restored: " .. tostring(installError), 0)
    end
  end

  error("Installation failed: " .. tostring(installError)
    .. "; rollback incomplete. Recovery files remain at " .. previousDir
    .. ". " .. table.concat(rollbackErrors, "; "), 0)
end

local function install(archive, unpacker)
  if not http or type(http.get) ~= "function" then
    error("HTTP API unavailable. Enable HTTP in CC:Tweaked settings.", 0)
  end
  if not shell or type(shell.run) ~= "function" then
    error("Shell API unavailable.", 0)
  end

  print("Radiance Shell installer " .. VERSION)
  print("The package contains only radiance-shell runtime files.")
  ensure(APP_DIR)

  local ok, err = pcall(function()
    prepareStage(archive, unpacker)
    installFiles()

    for _, name in ipairs(LEGACY_DIRECTORIES) do
      local target = fs.combine(APP_DIR, name)
      if fs.exists(target) then
        local removed, removeError = pcall(fs.delete, target)
        if not removed then
          printError("Could not remove legacy debug directory " .. target .. ": " .. tostring(removeError))
        end
      end
    end
  end)

  local keepRecoveryFiles = not ok
    and tostring(err):find("Recovery files remain at", 1, true) ~= nil
  if fs.exists(STAGE) and not keepRecoveryFiles then
    local cleaned, cleanupError = pcall(fs.delete, STAGE)
    if not cleaned and ok then
      printError("Could not remove installer staging files: " .. tostring(cleanupError))
    end
  end
  if not ok then error(err, 0) end

  addAppToPath()
  print("Radiance Shell installed. Reboot to start it.")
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

  for _, name in ipairs(APP_FILES) do
    local target = fs.combine(APP_DIR, name)
    if fs.exists(target) then fs.delete(target) end
  end
  for _, name in ipairs(LEGACY_FILES) do
    local target = fs.combine(APP_DIR, name)
    if fs.exists(target) then fs.delete(target) end
  end
  for _, name in ipairs(LEGACY_DIRECTORIES) do
    local target = fs.combine(APP_DIR, name)
    if fs.exists(target) then fs.delete(target) end
  end

  if fs.exists(STAGE) then fs.delete(STAGE) end
  if not keepBackup and fs.exists(BACKUP_DIR) then fs.delete(BACKUP_DIR) end

  print("Radiance Shell removed.")
end

local mode = ...
local ok, err = pcall(function()
  if mode == "uninstall" then
    uninstall()
  else
    local archive, unpacker = offerFloppyCopy()
    if askYesNo("Install Radiance Shell on this computer now?", true) then
      install(archive, unpacker)
    else
      print("Portable package is ready on the floppy disk.")
    end
  end
end)

if not ok then printError("Installer failed: " .. tostring(err)) end
