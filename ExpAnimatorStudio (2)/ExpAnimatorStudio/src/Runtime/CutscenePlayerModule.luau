--[[
    ExpAnimator Studio — CutscenePlayerModule (Runtime)
    ------------------------------------------------------------------
    Standalone cutscene playback for real games: sequenced camera shots,
    audio cues, environment property tracks and timeline events. ZERO
    plugin dependencies and ZERO module requires — the signal class,
    easing subset and config decoders are implemented locally on purpose
    (Section 1, Rule 3 runtime side). Rig tracks drive Motor6D.Transform
    only (never C0 at runtime) and every animated channel is restored on
    Stop/Destroy.
    License: MIT (see repository root)
]]

local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")

local M = {}
M.__index = M

-- ================================================================== signal

--- Minimal observer signal. Intentionally local: the shipped game never
--- contains the ExpAnimator Core sources, so this module brings its own.
local Signal = {}
Signal.__index = Signal

function Signal.new()
    return setmetatable({ _handlers = {} }, Signal)
end

function Signal:Connect(fn)
    local handler = { fn = fn, connected = true }
    table.insert(self._handlers, handler)
    return { Connected = true, Disconnect = function() handler.connected = false end }
end

function Signal:Fire(...)
    for _, handler in ipairs(self._handlers) do
        if handler.connected then
            -- protected: one broken listener must never kill the frame loop
            local ok, err = pcall(handler.fn, ...)
            if not ok then
                warn("[ExpAnimator] Cutscene signal handler error: " .. tostring(err))
            end
        end
    end
end

function Signal:DisconnectAll()
    table.clear(self._handlers)
end

-- ================================================================== easing

--- Small easing subset duplicated from EasingLibrary — intentional, this
--- file must run with zero dependencies (see INTERFACES §9).
local EASING_FUNCTIONS = {
    Linear = function(t) return t end,
    -- Editor "Constant" interpolation arrives as style "Stepped" (see
    -- CutsceneSerializer): hold the left value until the segment ends.
    Stepped = function(t) return 0 end,
    Smooth = function(t) return t * t * (3 - 2 * t) end,
    Sine = function(t) return 1 - math.cos(t * math.pi * 0.5) end,
    Quad = function(t) return t * t end,
    Cubic = function(t) return t * t * t end,
}

--- CutsceneSerializer emits easing as the frozen §7 named layout
--- e = {style =, dir =}; hand-authored configs may use array form
--- e = {style, dir}. Both shapes resolve through this helper.
local function easingArgs(easing)
    easing = (type(easing) == "table") and easing or {}
    local style = (type(easing.style) == "string" and easing.style)
        or (type(easing[1]) == "string" and easing[1])
    local dir = (type(easing.dir) == "string" and easing.dir)
        or (type(easing[2]) == "string" and easing[2])
    return style, dir
end

local function easeValue(style, direction, t)
    if t <= 0 then
        return 0
    elseif t >= 1 then
        return 1
    end
    local fn = EASING_FUNCTIONS[style]
    if fn == nil then
        return t
    end
    if direction == "In" then
        return fn(t)
    elseif direction == "Out" then
        return 1 - fn(1 - t)
    elseif t <= 0.5 then
        return fn(t * 2) * 0.5
    end
    return 1 - fn(2 - t * 2) * 0.5
end

-- ================================================================ decoders

--- Mirrors Data/CutsceneSerializer EncodeCFrame layout {px,py,pz,rx,ry,rz}
--- (radians, FromEulerAnglesYXZ). Tolerates already-decoded CFrames.
local function decodeCFrame(value)
    if typeof(value) == "CFrame" then
        return value
    end
    if type(value) ~= "table" then
        return CFrame.identity
    end
    return CFrame.new(value.px or 0, value.py or 0, value.pz or 0)
        * CFrame.FromEulerAnglesYXZ(value.rx or 0, value.ry or 0, value.rz or 0)
end

local function decodeVector3(value)
    if typeof(value) == "Vector3" then
        return value
    end
    if type(value) ~= "table" then
        return nil
    end
    return Vector3.new(value.x or value.px or 0, value.y or value.py or 0, value.z or value.pz or 0)
