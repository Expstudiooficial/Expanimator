--[[
    ExpAnimator Studio — AudioController
    ------------------------------------------------------------------
    Owner of Section 1, Rule 4: Edit-Mode sound preview.

    Sounds parented to Workspace / SoundService are silent in Edit Mode
    and PlayLocalSound cannot be paused or seeked, while sounds parented
    INSIDE a DockWidgetPluginGui accept :Play() / :Pause() / :Stop() plus
    .Volume / .PlaybackSpeed / .TimePosition writes in Edit Mode. This
    module therefore clones every preview sound into the hidden
    Widget.SoundLayer frame owned by WidgetManager — that layer is the
    ONLY legal parent for preview sounds anywhere in the suite.

    Also owns: audio track/key model helpers (EnsureAudioTrack,
    PlaceSoundKey), the live preview clone map, playback-loop + scrub
    window syncing, sound length resolution (ContentProvider preload +
    Loaded timeout) and the master volume multiplier.
    License: MIT (see repository root)
]]

local RunService = game:GetService("RunService")
local ContentProvider = game:GetService("ContentProvider")

local Config = require(script.Parent.Parent.Core.Config)
local Maid = require(script.Parent.Parent.Core.Maid)
local Signal = require(script.Parent.Parent.Core.Signal)
local Util = require(script.Parent.Parent.Core.Util)

local Audio = {}
Audio.Name = "Audio"

-- ------------------------------------------------------------------ state

-- [Rule 4] Live preview clones: [keyId] = { Sound, Track, Key, BaseVolume,
-- Pinned, EndedConn }. Every Sound in this map is a child of
-- Widget.SoundLayer — never of Workspace, SoundService or the DataModel.
Audio.ActiveClones = {}

-- Informational: (soundId, seconds) after an async length probe lands.
-- AudioPanelUI listens to upgrade its duration labels from the 0 fallback.
Audio.SoundLengthResolved = Signal.new()

local _pluginRef = nil -- [Rule 1] captured reference; the global is never touched here
local _services = nil
local _maid = nil
local _destroyed = false

local _masterVolume = 1
local _playbackConn = nil  -- Heartbeat connection while Engine.Playing
local _lastScrubSync = 0   -- os.clock of the last scrub-driven sync pass
local _lastAutoPause = 0   -- os.clock of the last playing->false transition

local _lengthCache = {}    -- [soundId] = seconds (0 = unknown / failed / still probing)
local _lengthPending = {}  -- [soundId] = true while a resolve task is in flight
local _lengthProbeGen = {} -- [soundId] = generation token for the timeout guard

-- ----------------------------------------------------------------- tuning

local SCRUB_SYNC_HZ = 15    -- scrub-path throttle (os.clock based, per contract)
local RESYNC_EPSILON = 0.08 -- |expected - actual| beyond which we reseek a clone
local DEFAULT_WINDOW = 3    -- seconds a key plays when Data.Length is unset
local LENGTH_TIMEOUT = 8    -- seconds before the sound.Loaded wait gives up
local WINDOW_EPSILON = 1e-3
local MASTER_MAX = 2        -- matches the AudioPanel master slider range
local SPEED_MIN = 0.05
local RESTART_GUARD_SEC = 0.05 -- same-frame pause guard for the scrub path

-- Default key payload; PlaceSoundKey merges caller data over these.
local AUDIO_DEFAULTS = { Volume = 1, Speed = 1, Loop = false, Offset = 0, Length = 0 }

-- ============================================================== helpers

local function logWarn(message)
    warn("[ExpAnimator Studio] Audio: " .. tostring(message))
end

--- [Rule 4] The single legal parent for preview sounds. Returns nil until
--- WidgetManager.Start has built the dock widget (all callers stay defensive).
local function soundLayer()
    local widget = _services ~= nil and _services.Widget or nil
    if widget == nil then
        return nil
    end
    return widget.SoundLayer
end

--- Find a key by Id on a track (TrackModel has no Id-indexed lookup).
local function findKeyById(track, keyId)
    for _, key in ipairs(track:GetKeys()) do
        if key.Id == keyId then
            return key
        end
    end
    return nil
end

