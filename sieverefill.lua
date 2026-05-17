local event = require("event")
local component = require("component")
local serialization = require("serialization")

local SIEVE = "forestry:alveary.sieve"
local ALLOW_STORAGE = {
 ["storagedrawers:controllerslave"] = true,
}
local WOVEN_SILK_ITEM = {
 name = "forestry:crafting_material",
 damage = 3,
}
local CFG_PATH = "/etc/sieverefill.cfg"

local function print_error(msg)
 io.stderr:write(tostring(msg) .. "\n")
end

---@param prompt? string
---@param trim? boolean
local function read_input(prompt, trim)
 if prompt then
  io.write(prompt)
  io.flush()
 end
 local result, reason = io.read("*l")
 if not result then
  return nil, reason
 end
 if trim then
  result = result:gsub("^%s*", ""):gsub("%s*$", "")
 end
 return result
end

local function read_file(path)
 local file, reason = io.open(path, "r")
 if not file then
  return nil, reason
 end
 local data
 data, reason = file:read("*a")
 file:close()
 return data, reason
end

local function write_file(path, data)
 local file, reason = io.open(path, "w")
 if not file then
  return false, reason
 end
 local success
 success, reason = file:write(data)
 if not success then
  return false, reason
 end
 file:close()
 return true
end

local cfg = nil

local function savecfg()
 local success, reason = write_file(CFG_PATH, serialization.serialize(cfg))
 if not success then
  print_error("Failed to write config: " .. tostring(reason))
 end
 return success
end

do
 local data = read_file(CFG_PATH)
 if data then
  cfg = serialization.unserialize(data)
 end
 if type(cfg) ~= "table" then
  cfg = {}
  savecfg()
 end
end

---@alias KeyValue string | number | boolean
---@alias KeyFunc (fun(k: std.NotNull<any>): boolean) & fun(): KeyValue
---@alias KeyEntry KeyValue | KeyFunc

---@param tbl table
---@param key KeyEntry
---@return KeyValue
local function resolve_key(tbl, key)
 if type(key) ~= "function" then
  ---@cast key -KeyFunc
  return key
 end
 for k in pairs(tbl) do
  if key(k) then
   return k
  end
 end
 return key()
end

---@param keys KeyEntry[]
---@param value any
local function putcfg(keys, value)
 local n = #keys
 assert(n > 0)
 local parent = cfg
 for i = 1, n - 1 do
  local key = resolve_key(parent, keys[i])
  local child = parent[key]
  if type(child) ~= "table" then
   child = {}
   parent[key] = child
  end
  parent = child
 end
 local key = resolve_key(parent, keys[n])
 parent[key] = value
 savecfg()
end

---@generic T
---@param keys KeyEntry[]
---@param types? std.type[]?
---@param dflt? T
---@param init? boolean
---@return (std.NotNull<unknown> | T)
local function getcfg(keys, types, dflt, init)
 local n = #keys
 assert(not init or n > 0)
 local parent = cfg
 for i = 1, n - 1 do
  local key = resolve_key(parent, keys[i])
  local child = parent[key]
  if type(child) ~= "table" then
   if not init then
    return dflt
   end
   child = {}
   parent[key] = child
  end
  parent = child
 end
 local key = resolve_key(parent, keys[n])
 local found = parent[key]
 local valid = found ~= nil
 if types then
  valid = false
  local actual = type(found)
  for _, t in ipairs(types) do
   if t == actual then
    valid = true
    break
   end
  end
 end
 if valid then
  return found
 end
 if init then
  parent[key] = dflt
  savecfg()
 end
 return dflt
end