end

--- Runtime-safe twin of Core/Util.GetInstance: absolute "game.X.Y" path
--- resolved name-by-name, never errors, returns nil on any miss.
local function resolvePath(path)
    if typeof(path) == "Instance" then
        return path
    end
    if type(path) ~= "string" or path == "" then
        return nil
    end
    local current = game
    for segment in string.gmatch(path, "[^.]+") do
        if current == nil then
            return nil
        end
        if not (current == game and segment == "game") then
            local ok, child = pcall(current.FindFirstChild, current, segment)
            current = (ok and child) or nil
        end
    end
    return current
end

-- ==================================================== config normalization

--- Ordered camera shots. Accepted per-shot fields (all optional except
--- CFrame): Time/StartTime, Duration/fDuration, CFrame, EndCFrame, Target,
--- TargetEnd, Fov/FOV, EndFov, EasingStyle/EasingDirection or
--- Easing = {style, dir}. Missing times produce a cumulative timeline.
local function normalizeShots(config)
    local shots = {}
    local raw = type(config.Shots) == "table" and config.Shots or nil
    if raw == nil then
        return shots
    end
    local cursor = 0
    for _, shot in ipairs(raw) do
        if type(shot) == "table" then
            local startCFrame = decodeCFrame(shot.CFrame)
            local endCFrame = (shot.EndCFrame ~= nil and decodeCFrame(shot.EndCFrame)) or startCFrame
            local target = decodeVector3(shot.Target)
            local targetEnd = (shot.TargetEnd ~= nil and decodeVector3(shot.TargetEnd)) or target
            local duration = shot.Duration or shot.fDuration or shot.duration
            if type(duration) ~= "number" or duration <= 0 then
                duration = 3
            end
            local startTime = shot.Time or shot.StartTime
            if type(startTime) ~= "number" then
                startTime = cursor
            end
            local fovStart = shot.Fov
            if type(fovStart) ~= "number" then
                fovStart = shot.FOV
            end
            local fovEnd = (type(shot.EndFov) == "number" and shot.EndFov)
                or (type(fovStart) == "number" and fovStart) or nil
            local easingStyle, easingDir = easingArgs(shot.Easing)
            shots[#shots + 1] = {
                StartTime = startTime,
                EndTime = startTime + duration,
                StartCFrame = startCFrame,
                EndCFrame = endCFrame,
                Target = target,
                TargetEnd = targetEnd,
                StartFov = (type(fovStart) == "number" and fovStart) or nil,
                EndFov = fovEnd,
                EasingStyle = easingStyle or shot.EasingStyle or "Smooth",
                EasingDirection = easingDir or shot.EasingDirection or "InOut",
            }
            cursor = startTime + duration
        end
    end
    table.sort(shots, function(a, b) return a.StartTime < b.StartTime end)
    return shots
end

