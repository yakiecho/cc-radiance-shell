local WINDOW_SIZE = 4096
local MAX_DISTANCE = 4095
local OUTPUT_BLOCK = 256
local APP_DIR = "/usr/lib/radiance-shell"

local function ensure(path)
  if path == "" or path == "/" or fs.exists(path) then return end
  ensure(fs.getDir(path))
  fs.makeDir(path)
end

local function readBinary(path)
  local handle, err = fs.open(path, "rb")
  if not handle then error("Cannot open " .. path .. ": " .. tostring(err), 0) end
  local ok, value = pcall(handle.readAll)
  local closeOk, closeErr = pcall(handle.close)
  if not ok then error("Cannot read " .. path .. ": " .. tostring(value), 0) end
  if not closeOk then error("Cannot close " .. path .. ": " .. tostring(closeErr), 0) end
  if type(value) ~= "string" then error("Invalid archive data.", 0) end
  return value
end

local function writeBinary(path, value)
  ensure(fs.getDir(path))
  local handle, err = fs.open(path, "wb")
  if not handle then error("Cannot create " .. path .. ": " .. tostring(err), 0) end
  local ok, writeErr = pcall(handle.write, value)
  local closeOk, closeErr = pcall(handle.close)
  if not ok then error("Cannot write " .. path .. ": " .. tostring(writeErr), 0) end
  if not closeOk then error("Cannot close " .. path .. ": " .. tostring(closeErr), 0) end
end

