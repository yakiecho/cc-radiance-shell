local PathCommands = dofile("radiance-shell/core/path_commands.lua")

local function makeFileSystem()
  local nodes = {
    ["/sandbox"] = { directory = true },
    ["/sandbox/empty"] = { directory = true },
    ["/sandbox/a.txt"] = { data = "abcd" },
    ["/sandbox/sub"] = { directory = true },
    ["/sandbox/sub/b.txt"] = { data = "123456" },
    ["/sandbox/sub/c.txt"] = { data = "xy" },
  }
  local function normalize(path)
    local parts = {}
    for part in tostring(path):gmatch("[^/]+") do
      if part == ".." then parts[#parts] = nil
      elseif part ~= "." and part ~= "" then parts[#parts + 1] = part end
    end
    return "/" .. table.concat(parts, "/")
  end
  local fs = {}
  function fs.combine(first, second)
    return normalize((tostring(first):sub(1, 1) == "/" and first or ("/" .. first))
      .. "/" .. tostring(second or ""))
  end
  function fs.exists(path) return nodes[normalize(path)] ~= nil end
  function fs.isDir(path)
    local node = nodes[normalize(path)]
    return node ~= nil and node.directory == true
  end
  function fs.list(path)
    path = normalize(path)
    if not fs.isDir(path) then error("not a directory") end
    local result, prefix, seen = {}, path == "/" and "/" or (path .. "/"), {}
    for candidate in pairs(nodes) do
      if candidate:sub(1, #prefix) == prefix then
        local name = candidate:sub(#prefix + 1):match("^[^/]+")
        if name and not seen[name] then seen[name] = true; result[#result + 1] = name end
      end
    end
    return result
  end
  function fs.getSize(path)
    local node = nodes[normalize(path)]
    if not node or node.directory then error("not a file") end
    return #node.data
  end
  return fs
end

local function run()
  local fs = makeFileSystem()
  local output = {}
  local shell = {
    resolve = function(path)
      if tostring(path):sub(1, 1) == "/" then return path end
      return fs.combine("/sandbox", path)
    end,
  }
  local commands = PathCommands.new({
    fs = fs,
    shell = shell,
    print = function(value) output[#output + 1] = tostring(value) end,
    out = function(_, value) output[#output + 1] = tostring(value) end,
    formatBytes = function(bytes, human) return human and (tostring(bytes) .. " B") or tostring(bytes) end,
  })
  local function invoke(name, ...)
    output = {}
    local args = { name, ... }
    local status = commands[name](args)
    return status, table.concat(output, "\n")
  end

  local status, value = invoke("basename", "/alpha/beta.txt")
  assert(status == 0 and value == "beta.txt")
  status, value = invoke("basename", "folder/")
  assert(status == 0 and value == "folder")
  status, value = invoke("basename", "/")
  assert(status == 0 and value == "/")
  status, value = invoke("basename", "/alpha/archive.tar", ".tar")
  assert(status == 0 and value == "archive")
  status = invoke("basename")
  assert(status == 2)

  status, value = invoke("dirname", "/alpha/beta.txt")
  assert(status == 0 and value == "/alpha")
  status, value = invoke("dirname", "folder/file.txt")
  assert(status == 0 and value == "folder")
  status, value = invoke("dirname", "/")
  assert(status == 0 and value == "/")
  status = invoke("dirname")
  assert(status == 2)

  status, value = invoke("tree", ".")
  assert(status == 0 and value:find("a.txt", 1, true) and value:find("b.txt", 1, true))
  status = invoke("tree", "missing")
  assert(status == 1)

  status, value = invoke("du", "a.txt")
  assert(status == 0 and value:find("4", 1, true) and value:find("a.txt", 1, true))
  status, value = invoke("du", "-h", ".")
  assert(status == 0 and value:find("12 B", 1, true) and value:find("/sandbox", 1, true))
  status, value = invoke("du", "-a", "-s", "sub")
  assert(status == 0 and value:find("sub", 1, true) and not value:find("b.txt", 1, true))
  status, value = invoke("du", "--human-readable", "--all", "sub")
  assert(status == 0 and value:find("b.txt", 1, true) and value:find("c.txt", 1, true))
  status = invoke("du", "--storage", "/")
  assert(status == 2)
  status = invoke("du", "missing")
  assert(status == 1)
end

run()
print("Path command tests passed.")