--- Compact rig tracks (Motor/Bone) pre-decoded into sortable key lists.
--- Key layout mirrors CutsceneSerializer: {t, v, e = {style, dir}}.
local function normalizeTracks(config)
    local tracks = {}
    local raw = type(config.Tracks) == "table" and config.Tracks or nil
    if raw == nil then
        return tracks
    end
    for _, track in ipairs(raw) do
        if type(track) == "table" and (track.Kind == "Motor" or track.Kind == "Bone") then
            local decoded = { Kind = track.Kind, RigTarget = track.RigTarget, Keys = {} }
            for _, key in ipairs(type(track.Keys) == "table" and track.Keys or {}) do
                if type(key) == "table" and type(key.t) == "number" then
                    local easingStyle, easingDir = easingArgs(key.e)
                    decoded.Keys[#decoded.Keys + 1] = {
                        Time = key.t,
                        Value = decodeCFrame(key.v),
                        Style = easingStyle or "Linear",
                        Dir = easingDir or "Out",
                    }
                end
            end
            table.sort(decoded.Keys, function(a, b) return a.Time < b.Time end)
            if #decoded.Keys > 0 then
                tracks[#tracks + 1] = decoded
            end
        end
    end
    return tracks
end

--- Shared key sampler for rig tracks and keyed environment properties.
local function sampleKeys(keys, time)
    local count = #keys
    if count == 0 then
        return nil
    end
    if time <= keys[1].Time then
        return keys[1].Value
    end
    if time >= keys[count].Time then
        return keys[count].Value
    end
    for index = 1, count - 1 do
        local a, b = keys[index], keys[index + 1]
        if time >= a.Time and time <= b.Time then
            local span = b.Time - a.Time
            local alpha = (span > 1e-6) and ((time - a.Time) / span) or 1
            local eased = easeValue(a.Style, a.Dir, alpha)
            if typeof(a.Value) == "CFrame" and typeof(b.Value) == "CFrame" then
                return a.Value:Lerp(b.Value, eased)
            elseif type(a.Value) == "number" and type(b.Value) == "number" then
                return a.Value + (b.Value - a.Value) * eased
            elseif type(a.Value) == "table" and type(b.Value) == "table"
                and type(a.Value.r) == "number" and type(b.Value.r) == "number" then
                -- {r,g,b} Color channels (environment color tracks) — without
                -- this lerp the runtime would snap colors between keys.
                return {
                    r = a.Value.r + (b.Value.r - a.Value.r) * eased,
                    g = a.Value.g + (b.Value.g - a.Value.g) * eased,
                    b = a.Value.b + (b.Value.b - a.Value.b) * eased,
                }
            end
            return a.Value
        end
    end
    return keys[count].Value
end

local function normalizeCues(config)
    local cues = {}
    for index, cue in ipairs(type(config.Audio) == "table" and config.Audio or {}) do
        if type(cue) == "table" and type(cue.SoundId) == "string" and cue.SoundId ~= "" then
            cues[#cues + 1] = {
                SoundId = cue.SoundId,
                Time = (type(cue.Time) == "number" and cue.Time) or 0,
                Volume = (type(cue.Volume) == "number" and cue.Volume) or 1,
                Speed = (type(cue.Speed) == "number" and cue.Speed) or 1,
                Loop = cue.Loop == true,
                Offset = (type(cue.Offset) == "number" and cue.Offset) or 0,
                Length = (type(cue.Length) == "number" and cue.Length) or 0,
            }
        end
    end
    return cues
end

--- Events and Markers share the MarkerHit payload (name, time).
local function normalizeEvents(config)
    local events = {}
    local groups = { config.Events, config.Markers }
    for _, group in ipairs(groups) do
        for _, event in ipairs(type(group) == "table" and group or {}) do
            local time = event and (event.t or event.Time)
            local name = event and (event.name or event.Name)
            if type(time) == "number" and type(name) == "string" then
                events[#events + 1] = { Time = time, Name = name }
            end
        end
    end
    table.sort(events, function(a, b) return a.Time < b.Time end)
    return events
end

--- Environment entries: {Path, Property, Type, Value?} static snapshot, or
--- Keys = {{t, v}} for a keyed property over time.
local function normalizeEnvironment(config)
    local entries = {}
    local raw = type(config.Environment) == "table" and config.Environment or nil
    if raw == nil then
        return entries
    end
    for _, entry in ipairs(raw) do
        if type(entry) == "table" and type(entry.Path) == "string" and type(entry.Property) == "string" then
            local normalized = {
                Path = entry.Path,
                Property = entry.Property,
                Type = entry.Type or "Number",
                Value = entry.Value,
                Keys = {},
            }
            for _, key in ipairs(type(entry.Keys) == "table" and entry.Keys or {}) do
                if type(key) == "table" and type(key.t) == "number" then
                    local item = { Time = key.t, Value = key.v, Style = "Smooth", Dir = "InOut" }
                    normalized.Keys[#normalized.Keys + 1] = item
                end
            end
            table.sort(normalized.Keys, function(a, b) return a.Time < b.Time end)
            entries[#entries + 1] = normalized
        end
    end
    return entries
end

local function computeLength(config, shots, tracks, cues, events)
    local length = (type(config.Length) == "number" and config.Length) or 0
    for _, shot in ipairs(shots) do
        length = math.max(length, shot.EndTime)
    end
    for _, track in ipairs(tracks) do
        length = math.max(length, track.Keys[#track.Keys].Time)
    end
    for _, cue in ipairs(cues) do
        length = math.max(length, cue.Time + cue.Length)
    end
    for _, event in ipairs(events) do
        length = math.max(length, event.Time)
    end
    return length
end

-- =================================================================== player

--- CutscenePlayer.new(cutsceneData, options?)
--- options: { RigRoot = Instance?, SkipAudio = bool?, SkipCamera = bool?,
---            CameraOnly = bool?, Workspace = Instance?, Camera = Camera? }
function M.new(config, options)
    config = (type(config) == "table" and config) or {}
    options = (type(options) == "table" and options) or {}

    local self = setmetatable({}, M)

    self._config = config
    self._shots = normalizeShots(config)
    self._tracks = normalizeTracks(config)
    self._cues = normalizeCues(config)
    self._events = normalizeEvents(config)
    self._envEntries = normalizeEnvironment(config)
    self._length = computeLength(config, self._shots, self._tracks, self._cues, self._events)
    self._loop = config.Loop == true

    -- Finished is an alias of Ended, kept for template readability
    self.Finished = Signal.new()
    self.Ended = Signal.new()
    self.Progress = Signal.new()
    self.TimeChanged = Signal.new()
    self.MarkerHit = Signal.new()

    self._workspace = options.Workspace
    self._cameraOverride = options.Camera
    self._rigRoot = options.RigRoot
    self._skipAudio = options.SkipAudio == true
    -- SkipCameraRestore is the native name; SkipCamera is the §9 alias.
    self._skipCameraRestore = options.SkipCameraRestore == true or options.SkipCamera == true
    self._cameraOnly = options.CameraOnly == true

    self._time = 0
    self._playing = false
    self._paused = false
    self._activeSession = false
    self._heartbeat = nil
    self._cameraSnapshot = nil
    self._cameraWarned = false
    self._audioFolder = nil
    self._cueStates = {}
    self._envSnapshot = {}
    self._motors = {}
    self._bones = {}
    self._firedEvents = {}
    self._destroyed = false

    return self
end

-- ---------------------------------------------------------- camera plumbing

function M:_getCamera()
    if self._cameraOverride ~= nil and self._cameraOverride.Parent ~= nil then
        return self._cameraOverride
    end
    local ws = self._workspace
    if ws == nil or ws.Parent == nil then
        ws = workspace
    end
    local ok, camera = pcall(function() return ws.CurrentCamera end)
    return (ok and camera) or nil
end

--- Snapshot captured EXACTLY ONCE per session: repeat Play calls always
--- pass through a full teardown first, so it is never overwritten.
function M:_captureCameraSnapshot(camera)
    local okType, cameraType = pcall(function() return camera.CameraType end)
    local okCf, cframe = pcall(function() return camera.CFrame end)
    local okFov, fov = pcall(function() return camera.FieldOfView end)
    return {
        CameraType = (okType and cameraType) or Enum.CameraType.Custom,
        CFrame = (okCf and cframe) or CFrame.identity,
        FieldOfView = (okFov and fov) or 70,
    }
end

function M:_restoreCamera()
    if self._skipCameraRestore or self._cameraSnapshot == nil then return end
    local camera = self:_getCamera()
    if camera == nil then return end
    local snapshot = self._cameraSnapshot
    pcall(function()
        camera.CameraType = snapshot.CameraType
        camera.CFrame = snapshot.CFrame
        camera.FieldOfView = snapshot.FieldOfView
    end)
end

function M:_applyShotCamera(time)
    local camera = self:_getCamera()
    if camera == nil then
        if not self._cameraWarned then
            self._cameraWarned = true
            warn("[ExpAnimator] CutscenePlayer: no CurrentCamera available — camera playback skipped")
        end
        return
    end
    if #self._shots == 0 then return end
    local shot = nil
    for _, candidate in ipairs(self._shots) do
        if time >= candidate.StartTime and time <= candidate.EndTime then
            shot = candidate
        end
    end
    if shot == nil then
        -- before the first / after the last shot: clamp to the nearest pose
        shot = (time < self._shots[1].StartTime) and self._shots[1] or self._shots[#self._shots]
    end

    local span = shot.EndTime - shot.StartTime
    local alpha = (span > 1e-6) and ((time - shot.StartTime) / span) or 0
    alpha = easeValue(shot.EasingStyle, shot.EasingDirection, alpha)

    local pose = shot.StartCFrame:Lerp(shot.EndCFrame, alpha)
    local target = shot.Target
    if target ~= nil and shot.TargetEnd ~= nil then
        target = shot.Target:Lerp(shot.TargetEnd, alpha)
    end
    if target ~= nil and (target - pose.Position).Magnitude > 1e-3 then
        pose = CFrame.lookAt(pose.Position, target)
    end

    pcall(function()
        camera.CFrame = pose
        if shot.StartFov ~= nil then
            local fov = shot.StartFov
            if shot.EndFov ~= nil and shot.EndFov ~= shot.StartFov then
                fov = shot.StartFov + (shot.EndFov - shot.StartFov) * alpha
            end
            camera.FieldOfView = fov
        end
    end)
end

-- ---------------------------------------------------------- audio plumbing

function M:_createAudioFolder()
    if self._audioFolder ~= nil and self._audioFolder.Parent ~= nil then
        return self._audioFolder
    end
    local host = self._workspace
    if host == nil or host.Parent == nil then
        host = SoundService
    end
    local folder = Instance.new("Folder")
    folder.Name = "ExpAnimator_CutsceneAudio"
    folder.Parent = host
    self._audioFolder = folder
    return folder
end

function M:_createSound(cue)
    local sound = Instance.new("Sound")
    sound.Name = "ExpCutscene_" .. cue.SoundId
    sound.SoundId = cue.SoundId
    sound.Volume = cue.Volume
    sound.PlaybackSpeed = cue.Speed
    sound.Looped = cue.Loop
    sound.Parent = self:_createAudioFolder()
    return sound
end

function M:_resetAudioCues()
    for _, state in ipairs(self._cueStates) do
        if state.Sound ~= nil then
            pcall(function()
                state.Sound:Stop()
                state.Sound:Destroy()
            end)
            state.Sound = nil
        end
    end
end

--- Cue scheduling is driven by the playhead so Pause, Resume and Seek all
--- stay consistent: a reached cue plays from its offset within the cue; a
--- cue the playhead moved back before gets reset.
function M:_updateAudio(time)
    if self._skipAudio then return end
    for index, cue in ipairs(self._cues) do
        local state = self._cueStates[index]
        if state == nil then
            state = { Sound = nil }
            self._cueStates[index] = state
        end
        if time >= cue.Time then
            if state.Sound == nil then
                state.Sound = self:_createSound(cue)
            end
            if not state.Sound.Playing then
                local offset = math.max(0, (time - cue.Time) + cue.Offset)
                pcall(function()
                    state.Sound.TimePosition = offset
                    state.Sound:Play()
                end)
            end
        elseif state.Sound ~= nil then
            pcall(function()
                state.Sound:Stop()
                state.Sound:Destroy()
            end)
            state.Sound = nil
        end
    end
end

-- ------------------------------------------------------ rig tracks (Rule 3)

--- Bind decoded Motor/Bone tracks to live instances under the rig root.
--- Matching key: Motor6D.Part1.Name (same convention as the importer).
function M:_bindRigTracks()
    table.clear(self._motors)
    table.clear(self._bones)
    local rigRoot = self._rigRoot
    if rigRoot == nil or rigRoot.Parent == nil or self._cameraOnly then return end
    for _, track in ipairs(self._tracks) do
        if track.Kind == "Motor" then
            for _, candidate in ipairs(rigRoot:GetDescendants()) do
                local matches = candidate:IsA("Motor6D") and candidate.Part1 ~= nil
                    and candidate.Part1.Name == track.RigTarget
                if matches then
                    self._motors[candidate] = track
                    break
                end
            end
        elseif track.Kind == "Bone" then
            local bone = rigRoot:FindFirstChild(track.RigTarget, true)
            if bone ~= nil and bone:IsA("Bone") then
                self._bones[bone] = track
            end
        end
    end
end

function M:_applyTracks(time)
    for motor, track in pairs(self._motors) do
        -- [Rule 3 runtime invariant] Transform ONLY — C0 belongs to the
        -- Edit-mode plugin and is never touched in a live game.
        local value = sampleKeys(track.Keys, time)
        if typeof(value) == "CFrame" then
            motor.Transform = value
        end
    end
    for bone, track in pairs(self._bones) do
        local value = sampleKeys(track.Keys, time)
        if typeof(value) == "CFrame" then
            bone.Transform = value
        end
    end
end

function M:_restoreRigTracks()
    for motor in pairs(self._motors) do
        pcall(function() motor.Transform = CFrame.identity end)
    end
    for bone in pairs(self._bones) do
        pcall(function() bone.Transform = CFrame.identity end)
    end
    table.clear(self._motors)
    table.clear(self._bones)
end

-- ------------------------------------------------------ environment tracks

local function decodePropertyValue(entryType, value)
    if entryType == "Color" and type(value) == "table" then
        return Color3.new(value.r or 0, value.g or 0, value.b or 0)
    end
    return value
end

function M:_captureEnvironmentSnapshot()
    table.clear(self._envSnapshot)
    for index, entry in ipairs(self._envEntries) do
        local target = resolvePath(entry.Path)
        if target ~= nil then
            local ok, current = pcall(function() return target[entry.Property] end)
            if ok then
                self._envSnapshot[index] = current
            end
        end
    end
end

function M:_applyEnvironment(time)
    for index, entry in ipairs(self._envEntries) do
        local raw = (#entry.Keys > 0) and sampleKeys(entry.Keys, time) or entry.Value
        if raw ~= nil then
            local value = decodePropertyValue(entry.Type, raw)
            local target = resolvePath(entry.Path)
            if target ~= nil then
                pcall(function() target[entry.Property] = value end)
            end
        end
    end
end

function M:_restoreEnvironment()
    for index, entry in ipairs(self._envEntries) do
        local saved = self._envSnapshot[index]
        if saved ~= nil then
            local target = resolvePath(entry.Path)
            if target ~= nil then
                pcall(function() target[entry.Property] = saved end)
            end
        end
    end
    table.clear(self._envSnapshot)
end

-- ---------------------------------------------------------- session control

function M:_applyAt(time)
    self:_applyShotCamera(time)
    self:_updateAudio(time)
    self:_applyTracks(time)
    self:_applyEnvironment(time)
    for index, event in ipairs(self._events) do
        if not self._firedEvents[index] and time >= event.Time then
            self._firedEvents[index] = true
            self.MarkerHit:Fire(event.Name, event.Time)
        end
    end
end

function M:_step(deltaTime)
    self._time = self._time + deltaTime
    if self._length > 0 and self._time >= self._length then
        if self._loop then
            self._time = self._time % self._length
            self:_resetAudioCues()
        else
            self._time = self._length
            self:_applyAt(self._length)
            self:_endSession(true)
            return
        end
    end
    self:_applyAt(self._time)
    self.TimeChanged:Fire(self._time)
    self.Progress:Fire(self:GetProgress())
end

function M:_endSession(fireEnded)
    if self._heartbeat ~= nil then
        self._heartbeat:Disconnect()
        self._heartbeat = nil
    end
    self:_resetAudioCues()
    if self._audioFolder ~= nil then
        pcall(function() self._audioFolder:Destroy() end)
        self._audioFolder = nil
    end
    self:_restoreRigTracks()
    self:_restoreEnvironment()
    self:_restoreCamera()
    self._cameraSnapshot = nil
    self._playing = false
    self._paused = false
    self._activeSession = false
    if fireEnded then
        self.Finished:Fire()
        self.Ended:Fire()
    end
end

--- Play(options): options may override { Workspace, Camera,
--- SkipCameraRestore, SkipAudio, CameraOnly, RigRoot } per session.
function M:Play(options)
    if self._destroyed then
        return false
    end
    if type(options) == "table" then
        if options.Workspace ~= nil then
            self._workspace = options.Workspace
        end
        if options.Camera ~= nil then
            self._cameraOverride = options.Camera
        end
        if type(options.SkipCameraRestore) == "boolean" then
            self._skipCameraRestore = options.SkipCameraRestore
        elseif options.SkipCamera == true then
            self._skipCameraRestore = true
        end
        if type(options.SkipAudio) == "boolean" then
            self._skipAudio = options.SkipAudio
        end
        if type(options.CameraOnly) == "boolean" then
            self._cameraOnly = options.CameraOnly
        end
        if options.RigRoot ~= nil then
            self._rigRoot = options.RigRoot
        end
    end

    -- a re-Play always tears the previous session down first so snapshots
    -- are captured exactly once and sounds never leak
    if self._activeSession then
        self:_endSession(false)
    end

    self._time = 0
    table.clear(self._firedEvents)
    table.clear(self._cueStates)

    local camera = self:_getCamera()
    if camera == nil then
        warn("[ExpAnimator] CutscenePlayer: starting without a camera — camera channels skipped")
    else
        self._cameraSnapshot = self:_captureCameraSnapshot(camera)
        pcall(function() camera.CameraType = Enum.CameraType.Scriptable end)
    end

    self:_captureEnvironmentSnapshot()
    self:_bindRigTracks()

    self._playing = true
    self._paused = false
    self._activeSession = true

    self:_applyAt(0)
    self._heartbeat = RunService.Heartbeat:Connect(function(deltaTime)
        self:_step(deltaTime)
    end)
    return true
end

function M:Pause()
    if not self._activeSession or self._paused then return end
    self._paused = true
    if self._heartbeat ~= nil then
        self._heartbeat:Disconnect()
        self._heartbeat = nil
    end
    for _, state in ipairs(self._cueStates) do
        if state.Sound ~= nil and state.Sound.Playing then
            pcall(function() state.Sound:Pause() end)
        end
    end
end

function M:Resume()
    if not self._activeSession or not self._paused then return end
    self._paused = false
    for _, state in ipairs(self._cueStates) do
        if state.Sound ~= nil and not state.Sound.Playing then
            pcall(function() state.Sound:Resume() end)
        end
    end
    self._heartbeat = RunService.Heartbeat:Connect(function(deltaTime)
        self:_step(deltaTime)
    end)
end

function M:Stop()
    if not self._activeSession then return end
    self:_endSession(true)
    self._time = 0
end

function M:Seek(time)
    if not self._activeSession then return end
    self._time = math.clamp(time, 0, math.max(self._length, 0))
    -- events before the new playhead count as consumed; cues re-evaluate
    for index, event in ipairs(self._events) do
        if event.Time <= self._time then
            self._firedEvents[index] = true
        end
    end
    self:_resetAudioCues()
    self:_applyAt(self._time)
    self.TimeChanged:Fire(self._time)
    self.Progress:Fire(self:GetProgress())
end

function M:GetTime()
    return self._time
end

function M:GetLength()
    return self._length
end

function M:GetProgress()
    if self._length <= 0 then
        return 0
    end
    return math.clamp(self._time / self._length, 0, 1)
end

function M:IsPlaying()
    return self._activeSession and self._playing and not self._paused
end

function M:Destroy()
    if self._activeSession then
        self:_endSession(false)
    end
    self._destroyed = true
    self.Finished:DisconnectAll()
    self.Ended:DisconnectAll()
    self.Progress:DisconnectAll()
    self.TimeChanged:DisconnectAll()
    self.MarkerHit:DisconnectAll()
end

return M