--- A clone may survive only while its owning track still exists in the
--- Engine AND the key is still on that track (undo/delete cleanup path).
local function keyStillExists(entry)
    local track = entry.Track
    if track == nil or _services == nil or _services.Engine == nil then
        return false
    end
    if _services.Engine:TrackById(track.Id) ~= track then
        return false -- track was removed from the engine
    end
    return findKeyById(track, entry.Key.Id) ~= nil
end

--- Timeline window of one audio key: returns (start, finish) in seconds.
--- Data.Length is expressed in real sound seconds; dividing by the key's
--- PlaybackSpeed converts it into timeline seconds (speed 2 halves it).
--- When Data.Length is unset (0) the window falls back to DEFAULT_WINDOW.
local function keyWindow(key)
    local data = (type(key.Data) == "table") and key.Data or {}
    local offset = tonumber(data.Offset) or 0
    local speed = math.max(SPEED_MIN, tonumber(data.Speed) or 1)
    local length = tonumber(data.Length) or 0
    local span = length > 0 and (length / speed) or DEFAULT_WINDOW
    return key.Time + offset, key.Time + offset + span
end

--- Effective sound length in real seconds used to clamp restarts: the
--- trimmed Data.Length when present, otherwise the default window.
local function effectiveSoundSeconds(data)
    local length = tonumber(data.Length) or 0
    if length > 0 then
        return length
    end
    return DEFAULT_WINDOW
end

--- Stop and destroy one clone: disconnects its Ended hook first, then
--- removes it from the map so no sync pass can resurrect a dying instance.
--- Safe to call while iterating the map with pairs(): removes exactly the
--- current key.
local function destroyClone(keyId)
    local entry = Audio.ActiveClones[keyId]
    if entry == nil then
        return
    end
    Audio.ActiveClones[keyId] = nil
    if entry.EndedConn ~= nil then
        pcall(function()
            entry.EndedConn:Disconnect()
        end)
        entry.EndedConn = nil
    end
    local sound = entry.Sound
    if sound ~= nil then
        -- [Rule 4] preview sounds die with the plugin session; Destroy is
        -- pcall-guarded because teardown may race the widget close path.
        pcall(function()
            sound:Stop()
            sound:Destroy()
        end)
    end
end

--- Keep a live clone in lockstep with its key Data — volume / speed /
--- loop may be edited mid-preview from the Inspector. TimePosition is
--- deliberately NOT touched here; resync owns seeking via the epsilon.
local function applyCloneProps(entry, data)
    local sound = entry.Sound
    if sound == nil or sound.Parent == nil then
        return
    end
    local volume = math.max(0, tonumber(data.Volume) or 1)
    entry.BaseVolume = volume
    local targetVolume = volume * _masterVolume
    if math.abs(sound.Volume - targetVolume) > 1e-3 then
        sound.Volume = targetVolume
    end
    local speed = math.max(SPEED_MIN, tonumber(data.Speed) or 1)
    if math.abs(sound.PlaybackSpeed - speed) > 1e-3 then
        sound.PlaybackSpeed = speed
    end
    local looped = data.Loop == true
    if sound.Looped ~= looped then
        sound.Looped = looped
    end
end

--- [Rule 4] Window-sync clone factory. Creates the Sound strictly inside
--- Widget.SoundLayer; reuses an existing healthy clone for the same key.
local function ensureClone(track, key, data)
    local existing = Audio.ActiveClones[key.Id]
    if existing ~= nil and existing.Sound ~= nil and existing.Sound.Parent ~= nil then
        -- Refresh the owning track/key — undo may have re-planted the key.
        existing.Track = track
        existing.Key = key
        return existing
    end
    if existing ~= nil then
        destroyClone(key.Id) -- orphaned instance (layer destroyed under it)
    end

    local layer = soundLayer()
    if layer == nil then
        return nil
    end

    local sound = Instance.new("Sound")
    sound.Name = Config.SOUND_PREFIX .. key.Id
    sound.SoundId = key.Value
    sound.Volume = (tonumber(data.Volume) or 1) * _masterVolume
    sound.PlaybackSpeed = math.max(SPEED_MIN, tonumber(data.Speed) or 1)
    sound.Looped = data.Loop == true
    sound.Parent = layer -- [Rule 4] SoundLayer is the ONLY legal parent

    local entry = {
        Sound = sound,
        Track = track,
        Key = key,
        BaseVolume = tonumber(data.Volume) or 1,
        Pinned = false,
        EndedConn = nil,
    }
    Audio.ActiveClones[key.Id] = entry
    return entry
