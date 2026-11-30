--[[
    ExpAnimator Studio — TimelineEngine
    ------------------------------------------------------------------
    The central animation state machine: project model (tracks, markers,
    length, fps), the playhead playback clock, key selection, and every
    undo-aware key operation (Section 1, Rule 6 internal stack). Services
    register appliers here and get called with (time, mode) whenever the
    playhead moves — that is the whole dataflow of posing, camera and
    environment preview.
    License: MIT (see repository root)
]]

local RunService = game:GetService("RunService")

local Signal = require(script.Parent.Parent.Core.Signal)
local Maid = require(script.Parent.Parent.Core.Maid)
local Util = require(script.Parent.Parent.Core.Util)
local UndoStack = require(script.Parent.Parent.Core.UndoStack)
local Config = require(script.Parent.Parent.Core.Config)
local TrackModel = require(script.Parent.TrackModel)
local KeyframeModel = require(script.Parent.KeyframeModel)

local Engine = {}
Engine.Name = "Engine"

-- ------------------------------------------------------------------ state

Engine.Playhead = 0
Engine.Length = Config.DEFAULT_LENGTH
Engine.Fps = Config.DEFAULT_FPS
Engine.Loop = false
Engine.Speed = 1
Engine.Snap = true
Engine.Playing = false
Engine.Markers = {}
Engine.Selected = {} -- { {TrackId=, KeyId=} }

Engine.Undo = UndoStack.new("Timeline")

-- ------------------------------------------------------------------ signals

Engine.PlayheadChanged = Signal.new()
Engine.PlayingChanged = Signal.new()
Engine.ProjectChanged = Signal.new()
Engine.TrackAdded = Signal.new()
Engine.TrackRemoved = Signal.new()
Engine.TrackReordered = Signal.new()
Engine.KeysChanged = Signal.new()
Engine.SelectionChanged = Signal.new()
Engine.MarkersChanged = Signal.new()
Engine.StateChanged = Signal.new()
Engine.RigsInvalidated = Signal.new()

local _maid = Maid.new("Engine")
local _tracks = {} -- ordered array
local _appliers = {} -- [name] = fn(time, mode)
local _heartbeat = nil
local _lastTick = 0
local _projectName = "Untitled Cutscene"
local _services = nil

-- ============================================================== lifecycle

function Engine.Init(pluginRef, services)
        _services = services
end

function Engine.Start()
        -- Nothing to connect until Play() — playback owns its own heartbeat.
end

function Engine.Destroy()
        Engine:Pause()
        _maid:Clean()
        for _, track in ipairs(_tracks) do
                track:Destroy()
        end
        table.clear(_tracks)
        for name, fn in pairs(_appliers) do
                _ = fn
                _appliers[name] = nil
        end
        Engine:_destroySignals()
end

function Engine._destroySignals()
        Engine.PlayheadChanged:Destroy()
        Engine.PlayingChanged:Destroy()
        Engine.ProjectChanged:Destroy()
        Engine.TrackAdded:Destroy()
        Engine.TrackRemoved:Destroy()
        Engine.TrackReordered:Destroy()
        Engine.KeysChanged:Destroy()
        Engine.SelectionChanged:Destroy()
        Engine.MarkersChanged:Destroy()
        Engine.StateChanged:Destroy()
        Engine.RigsInvalidated:Destroy()
        Engine.Undo:Destroy()
end

-- ============================================================== project

function Engine:NewProject(name)
        self:Pause()
        for _, track in ipairs(_tracks) do
                track:Destroy()
        end
        table.clear(_tracks)
        table.clear(self.Markers)
        self:ClearSelection()

        _projectName = name or "Untitled Cutscene"
        self.Playhead = 0
        self.Length = Config.DEFAULT_LENGTH
        self.Fps = Config.DEFAULT_FPS
        self.Loop = false
        self.Speed = 1

        self.Undo:Clear()
        self.ProjectChanged:Fire()
        self.StateChanged:Fire()
        self.MarkersChanged:Fire()
        -- Clear any residue the old project left in the world.
        if _services.Rigs then
                _services.Rigs:ResetAllBindPoses()
        end
        if _services.Audio then
                _services.Audio:StopAll()
        end
