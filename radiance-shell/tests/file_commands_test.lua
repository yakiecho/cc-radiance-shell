local FileCommands = dofile("radiance-shell/core/file_commands.lua")
local nodes = {
  ["/"]={dir=true},["/sandbox"]={dir=true},
  ["/sandbox/src"]={dir=true},["/sandbox/src/sub"]={dir=true},
  ["/sandbox/src/file.txt"]={data="source"},
  ["/sandbox/src/sub/child.txt"]={data="child"},
  ["/sandbox/target.txt"]={data="old"},
}
local links, output = {}, {}
local function norm(path)
  local parts={}
  for part in tostring(path):gmatch("[^/]+") do
    if part==".." then parts[#parts]=nil elseif part~="." then parts[#parts+1]=part end
  end
  return "/"..table.concat(parts,"/")
end
local function within(path, root)
  path,root=norm(path),norm(root)
  return path==root or path:sub(1,#root+1)==root.."/"
end
local function parent(path) path=norm(path); return path=="/" and "/" or path:match("^(.*)/[^/]+$") or "/" end
local function name(path) return norm(path):match("([^/]+)$") or "/" end
local function remove(path)
  for p in pairs(nodes) do if within(p,path) then nodes[p]=nil end end
  for p in pairs(links) do if within(p,path) then links[p]=nil end end
end
local function clone(source,destination)
  local staged={}
  for p,node in pairs(nodes) do if within(p,source) then
    staged[#staged+1]={norm(destination)..p:sub(#norm(source)+1),node.dir and {dir=true} or {data=node.data}}
  end end
  for _,entry in ipairs(staged) do nodes[entry[1]]=entry[2] end
end
local fs={}
function fs.combine(a,b) return norm((tostring(a):sub(1,1)=="/" and a or "/"..a).."/"..tostring(b or "")) end
function fs.exists(p) return nodes[norm(p)]~=nil end
function fs.isDir(p) local n=nodes[norm(p)]; return n and n.dir or false end
function fs.getDir(p) return parent(p) end
function fs.getName(p) return name(p) end
function fs.list(p)
  p=norm(p); if not fs.isDir(p) then error("not a directory") end
  local values,seen={},{}
  for candidate in pairs(nodes) do if candidate~=p and within(candidate,p) then
    local child=candidate:sub(#p+2):match("^[^/]+")
    if child and not seen[child] then seen[child]=true; values[#values+1]=child end
  end end
  table.sort(values); return values
end
function fs.makeDir(p) p=norm(p); if fs.exists(p) then error("exists") end; if not fs.exists(parent(p)) then fs.makeDir(parent(p)) end; nodes[p]={dir=true} end
function fs.delete(p) p=norm(p); if not fs.exists(p) then error("missing") end; remove(p) end
function fs.copy(a,b) a,b=norm(a),norm(b); if not fs.exists(a) or fs.exists(b) then error("copy path error") end; clone(a,b) end
function fs.move(a,b) a,b=norm(a),norm(b); if not fs.exists(a) or fs.exists(b) then error("move path error") end
  local moved, targets = {}, {}
  for link,target in pairs(links) do
    if link==a or within(link,a) then moved[b..link:sub(#a+1)]=target
    elseif target==a or within(target,a) then targets[link]=b..target:sub(#a+1) end
  end
  clone(a,b); remove(a)
  for link,target in pairs(targets) do links[link]=target end
  for link,target in pairs(moved) do links[link]=target end
end
function fs.open(p,mode) p=norm(p); if mode~="w" or not fs.exists(parent(p)) then return nil,"cannot open" end
  nodes[p]={data=""}; return {close=function() end}
end
local function resolve(p) p=tostring(p); return norm(p:sub(1,1)=="/" and p or "/sandbox/"..p) end
local shell={resolve=resolve,dir=function() return "/sandbox" end}
local failSaveLinks = false
local function saveLinks() return not failSaveLinks end
local function isWithin(path,root) return within(path,root) end
local commands=FileCommands.new({
  fs=fs,shell=shell,links=links,rawShellPath=resolve,
  resolveLinkTarget=function(path,link) local t=resolve(path); return within(t,link) and nil or t end,
  saveLinks=saveLinks,isProtectedPath=function(p) return norm(p)=="/" or within(p,"/protected") end,
  pathWithin=isWithin,colors={red=1,yellow=2},out=function(_,v) output[#output+1]=tostring(v) end,
  print=function(v) output[#output+1]=tostring(v) end,usage=function(v) output[#output+1]="Usage: "..v end,
  os={epoch=function() return 1 end,clock=function() return 1 end},
})
local function run(name,...)
  output={}; local args={name,...}; local result=commands[name](args)
  return result,table.concat(output,"\n")
end
assert(run("rm")==2 and run("rm","missing")==1 and run("rm","-f","missing")==0)
assert(run("rm","/")==1 and run("rm","src")==1)
assert(run("rm","-R","src")==0 and not fs.exists("/sandbox/src"))
nodes["/sandbox/src"]={dir=true}; nodes["/sandbox/src/file.txt"]={data="source"}
assert(run("rm","-r","src")==0 and not fs.exists("/sandbox/src"))
nodes["/sandbox/src"]={dir=true}; nodes["/sandbox/src/sub"]={dir=true}; nodes["/sandbox/src/file.txt"]={data="source"}
nodes["/sandbox/src/sub/child.txt"]={data="child"}
nodes["/sandbox/source.txt"]={data="source"}
assert(run("cp","src","copy")==1 and run("cp","-r","src","copy")==0)
assert(fs.exists("/sandbox/copy/sub/child.txt"))
assert(run("cp","-r","src","src/sub/inside")==1
  and not fs.exists("/sandbox/src/sub/inside"),
  "cp allowed copying a directory into itself")
assert(run("mv","src","src/sub/inside")==1 and fs.exists("/sandbox/src"),
  "mv allowed moving a directory into itself")

nodes["/sandbox/deep"]={dir=true}
local deepPath="/sandbox/deep"
for _ = 1, 66 do
  deepPath=deepPath.."/nested"
  nodes[deepPath]={dir=true}
end
assert(run("cp","-r","deep","deep-copy")==1,
  "cp did not enforce its directory depth limit")
fs.delete("/sandbox/deep")
if fs.exists("/sandbox/deep-copy") then fs.delete("/sandbox/deep-copy") end
assert(run("cp","source.txt","target.txt")==0 and nodes["/sandbox/target.txt"].data=="source")
assert(run("cp","-n","source.txt","target.txt")==0)
local combinedStatus, combinedOutput = run("cp","-rv","src","copy-verbose")
assert(combinedStatus==0 and combinedOutput:find("->",1,true),
  "cp did not accept grouped -r and -v options")
assert(fs.exists("/sandbox/copy-verbose/sub/child.txt"),
  "cp grouped options did not copy the directory tree")
assert(run("cp","-nr","source.txt","target.txt")==0,
  "cp did not accept grouped -n and -r options")
assert(nodes["/sandbox/target.txt"].data=="source",
  "cp -n replaced an existing file")
assert(run("cp","-rx","src","invalid-copy")==2,
  "cp accepted an unknown option in a grouped flag")
assert(run("cp","source.txt","/protected/new.txt")==1)
local oldCopy=fs.copy; fs.copy=function() end
assert(run("cp","source.txt","no-copy.txt")==1); fs.copy=oldCopy
assert(run("mv","source.txt","moved.txt")==0 and not fs.exists("/sandbox/source.txt"))
assert(run("ln","moved.txt","link.txt")==0 and links["/sandbox/link.txt"]=="/sandbox/moved.txt")
assert(run("mv","link.txt","new-link.txt")==0 and links["/sandbox/new-link.txt"]=="/sandbox/moved.txt")
assert(run("unlink","new-link.txt")==0 and not fs.exists("/sandbox/new-link.txt"))
assert(run("ln","-s","moved.txt","bad-link","extra")==2)
local oldMove=fs.move; fs.move=function() end
assert(run("mv","moved.txt","no-move.txt")==1)
fs.move=oldMove
assert(fs.exists("/sandbox/moved.txt") and not fs.exists("/sandbox/no-move.txt"))

nodes["/sandbox/existing.txt"]={data="keep"}
assert(run("ln","existing.txt","existing-link.txt")==0)
local nativeMove=fs.move; local moveCalls=0
fs.move=function(source,destination)
  moveCalls=moveCalls+1
  if moveCalls==2 then error("injected source move failure") end
  return nativeMove(source,destination)
end
assert(run("mv","moved.txt","existing.txt")==1)
fs.move=nativeMove
assert(fs.exists("/sandbox/moved.txt"), "failed move removed its source")
assert(nodes["/sandbox/existing.txt"].data=="keep", "failed move did not restore destination")
assert(links["/sandbox/existing-link.txt"]=="/sandbox/existing.txt",
  "failed move left a symbolic link pointing at its temporary backup")

-- Keep the original file and its symlink reachable if the final link update fails.
nodes["/sandbox/copy-source.txt"]={data="new copy"}
nodes["/sandbox/target.txt"]={data="old copy"}
links["/sandbox/target-link.txt"]="/sandbox/target.txt"
failSaveLinks=true
local copyStatus=run("cp","copy-source.txt","target.txt")
failSaveLinks=false
local copyBackup=links["/sandbox/target-link.txt"]
assert(copyStatus==1 and copyBackup and copyBackup~="/sandbox/target.txt" and fs.exists(copyBackup),
  "cp discarded its original backup after a link database failure")
assert(nodes["/sandbox/target.txt"].data=="new copy",
  "cp did not install the new file before reporting the link metadata failure")

nodes["/sandbox/move-source.txt"]={data="new move"}
nodes["/sandbox/move-target.txt"]={data="old move"}
links["/sandbox/move-target-link.txt"]="/sandbox/move-target.txt"
failSaveLinks=true
local moveStatus=run("mv","move-source.txt","move-target.txt")
failSaveLinks=false
local moveBackup=links["/sandbox/move-target-link.txt"]
assert(moveStatus==1 and moveBackup and moveBackup~="/sandbox/move-target.txt" and fs.exists(moveBackup),
  "mv discarded its original backup after a link database failure")
assert(nodes["/sandbox/move-target.txt"].data=="new move",
  "mv did not install the source after reporting the link metadata failure")

links["/sandbox/dangling-link.txt"]="/sandbox/source.txt"
failSaveLinks=true
local unlinkStatus=run("unlink","dangling-link.txt")
failSaveLinks=false
assert(unlinkStatus==1 and links["/sandbox/dangling-link.txt"]=="/sandbox/source.txt",
  "unlink removed dangling-link metadata even though persistence failed")
assert(run("unlink","dangling-link.txt")==0 and not links["/sandbox/dangling-link.txt"],
  "unlink could not remove a dangling link after persistence recovered")
print("File command tests passed.")