end

-- ========================================================== playback loop

local function _startPlaybackLoop()
    if _playbackConn ~= nil then
        return
    end
    _playbackConn = RunService.Heartbeat:Connect(function()
        Audio:SyncToPlayhead()
    end)
end

local function _stopPlaybackLoop()
    if _playbackConn ~= nil then
        pcall(function()
            _playbackConn:Disconnect()
        end)
        _playbackConn = nil
    end
end

-- ============================================================== lifecycle

function Audio.Init(pluginRef, services)
    -- [Rule 1] the plugin reference arrives as a parameter; the global
    -- `plugin` is only ever touched inside MainPlugin.server.luau.
    _pluginRef = pluginRef
    _services = services
    _maid = Maid.new("AudioController")
end

function Audio.Start()
    if _destroyed or _services == nil then
        return
    end
    local engine = _services.Engine
    if engine == nil then
        logWarn("Start: Engine service missing — preview sync disabled")
        return
    end

    -- Playback loop ownership (contract): while the engine plays, a
    -- Heartbeat drives window sync every frame so keys start and stop
    -- sounds automatically; the moment playback pauses, every live clone
    -- pauses (never destroyed — a scrub may resume them).
    _maid:GiveTask(engine.PlayingChanged:Connect(function(playing)
        if playing then
            -- Manual auditions lose their pinned status: window math takes over.
            for _, entry in pairs(Audio.ActiveClones) do
                entry.Pinned = false
            end
            _startPlaybackLoop()
        else
            _stopPlaybackLoop()
            _lastAutoPause = os.clock()
            Audio:PauseAll()
        end
    end))

    -- Scrub sync (contract): SetPlayhead / Stop / drag-scrub all funnel
    -- through PlayheadChanged. Throttled to SCRUB_SYNC_HZ with os.clock.
    -- While the engine is playing the Heartbeat loop owns sync, so the
    -- scrub path stands down to avoid double-syncing every frame.
    _maid:GiveTask(engine.PlayheadChanged:Connect(function()
        if engine.Playing then
            return
        end
        local now = os.clock()
        -- Same-frame guard: Engine:Stop fires PlayheadChanged(0) between its
        -- Pause() and its own Audio:StopAll() call — syncing there would
        -- spawn clones that are destroyed microseconds later.
        if now - _lastAutoPause < RESTART_GUARD_SEC then
            return
        end
        if now - _lastScrubSync < (1 / SCRUB_SYNC_HZ) then
            return
        end
        _lastScrubSync = now
        Audio:SyncToPlayhead()
    end))

    -- A new / loaded project wipes every preview clone.
    _maid:GiveTask(engine.ProjectChanged:Connect(function()
        Audio:StopAll()
    end))

    -- Track removed → its clones must not outlive it.
    _maid:GiveTask(engine.TrackRemoved:Connect(function(track)
        Audio._stopTrackClones(track)
    end))

    -- Key edits (move / delete / undo) → prune clones whose key vanished,
    -- then re-run the window math so audible state matches the dope sheet.
    _maid:GiveTask(engine.KeysChanged:Connect(function(track)
        Audio._pruneTrackClones(track)
        task.defer(function()
            if not _destroyed then
                Audio:SyncToPlayhead()
            end
        end)
    end))

    -- Widget close (user closes the dock) → silence everything (Rule 4).
    local widget = _services.Widget
    if widget ~= nil and type(widget.BindToCloseCleanup) == "function" then
        pcall(function()
            widget:BindToCloseCleanup(function()
                Audio:StopAll()
            end)
        end)
    end

    -- If the engine was already playing when Audio started (mid-session
    -- reload), adopt the loop immediately instead of waiting for a change.
    if engine.Playing then
        _startPlaybackLoop()
    end
end

function Audio.Destroy()
    if _destroyed then
        return
    end
    _destroyed = true

    _stopPlaybackLoop()
    Audio:StopAll()

    if _maid ~= nil then
        _maid:Clean()
    end

    table.clear(Audio.ActiveClones)
    table.clear(_lengthCache)
    table.clear(_lengthPending)
    table.clear(_lengthProbeGen)
    _lastScrubSync = 0
    _lastAutoPause = 0
    _masterVolume = 1
    _pluginRef = nil
    _services = nil

    Audio.SoundLengthResolved:Destroy()
