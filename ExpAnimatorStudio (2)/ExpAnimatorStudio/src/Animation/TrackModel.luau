--[[
    ExpAnimator Studio — TrackModel
    ------------------------------------------------------------------
    One animated property channel: a sorted keyframe list plus the
    target/property identity that binds it to the world (Motor6D, Bone,
    Part, Camera, Lighting property, Sound or Event). Owns interpolated
    sampling — the single place easing math is applied to values.
    License: MIT (see repository root)
]]

local Signal = require(script.Parent.Parent.Core.Signal)
local Util = require(script.Parent.Parent.Core.Util)
local KeyframeModel = require(script.Parent.KeyframeModel)
local Easing = require(script.Parent.EasingLibrary)
local Config = require(script.Parent.Parent.Core.Config)

local TrackModel = {}
TrackModel.__index = TrackModel

TrackModel.KINDS = Config.TRACK_KINDS

local _counter = 0

--- Binary search: index of the last key with Time <= t (0 if none).
local function findFloorIndex(keys, t)
        local low, high = 1, #keys
        local result = 0
        while low <= high do
                local mid = (low + high) // 2
                if keys[mid].Time <= t + 1e-6 then
                        result = mid
                        low = mid + 1
                else
                        high = mid - 1
                end
        end
        return result
end

local function sortKeys(keys)
        table.sort(keys, function(a, b)
                return a.Time < b.Time
        end)
end

function TrackModel.new(props)
        props = props or {}
        local self = setmetatable({}, TrackModel)
        _counter += 1
        self.Id = props.Id or string.format("T%06d", _counter)
        self.Name = props.Name or "Track"
        self.Kind = props.Kind or "Number"
        self.TargetPath = props.TargetPath or ""
        self.Property = props.Property or ""
        self.RigId = props.RigId or nil
        self.RigTarget = props.RigTarget or nil
        self.Enabled = props.Enabled ~= false
        local color = props.Color
        if type(color) == "table" then
                -- Serialized tracks (Clone/undo restore) carry {r,g,b} tables; the live
                -- field must be a Color3 or the next Serialize (color.R) silently nils.
                color = Util.ColorFromTable(color)
        end
        self.Color = color or (Config.TRACK_KINDS[self.Kind] and Config.TRACK_KINDS[self.Kind].Color) or Color3.new(1, 1, 1)

        self._keys = {}
        self._keyConns = {}

        self.KeyAdded = Signal.new()
        self.KeyRemoved = Signal.new()
        self.KeyChanged = Signal.new()
        self.Changed = Signal.new()
        self._alive = true

        -- Preload serialized keys, if given.
        if type(props.Keys) == "table" then
                for _, keyTbl in ipairs(props.Keys) do
                        local key = KeyframeModel.Deserialize(keyTbl)
                        self:_attachKey(key)
                end
                sortKeys(self._keys)
        end

        return self
end

-- ------------------------------------------------------------------ keys

function TrackModel:_attachKey(key)
        table.insert(self._keys, key)
        self._keyConns[key.Id] = key.Changed:Connect(function()
                if self._alive then
                        self.KeyChanged:Fire(key)
                        self.Changed:Fire()
                end
        end)
end

--- Insert (or replace at the same time, epsilon 1e-3) and re-sort.
function TrackModel:AddKey(time, value, overrides)
        local existing = self:KeyAt(time)
        if existing ~= nil then
                existing:SetValue(value)
                if overrides then
                        if overrides.Interpolation then
                                existing:SetInterpolation(overrides.Interpolation)
                        end
                        if overrides.EasingStyle or overrides.EasingDirection then
                                existing:SetEasing(overrides.EasingStyle, overrides.EasingDirection)
                        end
                        if overrides.Data then
                                existing:SetData(overrides.Data)
                        end
                end
                return existing
        end

        local key = KeyframeModel.new({
                -- Keep the caller's Id (undo-restore paths re-add serialized keys
                -- and redo/selection lookups match by Id).
                Id = overrides and overrides.Id or nil,
                Time = time,
                Value = value,
                Interpolation = overrides and overrides.Interpolation or "Easing",
                EasingStyle = overrides and overrides.EasingStyle or Config.DEFAULT_EASING_STYLE,
                EasingDirection = overrides and overrides.EasingDirection or Config.DEFAULT_EASING_DIRECTION,
                Data = overrides and overrides.Data or nil,
        })
        self:_attachKey(key)
        sortKeys(self._keys)

        if self._alive then
                self.KeyAdded:Fire(key)
                self.Changed:Fire()
        end
        return key
end

function TrackModel:RemoveKey(key)
        local index = Util.IndexOf(self._keys, key)
        if index == nil then
                return false
        end
        table.remove(self._keys, index)

        local conn = self._keyConns[key.Id]
        if conn ~= nil then
                conn:Disconnect()
                self._keyConns[key.Id] = nil
        end

        if self._alive then
                self.KeyRemoved:Fire(key)
                self.Changed:Fire()
        end
        key:Destroy()
        return true
end

function TrackModel:GetKeys()
        return table.clone(self._keys)
end