local function has_prefix(str, prefix)
 return str:sub(1, #prefix) == prefix
end

---@param str string
---@return KeyFunc
local function prefix_key(str)
 return function(name)
  if name == nil then
   return str
  end
  if type(name) ~= "string" then
   return false
  end
  return has_prefix(str, name)
 end
end

---@class Transposer
---@field address string
---@field getAllStacks function
---@field getInventoryName function
---@field getStackInSlot function
---@field getInventorySize function
---@field transferItem function

---@param tr Transposer
---@return string
local function transposer_name(tr)
 local addr = tr.address
 local dflt = addr:sub(1, 4)
 return getcfg({"transposers", prefix_key(addr), "name"}, {"string"}, dflt)
end

---@type table<string?, Transposer?>
local transposers = {}

---@type table<Transposer?, {sieve: integer, storage: integer}?>
local sidecfg = setmetatable({}, {__mode = "k"})

---@alias Flag "full" | "empty" | "no_silk"
---@alias State table<Flag, boolean>

---@type table<Transposer?, State?>
local stateflags = setmetatable({}, {__mode = "k"})

---@param tr Transposer
---@return State
local function get_state(tr)
 local state = stateflags[tr]
 if not state then
  state = {full = false, empty = false, no_silk = false}
  stateflags[tr] = state
 end
 return state
end

---@type table<Flag, string?>
local flag_messages = {
 full = "Pollen slots full in %s",
 no_silk = "Missing woven silk in the storage attached to %s",
}

---@param tr Transposer
---@param key Flag
---@param value boolean
local function set_flag(tr, key, value)
 local state = get_state(tr)
 if state[key] == value then
  return
 end
 state[key] = value
 if value then
  local msg = flag_messages[key]
  if msg then
   print(msg:format(transposer_name(tr)))
  end
 end
end

local function stack_matches(stack, filter)
 for k, v in pairs(filter) do
  if stack[k] ~= v then
   return false
  end
 end
 return true
end

local function find_woven_silk(tr, side)
 local i = 0
 for stack in tr.getAllStacks(side) do
  i = i + 1
  if stack.size and stack.size > 0 and stack_matches(stack, WOVEN_SILK_ITEM) then
   return i
  end
 end
 return nil
end

local function update_transposer(tr)
 ---@type integer?, integer?
 local sieve_side, storage_side = nil, nil
 for side = 0, 5 do
  ---@type string?
  local inv_kind = tr.getInventoryName(side)
  if inv_kind == SIEVE then
   sieve_side = side
  elseif inv_kind and ALLOW_STORAGE[inv_kind] then
   storage_side = side
  end
 end
 local old = sidecfg[tr]
 if sieve_side and storage_side then
  if not old then
   print("Enabled transposer " .. transposer_name(tr))
  elseif old.sieve ~= sieve_side or old.storage ~= storage_side then
   print("Reconfigured transposer " .. transposer_name(tr))
  end
  sidecfg[tr] = {sieve = sieve_side, storage = storage_side}
 else
  if old then
   print("Disabled transposer " .. transposer_name(tr))
  end
  sidecfg[tr] = nil
 end
end

local function register_transposer(addr)
 local tr = component.proxy(addr)
 if not tr or tr.type ~= "transposer" then
  print_error("not a transposer: " .. addr)
  return
 end
 print("Connected transposer " .. transposer_name(tr))
 update_transposer(tr)
 transposers[addr] = tr
end

local function deregister_transposer(addr)
 local tr = transposers[addr]
 if tr then
  print("Disconnected transposer " .. transposer_name(tr))
  transposers[addr] = nil
 end
end

local running = true

local evhandlers = {
 component_added = function(addr, kind)
  if kind == "transposer" then
   register_transposer(addr)
  end
 end,
 component_removed = function(addr, kind)
  if kind == "transposer" then
   deregister_transposer(addr)
  end
 end,
 interrupted = function()
  running = false
 end,
 key_down = function(_, char_code)
  if char_code == 63 then  -- ?
   print("?", "show keys")
   print("q", "quit")
   print("r", "rescan all transposer sides")
   print("n", "rename a transposer")
   print("i", "show current issues")
  elseif char_code == 113 then  -- q
   running = false
  elseif char_code == 114 then  -- r
   for _, tr in pairs(transposers) do
    update_transposer(tr)
   end
  elseif char_code == 110 then  -- n
   print("Renaming a transposer")
   local prefix = read_input("Address beginning: ", true)
   if not prefix or #prefix == 0 then
    return print("Renaming cancelled")
   end
   local matches = {}
   for addr in pairs(transposers) do
    if has_prefix(addr, prefix) then
     table.insert(matches, addr)
    end
   end
   print(("Found %d transposers:"):format(#matches))
   for i, addr in ipairs(matches) do
    local tr = transposers[addr]
    ---@cast tr -?
    print(("% 2d: %s (old name: %q)"):format(i, addr, transposer_name(tr)))
   end
   print("Insert the index to rename the found transposer, 0 to rename any future transposer by the prefix, or anything else to cancel")
   local index_str = read_input("Index: ", true)
   if not index_str then
    return print("Renaming cancelled")
   end
   local index = tonumber(index_str)
   local key
   if index == nil then
    return print("Renaming cancelled")
   elseif index == 0 then
    key = prefix
   elseif matches[index] then
    local addr = matches[index]
    key = prefix_key(addr)
   else
    return print("Renaming cancelled")
   end
   local name = read_input("New name: ")
   if not name or #name == 0 then
    return print("Renaming cancelled")
   end
   putcfg({"transposers", key, "name"}, name)
   return print("Renaming successful")
  elseif char_code == 105 then  -- i
   for _, tr in pairs(transposers) do
    local state = get_state(tr)
    for key, value in pairs(state) do
     if value then
      local msg = flag_messages[key]
      if msg then
       print(msg:format(transposer_name(tr)))
      end
     end
    end
   end
  end
 end,
}

for k in pairs(component.list("transposer")) do
 register_transposer(k)
end

local function process_transposer(tr, sieve_side, storage_side)
 local is_empty = true
 local is_full = true
 for slot = 1, 4 do  -- sieve output
  if tr.getStackInSlot(sieve_side, slot) then
   is_empty = false
  else
   is_full = false
  end
 end
 set_flag(tr, "empty", is_empty)
 set_flag(tr, "full", is_full)
 local missing_silk = false
 if is_empty and not tr.getStackInSlot(sieve_side, 5) then  -- woven silk input
  local slot = find_woven_silk(tr, storage_side)
  if slot then
   print("Refilling " .. transposer_name(tr) .. "...")
   tr.transferItem(storage_side, sieve_side, 1, slot, 5)
  else
   missing_silk = true
  end
 end
 set_flag(tr, "no_silk", missing_silk)
end

local poll = coroutine.wrap(function()
 while running do
  for _, tr in pairs(transposers) do
   coroutine.yield()
   if not running then break end
   local c = sidecfg[tr]
   if c then
    local res = {xpcall(process_transposer, debug.traceback, tr, c.sieve, c.storage)}
    if not res[1] then
     print_error("Transposer " .. transposer_name(tr) .. ": " .. tostring(res[2]))
     pcall(update_transposer, tr)
    end
   end
  end
  coroutine.yield()
  if not running then break end
 end
end)

while running do
 while running do
  local ev = table.pack(event.pull(0))
  if not ev[1] then
   break
  end
  local cb = evhandlers[ev[1]]
  if cb then
   cb(table.unpack(ev, 2, ev.n))
  end
 end
 poll()
end