end

-- ================================================================= tracks

--- Find-or-create the audio track. Identity per the frozen contract:
--- { Kind = "Audio", Name = name or "Audio", TargetPath = "", Property = "" }.
--- Note: Engine:EnsureTrack matches on Kind+TargetPath+Property, so every
--- EnsureAudioTrack call resolves to the same track by design (one sound
--- role); extra audio tracks can only arrive through imported projects.
function Audio:EnsureAudioTrack(name)
    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil then
        logWarn("EnsureAudioTrack: Engine service missing")
        return nil
    end
    return engine:EnsureTrack({
        Kind = "Audio",
        Name = name or "Audio",
        TargetPath = "",
        Property = "",
    })
end

--- Coerce caller data into a safe payload; unknown / malformed fields
--- fall back to the contract defaults instead of erroring later.
local function sanitizeAudioData(data)
    data = (type(data) == "table") and data or {}
    return {
        Volume = math.max(0, tonumber(data.Volume) or AUDIO_DEFAULTS.Volume),
        Speed = Util.Clamp(tonumber(data.Speed) or AUDIO_DEFAULTS.Speed, SPEED_MIN, 16),
        Loop = data.Loop == true,
        Offset = tonumber(data.Offset) or AUDIO_DEFAULTS.Offset,
        Length = math.max(0, tonumber(data.Length) or AUDIO_DEFAULTS.Length),
    }
end

