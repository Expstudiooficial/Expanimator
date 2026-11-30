--[[
    ExpAnimator Studio — UndoStack
    ------------------------------------------------------------------
    The internal timeline undo/redo command stack (Section 1, Rule 6:
    in-editor undo is separate from Studio's DataModel undo, which lives
    in HistoryBridge). Depth is UNLIMITED by product decision — it grows
    for the whole session; coalescing keeps slider/scrub spam from
    exploding memory.
    License: MIT (see repository root)
]]

local Signal = require(script.Parent.Signal)

local UndoStack = {}
UndoStack.__index = UndoStack

local DEFAULT_COALESCE_WINDOW = 0.6

function UndoStack.new(name)
        local self = setmetatable({}, UndoStack)
        self.Name = name or "UndoStack"
        self.Changed = Signal.new()
        self.Busy = false
        self._undo = {} -- top = last entry
        self._redo = {}
        return self
end

--- cmd = { Name = string, Undo = fn, Redo = fn, Tag = string?, CoalesceWindow = number? }
function UndoStack:Push(cmd)
        if self.Busy then
                -- Never push while an Undo()/Redo() is replaying a command: the
                -- command being replayed mutates state through the same ops.
                return
        end
        if type(cmd) ~= "table" or type(cmd.Redo) ~= "function" or type(cmd.Undo) ~= "function" then
                warn(string.format("[ExpAnimator Studio] %s:Push requires {Name, Undo, Redo}", self.Name))
                return
        end

        local now = os.clock()
        local top = self._undo[#self._undo]
        local window = cmd.CoalesceWindow or DEFAULT_COALESCE_WINDOW

        -- Coalescing: continuous drags replace the top command so 60 Hz scrubbing
        -- does not create 600 undo entries (keeps the unlimited stack lean).
        if top ~= nil and cmd.Tag ~= nil and top.Tag == cmd.Tag and (now - (top._pushedAt or 0)) <= window then
                top.Redo = cmd.Redo
                top._pushedAt = now
                -- The pushed state diverged from the redo branch (e.g. undo a drag,
                -- then drag the same property again) — the old redo branch is stale.
                table.clear(self._redo)
                self.Changed:Fire(self:CanUndo(), self:CanRedo())
                return
        end

        cmd._pushedAt = now
        table.insert(self._undo, cmd)
        table.clear(self._redo)

        self.Changed:Fire(self:CanUndo(), self:CanRedo())
end

function UndoStack:Undo()
        if #self._undo == 0 or self.Busy then
                return false
        end
        local cmd = table.remove(self._undo)
        self.Busy = true
        local ok, err = pcall(cmd.Undo)
        self.Busy = false
        if not ok then
                warn(string.format("[ExpAnimator Studio] Undo '%s' failed: %s", tostring(cmd.Name), tostring(err)))
        end
        table.insert(self._redo, cmd)
        self.Changed:Fire(self:CanUndo(), self:CanRedo())
        return true
end

function UndoStack:Redo()
        if #self._redo == 0 or self.Busy then
                return false
        end
        local cmd = table.remove(self._redo)
        self.Busy = true
        local ok, err = pcall(cmd.Redo)
        self.Busy = false
        if not ok then
                warn(string.format("[ExpAnimator Studio] Redo '%s' failed: %s", tostring(cmd.Name), tostring(err)))
        end
        table.insert(self._undo, cmd)
        self.Changed:Fire(self:CanUndo(), self:CanRedo())
        return true
end

function UndoStack:CanUndo()
        return #self._undo > 0
end

function UndoStack:CanRedo()
        return #self._redo > 0
end

function UndoStack:Peek()
        return self._undo[#self._undo]
end

function UndoStack:GetStackDepth()
        return #self._undo
end

function UndoStack:GetRedoDepth()
        return #self._redo
end

function UndoStack:Clear()
        table.clear(self._undo)
        table.clear(self._redo)
        self.Changed:Fire(false, false)
end

function UndoStack:Destroy()
        self:Clear()
        self.Changed:Destroy()
end

return UndoStack
