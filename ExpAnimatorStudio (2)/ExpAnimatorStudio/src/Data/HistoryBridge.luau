--[[
    ExpAnimator Studio — HistoryBridge
    ------------------------------------------------------------------
    Section 1 Rule 6 owner: the single sanctioned seam between Studio's
    ChangeHistoryService and the suite's internal timeline UndoStack.
    DataModel mutations go through History.Record (a ChangeHistoryService
    recording wrapped in pcall, with a waypoint fallback for older Studio
    builds where recordings are unavailable); pure timeline edits — the
    non-rig operations — go through History.Push, which lands on the
    shared UndoStack with a 0.6 s coalescing window so drag spam never
    explodes the unlimited stack.
    License: MIT (see repository root)
]]

local UndoStack = require(script.Parent.Parent.Core.UndoStack)
local Config = require(script.Parent.Parent.Core.Config)

local History = {}
History.Name = "History"

-- ------------------------------------------------------------------ state

local _pluginRef = nil -- [Rule 1] injected plugin reference; the global is never read
local _services = nil
local _chs = nil -- cached ChangeHistoryService (nil-safe when the service is unavailable)
local _stack = nil -- UndoStack instance backing History.Push
local _ownsStack = false -- true when this module constructed its own UndoStack
local _recording = false -- [Rule 6] internal guard: ChangeHistoryService recordings never nest
local _warnedNoRecording = false -- warn once per session, not once per edit
local _coalesceWindow = 0.6 -- seconds; resolved from Config at Init

-- ----------------------------------------------------------------- helpers

local function getChangeHistoryService()
	if _chs ~= nil then
		return _chs
	end
	local ok, service = pcall(game.GetService, game, "ChangeHistoryService")
	if ok and service ~= nil then
		_chs = service
	end
	return _chs
end

--- Resolve the UndoStack instance that History.Push lands on. The entry
--- script usually provides a live instance via services.Undo; when only the
--- class is injected (or the key is absent) this module owns its own stack.
local function resolveStack(services)
	local candidate = services and services.Undo
	if type(candidate) == "table"
		and type(candidate.Push) == "function"
		and candidate.Changed ~= nil then
		-- Live UndoStack instance: share it so timeline undo/redo buttons
		-- observe the commands pushed through this bridge.
		return candidate, false
	end
	return UndoStack.new("ExpAnimatorHistory"), true
end

local function warnNoRecordingOnce(name)
	if not _warnedNoRecording then
		_warnedNoRecording = true
		warn(string.format(
			"[ExpAnimator Studio] ChangeHistoryService recording unavailable"
				.. " (older Studio build or playtest) — '%s' runs bare with a waypoint fallback.",
			tostring(name)
		))
	end
end

-- ============================================================== lifecycle

function History.Init(pluginRef, services)
	-- [Rule 1] the plugin reference is injected; the global `plugin` is never read here.
	_pluginRef = pluginRef
	_services = services

	local cfg = (services and services.Config) or Config
	-- Task contract: 0.6 s coalesce window, overridable via Config.
	_coalesceWindow = cfg.COALESCE_WINDOW or cfg.DRAG_COALESCE_WINDOW or 0.6

	_stack, _ownsStack = resolveStack(services)
end

function History.Start()
	-- Nothing to connect: Record/Push are synchronous call-in APIs.
end

function History.Destroy()
	if _ownsStack and _stack ~= nil then
		_stack:Destroy()
	end
	_stack = nil
	_ownsStack = false
	_recording = false
	_services = nil
	_pluginRef = nil
	_chs = nil
end

-- ==================================================== ChangeHistoryService