--- Place one audio key through the undo-aware Engine path ([Rule 6]: the
--- command lands on the internal ExpAnimator undo stack, not Studio's).
--- Value carries the SoundId string; Data carries the merged payload.
function Audio:PlaceSoundKey(track, time, soundId, data)
    if _destroyed or track == nil or type(soundId) ~= "string" or soundId == "" then
        return nil
    end
    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil then
        logWarn("PlaceSoundKey: Engine service missing")
        return nil
    end

    local merged = sanitizeAudioData(data)
    local key = engine:AddKeyWithUndo(track, time, soundId, { Data = merged })

    -- Warm the length cache so windows / panel labels upgrade as soon as
    -- the probe resolves (key.Data.Length itself stays 0 = auto until the
    -- user trims, per contract).
    if key ~= nil then
        Audio:GetSoundLength(soundId)
    end
    return key
end

-- ============================================================ preview I/O

--- [Rule 4] Manual audition of one audio key.
--- The clone Sound is parented to services.Widget.SoundLayer — a
--- DockWidgetPluginGui descendant — because ONLY PluginGui descendants
--- can :Play() / :Pause() / :Stop() and take .Volume / .PlaybackSpeed /
--- .TimePosition writes while Studio sits in Edit Mode.
function Audio:PlayKey(track, key)
    if _destroyed or track == nil or key == nil then
        return nil
    end
    local soundId = key.Value
    if type(soundId) ~= "string" or soundId == "" then
        logWarn("PlayKey: key '" .. tostring(key.Id) .. "' has no SoundId value")
        return nil
    end
    local layer = soundLayer()
    if layer == nil then
        logWarn("PlayKey: Widget.SoundLayer is not built yet — cannot preview")
        return nil
    end

    local data = (type(key.Data) == "table") and key.Data or {}

    -- Stop + destroy any previous clone for the same key first (contract).
    destroyClone(key.Id)

    local sound = Instance.new("Sound")
    sound.Name = Config.SOUND_PREFIX .. key.Id
    sound.SoundId = soundId
    sound.Volume = (tonumber(data.Volume) or 1) * _masterVolume
    sound.PlaybackSpeed = math.max(SPEED_MIN, tonumber(data.Speed) or 1)
    sound.Looped = data.Loop == true
    sound.Parent = layer -- [Rule 4] SoundLayer is the ONLY legal parent

    local entry = {
        Sound = sound,
        Track = track,
        Key = key,
        BaseVolume = tonumber(data.Volume) or 1,
        Pinned = true, -- manual audition: window sync must not kill it
        EndedConn = nil,
    }
    entry.EndedConn = sound.Ended:Connect(function()
        -- Non-looped auditions clean themselves up once they finish;
        -- looped ones keep playing until PauseAll / StopAll / playback.
        if entry.Pinned then
            destroyClone(key.Id)
        end
    end)
    Audio.ActiveClones[key.Id] = entry

    sound:Play() -- [Rule 4] allowed on PluginGui descendants in Edit Mode
    -- Seek relative to the key: playhead minus key time plus the user
    -- offset; negative positions clamp to the beginning of the sound.
    sound.TimePosition = math.max(0, _services.Engine.Playhead - key.Time + (tonumber(data.Offset) or 0))

    return sound
end

--- Pause (never destroy) every active clone. Used by the playing->paused
--- transition, the AudioPanel pause button and the editor Deactivation path.
function Audio:PauseAll()
    if _destroyed then
        return
    end
    for _, entry in pairs(Audio.ActiveClones) do
        local sound = entry.Sound
        if sound ~= nil and sound.Parent ~= nil and sound.IsPlaying then
            -- [Rule 4] Pause keeps TimePosition so a scrub can resume cleanly.
            pcall(function()
                sound:Pause()
            end)
        end
    end
end

--- Destroy every preview clone and clear the map. Wired into Engine:Stop
--- (full stop sequence), the Widget close cleanup and the Unloading path.
function Audio:StopAll()
    for keyId in pairs(Audio.ActiveClones) do
        -- destroyClone removes exactly the current key: safe during pairs().
        destroyClone(keyId)
    end
    table.clear(Audio.ActiveClones)
end

-- ============================================================ window sync

--- Destroy clones whose backing key disappeared from the model.
function Audio._pruneTrackClones(track)
    if track == nil then
        return
    end
    for keyId, entry in pairs(Audio.ActiveClones) do
        if entry.Track == track and not keyStillExists(entry) then
            destroyClone(keyId)
        end
    end
end

--- Destroy every clone owned by one track (TrackRemoved path).
function Audio._stopTrackClones(track)
    if track == nil then
        return
    end
    for keyId, entry in pairs(Audio.ActiveClones) do
        if entry.Track == track then
            destroyClone(keyId)
        end
    end
end

--- Core sync pass: windows [key.Time + Offset, ... + Length/Speed] decide
--- which keys should be audible at the current playhead. In-window keys
--- get a playing clone seeked to the expected position (reseek only when
--- drift exceeds RESYNC_EPSILON); out-of-window clones are stopped but
--- kept in the map while their key exists (fast re-entry on loop/scrub).
--- Pinned (manual audition) clones are left untouched by window math.
--- Returns the number of clones started by this pass.
function Audio:SyncToPlayhead()
    if _destroyed or _services == nil or _services.Engine == nil then
        return 0
    end
    local engine = _services.Engine
    local playhead = engine.Playhead

    -- Collect every audio key whose window contains the playhead.
    local wanted = {} -- [keyId] = { Track = track, Key = key }
    for _, track in ipairs(engine:GetTracksOfKind("Audio")) do
        for _, key in ipairs(track:GetKeys()) do
            if type(key.Value) == "string" and key.Value ~= "" then
                local start, finish = keyWindow(key)
                if playhead >= start - WINDOW_EPSILON and playhead <= finish + WINDOW_EPSILON then
                    wanted[key.Id] = { Track = track, Key = key }
                end
            end
        end
    end

    -- Pass 1: stop auto clones that left their windows; prune auditions
    -- whose key vanished; leave healthy pinned auditions alone.
    for keyId, entry in pairs(Audio.ActiveClones) do
        if entry.Pinned then
            if not keyStillExists(entry) then
                destroyClone(keyId)
            end
        elseif wanted[keyId] == nil then
            local sound = entry.Sound
            if sound ~= nil and sound.Parent ~= nil and sound.IsPlaying then
                -- [Rule 4] Stop on PluginGui descendants works in Edit Mode.
                pcall(function()
                    sound:Stop()
                end)
            end
        end
    end

    -- Pass 2: ensure every in-window key has a playing, correctly seeked
    -- clone with fresh Volume/Speed/Loop from its key Data.
    local started = 0
    for keyId, want in pairs(wanted) do
        local key = want.Key
        local entry = Audio.ActiveClones[keyId]
        if entry ~= nil and entry.Pinned then
            -- A manual audition owns this key right now; do not fight it.
            -- It unpins on the next playback start or when it finishes.
        else
            local data = (type(key.Data) == "table") and key.Data or {}
            entry = ensureClone(want.Track, key, data)
            if entry ~= nil then
                applyCloneProps(entry, data)
                local sound = entry.Sound
                local expected = math.max(0, playhead - key.Time + (tonumber(data.Offset) or 0))
                if not sound.IsPlaying then
                    -- Restarting a non-looped sound past its end would cause
                    -- an end/restart churn loop every frame — guard it.
                    local soundSeconds = effectiveSoundSeconds(data)
                    if sound.Looped or expected < soundSeconds - WINDOW_EPSILON then
                        sound.TimePosition = expected
                        pcall(function()
                            sound:Play() -- [Rule 4]
                        end)
                        started += 1
                    end
                elseif math.abs(sound.TimePosition - expected) > RESYNC_EPSILON then
                    pcall(function()
                        sound.TimePosition = expected
                    end)
                end
            end
        end
    end

    return started
end

-- ========================================================= sound lengths

--- Cached sound length resolution (seconds). Contract: first call returns
--- the fallback (0 — mirrors an unset Data.Length) and kicks off one async
--- probe; the resolved value lands in the cache and fires
--- SoundLengthResolved so panels can upgrade their labels.
--- [Rule 4] the probe Sound also lives in Widget.SoundLayer and is
--- destroyed as soon as the measurement completes.
function Audio:GetSoundLength(soundId)
    if type(soundId) ~= "string" or soundId == "" then
        return 0
    end
    local cached = _lengthCache[soundId]
    if cached ~= nil then
        return cached
    end
    if not _lengthPending[soundId] and not _destroyed then
        _lengthPending[soundId] = true
        task.spawn(Audio._resolveSoundLength, soundId)
    end
    return 0
end

--- The async probe: preload via ContentProvider (pcall — invalid asset ids
--- must not unwind the thread), wait for sound.Loaded with an 8-second
--- task.delay guard, read TimeLength, destroy the temp Sound.
function Audio._resolveSoundLength(soundId)
    local layer = soundLayer()
    if layer == nil then
        _lengthPending[soundId] = nil
        _lengthCache[soundId] = 0
        if not _destroyed then
            Audio.SoundLengthResolved:Fire(soundId, 0)
        end
        return
    end

    -- Generation token: a stale timeout from an older probe can never cut
    -- short (or be attributed to) a newer probe of the same sound id.
    _lengthProbeGen[soundId] = (_lengthProbeGen[soundId] or 0) + 1
    local generation = _lengthProbeGen[soundId]

    local sound = Instance.new("Sound")
    sound.Name = Config.SOUND_PREFIX .. "LengthProbe"
    sound.SoundId = soundId
    sound.Parent = layer -- [Rule 4] SoundLayer is the ONLY legal parent

    pcall(function()
        ContentProvider:PreloadAsync({ sound })
    end)

    local loaded = sound.IsLoaded
    if not loaded then
        local loadedConn = sound.Loaded:Connect(function()
            loaded = true
        end)
        local timedOut = false
        task.delay(LENGTH_TIMEOUT, function()
            if _lengthProbeGen[soundId] == generation then
                timedOut = true
            end
        end)
        while not loaded and not timedOut and not _destroyed do
            task.wait(0.05)
        end
        pcall(function()
            loadedConn:Disconnect()
        end)
    end

    local length = 0
    if loaded and sound.IsLoaded then
        local ok, timeLength = pcall(function()
            return sound.TimeLength
        end)
        if ok and type(timeLength) == "number" and timeLength > 0 then
            length = timeLength
        end
    end

    pcall(function()
        sound:Destroy()
    end)

    _lengthCache[soundId] = length
    _lengthPending[soundId] = nil
    if not _destroyed then
        Audio.SoundLengthResolved:Fire(soundId, length)
    end
end

-- ========================================================== master volume

--- Master multiplier applied on top of every key's own Volume. Live
--- clones re-apply immediately; future clones pick it up at creation.
function Audio:SetMasterVolume(v)
    v = Util.Clamp(tonumber(v) or 1, 0, MASTER_MAX)
    _masterVolume = v
    for _, entry in pairs(Audio.ActiveClones) do
        local sound = entry.Sound
        if sound ~= nil and sound.Parent ~= nil then
            pcall(function()
                sound.Volume = (entry.BaseVolume or 1) * _masterVolume
            end)
        end
    end
end

function Audio:GetMasterVolume()
    return _masterVolume
end

return Audio