end

function Engine:GetProjectName()
        return _projectName
end

function Engine:SerializeProject()
        local tracks = {}
        for _, track in ipairs(_tracks) do
                table.insert(tracks, track:Serialize())
        end
        local markers = {}
        for _, marker in ipairs(self.Markers) do
                table.insert(markers, { Time = marker.Time, Name = marker.Name })
        end
        return {
                Name = _projectName,
                Version = 1,
                Length = self.Length,
                Fps = self.Fps,
                Loop = self.Loop,
                Speed = self.Speed,
                Markers = markers,
                Tracks = tracks,
        }
end

function Engine:LoadProject(tbl)
        if type(tbl) ~= "table" then
                return false, "Project payload is not a table"
        end

        self:Pause()
        for _, track in ipairs(_tracks) do
                track:Destroy()
        end
        table.clear(_tracks)

        _projectName = tbl.Name or "Imported Cutscene"
        self.Length = math.clamp(tonumber(tbl.Length) or Config.DEFAULT_LENGTH, Config.MIN_LENGTH, Config.MAX_LENGTH)
        self.Fps = math.clamp(math.floor(tonumber(tbl.Fps) or Config.DEFAULT_FPS), 1, 240)
        self.Loop = tbl.Loop == true
        -- Clamp like SetSpeed does: a corrupt project file must not park the
        -- playback clock at 0 (or negative) speed.
        self.Speed = math.clamp(tonumber(tbl.Speed) or 1, 0.05, 16)
        self.Playhead = 0

        table.clear(self.Markers)
        if type(tbl.Markers) == "table" then
                for _, marker in ipairs(tbl.Markers) do
                        table.insert(self.Markers, { Time = marker.Time or 0, Name = marker.Name or "marker" })
                end
        end
        table.sort(self.Markers, function(a, b)
                return a.Time < b.Time
        end)

        if type(tbl.Tracks) == "table" then
                for _, trackTbl in ipairs(tbl.Tracks) do
                        local ok, track = pcall(TrackModel.Deserialize, trackTbl)
                        if ok and track ~= nil then
                                table.insert(_tracks, track)
                        else
                                warn("[ExpAnimator Studio] Skipped invalid track in project: " .. tostring(ok and "" or track))
                        end
                end
        end

        self:ClearSelection()
        self.Undo:Clear()
        self.ProjectChanged:Fire()
        self.StateChanged:Fire()
        self.MarkersChanged:Fire()
        return true, _projectName
end

-- ================================================================ tracks

function Engine:AddTrack(track)
        if track == nil then
                return nil
        end
        if self:FindTrack(function(t)
                return t == track
        end) ~= nil then
                return track
        end
        table.insert(_tracks, track)
        self.TrackAdded:Fire(track)
        return track
end

function Engine:RemoveTrack(track)
        local index = Util.IndexOf(_tracks, track)
        if index == nil then
                return false
        end
        table.remove(_tracks, index)
        self.TrackRemoved:Fire(track)
        -- Drop selection entries pointing into the removed track.
        local dirty = false
        for i = #self.Selected, 1, -1 do
                if self.Selected[i].TrackId == track.Id then
                        table.remove(self.Selected, i)
                        dirty = true
                end
        end
        if dirty then
                self.SelectionChanged:Fire()
        end
        return true
end

function Engine:GetTracks()
        return table.clone(_tracks)
end

function Engine:GetTracksOfKind(kind)
        local out = {}
        for _, track in ipairs(_tracks) do
                if track.Kind == kind then
                        table.insert(out, track)
                end
        end
        return out
end

function Engine:TrackById(id)
        for _, track in ipairs(_tracks) do
                if track.Id == id then
                        return track
                end
        end
        return nil
end

function Engine:FindTrack(pred)
        for _, track in ipairs(_tracks) do
                if pred(track) then
                        return track
                end
        end
        return nil
end

--- Match on identity: Kind + TargetPath + Property (+ RigTarget for rigs).
function Engine:EnsureTrack(props)
        local kind = props.Kind
        local targetPath = props.TargetPath
        local property = props.Property
        local rigTarget = props.RigTarget

        for _, track in ipairs(_tracks) do
                if track.Kind == kind
                        and track.TargetPath == targetPath
                        and track.Property == property
                        and track.RigTarget == rigTarget then
                        return track
                end
        end

        local track = TrackModel.new(props)
        self:AddTrack(track)
        return track
