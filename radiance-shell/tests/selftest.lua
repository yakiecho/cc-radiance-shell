local api = assert(RADIANCE_SELFTEST_API, "Radiance test API is unavailable")

return function(options)
  options = options or {}
  local fs = api.fs
  local shell = api.shell
  local records, covered, details = {}, {}, {}
  local passed, failed, skipped = 0, 0, 0
  local testRoot
  local sandbox = api.snapshot()

  local function verify(condition, message)
    if not condition then error(message or "assertion failed", 2) end
  end

  local function contains(value, needle)
    return tostring(value):find(needle, 1, true) ~= nil
  end

  local function invoke(name, ...)
    local args = { ... }
    local ok, status, output = api.capture(function()
      return api.invoke(name, table.unpack(args))
    end)
    if not ok then error(tostring(status), 2) end
    return status, output
  end

  local function runLine(line)
    local ok, status, output = api.capture(function()
      return api.runLine(line)
    end)
    if not ok then error(tostring(status), 2) end
    return status, output
  end

  local function addTest(name, commandName, fn, logOutput)
    records[#records + 1] = {
      name = name,
      command = commandName,
      run = fn,
      logOutput = logOutput ~= false,
    }
    if commandName then covered[commandName] = true end
  end

  local function addSkip(name, commandName, reason)
    records[#records + 1] = { name = name, command = commandName, skip = reason }
    if commandName then covered[commandName] = true end
  end

  local function path(name)
    return fs.combine(testRoot, name)
  end

  local function writeFixture(name, value)
    local full = path(name)
    local parent = fs.getDir(full)
    if parent ~= "" and not fs.exists(parent) then fs.makeDir(parent) end
    verify(api.writeFile(full, value), "could not write fixture: " .. name)
    return full
  end

  local function readFixture(name)
    local value = api.readFile(path(name))
    verify(value ~= nil, "could not read fixture: " .. name)
    return value
  end

  local function prepare()
    local nonce = tostring(math.floor((api.os.epoch and api.os.epoch("utc") or api.os.clock() * 1000)))
      .. "-" .. tostring(api.os.getComputerID and api.os.getComputerID() or 0)
    testRoot = fs.combine(api.APP_DIR, ".selftest-" .. nonce)
    local suffix = 0
    while fs.exists(testRoot) do
      suffix = suffix + 1
      testRoot = fs.combine(api.APP_DIR, ".selftest-" .. nonce .. "-" .. suffix)
    end

    fs.makeDir(testRoot)
    fs.makeDir(path("src/nested"))
    fs.makeDir(path("src/empty-nested"))
    fs.makeDir(path("empty"))
    writeFixture("sample.txt", "alpha\nBeta\nalpha\n")
    writeFixture(".hidden.txt", "hidden\n")
    writeFixture("unsorted.txt", "zeta\nalpha\nbeta\n")
    writeFixture("data.csv", "name,age\nAda,36\nLinus,55\n")
    writeFixture("same.txt", "alpha\nBeta\nalpha\n")
    writeFixture("src/root.txt", "root file\n")
    writeFixture("src/nested/child.txt", "nested file\n")
    shell.setDir(testRoot)
  end

  local function filesystemTests()
    addTest("pwd and cd", "pwd", function()
      local _, output = invoke("pwd")
      verify(#output > 0, "pwd printed nothing")
      invoke("cd", "src")
      verify(fs.combine("/", shell.dir()) == path("src"), "cd selected the wrong directory")
      invoke("cd", "/" .. testRoot)
      verify(fs.combine("/", shell.dir()) == fs.combine("/", testRoot), "cd could not return to test root")
    end)

    addTest("cd rejects a missing directory", "cd", function()
      local before = shell.dir()
      invoke("cd", "missing-directory")
      verify(shell.dir() == before, "cd changed directory after invalid input")
    end)

    addTest("ls directory, file and missing path", "ls", function()
      local _, output = invoke("ls", ".")
      verify(contains(output, "sample.txt"), "ls omitted a file")
      local _, fileOutput = invoke("ls", "sample.txt")
      verify(contains(fileOutput, "sample.txt"), "ls did not show a file")
      local _, missing = invoke("ls", "missing-entry")
      verify(contains(missing, "No such path"), "ls did not report a missing path")
      verify(not contains(output, ".hidden.txt"), "ls displayed a hidden file without -a")
      local _, allOutput = invoke("ls", "-a")
      verify(contains(allOutput, ".hidden.txt"), "ls -a omitted a hidden file")
      local _, aliasOutput = runLine("la")
      verify(contains(aliasOutput, ".hidden.txt"), "la alias did not enable -a")
    end)

    addTest("mkdir create, nested path and existing path", "mkdir", function()
      verify(invoke("mkdir", "made") == 0, "mkdir did not create a directory")
      verify(fs.isDir(path("made")), "mkdir path is missing")
      verify(invoke("mkdir", "/usr/radiance-selftest") == 1,
        "mkdir did not protect system directories")
      verify(invoke("mkdir", "made/nested/child") == 0, "mkdir did not create parent directories")
      verify(fs.isDir(path("made/nested/child")), "mkdir nested path is missing")
      verify(invoke("mkdir", "made") == 1, "mkdir existing path should fail")
      verify(invoke("mkdir") == 2, "mkdir without a path should return usage status")
      verify(invoke("mkdir", "-p", "made", "made/parents/child") == 0,
        "mkdir -p did not accept existing or multiple paths")
      verify(fs.isDir(path("made/parents/child")), "mkdir -p did not create nested directories")
      verify(invoke("mkdir", "-q", "invalid-option") == 2,
        "mkdir accepted an unknown option")
      verify(invoke("mkdir", "-v", "made-verbose") == 0,
        "mkdir -v did not create a directory")
    end)

    addTest("rm file, directory tree, missing and protected paths", "rm", function()
      writeFixture("remove.txt", "remove me")
      invoke("rm", "remove.txt")
      verify(not fs.exists(path("remove.txt")), "rm did not remove the file")
      fs.makeDir(path("remove-dir/nested"))
      writeFixture("remove-dir/nested/file.txt", "remove tree")
      verify(invoke("rm", "remove-dir") == 1, "rm removed a directory without -r")
      verify(fs.exists(path("remove-dir")), "rm changed a directory without -r")
      verify(invoke("rm", "-r", "remove-dir") == 0, "rm -r did not remove a directory tree")
      verify(not fs.exists(path("remove-dir")), "rm -r did not remove a directory tree")
      verify(invoke("rm", "-f", "missing-remove-path") == 0, "rm -f did not ignore a missing path")
      local _, missing = invoke("rm", "missing-remove-path")
      verify(contains(missing, "path not found"), "rm did not report a missing path")
      local _, output = invoke("rm", "/")
      verify(fs.exists("/"), "rm damaged the root filesystem")
      verify(contains(output, "protected"), "rm did not report root protection")
      local _, systemOutput = invoke("rm", "-r", "/usr")
      verify(contains(systemOutput, "protected"), "rm did not protect system directory descendants")
      local _, appOutput = invoke("rm", "-r", api.APP_DIR .. "/tests")
      verify(contains(appOutput, "protected"), "rm did not protect the installed shell tree")

      writeFixture("remove-noop.txt", "keep this file")
      local nativeDelete = api.fs.delete
      api.fs.delete = function() end
      local callOk, status = pcall(invoke, "rm", "remove-noop.txt")
      api.fs.delete = nativeDelete
      verify(callOk and status == 1 and fs.exists(path("remove-noop.txt")),
        "rm accepted a filesystem delete that left the file in place")

      writeFixture("unlink-noop-target.txt", "keep this target")
      verify(invoke("ln", "-s", "unlink-noop-target.txt", "unlink-noop") == 0,
        "unlink no-op test could not create a symbolic link")
      api.fs.delete = function() end
      local unlinkOk, unlinkStatus = pcall(invoke, "unlink", "unlink-noop")
      api.fs.delete = nativeDelete
      verify(unlinkOk and unlinkStatus == 1 and fs.exists(path("unlink-noop")),
        "unlink accepted a filesystem delete that left the link in place")
      verify(invoke("unlink", "unlink-noop") == 0,
        "unlink no-op test could not clean up the link")
    end)

    addTest("rmdir empty-only behavior", "rmdir", function()
      verify(invoke("rmdir", "empty") == 0, "rmdir did not return success")
      verify(not fs.exists(path("empty")), "rmdir did not remove an empty directory")
      verify(invoke("rmdir", "src") == 1, "rmdir removed a non-empty directory")
      verify(fs.exists(path("src")), "rmdir removed a non-empty directory")
      fs.makeDir(path("rmdir-link-target"))
      verify(invoke("ln", "-s", "rmdir-link-target", "rmdir-link") == 0,
        "directory symbolic link creation failed")
      verify(invoke("rmdir", "rmdir-link") == 1, "rmdir followed a symbolic link")
      verify(fs.exists(path("rmdir-link-target")), "rmdir removed the symbolic link target")
      verify(invoke("rmdir", api.APP_DIR) == 1, "rmdir did not protect the shell installation")
      fs.makeDir(path("rmdir-first"))
      fs.makeDir(path("rmdir-second"))
      verify(invoke("rmdir", "rmdir-first", "rmdir-second") == 0,
        "rmdir did not process multiple directories")
      verify(not fs.exists(path("rmdir-first")) and not fs.exists(path("rmdir-second")),
        "rmdir left a directory after a multi-path operation")
      verify(invoke("rmdir", "-bad") == 2, "rmdir accepted an unsupported option")
    end)

    addTest("touch creates without truncating", "touch", function()
      invoke("touch", "touch.txt")
      verify(fs.exists(path("touch.txt")), "touch did not create a file")
      writeFixture("touch.txt", "keep this")
      invoke("touch", "touch.txt")
      verify(readFixture("touch.txt") == "keep this", "touch truncated an existing file")
    end)

    addTest("cat reads text", "cat", function()
      local _, output = invoke("cat", "sample.txt")
      verify(contains(output, "Beta"), "cat output missing")
    end)

    addTest("cp copies and overwrites files", "cp", function()
      verify(invoke("cp", "sample.txt", "sample-copy.txt") == 0, "file copy failed")
      verify(readFixture("sample-copy.txt") == readFixture("sample.txt"), "copied file contents differ")
      writeFixture("sample-copy.txt", "old")
      verify(invoke("cp", "sample.txt", "sample-copy.txt") == 0, "cp overwrite failed")
      verify(readFixture("sample-copy.txt") == readFixture("sample.txt"), "cp did not overwrite")

      writeFixture("copy-link-target.txt", "old link target")
      verify(invoke("ln", "-s", "copy-link-target.txt", "copy-link") == 0,
        "cp link-target setup failed")
      verify(invoke("cp", "sample.txt", "copy-link-target.txt") == 0,
        "cp could not replace a linked target")
      verify(shell.resolve("copy-link") == path("copy-link-target.txt"),
        "cp replacement changed the symbolic link target")
      verify(readFixture("copy-link-target.txt") == readFixture("sample.txt"),
        "cp replacement did not update target contents")
      verify(invoke("unlink", "copy-link") == 0, "cp link-target cleanup failed")

      writeFixture("sample-copy.txt", "preserve on copy failure")
      local nativeCopy = api.fs.copy
      api.fs.copy = function() error("simulated copy failure") end
      local failedCopy = invoke("cp", "sample.txt", "sample-copy.txt")
      api.fs.copy = nativeCopy
      verify(failedCopy == 1, "cp did not report a staging failure")
      verify(readFixture("sample-copy.txt") == "preserve on copy failure",
        "cp destroyed the existing file after a staging failure")

      local nativeMove = api.fs.move
      local failInstallOnce = true
      api.fs.move = function(source, destination)
        if destination == path("sample-copy.txt") and failInstallOnce then
          failInstallOnce = false
          error("simulated install failure")
        end
        return nativeMove(source, destination)
      end
      local failedInstall = invoke("cp", "sample.txt", "sample-copy.txt")
      api.fs.move = nativeMove
      verify(failedInstall == 1, "cp did not report an installation failure")
      verify(readFixture("sample-copy.txt") == "preserve on copy failure",
        "cp did not restore the old file after an installation failure")
      for _, name in ipairs(fs.list(testRoot)) do
        verify(not name:find(".rshell-", 1, true), "cp left a temporary or backup file behind")
      end
    end)

    addTest("cp refuses directories without -r", "cp", function()
      verify(invoke("cp", "src", "src-no-recursive") == 1, "cp copied a directory without -r")
    end)

    addTest("cp recursive directories including empty folders", "cp", function()
      verify(invoke("cp", "-R", "src", "src-copy") == 0, "recursive copy with -R failed")
      verify(invoke("cp", "--recursive", "src", "src-copy-long") == 0,
        "recursive copy with --recursive failed")
      verify(readFixture("src-copy-long/nested/child.txt") == "nested file\n",
        "long recursive option omitted nested content")
      verify(readFixture("src-copy/root.txt") == "root file\n", "root file was not copied")
      verify(readFixture("src-copy/nested/child.txt") == "nested file\n", "nested file was not copied")
      verify(fs.isDir(path("src-copy/empty-nested")), "empty folder was not copied")
    end)

    addTest("cp no-clobber merges directories", "cp", function()
      fs.makeDir(path("merge/src/nested"))
      writeFixture("merge/src/root.txt", "keep existing")
      verify(invoke("cp", "-r", "-n", "src", "merge") == 0, "cp -r -n merge failed")
      verify(readFixture("merge/src/root.txt") == "keep existing", "no-clobber overwrote an existing file")
      verify(readFixture("merge/src/nested/child.txt") == "nested file\n", "no-clobber did not add a missing file")
      verify(fs.isDir(path("merge/src/empty-nested")), "no-clobber did not add an empty folder")
    end)

    addTest("cp verbose and long options", "cp", function()
      fs.makeDir(path("archive"))
      verify(invoke("cp", "--no-clobber", "sample.txt", "archive") == 0, "long no-clobber option failed")
      local _, output = invoke("cp", "--verbose", "sample.txt", "archive")
      verify(readFixture("archive/sample.txt") == readFixture("sample.txt"), "copy into directory failed")
      verify(contains(output, "->"), "verbose copy did not print a path")
      local _, shortOutput = invoke("cp", "-v", "data.csv", "archive")
      verify(contains(shortOutput, "->"), "short verbose option did not print a path")
    end)

    addTest("cp prevents self-copy and supports multiple sources", "cp", function()
      local status, output = invoke("cp", "-r", "src", "src/inside")
      verify(status == 1 and contains(output, "itself"), "cp allowed copying a directory into itself")
      fs.makeDir(path("multi"))
      verify(invoke("cp", "--", "sample.txt", "data.csv", "multi") == 0, "multiple-source copy failed")
      verify(fs.exists(path("multi/sample.txt")) and fs.exists(path("multi/data.csv")),
        "multiple-source copy omitted a file")
      verify(invoke("cp", "missing-cp-source", "sample.txt", "multi") == 1,
        "cp did not report a missing source in a multi-source operation")
      verify(fs.exists(path("multi/sample.txt")), "cp stopped processing valid sources after an error")
      local _, protectedOutput = invoke("cp", "sample.txt", api.APP_DIR .. "/tests/selftest.lua")
      verify(contains(protectedOutput, "protected"), "cp did not protect installed shell files")
    end)

    addTest("mv files and directories", "mv", function()
      writeFixture("move.txt", "move")
      verify(invoke("mv", "move.txt", "moved.txt") == 0, "mv did not return success")
      verify(not fs.exists(path("move.txt")) and readFixture("moved.txt") == "move", "mv file failed")

      invoke("mv", "src-copy", "moved-dir")
      verify(fs.exists(path("moved-dir/nested/child.txt")), "mv directory failed")

      writeFixture("replace-source.txt", "new")
      writeFixture("replace-target.txt", "old")
      verify(invoke("mv", "replace-source.txt", "replace-target.txt") == 0,
        "mv did not replace an existing file")
      verify(readFixture("replace-target.txt") == "new", "mv replacement contents mismatch")

      writeFixture("mv-link-target.txt", "old")
      verify(invoke("ln", "-s", "mv-link-target.txt", "mv-link") == 0,
        "mv link-target setup failed")
      writeFixture("mv-link-source.txt", "replacement")
      verify(invoke("mv", "mv-link-source.txt", "mv-link-target.txt") == 0,
        "mv could not replace a linked target")
      verify(shell.resolve("mv-link") == path("mv-link-target.txt")
        and readFixture("mv-link-target.txt") == "replacement",
        "mv replacement broke a symbolic link target")
      verify(invoke("unlink", "mv-link") == 0, "mv link-target cleanup failed")

      writeFixture("mv-rollback-source.txt", "new")
      writeFixture("mv-rollback-target.txt", "old")
      local nativeMove = api.fs.move
      local failInstallOnce = true
      api.fs.move = function(source, destination)
        if destination == path("mv-rollback-target.txt") and failInstallOnce then
          failInstallOnce = false
          error("simulated move failure")
        end
        return nativeMove(source, destination)
      end
      local rollbackStatus = invoke("mv", "mv-rollback-source.txt", "mv-rollback-target.txt")
      api.fs.move = nativeMove
      verify(rollbackStatus == 1, "mv did not report an installation failure")
      verify(readFixture("mv-rollback-target.txt") == "old"
        and fs.exists(path("mv-rollback-source.txt")),
        "mv did not preserve the old destination after a failed move")

      writeFixture("keep-source.txt", "source")
      writeFixture("keep-target.txt", "target")
      verify(invoke("mv", "-n", "keep-source.txt", "keep-target.txt") == 0,
        "mv -n did not complete successfully")
      verify(fs.exists(path("keep-source.txt")) and readFixture("keep-target.txt") == "target",
        "mv -n overwrote an existing file")

      verify(invoke("mv", "missing-move-source", "missing-move-target") == 1,
        "mv did not fail for a missing source")
      verify(invoke("mv") == 2, "mv without operands did not return usage status")

      fs.makeDir(path("multi-move"))
      writeFixture("multi-one.txt", "one")
      writeFixture("multi-two.txt", "two")
      verify(invoke("mv", "--", "missing-multi-source", "multi-one.txt", "multi-two.txt", "multi-move") == 1,
        "mv did not report a missing source in a multi-source operation")
      verify(fs.exists(path("multi-move/multi-one.txt")) and fs.exists(path("multi-move/multi-two.txt")),
        "mv stopped processing valid sources after an earlier source failed")
      verify(invoke("mv", "-r", "src", "src/inside") == 2,
        "mv accepted an unsupported option")
    end)

    addTest("symbolic link move and unlink", "ln", function()
      verify(invoke("ln", "sample.txt", "sample-link") == 0, "ln could not create a file link")
      verify(shell.resolve("sample-link") == path("sample.txt"), "ln target did not resolve")
      verify(invoke("mv", "sample-link", "moved-link") == 0, "mv could not move a symbolic link")
      verify(shell.resolve("moved-link") == path("sample.txt"), "mv did not preserve symbolic link target")
      verify(invoke("unlink", "moved-link") == 0, "unlink could not remove the moved link")
      verify(not fs.exists(path("moved-link")) and fs.exists(path("sample.txt")),
        "unlink removed the symbolic link target")
    end)

    addTest("du size flags", "du", function()
      local _, output = invoke("du", "-h", ".")
      verify(contains(output, "sample.txt") or contains(output, " B") or contains(output, "KiB"),
        "du -h output missing")
      local _, summary = invoke("du", "-a", "-s", "src")
      verify(contains(summary, "src"), "du -a/-s output missing")
      local _, longOutput = invoke("du", "--human-readable", "--all", "--summarize", "src")
      verify(contains(longOutput, "src"), "du long options failed")
      verify(invoke("du", "--storage", "/") == 2, "du accepted the removed storage option")
      verify(invoke("du", "missing-du-path") == 1, "du did not fail for a missing path")
    end)

    addTest("stat file and directory", "stat", function()
      local _, fileOutput = invoke("stat", "sample.txt")
      verify(contains(fileOutput, "sample.txt"), "stat omitted a file")
      local _, dirOutput = invoke("stat", "src")
      verify(contains(dirOutput, "src"), "stat omitted a directory")
    end)

    addTest("tree lists nested entries", "tree", function()
      local _, output = invoke("tree", ".")
      verify(contains(output, "nested"), "tree omitted nested directories")
    end)

    addTest("find name, type, depth and case-insensitive filters", "find", function()
      local _, output = invoke("find", ".", "-name", "*.txt", "-type", "f", "-maxdepth", "3")
      verify(contains(output, "sample.txt") and contains(output, "child.txt"), "find -name/-type failed")
      local _, insensitive = invoke("find", ".", "-iname", "*.TXT", "-type", "f", "-maxdepth", "2")
      verify(contains(insensitive, "sample.txt"), "find -iname failed")
      local _, dirs = invoke("find", ".", "-type", "d", "-maxdepth", "1")
      verify(contains(dirs, "src"), "find directory filter failed")
      local _, positional = invoke("find", ".", "*.csv")
      verify(contains(positional, "data.csv"), "find positional name pattern failed")
    end)
  end

  local function storageTests()
    addTest("dk list/info/space", "dk", function()
      invoke("dk", "list")
      local _, info = invoke("dk", "info", "/")
      verify(contains(info, "Path: /"), "dk info output missing")
      local _, space = invoke("dk", "space", "/")
      verify(contains(space, "Free:"), "dk space output missing")
    end)

    addTest("dk write/read/verify/cleanup and invalid sizes", "dk", function()
      verify(invoke("dk", "test", ".", "96") == 0, "dk test failed")
      for _, name in ipairs(fs.list(testRoot)) do
        verify(name:sub(1, #".radiance-dk-test") ~= ".radiance-dk-test",
          "dk test left a temporary file")
      end
      verify(invoke("dk", "test", testRoot, "not-a-number") == 2, "dk accepted a non-numeric size")
      verify(invoke("dk", "test", testRoot, "0") == 2, "dk accepted zero bytes")
      verify(invoke("dk", "test", testRoot, "65537") == 2, "dk accepted an oversized test")
      verify(invoke("dk", "test", "missing-drive-path") == 1, "dk accepted a missing path")
      verify(invoke("dk", "unknown-action") == 2, "dk accepted an unknown subcommand")
      verify(invoke("dk", "list", "extra") == 2, "dk list accepted an extra argument")
      verify(invoke("dk", "info", "/", "extra") == 2, "dk info accepted an extra argument")
      verify(invoke("dk", "test", ".", "96", "extra") == 2,
        "dk test accepted an extra argument")
      verify(invoke("dk", "format", testRoot, "--yes", "extra") == 2,
        "dk format accepted an extra argument")
      verify(invoke("dk", "media", "not-a-side") == 2,
        "dk media accepted an invalid side")
      verify(invoke("dk", "eject", "not-a-side") == 2,
        "dk eject accepted an invalid side")
      verify(invoke("dk", "label", "not-a-side") == 2,
        "dk label accepted an invalid side")
    end)

    addTest("dk format requires confirmation and protects system mounts", "dk", function()
      verify(invoke("dk", "format", testRoot) == 2,
        "dk format did not require --yes")
      verify(invoke("dk", "format", testRoot, "--yes") == 1,
        "dk format accepted a normal directory instead of a mount root")
      verify(invoke("dk", "format", "/", "--yes") == 1,
        "dk format accepted the system filesystem")
      verify(fs.exists(path("sample.txt")), "dk format changed test files after rejecting the target")
    end)

    if fs.exists("/rom") then
      addTest("dk rejects writes to read-only ROM", "dk", function()
        verify(invoke("dk", "test", "/rom", "16") == 1, "dk did not reject read-only storage")
      end)
    else
      addSkip("dk read-only test", nil, "ROM mount is unavailable")
    end

    if api.disk and type(api.disk.isPresent) == "function" then
      addTest("dk removable media listing", nil, function() invoke("dk", "media") end, false)
      local labelSide
      for _, side in ipairs(api.diskSides()) do
        local ok, present = pcall(api.disk.isPresent, side)
        if ok and present then labelSide = side; break end
      end
      if labelSide and type(api.disk.getLabel) == "function" then
        addTest("dk removable disk label read and media filter", nil, function()
          invoke("dk", "media", labelSide)
          invoke("dk", "label", labelSide)
        end, false)
      else
        addSkip("dk label read", nil, "No local removable disk with label support is attached")
      end
    else
      addSkip("dk removable media listing", nil, "Disk API is unavailable")
      addSkip("dk label read", nil, "Disk API is unavailable")
    end

    addSkip("dk eject", nil, "Ejecting physical media is not safe for an automated test")
    addSkip("dk label write", nil, "Changing a physical disk label is not safe for an automated test")
  end

  local function utilityTests()
    addTest("file helpers close handles after I/O errors", nil, function()
      local nativeOpen = fs.open
      local readClosed = false
      fs.open = function(filePath, mode)
        if filePath == path("sample.txt") and mode == "r" then
          return {
            readAll = function() error("injected read failure") end,
            close = function() readClosed = true end
          }
        end
        return nativeOpen(filePath, mode)
      end
      local readCallOk, readValue = pcall(api.readFile, path("sample.txt"))
      fs.open = nativeOpen
      verify(readCallOk and readValue == nil and readClosed,
        "readFile did not close the handle after a read error")

      local writeClosed = false
      fs.open = function(filePath, mode)
        if filePath == path("write-failure.txt") and mode == "w" then
          return {
            write = function() error("injected write failure") end,
            close = function() writeClosed = true end
          }
        end
        return nativeOpen(filePath, mode)
      end
      local writeCallOk, writeResult = pcall(api.writeFile, path("write-failure.txt"), "test")
      fs.open = nativeOpen
      verify(writeCallOk and writeResult == false and writeClosed,
        "writeFile did not close the handle or report a write error")
    end, false)

    addTest("exit status normalization", "true", function()
      verify(api.normalizeExitStatus(nil) == 0, "nil status was not normalized to success")
      verify(api.normalizeExitStatus(false) == 1, "false status was not normalized to failure")
      verify(api.normalizeExitStatus(0) == 0, "zero status changed")
      verify(api.normalizeExitStatus(1) == 1, "one status changed")
      verify(api.normalizeExitStatus(255) == 255, "maximum POSIX status changed")
      verify(api.normalizeExitStatus(256) == 0, "status did not wrap to 8 bits")
      verify(api.normalizeExitStatus(-1) == 255, "negative status did not wrap to 8 bits")
      verify(api.normalizeExitStatus(3.9) == 3, "fractional status was not floored")
      verify(api.normalizeExitStatus(0 / 0) == 1, "NaN status was accepted")
      verify(api.normalizeExitStatus(math.huge) == 1, "infinite status was accepted")
      verify(invoke("true") == 0, "true returned a non-zero status")
      verify(invoke("false") == 1, "false returned a zero status")
    end)

    addTest("help command reference", "help", function()
      local status, output = invoke("help", "dk")
      verify(status == 0 and contains(output, "dk -"), "help did not describe dk")
      verify(invoke("help", "unknown-selftest-command") == 1,
        "help returned success for an unknown command")
      verify(invoke("help", "dk", "extra") == 2,
        "help accepted an extra argument")
      verify(invoke("help") == 0, "help command reference did not return success")
    end)

    addTest("version", "version", function()
      local _, output = invoke("version")
      verify(contains(output, api.VERSION), "version string missing")
    end)

    addTest("clear aliases", "clear", function()
      invoke("clear")
      invoke("cls")
      invoke("clr")
    end)
    covered.cls, covered.clr = true, true

    addTest("echo", "echo", function()
      local _, output = invoke("echo", "radiance-test")
      verify(contains(output, "radiance-test"), "echo output missing")
    end)

    addTest("whoami uses USER", "whoami", function()
      local _, output = invoke("whoami")
      verify(contains(output, api.getShellVariable("USER")), "whoami did not use USER")
    end)

    addTest("history", "history", function() invoke("history") end, false)

    addTest("alias and unalias", "alias", function()
      invoke("alias", "selftest_alias", "echo", "ok")
      local _, output = invoke("alias", "selftest_alias")
      verify(contains(output, "echo ok"), "alias definition was not returned")
      invoke("unalias", "selftest_alias")
      local _, after = invoke("alias", "selftest_alias")
      verify(not contains(after, "echo ok"), "unalias did not remove alias")
    end, false)
    covered.unalias = true

    addTest("export and unset", "export", function()
      invoke("export", "RADIANCE_SELFTEST=ready")
      verify(api.getShellVariable("RADIANCE_SELFTEST") == "ready", "export did not publish the value")
      invoke("unset", "RADIANCE_SELFTEST")
      verify(api.getShellVariable("RADIANCE_SELFTEST") ~= "ready", "unset did not remove the value")
    end)
    covered.unset = true

    addTest("unset usage status", nil, function()
      verify(invoke("unset") == 2, "unset without an argument did not return usage status")
      verify(invoke("unset", "USER", "HOSTNAME") == 2,
        "unset accepted more than one variable")
      verify(invoke("export", "UNKNOWN_SELFTEST_VARIABLE") == 2,
        "export accepted an unknown variable")
      verify(invoke("export", "1INVALID=value") == 2,
        "export accepted an invalid variable name")
    end)

    addTest("Unix status codes for file commands", nil, function()
      writeFixture("status-lines.txt", "beta,2\nalpha,1\nbeta,2\n")
      writeFixture("status-other.txt", "different\n")

      verify(invoke("wc") == 2, "wc usage status mismatch")
      verify(invoke("wc", "status-lines.txt") == 0, "wc success status mismatch")
      verify(invoke("wc", "missing-status-file.txt") == 1, "wc read failure status mismatch")

      verify(invoke("grep") == 2, "grep usage status mismatch")
      verify(invoke("grep", "beta", "status-lines.txt") == 0, "grep match status mismatch")
      verify(invoke("grep", "missing", "status-lines.txt") == 1, "grep no-match status mismatch")
      verify(invoke("grep", "beta", "missing-status-file.txt") == 2, "grep read failure status mismatch")

      verify(invoke("find", ".", "-type", "x") == 2, "find invalid type status mismatch")
      verify(invoke("find", "missing-status-dir") == 1, "find missing path status mismatch")
      verify(invoke("find", ".", "-type", "f") == 0, "find success status mismatch")

      verify(invoke("stat") == 2, "stat usage status mismatch")
      verify(invoke("stat", "missing-status-file.txt") == 1, "stat missing path status mismatch")
      verify(invoke("stat", "status-lines.txt") == 0, "stat success status mismatch")

      verify(invoke("sort") == 2, "sort usage status mismatch")
      verify(invoke("sort", "missing-status-file.txt") == 1, "sort read failure status mismatch")
      verify(invoke("sort", "status-lines.txt") == 0, "sort success status mismatch")

      verify(invoke("uniq") == 2, "uniq usage status mismatch")
      verify(invoke("uniq", "missing-status-file.txt") == 1, "uniq read failure status mismatch")
      verify(invoke("uniq", "status-lines.txt") == 0, "uniq success status mismatch")

      verify(invoke("cut") == 2, "cut usage status mismatch")
      verify(invoke("cut", "-d", ",", "-f", "2", "missing-status-file.txt") == 1,
        "cut read failure status mismatch")
      verify(invoke("cut", "-d", ",", "-f", "2", "status-lines.txt") == 0,
        "cut success status mismatch")

      verify(invoke("diff") == 2, "diff usage status mismatch")
      verify(invoke("diff", "status-lines.txt", "missing-status-file.txt") == 2,
        "diff read failure status mismatch")
      verify(invoke("diff", "status-lines.txt", "status-other.txt") == 1,
        "diff difference status mismatch")
      verify(invoke("diff", "status-lines.txt", "status-lines.txt") == 0,
        "diff identical status mismatch")

      verify(invoke("tail") == 2, "tail usage status mismatch")
      verify(invoke("tail", "-n", "bad", "status-lines.txt") == 2,
        "tail accepted an invalid count")
      verify(invoke("tail", "-n", "-1", "status-lines.txt") == 2,
        "tail accepted a negative count")
      verify(invoke("tail", "status-lines.txt", "extra") == 2,
        "tail accepted an extra operand")
      verify(invoke("tail", "-n", "2", "status-lines.txt") == 0,
        "tail success status mismatch")
      verify(invoke("tail", "missing-status-file.txt") == 1,
        "tail read failure status mismatch")

      verify(invoke("printf", "%d", "not-a-number") == 1,
        "printf did not report a format error")
      verify(invoke("printf", "ok") == 0, "printf success status mismatch")
      verify(invoke("config", "unknown-action") == 2,
        "config accepted an unknown subcommand")
      verify(invoke("config", "show", "extra") == 2,
        "config accepted an extra argument")
      verify(invoke("seq", "1", "5", "invalid") == 2,
        "seq accepted a non-numeric step")
      verify(invoke("seq", "1", "5", "2", "extra") == 2,
        "seq accepted an extra operand")
      verify(invoke("date", "extra") == 2, "date accepted an unexpected argument")
    end)

    addTest("sysinfo", "sysinfo", function() invoke("sysinfo") end, false)
    addTest("label query", "label", function() invoke("label") end, false)
    addTest("uptime", "uptime", function()
      local _, output = invoke("uptime")
      verify(#output > 0, "uptime output missing")
    end)

    addTest("clip persistence, copy, read, log and clear", "clip", function()
      invoke("clip", "set", "clipboard-test")
      verify(api.getClipboard() == "clipboard-test", "clip set failed")
      local _, output = invoke("clip")
      verify(contains(output, "clipboard-test"), "clip read failed")
      invoke("clip", "log")
      verify(fs.exists(path("clipboard.log")), "clip log did not create a file")
      verify(contains(api.readFile(path("clipboard.log")), "clipboard-test"), "clip log contents mismatch")
      invoke("clip", "clear")
      verify(api.getClipboard() == "", "clip clear failed")
      verify(invoke("clip", "log") == 1, "clip log accepted an empty clipboard")
      verify(invoke("clip", "invalid-action") == 2, "clip accepted an unknown action")
    end)

    addTest("clipboard refuses oversized content", nil, function()
      local previousValue = api.getClipboard()
      local ok, err = api.setClipboard(string.rep("x", api.clipboardLimit + 1))
      verify(ok == false and contains(err, "clipboard exceeds"),
        "clipboard accepted data larger than its configured limit")
      verify(api.getClipboard() == previousValue,
        "oversized clipboard update changed the in-memory clipboard")
    end, false)

    addTest("clipboard is written to persistent history", nil, function()
      local previousValue = api.getClipboard()
      local previousFile = api.readFile(api.clipboardPath)
      local ok, err = pcall(function()
        verify(api.persistClipboard("clipboard-persistence-test"), "clipboard file write failed")
        verify(api.readFile(api.clipboardPath) == "clipboard-persistence-test",
          "clipboard was not saved to history")
      end)
      local restored = true
      if previousFile == nil then
        if fs.exists(api.clipboardPath) then fs.delete(api.clipboardPath) end
      else
        restored = api.persistClipboard(previousFile)
      end
      api.setClipboard(previousValue)
      verify(restored, "could not restore the previous clipboard file")
      if not ok then error(err, 2) end
    end, false)

    addTest("basename", "basename", function()
      local _, output = invoke("basename", "/alpha/beta.txt")
      verify(contains(output, "beta.txt"), "basename failed")
      local _, trailing = invoke("basename", "folder/")
      verify(contains(trailing, "folder"), "basename did not ignore a trailing slash")
      local _, root = invoke("basename", "/")
      verify(contains(root, "/"), "basename did not preserve root")
    end)

    addTest("dirname", "dirname", function()
      local _, output = invoke("dirname", "/alpha/beta.txt")
      verify(contains(output, "/alpha"), "dirname failed")
      local _, relative = invoke("dirname", "folder/file.txt")
      verify(contains(relative, "folder"), "dirname relative path failed")
      local _, root = invoke("dirname", "/")
      verify(contains(root, "/"), "dirname did not preserve root")
    end)

    addTest("which", "which", function()
      local _, output = invoke("which", "cp")
      verify(contains(output, "cp"), "which did not locate a builtin")
    end)

    addTest("date and sleep", "date", function()
      local _, output = invoke("date")
      verify(#output > 0, "date output missing")
      invoke("sleep", "0")
    end)
    covered.sleep = true

    addTest("seq count, step and descending", "seq", function()
      local _, output = invoke("seq", "3")
      verify(contains(output, "1") and contains(output, "3"), "seq one-argument form failed")
      local _, step = invoke("seq", "2", "6", "2")
      verify(contains(step, "2") and contains(step, "6") and not contains(step, "3"), "seq step failed")
      local _, descending = invoke("seq", "3", "1", "-1")
      verify(contains(descending, "3") and contains(descending, "1"), "seq descending failed")
    end)

    addTest("sort", "sort", function()
      local _, output = invoke("sort", "unsorted.txt")
      local alpha = output:find("alpha", 1, true)
      local beta = output:find("beta", 1, true)
      local zeta = output:find("zeta", 1, true)
      verify(alpha and beta and zeta and alpha < beta and beta < zeta, "sort order failed")
    end)

    addTest("uniq adjacent duplicates", "uniq", function()
      writeFixture("duplicates.txt", "same\nsame\nother\n")
      local _, output = invoke("uniq", "duplicates.txt")
      local _, count = output:gsub("same", "")
      verify(count == 1, "uniq did not remove adjacent duplicates")
    end)

    addTest("cut delimited fields", "cut", function()
      local _, output = invoke("cut", "-d", ",", "-f", "2", "data.csv")
      verify(contains(output, "age") and contains(output, "36"), "cut field extraction failed")
    end)

    addTest("diff identical and changed files", "diff", function()
      local _, identical = invoke("diff", "sample.txt", "same.txt")
      verify(contains(identical, "identical"), "diff identical case failed")
      writeFixture("different.txt", "changed\n")
      local _, changed = invoke("diff", "sample.txt", "different.txt")
      verify(contains(changed, "changed"), "diff did not report changed contents")
    end)

    addTest("printf", "printf", function()
      local _, output = invoke("printf", "%s\\n%d", "value", "7")
      verify(contains(output, "value") and contains(output, "7"), "printf formatting failed")
    end)

    addTest("man alias", nil, function()
      local _, output = runLine("man cp")
      verify(contains(output, "cp") and contains(output, "Copy files"), "man alias did not show help")
    end)

    addTest("config show", "config", function() invoke("config", "show") end, false)
    addSkip("config reset", nil, "Would overwrite the user's current settings")

    addTest("test file, string and numeric operators", "test", function()
      verify(invoke("test", "-f", "sample.txt") == 0, "test -f failed")
      verify(invoke("test", "-d", "src") == 0, "test -d failed")
      verify(invoke("test", "-e", "sample.txt") == 0, "test -e failed")
      verify(invoke("test", "-n", "x") == 0 and invoke("test", "-z", "") == 0, "test string predicates failed")
      verify(invoke("test", "2", "-eq", "2") == 0, "test -eq failed")
      verify(invoke("test", "2", "-ne", "3") == 0, "test -ne failed")
      verify(invoke("test", "2", "-lt", "3") == 0, "test -lt failed")
      verify(invoke("test", "2", "-le", "2") == 0, "test -le failed")
      verify(invoke("test", "3", "-gt", "2") == 0, "test -gt failed")
      verify(invoke("test", "3", "-ge", "3") == 0, "test -ge failed")
      verify(invoke("test", "a", "!=", "b") == 0, "test != failed")
      verify(invoke("test", "!", "a", "=", "b") == 0, "test ! failed")
    end)

    addTest("[ command", "[", function()
      verify(invoke("[", "-f", "sample.txt", "]") == 0, "[ command failed")
    end)

    addTest("true", "true", function() verify(invoke("true") == 0, "true returned failure") end)
    addTest("false", "false", function() verify(invoke("false") == 1, "false returned success") end)
    addTest("env", "env", function() invoke("env") end, false)
  end

  local function textTests()
    addTest("captured output has a fixed memory limit", nil, function()
      local ok, captureError, captured = api.capture(function()
        for _ = 1, 1025 do write(string.rep("x", 1024)) end
      end)
      verify(not ok and contains(captureError, "1 MiB"),
        "capture did not report the configured output limit")
      verify(#captured == 1024 * 1024,
        "capture retained more data than its configured limit")
    end, false)

    addTest("head default and -n", "head", function()
      local _, output = invoke("head", "sample.txt")
      verify(contains(output, "alpha"), "head output missing")
      local _, oneLine = invoke("head", "-n", "1", "sample.txt")
      verify(contains(oneLine, "alpha") and not contains(oneLine, "Beta"), "head -n failed")
      local invalidStatus, invalidOutput = invoke("head", "-n", "invalid", "sample.txt")
      verify(invalidStatus == 2 and contains(invalidOutput, "Usage:"), "head accepted an invalid count")
      verify(invoke("head", "-n", "0", "sample.txt") == 0, "head -n 0 failed")
      local _, empty = invoke("head", "-n", "0", "sample.txt")
      verify(empty == "", "head -n 0 produced output")
      verify(invoke("head", "missing-head-file.txt") == 1, "head accepted a missing file")
    end)

    addTest("tail default and -n", "tail", function()
      local _, output = invoke("tail", "sample.txt")
      verify(contains(output, "Beta"), "tail default output missing")
      local _, oneLine = invoke("tail", "-n", "1", "sample.txt")
      verify(contains(oneLine, "alpha") and not contains(oneLine, "Beta"), "tail -n failed")
      verify(invoke("tail", "-n", "0", "sample.txt") == 0, "tail -n 0 failed")
      local _, empty = invoke("tail", "-n", "0", "sample.txt")
      verify(empty == "", "tail -n 0 produced output")
      verify(invoke("tail", "-n", "invalid", "sample.txt") == 2,
        "tail accepted an invalid line count")
      verify(invoke("tail", "missing-tail-file.txt") == 1, "tail accepted a missing file")
    end)

    addTest("less plain capture and line numbers", "less", function()
      local _, output = invoke("less", "-N", "sample.txt")
      verify(contains(output, "alpha") and contains(output, "Beta"), "less did not render file contents")
      verify(contains(output, "1  ") and contains(output, "2  "), "less -N omitted line numbers")
    end)

    addTest("paste line-wise, delimiter and serial modes", "paste", function()
      writeFixture("paste-left.txt", "one\ntwo\n")
      writeFixture("paste-right.txt", "red\nblue\n")
      local _, merged = invoke("paste", "paste-left.txt", "paste-right.txt")
      verify(contains(merged, "one\tred") and contains(merged, "two\tblue"),
        "paste did not merge matching lines")
      local _, comma = invoke("paste", "-d", ",", "paste-left.txt", "paste-right.txt")
      verify(contains(comma, "one,red"), "paste -d did not use the requested delimiter")
      local _, serial = invoke("paste", "-s", "-d", ",", "paste-left.txt")
      verify(contains(serial, "one,two"), "paste -s did not join each file serially")
    end)

    addTest("mktemp creates unique files and directories", "mktemp", function()
      local _, firstOutput = invoke("mktemp", "temp.XXXXXX")
      local first = firstOutput:match("^([^\n]+)")
      verify(first and fs.exists(first) and not fs.isDir(first), "mktemp did not create its file")
      local _, secondOutput = invoke("mktemp", "temp.XXXXXX")
      local second = secondOutput:match("^([^\n]+)")
      verify(second and second ~= first and fs.exists(second), "mktemp reused an existing path")
      verify(invoke("mktemp", "/usr/radiance.XXXXXX") == 1,
        "mktemp did not protect system directories")
      local _, directoryOutput = invoke("mktemp", "-d", "work.XXXXXX")
      local directory = directoryOutput:match("^([^\n]+)")
      verify(directory and fs.isDir(directory), "mktemp -d did not create a directory")
    end)

    addTest("file identifies text, binary and directories", "file", function()
      writeFixture("binary.dat", string.char(0, 65, 66, 255))
      local _, textOutput = invoke("file", "sample.txt")
      verify(contains(textOutput, "text"), "file did not identify text")
      local _, binaryOutput = invoke("file", "binary.dat")
      verify(contains(binaryOutput, "binary data"), "file did not identify binary data")
      local _, directoryOutput = invoke("file", "src")
      verify(contains(directoryOutput, "directory"), "file did not identify a directory")
    end)

    addTest("hexdump displays bytes, offsets and ASCII", "hexdump", function()
      writeFixture("hex.dat", string.char(0, 65, 66, 255))
      local _, full = invoke("hexdump", "-C", "hex.dat")
      verify(contains(full, "00 41 42 ff") and contains(full, ".AB."),
        "hexdump did not render hex bytes and ASCII")
      local _, slice = invoke("hexdump", "-s", "1", "-n", "2", "hex.dat")
      verify(contains(slice, "41 42") and contains(slice, "AB"),
        "hexdump offset or length options failed")
    end)

    addTest("links extracts URLs and removes duplicates", "links", function()
      writeFixture("web.html",
        '<a href="https://example.com/a">first</a>\nhttps://example.net/page.\nhttps://example.com/a\n')
      local _, output = invoke("links", "-u", "-n", "web.html")
      verify(contains(output, "1:https://example.com/a"), "links missed the HTML href")
      verify(contains(output, "2:https://example.net/page"), "links missed or failed to trim a URL")
      local _, count = output:gsub("https://example.com/a", "")
      verify(count == 1, "links -u did not remove duplicates")
    end)

    addTest("wc counts one and multiple files", "wc", function()
      local _, output = invoke("wc", "sample.txt")
      verify(contains(output, "sample.txt"), "wc output missing")
      local _, multiple = invoke("wc", "sample.txt", "data.csv")
      verify(contains(multiple, "sample.txt") and contains(multiple, "data.csv"),
        "wc did not process multiple files")
    end)

    addTest("grep plain, -i, -n and -in", "grep", function()
      local _, plain = invoke("grep", "Beta", "sample.txt")
      verify(contains(plain, "Beta"), "grep plain search failed")
      local _, insensitive = invoke("grep", "-i", "beta", "sample.txt")
      verify(contains(insensitive, "Beta"), "grep -i failed")
      local _, numbered = invoke("grep", "-n", "Beta", "sample.txt")
      verify(contains(numbered, "2:Beta"), "grep -n failed")
      local _, combined = invoke("grep", "-in", "beta", "sample.txt")
      verify(contains(combined, "2:Beta"), "grep -in failed")
      local _, reverseCombined = invoke("grep", "-ni", "beta", "sample.txt")
      verify(contains(reverseCombined, "2:Beta"), "grep -ni failed")
      local _, multiple = invoke("grep", "alpha", "sample.txt", "same.txt")
      local _, count = multiple:gsub("alpha", "")
      verify(count == 4, "grep did not process multiple files")
    end)
  end

  local function applicationTests()
    addTest("edit usage and protected path", "edit", function()
      verify(invoke("edit") == 2, "edit usage status mismatch")
      local status, output = invoke("edit", "/usr/protected-file")
      verify(status == 1 and contains(output, "protected"), "edit did not protect system paths")
    end)
    addSkip("interactive Lua REPL", "lua", "Requires interactive keyboard input")
    addSkip("interactive editor keyboard and mouse workflow", nil, "Requires screen interaction")

    addTest("TinyArc pack and unpack round trip", "ta", function()
      local payload = string.rep("ABRACADABRA\0", 128) .. string.char(0, 255, 1, 2)
        .. string.rep("QQQQQQQQ", 96)
      writeFixture("src/nested/repeated.bin", payload)
      local packStatus, packOutput = runLine("ta pack src ta-selftest.ta")
      verify(packStatus == 0, "ta pack failed: " .. tostring(packOutput))
      local unpackStatus, unpackOutput = runLine("ta unpack ta-selftest.ta ta-unpacked")
      verify(unpackStatus == 0, "ta unpack failed: " .. tostring(unpackOutput))
      verify(api.readFile(path("ta-unpacked/nested/repeated.bin")) == payload,
        "ta did not preserve binary or repeated data")
      verify(fs.isDir(path("ta-unpacked/empty-nested")), "ta omitted an empty directory")

      writeFixture("single source.bin", payload)
      local filePackStatus, filePackOutput = runLine('ta pack "single source.bin" single-file.ta')
      verify(filePackStatus == 0, "ta could not pack an individual file: " .. tostring(filePackOutput))
      local fileUnpackStatus, fileUnpackOutput = runLine("ta unpack single-file.ta single-file-restored")
      verify(fileUnpackStatus == 0, "ta could not unpack an individual file: " .. tostring(fileUnpackOutput))
      verify(api.readFile(path("single-file-restored/single source.bin")) == payload,
        "ta did not preserve the original file name or binary contents")
      verify(runLine('ta pack "single source.bin" "single source.bin"') == 1,
        "ta allowed an archive to overwrite its source file")
      verify(runLine('ta pack "single source.bin" "/usr/radiance-test.ta"') == 1,
        "ta pack did not protect system paths")
      verify(runLine('ta unpack single-file.ta "/usr"') == 1,
        "ta unpack did not protect system paths")
    end)

    addTest("TinyArc rejects corrupt archives and traversal paths", "ta", function()
      writeFixture("ta-corrupt.ta", "\0")
      local corruptStatus = runLine("ta unpack ta-corrupt.ta ta-corrupt-out")
      verify(corruptStatus == 1, "ta accepted a truncated archive")

      local escapeName = ".ta-escape-" .. tostring(testRoot:match("([%w%-]+)$") or "test")
      local escapePath = fs.combine(api.APP_DIR, escapeName)
      verify(not fs.exists(escapePath), "ta traversal test target already exists")
      local malicious = textutils.serialize({ ["../" .. escapeName] = "must not escape" }, { compact = true })
      writeFixture("ta-malicious.ta", malicious)
      local traversalStatus = runLine("ta unpack ta-malicious.ta ta-malicious-out")
      verify(traversalStatus == 1, "ta accepted a traversal entry")
      verify(not fs.exists(escapePath), "ta wrote outside the extraction directory")
    end)

    addTest("external Lua applications load sibling modules", nil, function()
      writeFixture("LibDeflate.lua", "return { test_value = 42 }\n")
      writeFixture("module-smoke.lua", [[
local LibDeflate = require("LibDeflate")
assert(LibDeflate.test_value == 42, "wrong local module")
print("local-module-loaded")
]])
      local status, output = runLine("module-smoke.lua")
      verify(status == 0, "external Lua application returned " .. tostring(status))
      verify(contains(output, "local-module-loaded"), "external program did not load its sibling module")
    end)

    addTest("bg rejects unexpected arguments", "bg", function()
      local _, output = invoke("bg", "unexpected")
      verify(contains(output, "Usage:"), "bg did not reject unexpected arguments")
    end)

    addTest("fg rejects a nonexistent tab", "fg", function()
      local _, output = invoke("fg", "2147483647")
      verify(contains(output, "not found") or contains(output, "Multishell"),
        "fg did not reject an unknown tab or report missing Multishell")
    end)

    addTest("ps lists Multishell tabs", "ps", function() invoke("ps") end, false)

    addTest("kill rejects an unknown tab", "kill", function()
      local _, output = invoke("kill", "2147483647")
      verify(contains(output, "not found") or contains(output, "unavailable"), "kill did not reject an unknown tab")
    end)

    addTest("nano alias usage without opening editor", nil, function()
      verify(runLine("nano") == 2, "nano alias usage status mismatch")
    end)
  end

  local function shellLanguageTests()
    addTest("shell variables and arithmetic expansion", nil, function()
      runLine("SELFTEST_NAME=Radiance")
      local _, braced = runLine("echo ${SELFTEST_NAME}")
      verify(contains(braced, "Radiance"), "braced parameter expansion failed")
      local _, percent = runLine("echo %SELFTEST_NAME%")
      verify(contains(percent, "Radiance"), "percent variable expansion failed")
      local _, arithmetic = runLine("echo $((6 * 7))")
      verify(contains(arithmetic, "42"), "arithmetic expansion failed")
      runLine("LOCAL_ONLY=temporary echo scoped")
      verify(api.getShellVariable("LOCAL_ONLY") == "", "command-local variable leaked into shell variables")
    end)

    addTest("output redirection creates, appends and isolates command output", nil, function()
      local status, output = runLine('echo first > "redirect output.txt"')
      verify(status == 0 and output == "", "write redirection leaked output or failed")
      verify(readFixture("redirect output.txt") == "first\n", "single > did not replace file contents")
      local appendStatus = runLine('echo second >> "redirect output.txt"')
      verify(appendStatus == 0, "append redirection failed")
      verify(readFixture("redirect output.txt") == "first\nsecond\n", ">> did not append")
      local quotedStatus = runLine('echo "left > right" > literal-redirect.txt')
      verify(quotedStatus == 0 and readFixture("literal-redirect.txt") == "left > right\n",
        "quoted > was parsed as a redirection operator")
      local substitutionStatus = runLine('echo $(echo generated) > substitution-redirect.txt')
      verify(substitutionStatus == 0 and readFixture("substitution-redirect.txt") == "generated\n",
        "command substitution leaked into or bypassed redirected output")
      local copyStatus = runLine("cat sample.txt > cat-redirect.txt")
      verify(copyStatus == 0 and readFixture("cat-redirect.txt") == readFixture("sample.txt"),
        "redirection did not capture a built-in command")
      verify(runLine("echo denied > /usr/radiance-redirect") == 1,
        "redirection did not protect system paths")
      writeFixture("redirect-external.lua",
        'term.write("external term")\nprint("external print")\n')
      local externalStatus = runLine("redirect-external.lua > external-redirect.txt")
      local externalResult = readFixture("external-redirect.txt")
      local termPosition = externalResult:find("external term", 1, true)
      local printPosition = externalResult:find("external print", 1, true)
      verify(externalStatus == 0 and termPosition and printPosition and termPosition < printPosition,
        "redirection did not capture external terminal output in order")
    end)

    addTest("command substitution, status and if/elif/else", nil, function()
      local _, substitution = runLine("echo $(echo generated)")
      verify(contains(substitution, "generated"), "command substitution failed")
      local _, chain = runLine("false && echo no || echo fallback")
      verify(contains(chain, "fallback") and not contains(chain, "no"), "&&/|| execution failed")
      local _, status = runLine("false; echo status-$?")
      verify(contains(status, "status-1"), "exit status expansion failed")
      local _, conditional = runLine("if test 1 -gt 2; then echo no; elif test 2 -gt 1; then echo elif-ok; else echo bad; fi")
      verify(contains(conditional, "elif-ok") and not contains(conditional, "bad"), "if/elif/else failed")
    end)

    addTest("for, while, break, continue, functions and positional parameters", nil, function()
      local _, simpleFor = runLine("for item in one two; do echo $item; done")
      verify(contains(simpleFor, "one") and contains(simpleFor, "two"), "for loop failed")
      local _, breakOutput = runLine("for item in one two three; do if test $item = two; then break; fi; echo $item; done")
      verify(contains(breakOutput, "one") and not contains(breakOutput, "three"), "break failed")
      local _, continueOutput = runLine("for item in one two three; do if test $item = two; then continue; fi; echo $item; done")
      verify(contains(continueOutput, "one") and contains(continueOutput, "three")
        and not contains(continueOutput, "two"), "continue failed")
      runLine("COUNT=2")
      local _, whileOutput = runLine("while test $COUNT -gt 0; do echo $COUNT; COUNT=$((COUNT - 1)); done")
      verify(contains(whileOutput, "2") and contains(whileOutput, "1"), "while loop failed")
      local _, functionOutput = runLine("greet() { echo Hello-$1-$#-$2; echo Args-$@; echo Star-$*; }; greet world again")
      verify(contains(functionOutput, "Hello-world-2-again"), "function positional parameters failed")
      verify(contains(functionOutput, "Args-world again"), "$@ expansion failed")
      verify(contains(functionOutput, "Star-world again"), "$* expansion failed")
      local returnStatus, returnOutput = runLine("finish() { echo before-return; return 7; echo after-return; }; finish")
      verify(returnStatus == 7 and contains(returnOutput, "before-return")
        and not contains(returnOutput, "after-return"), "return flow failed")
    end)

    addTest("completion suggestions", nil, function()
      local dk = table.concat(api.complete("dk "), ",")
      verify(contains(dk, "list") and contains(dk, "test"), "dk completion missing subcommands")
      verify(contains(dk, "format"), "dk completion missing format")
      local dkFormatPath = table.concat(api.complete("dk format "), ",")
      verify(contains(dkFormatPath, "src/"), "dk format completion missing directory paths")
      local dkFormatConfirm = table.concat(api.complete("dk format src "), ",")
      verify(contains(dkFormatConfirm, "--yes"), "dk format completion missing --yes")
      local ta = table.concat(api.complete("ta "), ",")
      verify(contains(ta, "pack") and contains(ta, "unpack"), "ta completion missing actions")
      local taPack = table.concat(api.complete("ta pack "), ",")
      verify(contains(taPack, "single source.bin"), "ta pack completion omitted file paths")
      local cp = table.concat(api.complete("cp -"), ",")
      verify(contains(cp, "r") and contains(cp, "v"), "cp completion missing flags")
      local du = table.concat(api.complete("du -"), ",")
      verify(contains(du, "h") and not contains(du, "storage"), "du completion contains obsolete flags")
      local less = table.concat(api.complete("less "), ",")
      verify(contains(less, "sample.txt"), "less completion omitted files")
      local hexdump = table.concat(api.complete("hexdump "), ",")
      verify(contains(hexdump, "sample.txt"), "hexdump completion omitted files")
      local lsFlags = table.concat(api.complete("ls -"), ",")
      verify(contains(lsFlags, "a"), "ls completion omitted -a")
      local lsPaths = table.concat(api.complete("ls -a "), ",")
      verify(contains(lsPaths, "src/"), "ls -a completion omitted directory paths")
      local headFlags = table.concat(api.complete("head -"), ",")
      verify(contains(headFlags, "n"), "head completion omitted -n")
      local man = table.concat(api.complete("man "), ",")
      verify(contains(man, "cp"), "man alias completion omitted command names")
    end)
  end

  local function runRecords()
    for commandName in pairs(api.commands) do
      if not covered[commandName] then
        addSkip("command inventory: " .. commandName, commandName, "No safe automated scenario registered")
      end
    end

    for _, item in ipairs(records) do
      if item.skip then
        skipped = skipped + 1
        details[#details + 1] = "[SKIP] " .. item.name .. " :: " .. item.skip
      else
        shell.setDir(testRoot)
        local ok, err, output = api.capture(function() return item.run() end)
        pcall(shell.setDir, testRoot)
        if ok then
          passed = passed + 1
          details[#details + 1] = "[PASS] " .. item.name
        else
          failed = failed + 1
          details[#details + 1] = "[FAIL] " .. item.name .. " :: " .. tostring(err)
        end
        if item.logOutput and output and output ~= "" then
          details[#details + 1] = "  output: " .. output:gsub("\n", "\n          "):sub(1, 1500)
        end
      end
    end
  end

  local setupOk, setupError = pcall(prepare)
  if not setupOk then
    failed = failed + 1
    details[#details + 1] = "[FAIL] test fixture setup :: " .. tostring(setupError)
  else
    local suiteOk, suiteError = pcall(function()
      filesystemTests()
      storageTests()
      utilityTests()
      textTests()
      applicationTests()
      shellLanguageTests()
      runRecords()
    end)
    if not suiteOk then
      failed = failed + 1
      details[#details + 1] = "[FAIL] test suite execution :: " .. tostring(suiteError)
    end
  end

  local cleanupOk, cleanupError = pcall(function()
    if testRoot and fs.exists(testRoot) then fs.delete(testRoot) end
  end)
  if not cleanupOk then
    failed = failed + 1
    details[#details + 1] = "[FAIL] test cleanup :: " .. tostring(cleanupError)
  end

  local restoreOk, restoreError = pcall(api.restore, sandbox)
  if not restoreOk then
    failed = failed + 1
    details[#details + 1] = "[FAIL] shell state restore :: " .. tostring(restoreError)
  end

  local summary = ("Radiance Shell %s self-test | %d passed, %d failed, %d skipped")
    :format(api.VERSION, passed, failed, skipped)
  return {
    passed = passed,
    failed = failed,
    skipped = skipped,
    summary = summary,
    lines = details,
  }
end
