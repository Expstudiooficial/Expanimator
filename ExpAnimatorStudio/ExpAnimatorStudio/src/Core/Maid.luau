--[[
    ExpAnimator Studio — Maid
    ------------------------------------------------------------------
    Lightweight cleanup container. Every module owns one Maid and gives
    it every connection, Instance, nested Maid or cleanup function it
    creates, so the plugin.Unloading path (Section 1, Rule 6) can restore
    Studio to a pristine state with a single Clean() call.
    License: MIT (see repository root)
]]

local Maid = {}
Maid.__index = Maid

function Maid.new(name)
	return setmetatable({
		Name = name or "Maid",
		_items = {},
		_cleanup = nil,
	}, Maid)
end

local function cleanupItem(item)
	local itemType = typeof(item)
	if itemType == "function" then
		item()
	elseif itemType == "table" then
		-- Nested Maid?
		if typeof(item.Clean) == "function" then
			item:Clean()
		elseif typeof(item.Destroy) == "function" then
			item:Destroy()
		elseif typeof(item.Disconnect) == "function" then
			item:Disconnect()
		end
	elseif itemType == "Instance" then
		item:Destroy()
	elseif itemType == "RBXScriptConnection" then
		if item.Connected then
			item:Disconnect()
		end
	elseif itemType == "thread" then
		task.cancel(item)
	end
end

--- GiveTask accepts: function | Instance | RBXScriptConnection | table with
--- Clean/Destroy/Disconnect | nested Maid | thread. Returns the item for chaining.
function Maid:GiveTask(item)
	if item == nil then
		warn(string.format("[ExpAnimator Studio] %s:GiveTask(nil) ignored", self.Name))
		return nil
	end
	table.insert(self._items, item)
	return item
end

function Maid:Clean()
	if self._cleanup then
		-- Re-entrancy guard: a cleanup handler giving more tasks must not recurse forever.
		local pending = self._cleanup
		self._cleanup = nil
		pending()
	end

	local items = self._items
	self._items = {}
	-- Reverse order: LIFO matches how Maids accumulate (latest listener first).
	for index = #items, 1, -1 do
		local ok, err = pcall(cleanupItem, items[index])
		if not ok then
			warn(string.format("[ExpAnimator Studio] %s cleanup error: %s", self.Name, tostring(err)))
		end
	end
end

function Maid:Destroy()
	self:Clean()
end

--- Deferred convenience for teardown paths that may run inside signal handlers.
function Maid:CleanDeferred()
	if self._cleanup then
		return
	end
	self._cleanup = function()
		self:Clean()
	end
	task.defer(self._cleanup)
end

function Maid:ItemCount()
	return #self._items
end

return Maid