end

function Engine:ClearTracksForRig(rigId)
        for i = #_tracks, 1, -1 do
                local track = _tracks[i]
                if (track.Kind == "Motor" or track.Kind == "Bone") and track.RigId == rigId then
                        self:RemoveTrack(track)
                        track:Destroy()
                end
        end
end

function Engine:ClearTracksForTarget(path)
        for i = #_tracks, 1, -1 do
                local track = _tracks[i]
                if track.TargetPath == path then
                        self:RemoveTrack(track)
                        track:Destroy()
                end
        end
end

--- RigController calls this after binding: re-link stale RigIds on tracks
--- whose TargetPath matches the newly bound rig model.
function Engine:LinkTracksForRig(rigId, model)
        if model == nil then
                return
        end
        local modelPath = Util.PathOf(model)
        for _, track in ipairs(_tracks) do
                if (track.Kind == "Motor" or track.Kind == "Bone") and track.TargetPath == modelPath then
                        track.RigId = rigId
                end
        end
end

function Engine:ClearTracksForRigByModelPath(model)
        if model == nil then
                return
        end
        self:ClearTracksForTarget(Util.PathOf(model))
end

--- UI track list grouping: rig groups first, then camera / audio /
--- environment / events / loose properties.
function Engine:GetGroupedTracks()
        local groups = {}
        local byKey = {}

        local function ensureGroup(name, kind)
                local key = name .. "|" .. kind
                local group = byKey[key]
                if group == nil then
                        group = { Name = name, Kind = kind, Tracks = {} }
                        byKey[key] = group
                        table.insert(groups, group)
                end
                return group
        end

        if _services.Rigs then
                for _, rig in ipairs(_services.Rigs:GetRigs()) do
                        ensureGroup(rig.Name, "Rig")
                end
        end

        for _, track in ipairs(_tracks) do
                local group
                if track.Kind == "Motor" or track.Kind == "Bone" then
                        -- GetRig is dot-defined on RigController; a colon call
                        -- here would shift args and always yield nil.
                        local rig = _services.Rigs and _services.Rigs.GetRig(track.RigId) or nil
                        if rig ~= nil then
                                group = ensureGroup(rig.Name, "Rig")
                        else
                                group = ensureGroup("PROPERTIES", "Properties")
                        end
                elseif track.Kind == "Camera" then
                        group = ensureGroup(Config.TRACK_KINDS.Camera.Label, "Camera")
                elseif track.Kind == "Audio" then
                        group = ensureGroup(Config.TRACK_KINDS.Audio.Label, "Audio")
                elseif track.Kind == "Event" then
                        group = ensureGroup(Config.TRACK_KINDS.Event.Label, "Events")
                elseif track.Kind == "Environment" then
                        group = ensureGroup(Config.TRACK_KINDS.Environment.Label, "Environment")
                elseif track.TargetPath == "game.Lighting" or track.TargetPath == "game.Lighting.Atmosphere" then
                        group = ensureGroup(Config.TRACK_KINDS.Environment.Label, "Environment")
                elseif track.TargetPath == "game.Workspace.CurrentCamera" then
                        group = ensureGroup(Config.TRACK_KINDS.Camera.Label, "Camera")
                else
                        group = ensureGroup("PROPERTIES", "Properties")
                end
                table.insert(group.Tracks, track)
        end

        return groups
end

-- =============================================================== playhead

function Engine:SetPlayhead(time)
        local t = tonumber(time) or 0
        if self.Snap and not self.Playing then
                t = Util.Snap(t, self.Fps)
        end
        t = math.clamp(t, 0, self.Length)
        if t ~= self.Playhead then
                self.Playhead = t
                self:_runAppliers(t, "Scrub")
                self.PlayheadChanged:Fire(t)
        end
end

function Engine:_runAppliers(time, mode)
        for name, fn in pairs(_appliers) do
                local ok, err = pcall(fn, time, mode)
                if not ok then
                        warn(string.format("[ExpAnimator Studio] Applier '%s' failed: %s", name, tostring(err)))
                end
        end