--- Wrap a DataModel mutation in a Studio undo recording. The callable runs
--- exactly once; when a recording is available it is committed on success
--- and cancelled on failure, otherwise a plain waypoint is left behind so
--- older Studio builds still get one coarse undo entry.
--- Returns: ok (boolean), followed by whatever `fn` returned.
function History.Record(name, fn, ...)
	if type(fn) ~= "function" then
		warn("[ExpAnimator Studio] History.Record expects (name, fn, ...)")
		return false
	end
	name = tostring(name or "Edit")

	-- [Rule 6] recordings never nest: a call made inside an active recording
	-- simply executes, so the outer recording captures the whole mutation.
	if _recording then
		local results = table.pack(pcall(fn, ...))
		if not results[1] then
			warn(string.format("[ExpAnimator Studio] Nested edit '%s' failed: %s",
				name, tostring(results[2])))
		end
		return results[1], table.unpack(results, 2, results.n)
	end

	local chs = getChangeHistoryService()
	local recording = nil
	if chs ~= nil and type(chs.TryBeginRecording) == "function" then
		local okBegin, id = pcall(chs.TryBeginRecording, chs, name, name)
		if okBegin and id ~= nil then
			recording = id
		else
			-- Playtest, busy recorder or restricted build: run without a recording.
			warnNoRecordingOnce(name)
		end
	else
		warnNoRecordingOnce(name)
	end

	if recording == nil then
		-- Fallback path: execute bare, then leave a best-effort waypoint.
		local results = table.pack(pcall(fn, ...))
		if not results[1] then
			warn(string.format("[ExpAnimator Studio] Edit '%s' failed: %s",
				name, tostring(results[2])))
		end
		History.Waypoint(name)
		return results[1], table.unpack(results, 2, results.n)
	end

	_recording = true
	local results = table.pack(pcall(fn, ...))
	_recording = false

	local operation = results[1]
		and Enum.FinishRecordingOperation.Commit
		or Enum.FinishRecordingOperation.Cancel
	pcall(chs.FinishRecording, chs, recording, operation)

	if not results[1] then
		warn(string.format("[ExpAnimator Studio] Recording '%s' failed: %s",
			name, tostring(results[2])))
	end
	return results[1], table.unpack(results, 2, results.n)
end

--- Waypoint fallback for callers that already performed (or bypassed) a
--- recording. SetWaypoint is pcall-guarded: playtest sessions may refuse it.
function History.Waypoint(name)
	local chs = getChangeHistoryService()
	if chs == nil or type(chs.SetWaypoint) ~= "function" then
		return false
	end
	local ok, err = pcall(chs.SetWaypoint, chs, tostring(name or "Edit"))
	if not ok then
		warn("[ExpAnimator Studio] SetWaypoint failed: " .. tostring(err))
	end
	return ok
end

-- =========================================================== internal stack

--- Push a coalescing-aware undo command onto the shared timeline UndoStack
--- (Section 1 Rule 6 internal stack — the non-rig / timeline-edit path).
---   Push(tag, undoFn, redoFn)
---   Push(tag, undoFn, redoFn, { Coalesce = false })  -- discrete one-shot edit
---   Push(tag, undoFn, redoFn, { Window = seconds })  -- custom coalesce window
--- Rapid calls with the same tag inside the window replace the top entry
--- (keeps the original Undo fn, takes the latest Redo fn) — slider drags,
--- playhead-attached key drags and numeric steppers rely on this.
function History.Push(tag, undoFn, redoFn, opts)
	if _stack == nil then
		_stack, _ownsStack = resolveStack(_services)
	end
	if type(undoFn) ~= "function" or type(redoFn) ~= "function" then
		warn("[ExpAnimator Studio] History.Push requires undo and redo functions")
		return false
	end

	local label = tostring(tag or "Edit")
	local coalesce = (opts == nil) or (opts.Coalesce ~= false)
	local cmd = {
		Name = label,
		Undo = undoFn,
		Redo = redoFn,
		-- Tag nil disables coalescing so discrete edits never merge.
		Tag = coalesce and label or nil,
		CoalesceWindow = (opts and opts.Window) or _coalesceWindow,
	}
	_stack:Push(cmd)
	return true
end

return History
