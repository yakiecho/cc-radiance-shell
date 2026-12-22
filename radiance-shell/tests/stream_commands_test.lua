local StreamCommands = dofile("radiance-shell/core/stream_commands.lua")

local files = {
  ["/sandbox/sample.txt"] = "line1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9\nline10\nline11\nline12\n",
  ["/sandbox/empty.txt"] = "",
  ["/sandbox/no-newline.txt"] = "single line",
}

local fs = {}
function fs.exists(path) return files[path] ~= nil or path == "/sandbox/folder" end
function fs.isDir(path) return path == "/sandbox/folder" end
function fs.open(path, mode)
  local data = files[path]
  if mode ~= "r" or data == nil then return nil, "file not found" end
  local position, closed = 1, false
  return {
    readLine = function()
      if closed then error("file is closed") end
      if position > #data then return nil end
      local nextLine = data:find("\n", position, true)
      local value
      if nextLine then
        value = data:sub(position, nextLine - 1)
        position = nextLine + 1
      else
        value = data:sub(position)
        position = #data + 1
      end
      if value:sub(-1) == "\r" then value = value:sub(1, -2) end
      return value
    end,
    close = function() closed = true end,
  }
end

local output = {}
local commands = StreamCommands.new({
  fs = fs,
  shell = { resolve = function(path)
    if tostring(path):sub(1, 1) == "/" then return path end
    return "/sandbox/" .. path
  end },
  print = function(value) output[#output + 1] = tostring(value) end,
  out = function(_, value) output[#output + 1] = tostring(value) end,
})

local function invoke(name, ...)
  output = {}
  local status = commands[name]({ name, ... })
  return status, table.concat(output, "\n"), #output
end

local status, text, count = invoke("head", "sample.txt")
assert(status == 0 and count == 10 and text:find("line1", 1, true)
  and text:find("line10", 1, true) and not text:find("line11", 1, true))
status, text, count = invoke("head", "-n", "1", "sample.txt")
assert(status == 0 and count == 1 and text == "line1")
status, text, count = invoke("head", "-n", "0", "sample.txt")
assert(status == 0 and count == 0)
status, text, count = invoke("head", "--", "no-newline.txt")
assert(status == 0 and count == 1 and text == "single line")
assert(invoke("head") == 2)
assert(invoke("head", "-n", "bad", "sample.txt") == 2)
assert(invoke("head", "sample.txt", "extra") == 2)
assert(invoke("head", "missing.txt") == 1)
assert(invoke("head", "folder") == 1)

status, text, count = invoke("tail", "sample.txt")
assert(status == 0 and count == 10 and text:find("line3", 1, true)
  and text:find("line12", 1, true) and not text:find("line2\n", 1, true))
status, text, count = invoke("tail", "-n", "2", "sample.txt")
assert(status == 0 and count == 2 and text == "line11\nline12")
status, text, count = invoke("tail", "-n", "0", "sample.txt")
assert(status == 0 and count == 0)
status, text, count = invoke("tail", "--", "no-newline.txt")
assert(status == 0 and count == 1 and text == "single line")
assert(invoke("tail") == 2)
assert(invoke("tail", "-n", "bad", "sample.txt") == 2)
assert(invoke("tail", "-n", "-1", "sample.txt") == 2)
assert(invoke("tail", "sample.txt", "extra") == 2)
assert(invoke("tail", "missing.txt") == 1)
assert(invoke("tail", "folder") == 1)

print("Stream command tests passed.")