end

function Engine:RegisterApplier(name, fn)
        _appliers[name] = fn
end

function Engine:Play()
        if self.Playing then
                return
        end
        if #_tracks == 0 then
                warn("[ExpAnimator Studio] Nothing to play — no tracks exist yet.")
                return
        end
        if self.Playhead >= self.Length - 1e-4 then
                self.Playhead = 0
                self:_runAppliers(0, "Scrub")
                self.PlayheadChanged:Fire(0)
        end
        self.Playing = true
        _lastTick = os.clock()
        self._heartbeat = _maid:GiveTask(RunService.Heartbeat:Connect(function()
                Engine:_tick()
        end))
        self.PlayingChanged:Fire(true)
end

function Engine:_tick()
        local now = os.clock()
        local dt = now - _lastTick
        _lastTick = now

        local nextTime = self.Playhead + dt * self.Speed
        if nextTime >= self.Length then
                if self.Loop then
                        -- Modulo wrap: survives lag spikes longer than one loop.
                        nextTime = nextTime % self.Length
                else
                        self.Playhead = self.Length
                        self:_runAppliers(self.Length, "Play")
                        self.PlayheadChanged:Fire(self.Length)
                        self:Pause()
                        return
                end
        end

        self.Playhead = nextTime
        self:_runAppliers(nextTime, "Play")
        self.PlayheadChanged:Fire(nextTime)
end

function Engine:Pause()
        if not self.Playing then
                return
        end
        self.Playing = false
        if self._heartbeat ~= nil then
                self._heartbeat:Disconnect()
                self._heartbeat = nil
        end
        self.PlayingChanged:Fire(false)
end

--- Full stop sequence — rewinds, restores every pre-session snapshot
--- (Rule 6: bind poses, camera, sounds, environment).
function Engine:Stop()
        self:Pause()
        self.Playhead = 0
        self:_runAppliers(0, "Scrub")
        self.PlayheadChanged:Fire(0)

        if _services.Audio then
                _services.Audio:StopAll()
        end
        if _services.Camera then
                _services.Camera:DisablePreview()
        end
        if _services.Rigs then
                _services.Rigs:ResetAllBindPoses()
        end
        if _services.Environment then
                _services.Environment:Restore()
        end
end

function Engine:TogglePlay()
        if self.Playing then
                self:Pause()
        else
                self:Play()
        end
end

function Engine:StepFrames(n)
        local step = (n or 1) * (1 / math.max(1, self.Fps))
        self:SetPlayhead(self.Playhead + step)
end

function Engine:SetLength(t)
        self.Length = math.clamp(tonumber(t) or self.Length, Config.MIN_LENGTH, Config.MAX_LENGTH)
        if self.Playhead > self.Length then
                self:SetPlayhead(self.Length)
        end
        self.StateChanged:Fire()
end

function Engine:SetFps(n)
        local fps = math.clamp(math.floor(tonumber(n) or self.Fps), 1, 240)
        if fps ~= self.Fps then
                self.Fps = fps
                self.StateChanged:Fire()
        end
end

function Engine:SetLoop(b)
        if self.Loop ~= b then
                self.Loop = b
                self.StateChanged:Fire()
        end
end

function Engine:SetSpeed(n)
        local speed = tonumber(n) or 1
        self.Speed = math.clamp(speed, 0.05, 16)
        self.StateChanged:Fire()
end

function Engine:SetSnap(b)
        if self.Snap ~= b then
                self.Snap = b
                self.StateChanged:Fire()
        end
end

-- ================================================================ markers

