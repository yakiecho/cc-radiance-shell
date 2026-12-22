local function new(options)
  options = options or {}
  local fs = assert(options.fs, "file commands: fs is required")
  local shell = assert(options.shell, "file commands: shell is required")
  local links = assert(options.links, "file commands: links are required")
  local rawShellPath = assert(options.rawShellPath, "file commands: rawShellPath is required")
  local resolveLinkTarget = assert(options.resolveLinkTarget, "file commands: resolveLinkTarget is required")
  local saveLinks = assert(options.saveLinks, "file commands: saveLinks is required")
  local isProtectedPath = assert(options.isProtectedPath, "file commands: isProtectedPath is required")
  local pathWithin = assert(options.pathWithin, "file commands: pathWithin is required")
  local colors = options.colors or colors
  local out = assert(options.out, "file commands: out is required")
  local print = options.print or print
  local usage = assert(options.usage, "file commands: usage is required")
  local os = options.os or os
  local APP_DIR = options.appDir or "/usr/lib/radiance-shell"

  local function snapshotLinks()
    local snapshot = {}
    for name, target in pairs(links) do snapshot[name] = target end
    return snapshot
  end

  local function restoreLinks(snapshot)
    for name in pairs(links) do links[name] = nil end
    for name, target in pairs(snapshot) do links[name] = target end
    return saveLinks()
  end

  local function updateBackupLinks(backup, destination)
    local snapshot = snapshotLinks()
    local changed = false

    for linkName, targetPath in pairs(links) do
      if pathWithin(targetPath, backup) then
        links[linkName] = destination .. targetPath:sub(#backup + 1)
        changed = true
      end
    end

    if not changed then return true end

    local saveCallOk, saved, saveError = pcall(saveLinks)
    if saveCallOk and saved == true then return true end

    local failure = saveCallOk and (saveError or "link database update failed") or saved
    local rollbackOk, rollbackError = pcall(restoreLinks, snapshot)
    if not rollbackOk then
      failure = tostring(failure) .. "; link rollback failed: " .. tostring(rollbackError)
    end
    return false, failure
  end

local copySequence = 0
local function uniqueCopyPath(destination, kind)
  local directory = fs.getDir(destination)
  if directory == "" then directory = "/" end
  local name = fs.getName(destination)
  for attempt = 1, 100 do
    copySequence = copySequence + 1
    local stamp = os.epoch and os.epoch("utc") or math.floor(os.clock() * 1000)
    local candidate = fs.combine(directory,
      "." .. name .. ".rshell-" .. tostring(stamp) .. "-" .. copySequence .. "-" .. kind)
    if not fs.exists(candidate) then return candidate end
  end
  error("could not allocate a temporary copy path for " .. destination)
end

local function copyPath(source, destination, noClobber, verbose, depth)
  depth = (depth or 0) + 1
  if depth > 64 then
    error("directory depth exceeds 64 levels")
  end

  if fs.isDir(source) then
    if fs.exists(destination) and not fs.isDir(destination) then
      error("destination is not a directory: " .. destination)
    end
    if not fs.exists(destination) then fs.makeDir(destination) end
    local entries = fs.list(source)
    table.sort(entries)
    for _, name in ipairs(entries) do
      copyPath(fs.combine(source, name), fs.combine(destination, name), noClobber, verbose, depth)
    end
    if verbose then print(source .. " -> " .. destination) end
    return
  end

  if fs.exists(destination) and fs.isDir(destination) then
    error("destination is a directory: " .. destination)
  end
  if fs.exists(destination) and noClobber then
    if verbose then print("Skipped existing file: " .. destination) end
    return
  end

  local temporary = uniqueCopyPath(destination, "new")
  local copied, copyError = pcall(fs.copy, source, temporary)
  if not copied or not fs.exists(temporary) or fs.isDir(temporary) then
    if fs.exists(temporary) then pcall(fs.delete, temporary) end
    error("could not stage copy: " .. tostring(copyError or "temporary file was not created"))
  end

  local backup
  local linkSnapshot = snapshotLinks()
  if fs.exists(destination) then
    backup = uniqueCopyPath(destination, "backup")
    local moved, moveError = pcall(fs.move, destination, backup)
    if not moved or not fs.exists(backup) or fs.exists(destination) then
      if fs.exists(backup) and not fs.exists(destination) then pcall(fs.move, backup, destination) end
      pcall(fs.delete, temporary)
      restoreLinks(linkSnapshot)
      error("could not preserve destination before replacement: "
        .. tostring(moveError or "move did not complete"))
    end
  end

  local installed, installError = pcall(fs.move, temporary, destination)
  if not fs.exists(destination) or fs.exists(temporary) then
    if fs.exists(destination) then pcall(fs.delete, destination) end
    local restoreError
    if backup then
      local restored, err = pcall(fs.move, backup, destination)
      if not restored or not fs.exists(destination) or fs.exists(backup) then
        restoreError = err or "destination restore did not complete"
      end
    end
    pcall(fs.delete, temporary)
    restoreLinks(linkSnapshot)
    if restoreError then
      error("copy failed and the original destination could not be restored: "
        .. tostring(installError) .. "; restore: " .. tostring(restoreError))
    end
    error("could not install copied file: " .. tostring(installError))
  end

  if backup then
    local linksUpdated, linkError = updateBackupLinks(backup, destination)
    if not linksUpdated then
      error("copy completed, but symbolic links still use the preserved original at "
        .. backup .. ": " .. tostring(linkError))
    end

    local removed, removeError = pcall(fs.delete, backup)
    if not removed or fs.exists(backup) then
      out(colors.yellow, "cp: copy completed, but temporary backup remains at "
        .. backup .. ": " .. tostring(removeError or "delete did not complete"))
    end
  end
  if verbose then print(source .. " -> " .. destination) end
end

local function rm(args)
  local recursive, force, verbose = false, false, false
  local paths, parseOptions = {}, true

  for index = 2, #args do
    local value = args[index]
    if parseOptions and value == "--" then
      parseOptions = false
    elseif parseOptions and value:sub(1, 1) == "-" and value ~= "-" then
      if value == "--recursive" then
        recursive = true
      elseif value == "--force" then
        force = true
      elseif value == "--verbose" then
        verbose = true
      elseif value:sub(1, 2) == "--" then
        usage("rm [-rR] [-f] [-v] [--] <path>...")
        return 2
      else
        for flag in value:sub(2):gmatch(".") do
          if flag == "r" or flag == "R" then recursive = true
          elseif flag == "f" then force = true
          elseif flag == "v" then verbose = true
          else
            usage("rm [-rR] [-f] [-v] [--] <path>...")
            return 2
          end
        end
      end
    else
      paths[#paths + 1] = value
    end
  end

  if #paths == 0 then
    usage("rm [-rR] [-f] [-v] [--] <path>...")
    return 2
  end

  local failed = false
  for _, name in ipairs(paths) do
    local rawPath = rawShellPath(name)
    local path = shell.resolve(name) or rawPath

    local protectionPath = links[rawPath] and rawPath or path
    if isProtectedPath(protectionPath) then
      out(colors and colors.red or 1, "rm: refusing to remove protected path: " .. protectionPath)
      failed = true
    elseif links[rawPath] then
      local ok, err = true, nil
      if fs.exists(rawPath) then
        ok, err = pcall(fs.delete, rawPath)
      else
        local oldTarget = links[rawPath]
        links[rawPath] = nil
        local saveCallOk, saved, saveError = pcall(saveLinks)
        if not saveCallOk or saved ~= true then
          links[rawPath] = oldTarget
          ok, err = false, saveCallOk and (saveError or "could not save link metadata") or saved
        end
      end
      if not ok then
        out(colors.red, "rm: cannot remove '" .. name .. "': " .. tostring(err))
        failed = true
      elseif fs.exists(rawPath) or links[rawPath] then
        out(colors.red, "rm: cannot remove '" .. name .. "': link still exists")
        failed = true
      elseif verbose then
        print("removed '" .. name .. "'")
      end
    elseif not fs.exists(path) then
      if not force then
        out(colors.red, "rm: cannot remove '" .. name .. "': path not found")
        failed = true
      end
    elseif fs.isDir(path) and not recursive then
      out(colors.red, "rm: cannot remove '" .. name .. "': is a directory (use -r)")
      failed = true
    else
      local ok, err = pcall(fs.delete, path)
      if not ok then
        out(colors.red, "rm: cannot remove '" .. name .. "': " .. tostring(err))
        failed = true
      elseif fs.exists(path) then
        out(colors.red, "rm: cannot remove '" .. name .. "': path still exists")
        failed = true
      elseif verbose then
        print("removed '" .. name .. "'")
      end
    end
  end

  return failed and 1 or 0
end

local function cp(args)
  local recursive, noClobber, verbose = false, false, false
  local operands, parseOptions = {}, true
  for index = 2, #args do
    local value = args[index]
    if parseOptions and value == "--" then
      parseOptions = false
    elseif parseOptions and value:sub(1, 2) == "--" then
      if value == "--recursive" then
        recursive = true
      elseif value == "--no-clobber" then
        noClobber = true
      elseif value == "--verbose" then
        verbose = true
      else
        usage("cp [-rR] [-n] [-v] [--] SOURCE... DESTINATION")
        return 2
      end
    elseif parseOptions and value:sub(1, 1) == "-" and value ~= "-" then
      for flag in value:sub(2):gmatch(".") do
        if flag == "r" or flag == "R" then recursive = true
        elseif flag == "n" then noClobber = true
        elseif flag == "v" then verbose = true
        else
          usage("cp [-rR] [-n] [-v] [--] SOURCE... DESTINATION")
          return 2
        end
      end
    else
      operands[#operands + 1] = value
    end
  end

  if #operands < 2 then
    usage("cp [-rR] [-n] [-v] [--] SOURCE... DESTINATION")
    return 2
  end

  local destinationArg = operands[#operands]
  local destinationRoot = shell.resolve(destinationArg)
  if not destinationRoot then
    out(colors.red, "cp: invalid destination: " .. destinationArg)
    return 1
  end
  destinationRoot = fs.combine("/", destinationRoot)
  local multiple = #operands > 2
  if multiple and (not fs.exists(destinationRoot) or not fs.isDir(destinationRoot)) then
    out(colors.red, "cp: destination must be an existing directory for multiple sources")
    return 1
  end

  local failed = false
  for index = 1, #operands - 1 do
    local sourceArg = operands[index]
    local source = shell.resolve(sourceArg)
    if not source or not fs.exists(source) then
      out(colors.red, "cp: source not found: " .. sourceArg)
      failed = true
    else
      source = fs.combine("/", source)
      local isDirectory = fs.isDir(source)
      if isDirectory and not recursive then
        out(colors.red, "cp: " .. sourceArg .. ": is a directory (use -r)")
        failed = true
      else
        local target = destinationRoot
        if fs.exists(destinationRoot) and fs.isDir(destinationRoot) then
          target = fs.combine(destinationRoot, fs.getName(source))
        end
        target = fs.combine("/", target)

        if isProtectedPath(target) then
          out(colors.red, "cp: refusing to write to protected path: " .. target)
          failed = true
        elseif source == target then
          out(colors.red, "cp: source and destination are the same path")
          failed = true
        elseif isDirectory and pathWithin(target, source) then
          out(colors.red, "cp: cannot copy a directory into itself")
          failed = true
        else
          local parent = fs.getDir(target)
          if parent == "" then parent = "/" end
          if not fs.exists(parent) or not fs.isDir(parent) then
            out(colors.red, "cp: destination directory does not exist: " .. parent)
            failed = true
          elseif noClobber and fs.exists(target)
            and not (isDirectory and fs.isDir(target)) then
            if verbose then print("Skipped existing path: " .. target) end
          else
            local ok, err = pcall(copyPath, source, target, noClobber, verbose)
            if not ok then
              out(colors.red, "cp: copy failed: " .. tostring(err))
              failed = true
            end
          end
        end
      end
    end
  end
  return failed and 1 or 0
end

local function mv(args)
  local noClobber, verbose = false, false
  local operands, parseOptions = {}, true

  for index = 2, #args do
    local value = args[index]
    if parseOptions and value == "--" then
      parseOptions = false
    elseif parseOptions and value:sub(1, 1) == "-" and value ~= "-" then
      if value == "--no-clobber" then
        noClobber = true
      elseif value == "--force" then
        noClobber = false
      elseif value == "--verbose" then
        verbose = true
      elseif value:sub(1, 2) == "--" then
        usage("mv [-f] [-n] [-v] [--] SOURCE... DESTINATION")
        return 2
      else
        for flag in value:sub(2):gmatch(".") do
          if flag == "f" then noClobber = false
          elseif flag == "n" then noClobber = true
          elseif flag == "v" then verbose = true
          else
            usage("mv [-f] [-n] [-v] [--] SOURCE... DESTINATION")
            return 2
          end
        end
      end
    else
      operands[#operands + 1] = value
    end
  end

  if #operands < 2 then
    usage("mv [-f] [-n] [-v] [--] SOURCE... DESTINATION")
    return 2
  end

  local destinationArg = operands[#operands]
  local destinationRoot = shell.resolve(destinationArg)
  if not destinationRoot then
    out(colors.red, "mv: invalid destination: " .. destinationArg)
    return 1
  end
  destinationRoot = fs.combine("/", destinationRoot)

  local multiple = #operands > 2
  if multiple and (not fs.exists(destinationRoot) or not fs.isDir(destinationRoot)) then
    out(colors.red, "mv: destination must be an existing directory for multiple sources")
    return 1
  end


  local failed = false
  for index = 1, #operands - 1 do
    local sourceArg = operands[index]
    local rawSource = rawShellPath(sourceArg)
    local sourcePath = links[rawSource] and rawSource or shell.resolve(sourceArg)

    if not sourcePath or not fs.exists(sourcePath) then
      out(colors.red, "mv: source not found: " .. sourceArg)
      failed = true
    elseif isProtectedPath(sourcePath) then
      out(colors.red, "mv: refusing to move protected path: " .. sourcePath)
      failed = true
    else
      sourcePath = fs.combine("/", sourcePath)
      local target = destinationRoot
      if fs.exists(destinationRoot) and fs.isDir(destinationRoot) then
        target = fs.combine(destinationRoot, fs.getName(sourcePath))
      end
      target = fs.combine("/", target)

      if sourcePath == target then
        out(colors.red, "mv: source and destination are the same path")
        failed = true
      elseif fs.isDir(sourcePath) and pathWithin(target, sourcePath) then
        out(colors.red, "mv: cannot move a directory into itself")
        failed = true
      elseif isProtectedPath(target) then
        out(colors.red, "mv: refusing to replace protected path: " .. target)
        failed = true
      else
        local parent = fs.getDir(target)
        if parent == "" then parent = "/" end
        if not fs.exists(parent) or not fs.isDir(parent) then
          out(colors.red, "mv: destination directory does not exist: " .. parent)
          failed = true
        elseif fs.exists(target) and noClobber then
          if verbose then print("Skipped existing path: " .. target) end
        elseif fs.exists(target) and fs.isDir(target) then
          out(colors.red, "mv: destination already exists: " .. target)
          failed = true
        else
          local backup
          local linkSnapshot = snapshotLinks()
          local canMove = true
          if fs.exists(target) then
            backup = uniqueCopyPath(target, "mv-backup")
            local backupOk, backupError = pcall(fs.move, target, backup)
            if not backupOk or not fs.exists(backup) or fs.exists(target) then
              if fs.exists(backup) and not fs.exists(target) then pcall(fs.move, backup, target) end
              pcall(restoreLinks, linkSnapshot)
              out(colors.red, "mv: cannot preserve destination " .. target .. ": " .. tostring(backupError))
              failed = true
              canMove = false
            end
          end

          if canMove then
            local moveOk, moveError = pcall(fs.move, sourcePath, target)
            local moveCompleted = fs.exists(target) and not fs.exists(sourcePath)
            if not moveCompleted then
              if fs.exists(target) and fs.exists(sourcePath) then pcall(fs.delete, target) end
              local restoreError
              if backup then
                local restored, err = pcall(fs.move, backup, target)
                if not restored or not fs.exists(target) or fs.exists(backup) then
                  restoreError = err or "destination restore did not complete"
                end
              end
              pcall(restoreLinks, linkSnapshot)
              out(colors.red, "mv: cannot move " .. sourceArg .. ": "
                .. tostring(moveError or "move did not complete")
                .. (restoreError and "; destination restore failed: " .. tostring(restoreError) or ""))
              failed = true
            else
              if backup then
                local linksUpdated, linkError = updateBackupLinks(backup, target)
                if not linksUpdated then
                  out(colors.red, "mv: move completed, but symbolic links still use the preserved original at "
                    .. backup .. ": " .. tostring(linkError))
                  failed = true
                else
                  local removed, removeError = pcall(fs.delete, backup)
                  if not removed or fs.exists(backup) then
                    out(colors.yellow, "mv: move completed, but temporary backup remains at "
                      .. backup .. ": " .. tostring(removeError or "delete did not complete"))
                  end
                end
              end
              if verbose then print(sourceArg .. " -> " .. target) end
            end
          end
        end
      end
    end
  end

  return failed and 1 or 0
end

local function ln(args)
  local index = args[2] == "-s" and 3 or 2
  if not args[index] or not args[index + 1] or args[index + 2] then
    usage("ln [-s] <target> <link>")
    return 2
  end
  if index == 2 and tostring(args[2]):sub(1, 1) == "-" then
    usage("ln [-s] <target> <link>")
    return 2
  end
  local target, link = rawShellPath(args[index]), rawShellPath(args[index + 1])
  if isProtectedPath(link) then
    out(colors.red, "ln: refusing to create a link in a protected path")
    return 1
  end
  if links[link] or fs.exists(link) then
    out(colors.red, "ln: destination already exists")
    return 1
  end
  local parent = fs.getDir(link)
  if parent ~= "" and (not fs.exists(parent) or not fs.isDir(parent)) then
    out(colors.red, "ln: parent directory does not exist")
    return 1
  end
  local resolvedTarget = resolveLinkTarget(target, link)
  if not resolvedTarget then out(colors.red, "ln: link cycle"); return 1 end
  if fs.exists(resolvedTarget) and fs.isDir(resolvedTarget) then
    local ok, err = pcall(fs.makeDir, link)
    if not ok or not fs.exists(link) or not fs.isDir(link) then
      out(colors.red, "ln: could not create directory link: " .. tostring(err or "creation failed"))
      return 1
    end
  else
    local opened, handle, err = pcall(fs.open, link, "w")
    if not opened or not handle then
      out(colors.red, "ln: " .. tostring(opened and err or handle))
      return 1
    end
    local closed, closeError = pcall(handle.close)
    if not closed then
      pcall(fs.delete, link)
      out(colors.red, "ln: could not close link marker: " .. tostring(closeError))
      return 1
    end
    if not fs.exists(link) or fs.isDir(link) then
      out(colors.red, "ln: link marker was not created")
      return 1
    end
  end
  links[link] = resolvedTarget
  if not saveLinks() then
    links[link] = nil
    pcall(fs.delete, link)
    out(colors.red, "ln: could not save link metadata")
    return 1
  end
  return 0
end

local function unlink(args)
  if not args[2] then usage("unlink <link>..."); return 2 end
  local failed = false
  for i = 2, #args do
    local path = rawShellPath(args[i])
    if isProtectedPath(path) then
      out(colors.red, "unlink: refusing to remove a link in a protected path: " .. path)
      failed = true
    elseif not links[path] then
      out(colors.red, "unlink: not a symbolic link: " .. args[i])
      failed = true
    else
      local ok, err = true, nil
      if fs.exists(path) then
        ok, err = pcall(fs.delete, path)
      else
        local oldTarget = links[path]
        links[path] = nil
        local saveCallOk, saved, saveError = pcall(saveLinks)
        if not saveCallOk or saved ~= true then
          links[path] = oldTarget
          ok, err = false, saveCallOk and (saveError or "could not save link metadata") or saved
        end
      end
      if not ok then
        out(colors.red, "unlink: cannot remove " .. args[i] .. ": " .. tostring(err))
        failed = true
      elseif fs.exists(path) or links[path] then
        out(colors.red, "unlink: link still exists: " .. args[i])
        failed = true
      end
    end
  end
  return failed and 1 or 0
end


  return { rm = rm, cp = cp, mv = mv, ln = ln, unlink = unlink }
end

return { new = new }