local function decompress(data)
  local output, window = {}, {}
  local pending, pendingCount = {}, 0
  local index, outputLength = 1, 0

  local function flush()
    if pendingCount == 0 then return end
    output[#output + 1] = table.concat(pending)
    pending, pendingCount = {}, 0
  end

  local function emit(value)
    outputLength = outputLength + 1
    if outputLength > 2097152 then
      error("Archive expands beyond the 2 MiB safety limit.", 0)
    end

    window[((outputLength - 1) % WINDOW_SIZE) + 1] = value
    pendingCount = pendingCount + 1
    pending[pendingCount] = string.char(value)

    if pendingCount >= OUTPUT_BLOCK then flush() end
  end

  while index <= #data do
    local value = data:byte(index)

    if value == 0 then
      if index + 2 > #data then
        error("Corrupt archive: truncated match marker.", 0)
      end

      local high, low = data:byte(index + 1, index + 2)
      local code = high * 256 + low

      if code == 0 then
        emit(0)
      else
        local distance = math.floor(code / 16)
        local length = code % 16 + 3

        if distance < 1 or distance > MAX_DISTANCE or distance > outputLength then
          error("Corrupt archive: invalid back-reference.", 0)
        end

        for _ = 1, length do
          local sourceIndex = ((outputLength - distance) % WINDOW_SIZE) + 1
          local character = window[sourceIndex]
          if character == nil then
            error("Corrupt archive: missing back-reference data.", 0)
          end
          emit(character)
        end
      end

      index = index + 3
    else
      emit(value)
      index = index + 1
    end

    if index % 8192 == 0 and os and os.sleep then os.sleep(0) end
  end

  flush()
  return table.concat(output)
end

local function decodeArchive(raw)
  local ok, tree = pcall(textutils.unserialize, raw)
  if not ok or type(tree) ~= "table" then
    error("Invalid archive: cannot decode TinyArc directory data.", 0)
  end

  local allowed = {
    ["init.lua"] = true,
    ["rshell.lua"] = true,
    ["archive/tinyarc.lua"] = true,
    ["core/file_io.lua"] = true,
    ["core/output_capture.lua"] = true,
    ["core/history.lua"] = true,
    ["core/executor.lua"] = true,
    ["core/expansion.lua"] = true,
    ["core/parser.lua"] = true,
    ["core/links.lua"] = true,
    ["core/line_editor.lua"] = true,
    ["core/completion.lua"] = true,
    ["core/storage.lua"] = true,
    ["core/file_utils.lua"] = true,
    ["core/arithmetic.lua"] = true,
    ["core/path_commands.lua"] = true,
    ["core/stream_commands.lua"] = true,
    ["core/storage_commands.lua"] = true,
    ["core/file_commands.lua"] = true,
    ["tests/selftest.lua"] = true
  }

  for name, value in pairs(tree) do
    if not allowed[name] or type(value) ~= "string" then
      error("Archive contains an unexpected entry: " .. tostring(name), 0)
    end
  end

  for _, name in ipairs({ "init.lua", "rshell.lua", "archive/tinyarc.lua", "core/file_io.lua", "core/output_capture.lua", "core/history.lua", "core/executor.lua", "core/expansion.lua", "core/parser.lua", "core/links.lua", "core/line_editor.lua", "core/completion.lua", "core/storage.lua", "core/file_utils.lua", "core/arithmetic.lua", "core/path_commands.lua", "core/stream_commands.lua", "core/storage_commands.lua", "core/file_commands.lua", "tests/selftest.lua" }) do
    if type(tree[name]) ~= "string" then
      error("Archive is incomplete. Missing " .. name .. ".", 0)
    end
  end

  return tree
end

local function unpackArchive(archivePath, destination)
  if not fs.exists(archivePath) or fs.isDir(archivePath) then
    error("Archive not found: " .. archivePath, 0)
  end
  if fs.exists(destination) and not fs.isDir(destination) then
    error("Destination is not a directory: " .. destination, 0)
  end

  print("Reading " .. archivePath .. "...")
  local compressed = readBinary(archivePath)
  local raw = decompress(compressed)
  local tree = decodeArchive(raw)

  local stage = fs.combine(destination, ".rshell-unpack-stage")
  if fs.exists(stage) then fs.delete(stage) end
  ensure(stage)

  local files = { "init.lua", "rshell.lua", "archive/tinyarc.lua", "core/file_io.lua", "core/output_capture.lua", "core/history.lua", "core/executor.lua", "core/expansion.lua", "core/parser.lua", "core/links.lua", "core/line_editor.lua", "core/completion.lua", "core/storage.lua", "core/file_utils.lua", "core/arithmetic.lua", "core/path_commands.lua", "core/stream_commands.lua", "core/storage_commands.lua", "core/file_commands.lua", "tests/selftest.lua" }
  for _, name in ipairs(files) do
    writeBinary(fs.combine(stage, name), tree[name])
  end

  ensure(destination)

  local previousDir = fs.combine(stage, "previous")
  ensure(previousDir)
  local hadFiles = {}

  -- Back up the complete destination set before replacing the first file.
  for _, name in ipairs(files) do
    local target = fs.combine(destination, name)
    local backup = fs.combine(previousDir, name)
    hadFiles[name] = fs.exists(target)

    if hadFiles[name] then
      if fs.isDir(target) then
        error("Cannot replace a directory with an archive file: " .. target, 0)
      end

      ensure(fs.getDir(backup))
      local copied, copyError = pcall(fs.copy, target, backup)
      if not copied or not fs.exists(backup) or fs.isDir(backup) then
        error("Cannot preserve existing file " .. target .. ": "
          .. tostring(copyError or "backup was not created"), 0)
      end
    end
  end

  local installed, installError = pcall(function()
    for _, name in ipairs(files) do
      local staged = fs.combine(stage, name)
      local target = fs.combine(destination, name)

      if not fs.exists(staged) or fs.isDir(staged) then
        error("Staged archive file is missing: " .. name, 0)
      end

      if fs.exists(target) then fs.delete(target) end
      ensure(fs.getDir(target))
      fs.move(staged, target)

      if not fs.exists(target) or fs.isDir(target) then
        error("Archive file was not installed: " .. name, 0)
      end
      print("Extracted " .. name)
    end
  end)

  if not installed then
    local rollbackErrors = {}
    for index = #files, 1, -1 do
      local name = files[index]
      local target = fs.combine(destination, name)
      local backup = fs.combine(previousDir, name)
      local restored, restoreError = pcall(function()
        if fs.exists(target) then fs.delete(target) end
        if hadFiles[name] then
          if not fs.exists(backup) or fs.isDir(backup) then
            error("preserved copy is missing: " .. backup, 0)
          end
          ensure(fs.getDir(target))
          fs.move(backup, target)
          if not fs.exists(target) then error("restore did not create " .. target, 0) end
        end
      end)
      if not restored then
        rollbackErrors[#rollbackErrors + 1] = name .. ": " .. tostring(restoreError)
      end
    end

    if #rollbackErrors == 0 then
      if fs.exists(stage) then fs.delete(stage) end
      error("Extraction failed; previous files were restored: " .. tostring(installError), 0)
    end

    error("Extraction failed: " .. tostring(installError)
      .. "; rollback incomplete. Recovery files remain at " .. previousDir
      .. ". " .. table.concat(rollbackErrors, "; "), 0)
  end

  if fs.exists(stage) then
    local cleaned, cleanupError = pcall(fs.delete, stage)
    if not cleaned then
      printError("Could not remove extraction staging files: " .. tostring(cleanupError))
    end
  end
  print("Radiance Shell files extracted to " .. destination)
end

local archivePath, destination = ...

if archivePath == nil then
  local runningProgram = shell and shell.getRunningProgram and shell.getRunningProgram()
  local siblingArchive = runningProgram
    and fs.combine(fs.getDir(runningProgram), "rshell.ta")
  archivePath = siblingArchive and fs.exists(siblingArchive) and siblingArchive or "rshell.ta"
end

destination = destination or APP_DIR

local ok, err = pcall(unpackArchive, archivePath, destination)
if not ok then
  printError("rshell-unpack: " .. tostring(err))
  error(err, 0)
end