function Engine:AddMarker(t, name)
        table.insert(self.Markers, { Time = Util.Snap(t or self.Playhead, self.Fps), Name = name or ("Marker " .. tostring(#self.Markers + 1)) })
        table.sort(self.Markers, function(a, b)
                return a.Time < b.Time
        end)
        self.MarkersChanged:Fire()
end

function Engine:RemoveMarker(index)
        if self.Markers[index] ~= nil then
                table.remove(self.Markers, index)
                self.MarkersChanged:Fire()
        end
end

function Engine:GetMarkers()
        return table.clone(self.Markers)
end

-- ============================================================== selection

function Engine:SelectKey(trackId, keyId, additive)
        if not additive then
                local changed = #self.Selected > 0
                table.clear(self.Selected)
                if changed then
                        self.SelectionChanged:Fire()
                end
        end
        if trackId ~= nil and keyId ~= nil then
                for _, entry in ipairs(self.Selected) do
                        if entry.TrackId == trackId and entry.KeyId == keyId then
                                return -- already selected
                        end
                end
                table.insert(self.Selected, { TrackId = trackId, KeyId = keyId })
                self.SelectionChanged:Fire()
        end
end

function Engine:ClearSelection()
        if #self.Selected > 0 then
                table.clear(self.Selected)
                self.SelectionChanged:Fire()
        end
end

function Engine:IsSelected(trackId, keyId)
        for _, entry in ipairs(self.Selected) do
                if entry.TrackId == trackId and entry.KeyId == keyId then
                        return true
                end
        end
        return false
end

function Engine:GetSelectedKeys()
        local out = {}
        for _, entry in ipairs(self.Selected) do
                local track = self:TrackById(entry.TrackId)
                if track ~= nil then
                        for _, key in ipairs(track:GetKeys()) do
                                if key.Id == entry.KeyId then
                                        table.insert(out, { Track = track, Key = key })
                                        break
                                end
                        end
                end
        end
        return out
end

function Engine:ToggleSelectRange(track, t0, t1)
        for _, key in ipairs(track:KeysInWindow(math.min(t0, t1), math.max(t0, t1))) do
                if not self:IsSelected(track.Id, key.Id) then
                        table.insert(self.Selected, { TrackId = track.Id, KeyId = key.Id })
                end
        end
        self.SelectionChanged:Fire()
end

-- ================================================== undo-aware key ops
-- Every op below skips pushing while Undo.Busy (replay safety).

local function pushUndo(command)
        if not Engine.Undo.Busy then
                Engine.Undo:Push(command)
        end
end

local function fireKeysChanged(track)
        Engine.KeysChanged:Fire(track)
end

function Engine:AddKeyWithUndo(track, time, value, overrides)
        if track == nil then
                return nil
        end
        if self.Snap then
                time = Util.Snap(time, self.Fps)
        end
        time = math.clamp(time, 0, self.Length)

        local existing = track:KeyAt(time)
        local serializedOld = existing ~= nil and existing:Serialize() or nil

        local key = track:AddKey(time, value, overrides)
        -- Identity tracker: RemoveKey/AddKey cycles recreate the key object,
        -- so undo must always target the LIVE object, not the first one.
        local cmdKey = key

        pushUndo({
                Name = "Add Key — " .. track.Name,
                Undo = function()
                        if serializedOld ~= nil then
                                track:AddKey(serializedOld.Time, KeyframeModel.DeserializeValue(serializedOld.Value), serializedOld)
                        else
                                track:RemoveKey(cmdKey)
                        end
                        fireKeysChanged(track)
                end,
                Redo = function()
                        cmdKey = track:AddKey(time, value, overrides)
                        fireKeysChanged(track)
                end,
        })
        fireKeysChanged(track)
        return key
end

--- "K" action: stamp every enabled animatable track at the playhead with the
--- currently applied state (viewport is the source of truth).
function Engine:AddKeyAllWithUndo()
        local playhead = self.Playhead
        local stamped = 0

        -- Pre-capture the PRIOR state of each stampable track so undo restores
        -- exactly what was there before (a pre-existing key must be updated
        -- back to its old value on undo, never deleted).
        local entries = {}
        for _, track in ipairs(_tracks) do
                if track.Enabled then
                        local meta = Config.TRACK_KINDS[track.Kind]
                        if meta ~= nil and meta.Animatable then
                                local prior = track:KeyAt(playhead)
                                table.insert(entries, {
                                        Track = track,
                                        PriorSerialized = prior ~= nil and prior:Serialize() or nil,
                                        NewKey = nil,
                                        Value = nil,
                                })
                        end
                end
        end

        for _, entry in ipairs(entries) do
                local value = Engine:_captureTrackValue(entry.Track, playhead)
                entry.Value = value
                if value ~= nil then
                        entry.NewKey = entry.Track:AddKey(playhead, value, {
                                EasingStyle = Config.DEFAULT_EASING_STYLE,
                                EasingDirection = Config.DEFAULT_EASING_DIRECTION,
                        })
                        stamped += 1
                        fireKeysChanged(entry.Track)
                end
        end

        pushUndo({
                Name = "Add Keys To All Tracks",
                Undo = function()
                        for _, entry in ipairs(entries) do
                                if entry.PriorSerialized ~= nil then
                                        entry.Track:AddKey(
                                                entry.PriorSerialized.Time,
                                                KeyframeModel.DeserializeValue(entry.PriorSerialized.Value),
                                                entry.PriorSerialized
                                        )
                                elseif entry.NewKey ~= nil then
                                        entry.Track:RemoveKey(entry.NewKey)
                                        entry.NewKey = nil
                                end
                                fireKeysChanged(entry.Track)
                        end
                end,
                Redo = function()
                        -- Replay the CAPTURED values: the live viewport state may
                        -- have drifted between undo and redo, so re-capturing would
                        -- stamp something the user never asked for.
                        for _, entry in ipairs(entries) do
                                if entry.Value ~= nil then
                                        entry.NewKey = entry.Track:AddKey(playhead, entry.Value, {
                                                EasingStyle = Config.DEFAULT_EASING_STYLE,
                                                EasingDirection = Config.DEFAULT_EASING_DIRECTION,
                                        })
                                        fireKeysChanged(entry.Track)
                                end
                        end
                end,
        })
        return stamped
end

--- Read the live world value for a track (used by "K" stamping).
function Engine:_captureTrackValue(track, time)
        local kind = track.Kind
        if kind == "Motor" or kind == "Bone" then
                if _services.Rigs == nil then
                        return nil
                end
                local pose = _services.Rigs.GetCurrentPose(track.RigId)
                if pose == nil then
                        return nil
                end
                local prefix = kind == "Motor" and "M:" or "B:"
                return pose[prefix .. track.RigTarget]
        elseif kind == "Part" then
                local part = Util.GetInstance(track.TargetPath)
                if part ~= nil and part:IsA("BasePart") then
                        return part.CFrame
                end
        elseif kind == "Camera" then
                local camera = workspace.CurrentCamera
                if camera ~= nil then
                        return camera.CFrame
                end
        elseif kind == "Number" then
                local inst = Util.GetInstance(track.TargetPath)
                if inst ~= nil then
                        local ok, v = pcall(function()
                                return inst[track.Property]
                        end)
                        if ok and type(v) == "number" then
                                return v
                        end
                end
        elseif kind == "Color" then
                local inst = Util.GetInstance(track.TargetPath)
                if inst ~= nil then
                        local ok, v = pcall(function()
                                return inst[track.Property]
                        end)
                        if ok and typeof(v) == "Color3" then
                                return v
                        end
                end
        elseif kind == "Environment" then
                -- Number-typed environment properties ride Kind "Environment"
                -- (see EnvironmentController:CreatePropertyTrack); capture them
                -- like Number tracks so "K" stamps the live world value.
                local inst = Util.GetInstance(track.TargetPath)
                if inst ~= nil then
                        local ok, v = pcall(function()
                                return inst[track.Property]
                        end)
                        if ok and type(v) == "number" then
                                return v
                        end
                end
        end
        return nil
end

local function findOwnerTrack(key)
        for _, track in ipairs(_tracks) do
                for _, candidate in ipairs(track._keys) do
                        if candidate == key then
                                return track
                        end
                end
        end
        return nil
end

function Engine:DeleteSelectedWithUndo()
        local selected = self:GetSelectedKeys()
        if #selected == 0 then
                return 0
        end

        local snapshot = {}
        for _, item in ipairs(selected) do
                table.insert(snapshot, {
                        Track = item.Track,
                        Serialized = item.Key:Serialize(),
                })
        end

        for _, item in ipairs(snapshot) do
                for _, key in ipairs(item.Track:GetKeys()) do
                        if key.Id == item.Serialized.Id then
                                item.Track:RemoveKey(key)
                                break
                        end
                end
                fireKeysChanged(item.Track)
        end

        pushUndo({
                Name = "Delete Keys",
                Undo = function()
                        for _, item in ipairs(snapshot) do
                                item.Track:AddKey(item.Serialized.Time, KeyframeModel.DeserializeValue(item.Serialized.Value), item.Serialized)
                                fireKeysChanged(item.Track)
                        end
                end,
                Redo = function()
                        for _, item in ipairs(snapshot) do
                                for _, key in ipairs(item.Track:GetKeys()) do
                                        if key.Id == item.Serialized.Id then
                                                item.Track:RemoveKey(key)
                                                break
                                        end
                                end
                                fireKeysChanged(item.Track)
                        end
                end,
        })

        self:ClearSelection()
        return #snapshot
end

function Engine:DuplicateSelectedWithUndo(offset)
        offset = offset or (1 / math.max(1, self.Fps))
        local selected = self:GetSelectedKeys()
        if #selected == 0 then
                return 0
        end

        local created = {}
        for _, item in ipairs(selected) do
                local copy = item.Key:Clone()
                local newTime = math.clamp(item.Key.Time + offset, 0, self.Length)
                copy.Time = newTime
                local newKey = item.Track:AddKey(newTime, copy.Value, {
                        Interpolation = copy.Interpolation,
                        EasingStyle = copy.EasingStyle,
                        EasingDirection = copy.EasingDirection,
                        Data = copy.Data,
                })
                table.insert(created, { Track = item.Track, Key = newKey })
        end

        pushUndo({
                Name = "Duplicate Keys",
                Undo = function()
                        for _, entry in ipairs(created) do
                                entry.Track:RemoveKey(entry.Key)
                                fireKeysChanged(entry.Track)
                        end
                end,
                Redo = function()
                        for _, entry in ipairs(created) do
                                -- Re-adds create a NEW key object; keep the entry
                                -- pointing at the live one so the next Undo works.
                                entry.Key = entry.Track:AddKey(entry.Key.Time, entry.Key.Value, entry.Key)
                                fireKeysChanged(entry.Track)
                        end
                end,
        })

        for _, entry in ipairs(created) do
                table.insert(self.Selected, { TrackId = entry.Track.Id, KeyId = entry.Key.Id })
        end
        self.SelectionChanged:Fire()
        return #created
end

--- Multi-select drag: shift every selected key by deltaTime (clamped), then
--- push ONE coalesced command so a whole drag gesture is a single undo.
function Engine:MoveSelectedKeysWithUndo(deltaTime)
        local selected = self:GetSelectedKeys()
        if #selected == 0 or deltaTime == 0 then
                return false
        end

        -- Clamp the delta so no key leaves the timeline.
        local minDelta, maxDelta = -math.huge, math.huge
        for _, item in ipairs(selected) do
                minDelta = math.max(minDelta, -item.Key.Time)
                maxDelta = math.min(maxDelta, self.Length - item.Key.Time)
        end
        deltaTime = math.clamp(deltaTime, minDelta, maxDelta)
        if deltaTime == 0 then
                return false
        end

        local snapshot = {}
        for _, item in ipairs(selected) do
                table.insert(snapshot, { Track = item.Track, Key = item.Key, OldTime = item.Key.Time })
        end
        for _, item in ipairs(snapshot) do
                item.Track:MoveKey(item.Key, item.OldTime + deltaTime)
        end
        for _, item in ipairs(snapshot) do
                fireKeysChanged(item.Track)
        end

        pushUndo({
                Name = "Move Keys",
                Tag = "move-selected",
                Undo = function()
                        for _, item in ipairs(snapshot) do
                                item.Track:MoveKey(item.Key, item.OldTime)
                                fireKeysChanged(item.Track)
                        end
                end,
                Redo = function()
                        for _, item in ipairs(snapshot) do
                                item.Track:MoveKey(item.Key, item.OldTime + deltaTime)
                                fireKeysChanged(item.Track)
                        end
                end,
        })
        return true
end

function Engine:SetKeyValueWithUndo(key, value)
        if key == nil then
                return
        end
        local oldValue = key.Value
        key:SetValue(value)
        pushUndo({
                Name = "Edit Key Value",
                Undo = function()
                        key:SetValue(oldValue)
                end,
                Redo = function()
                        key:SetValue(value)
                end,
        })
end

function Engine:SetKeyTimeWithUndo(key, newTime)
        if key == nil then
                return
        end
        local track = findOwnerTrack(key)
        if track == nil then
                return
        end
        if self.Snap then
                newTime = Util.Snap(newTime, self.Fps)
        end
        newTime = math.clamp(newTime, 0, self.Length)

        local oldValue = key.Time
        key.Time = newTime
        track:MoveKey(key, newTime)
        fireKeysChanged(track)
        pushUndo({
                Name = "Move Key Time",
                Undo = function()
                        track:MoveKey(key, oldValue)
                        fireKeysChanged(track)
                end,
                Redo = function()
                        track:MoveKey(key, newTime)
                        fireKeysChanged(track)
                end,
        })
end

function Engine:SetKeyEasingWithUndo(key, style, dir)
        if key == nil then
                return
        end
        local oldStyle, oldDir = key.EasingStyle, key.EasingDirection
        key:SetEasing(style, dir)
        pushUndo({
                Name = "Edit Key Easing",
                Undo = function()
                        key:SetEasing(oldStyle, oldDir)
                end,
                Redo = function()
                        key:SetEasing(style, dir)
                end,
        })
end

function Engine:SetKeyInterpolationWithUndo(key, mode)
        if key == nil then
                return
        end
        local old = key.Interpolation
        key:SetInterpolation(mode)
        pushUndo({
                Name = "Edit Key Interpolation",
                Undo = function()
                        key:SetInterpolation(old)
                end,
                Redo = function()
                        key:SetInterpolation(mode)
                end,
        })
end

function Engine:SetKeyBezierWithUndo(key, inV2, outV2)
        if key == nil then
                return
        end
        local oldIn, oldOut = key.BezierIn, key.BezierOut
        key:SetBezier(inV2, outV2)
        pushUndo({
                Name = "Edit Key Tangents",
                Tag = "tangent-drag-" .. key.Id,
                Undo = function()
                        key:SetBezier(oldIn, oldOut)
                end,
                Redo = function()
                        key:SetBezier(inV2, outV2)
                end,
        })
end

--- Remove one track with undo (used by track context menus).
function Engine:RemoveTrackWithUndo(track)
        if track == nil or Util.IndexOf(_tracks, track) == nil then
                return false
        end
        local serialized = track:Serialize()
        local index = Util.IndexOf(_tracks, track)
        local removedId = track.Id
        self:RemoveTrack(track)
        track:Destroy()
        pushUndo({
                Name = "Remove Track",
                Undo = function()
                        local restored = TrackModel.new(serialized)
                        restored.Id = removedId -- keep identity stable across the undo cycle
                        table.insert(_tracks, math.min(index, #_tracks + 1), restored)
                        Engine.TrackAdded:Fire(restored)
                end,
                Redo = function()
                        -- Match by Id, not by index: the user may have reordered
                        -- tracks between the undo and the redo.
                        local current = Engine:TrackById(removedId)
                        if current ~= nil then
                                Engine:RemoveTrack(current)
                                current:Destroy()
                        end
                end,
        })
        return true
end

function Engine:ClearTrackKeysWithUndo(track)
        if track == nil or track:KeyCount() == 0 then
                return false
        end
        local serializedKeys = {}
        for _, key in ipairs(track:GetKeys()) do
                table.insert(serializedKeys, key:Serialize())
        end
        for _, key in ipairs(track:GetKeys()) do
                track:RemoveKey(key)
        end
        fireKeysChanged(track)
        pushUndo({
                Name = "Clear Track",
                Undo = function()
                        for _, s in ipairs(serializedKeys) do
                                track:AddKey(s.Time, KeyframeModel.DeserializeValue(s.Value), s)
                        end
                        fireKeysChanged(track)
                end,
                Redo = function()
                        for _, key in ipairs(track:GetKeys()) do
                                track:RemoveKey(key)
                        end
                        fireKeysChanged(track)
                end,
        })
        return true
end

return Engine