function TrackModel:KeyAt(time)
        for _, key in ipairs(self._keys) do
                if math.abs(key.Time - time) < 1e-3 then
                        return key
                end
        end
        return nil
end

function TrackModel:PrevKey(time)
        local index = findFloorIndex(self._keys, time)
        -- Strictly before (not the exact hit).
        while index >= 1 and self._keys[index].Time >= time - 1e-3 do
                index -= 1
        end
        if index >= 1 then
                return self._keys[index]
        end
        return nil
end

function TrackModel:NextKey(time)
        for index = 1, #self._keys do
                local key = self._keys[index]
                if key.Time > time + 1e-3 then
                        return key
                end
        end
        return nil
end

function TrackModel:KeysInWindow(t0, t1)
        local out = {}
        for _, key in ipairs(self._keys) do
                if key.Time >= t0 - 1e-6 and key.Time <= t1 + 1e-6 then
                        table.insert(out, key)
                end
        end
        return out
end

function TrackModel:MoveKey(key, newTime)
        if Util.IndexOf(self._keys, key) == nil then
                return false
        end
        key.Time = math.max(0, newTime)
        sortKeys(self._keys)
        if self._alive then
                self.KeyChanged:Fire(key)
                self.Changed:Fire()
        end
        return true
end

-- ----------------------------------------------------------------- sampling

--- Interpolated value at `time`. nil only when the track has no keys.
--- The LEFT key owns the easing payload (industry-standard dope-sheet rule).
function TrackModel:Sample(time)
        local keys = self._keys
        local count = #keys
        if count == 0 then
                return nil
        end
        if count == 1 then
                return keys[1].Value
        end

        local floorIndex = findFloorIndex(keys, time)
        if floorIndex == 0 then
                return keys[1].Value
        end

        local a = keys[floorIndex]
        if floorIndex >= count then
                return a.Value
        end

        local b = keys[floorIndex + 1]
        local span = b.Time - a.Time
        if span <= 1e-6 then
                return b.Value
        end

        local alpha = (time - a.Time) / span
        local eased = Easing.Sample(a.Interpolation, a.EasingStyle, a.EasingDirection, a.BezierIn, a.BezierOut, alpha)

        local typeA, typeB = typeof(a.Value), typeof(b.Value)
        if typeA == "CFrame" and typeB == "CFrame" then
                return a.Value:Lerp(b.Value, eased)
        elseif typeA == "number" and typeB == "number" then
                return Util.Lerp(a.Value, b.Value, eased)
        elseif typeA == "Color3" and typeB == "Color3" then
                return a.Value:Lerp(b.Value, eased)
        elseif typeA == "Vector3" and typeB == "Vector3" then
                return a.Value:Lerp(b.Value, eased)
        end

        -- Mixed / non-lerpable payloads: hold the left value.
        return a.Value
end

function TrackModel:HasKeyNear(time, tolerance)
        for _, key in ipairs(self._keys) do
                if math.abs(key.Time - time) <= (tolerance or 0.02) then
                        return true
                end
        end
        return false
end

function TrackModel:KeyCount()
        return #self._keys
end

function TrackModel:SetEnabled(enabled)
        if self.Enabled ~= enabled then
                self.Enabled = enabled
                if self._alive then
                        self.Changed:Fire()
                end
        end
end

function TrackModel:SetName(name)
        self.Name = name
        if self._alive then
                self.Changed:Fire()
        end
end

-- ------------------------------------------------------------ serialization

function TrackModel:Clone()
        return TrackModel.new(self:Serialize())
end

function TrackModel:Serialize()
        local keys = {}
        for _, key in ipairs(self._keys) do
                table.insert(keys, key:Serialize())
        end
        local out = {
                Name = self.Name,
                Kind = self.Kind,
                TargetPath = self.TargetPath,
                Property = self.Property,
                RigTarget = self.RigTarget,
                Enabled = self.Enabled,
                Keys = keys,
        }
        if self.Color ~= nil then
                out.Color = Util.ColorToTable(self.Color)
        end
        -- RigId intentionally NOT serialized: it is a session-local link that
        -- Engine:LinkTracksForRig rebuilds when the rig re-binds.
        return out
end

function TrackModel.Deserialize(tbl)
        local color = nil
        if type(tbl.Color) == "table" then
                color = Util.ColorFromTable(tbl.Color)
        end
        return TrackModel.new({
                Name = tbl.Name,
                Kind = tbl.Kind,
                TargetPath = tbl.TargetPath,
                Property = tbl.Property,
                RigTarget = tbl.RigTarget,
                Enabled = tbl.Enabled ~= false,
                Color = color,
                Keys = tbl.Keys,
        })
end

function TrackModel:Destroy()
        self._alive = false
        for _, conn in pairs(self._keyConns) do
                conn:Disconnect()
        end
        table.clear(self._keyConns)
        for _, key in ipairs(self._keys) do
                key:Destroy()
        end
        table.clear(self._keys)
        self.KeyAdded:Destroy()
        self.KeyRemoved:Destroy()
        self.KeyChanged:Destroy()
        self.Changed:Destroy()
end

return TrackModel
