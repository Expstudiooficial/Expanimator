--[[
    ExpAnimator Studio — Signal
    ------------------------------------------------------------------
    Zero-dependency signal implementation used by every module in the
    suite. Handler errors are isolated with pcall so one broken UI
    callback can never kill the playback clock or the whole plugin.
    License: MIT (see repository root)
]]

local Signal = {}
Signal.__index = Signal

-- ---------------------------------------------------------------- Connection

local Connection = {}
Connection.__index = Connection

function Connection._new(signal, fn)
	return setmetatable({
		Connected = true,
		_signal = signal,
		_fn = fn,
	}, Connection)
end

function Connection:Disconnect()
	if not self.Connected then
		return
	end
	self.Connected = false

	local handlers = self._signal._handlers
	for index = 1, #handlers do
		if handlers[index] == self then
			table.remove(handlers, index)
			break
		end
	end

	self._fn = nil
	self._signal = nil
end

Connection.Disconnect = Connection.Disconnect

-- ------------------------------------------------------------------- Signal

function Signal.new()
	return setmetatable({
		_handlers = {},
	}, Signal)
end

function Signal:Connect(fn)
	assert(type(fn) == "function", "Signal:Connect expects a function, got " .. typeof(fn))
	local connection = Connection._new(self, fn)
	table.insert(self._handlers, connection)
	return connection
end

function Signal:Once(fn)
	local connection
	connection = self:Connect(function(...)
		if connection then
			connection:Disconnect()
			connection = nil
		end
		fn(...)
	end)
	return connection
end

function Signal:Fire(...)
	-- Snapshot the handler list so handlers may disconnect (themselves or others)
	-- while the signal is firing without corrupting the iteration.
	local snapshot = table.clone(self._handlers)
	for index = 1, #snapshot do
		local connection = snapshot[index]
		if connection.Connected and connection._fn then
			-- Plugin robustness: a failing handler warns, never crashes the loop.
			local ok, err = pcall(connection._fn, ...)
			if not ok then
				warn(string.format("[ExpAnimator Studio] Signal handler error: %s", tostring(err)))
			end
		end
	end
end

function Signal:Wait()
	local thread = coroutine.running()
	local connection
	connection = self:Connect(function(...)
		if connection then
			connection:Disconnect()
			connection = nil
		end
		task.spawn(thread, ...)
	end)
	return coroutine.yield()
end

function Signal:DisconnectAll()
	for index = #self._handlers, 1, -1 do
		self._handlers[index]:Disconnect()
	end
	table.clear(self._handlers)
end

function Signal:HandlerCount()
	return #self._handlers
end

Signal.Destroy = Signal.DisconnectAll

return Signal
