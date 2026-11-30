--[[
    ExpAnimator Studio — AudioPanelUI
    ------------------------------------------------------------------
    Right-hand audio panel: place sound keys at the playhead, audition /
    pause / stop every audio track, master volume and trim-to-length.
    Pure view layer — every mutation flows through Audio / Engine so undo
    coverage stays centralized (Section 1, Rule 6), and every preview
    Sound is cloned inside services.Widget.SoundLayer by the
    AudioController (Section 1, Rule 4 owner); this panel never parents
    Sounds itself.
    License: MIT (see repository root)
]]

local Config = require(script.Parent.Parent.Core.Config)
local Icons = require(script.Parent.Parent.Core.Icons)
local Maid = require(script.Parent.Parent.Core.Maid)
local Util = require(script.Parent.Parent.Core.Util)

local AudioPanel = {}
AudioPanel.Name = "AudioPanel"

-- ============================================================== state

local _pluginRef = nil -- [Rule 1] captured reference; the global is never touched here
local _services = nil
local _maid = nil
local _destroyed = false
local _refreshQueued = false

local _root = nil
local _sectAdd = nil     -- section CONTENT frames (kept across refreshes)
local _sectTracks = nil
local _sectMaster = nil

-- Add-sound editor widgets (built once in Build, survive Refresh).
local _soundIdBox = nil
local _volumeBox = nil
local _speedBox = nil
local _offsetBox = nil
local _loopCheck = nil
local _soundIdDraft = ""      -- raw text while typing
local _committedSoundId = nil -- last id that passed validation

local _masterSlider = nil

local ROW_HEIGHT = 44
local MASTER_MAX = 2
local ROW_ACTION_AREA = 196 -- reserved right-cluster width of a track row

-- ============================================================== helpers

local function logWarn(message)
    warn("[ExpAnimator Studio] AudioPanel: " .. tostring(message))
end

--- Toast via the export dialog when it exists, console fallback otherwise.
--- kinds: "info" | "success" | "error".
local function toast(text, kind)
    local dialog = _services ~= nil and _services.ExportDialog or nil
    if dialog ~= nil and type(dialog.Toast) == "function" then
        local ok, err = pcall(function() dialog:Toast(tostring(text), kind or "info") end)
        if not ok then
            logWarn("toast failed: " .. tostring(err))
        end
    else
        logWarn(text)
    end
end

--- Destroy every child of a section content frame except its layout /
--- padding (rebuild-safety: section frames survive across refreshes).
local function clearContent(frame)
    if frame == nil then
        return
    end
    for _, child in ipairs(frame:GetChildren()) do
        if not child:IsA("UIListLayout") and not child:IsA("UIPadding") then
            child:Destroy()
        end
    end
end

--- Left-aligned truncated label pinned inside a row.
local function rowLabel(parent, text, props)
    props = props or {}
    return _services.UiLib.Label(text, {
        Position = props.Position, Size = props.Size,
        TextSize = props.TextSize or 12, FontWeight = props.FontWeight,
        TextColor3 = props.TextColor3 or "Text", TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd, Parent = parent,
    })
end

--- Muted hint label used for empty states inside section content.
local function hintLabel(parent, text, order, height)
    return _services.UiLib.Label(text, {
        Size = UDim2.new(1, 0, 0, height or 18), TextSize = 12,
        TextColor3 = "SubText", TextXAlignment = Enum.TextXAlignment.Left,
        TextWrapped = (height or 18) > 20, Parent = parent, LayoutOrder = order,
    })
end

--- Nearest key at or after the playhead: exact hit first, then the next
--- key, wrapping to the first key once the playhead sits past the end.
local function nearestKeyAtOrAfter(track, time)
    local hit = track:KeyAt(time)
    if hit ~= nil then
        return hit
    end
    local nextKey = track:NextKey(time)
    if nextKey ~= nil then
        return nextKey
    end
    return track:GetKeys()[1]
end

--- "Duration 0:07.35 · 3 ◆" style sub-label for a track row (the duration
--- describes the first key's sound; 0 while the async probe is in flight).
local function durationText(track)
    local audio = _services.Audio
    local length = 0
    local first = track:GetKeys()[1]
    if audio ~= nil and first ~= nil and type(first.Value) == "string" then
        local ok, seconds = pcall(function() return audio:GetSoundLength(first.Value) end)
        if ok and type(seconds) == "number" then
            length = seconds
        end
    end
    return string.format("%s %s · %d %s", _services.L.Get("Duration"),
        Util.FormatTime(length), track:KeyCount(), Icons.Get("Key"))
end

-- ========================================================== sound id state

--- Resolve the id to place: validate the current draft, falling back to
--- the last committed value. Returns nil when nothing valid exists yet.
local function currentSoundId()
    local normalized = Util.NormalizeSoundId(Util.Trim(_soundIdDraft))
    if normalized ~= "" and Util.IsValidSoundId(normalized) then
        _committedSoundId = normalized
        return normalized
    end
    if _committedSoundId ~= nil and Util.IsValidSoundId(_committedSoundId) then
        return _committedSoundId
    end
    return nil
end

--- TextBox commit: normalize ("123456" → "rbxassetid://123456") then
--- validate; a bad id toasts InvalidSoundId and keeps the previous value.
local function commitSoundIdText(text)
    local L = _services.L
    local normalized = Util.NormalizeSoundId(Util.Trim(text))
    if normalized == "" or not Util.IsValidSoundId(normalized) then
        warn("[ExpAnimator Studio] AudioPanel: " .. tostring(L.Get("InvalidSoundId")))
        toast(L.Get("InvalidSoundId"), "error")
        return
    end
    _committedSoundId = normalized
    if _soundIdBox ~= nil and _soundIdBox.Parent ~= nil then
        _soundIdBox.Text = normalized
    end
end

-- ============================================================== click handlers

local function placeKeyClicked()
    local audio = _services.Audio
    local engine = _services.Engine
    if audio == nil or engine == nil then
        logWarn("Place: Audio/Engine service missing")
        return
    end
    local soundId = currentSoundId()
    if soundId == nil then
        toast(_services.L.Get("InvalidSoundId"), "error")
        return
    end

    local data = {
        Volume = (_volumeBox ~= nil) and _volumeBox.GetValue() or 1,
        Speed = (_speedBox ~= nil) and _speedBox.GetValue() or 1,
        Loop = (_loopCheck ~= nil) and _loopCheck.IsChecked() or false,
        Offset = (_offsetBox ~= nil) and _offsetBox.GetValue() or 0,
        Length = 0, -- auto window until Trim To Timeline Length fills it in
    }

    -- [Rule 6] both calls land on the Engine internal undo stack.
    local okTrack, track = pcall(function() return audio:EnsureAudioTrack() end)
    if not okTrack or track == nil then
        logWarn("EnsureAudioTrack failed: " .. tostring(track))
        toast(tostring(track), "error")
        return
    end
    local okKey, key = pcall(function()
        return audio:PlaceSoundKey(track, engine.Playhead, soundId, data)
    end)
    if not okKey or key == nil then
        logWarn("PlaceSoundKey failed: " .. tostring(key))
        toast(tostring(key), "error")
        return
    end
    toast(string.format("%s @ %s", _services.L.Get("PlaceKey"),
        Util.FormatTime(key.Time)), "success")
    -- KeysChanged fires from the Engine and drives the deferred refresh.
end

--- [▶ preview] — plays the nearest key at/after the playhead.
--- [Rule 4] the preview clone is created inside Widget.SoundLayer by
--- Audio:PlayKey; this panel never parents Sounds itself.
local function previewClicked(track)
    local audio = _services.Audio
    local engine = _services.Engine
    if audio == nil or engine == nil or track == nil then
        return
    end
    local key = nearestKeyAtOrAfter(track, engine.Playhead)
    if key == nil then
        logWarn("Preview: track '" .. tostring(track.Name) .. "' has no keys")
        return
    end
    local ok, err = pcall(function() audio:PlayKey(track, key) end)
    if not ok then
        logWarn("PlayKey failed: " .. tostring(err))
    end
end

--- Shared pcall wrapper for the track-row [pause] / [stop] buttons:
--- PauseAll keeps clones alive for later resume, StopAll destroys them.
local function audioCall(methodName)
    local audio = _services.Audio
    if audio == nil then
        return
    end
    local ok, err = pcall(function() audio[methodName](audio) end)
    if not ok then
        logWarn(methodName .. " failed: " .. tostring(err))
    end
end

--- [Delete Track] — pcall-guarded undo-aware removal ([Rule 6]); the
--- TrackRemoved signal drives the deferred refresh.
local function deleteTrackClicked(track)
    local engine = _services.Engine
    if engine == nil or track == nil then
        return
    end
    local ok, result = pcall(function() return engine:RemoveTrackWithUndo(track) end)
    if not ok then
        logWarn("RemoveTrackWithUndo failed: " .. tostring(result))
        toast(tostring(result), "error")
    end
end

--- Re-broadcast KeysChanged so timeline/graph listeners repaint after a
--- direct key mutation (same pattern the Inspector uses after key:SetData).
local function fireTracks(tracks)
    local engine = _services ~= nil and _services.Engine or nil
    if engine ~= nil then
        for _, track in ipairs(tracks) do
            engine.KeysChanged:Fire(track)
        end
    end
end

--- Write Data.Length on one key (merged over the existing payload) via
--- key:SetData so the key.Changed → track repaint pipeline stays intact.
local function applyTrimLength(change, lengthValue)
    local key = change.Key
    local data = (type(key.Data) == "table") and Util.ShallowCopy(key.Data)
        or { Volume = 1, Speed = 1, Loop = false, Offset = 0, Length = 0 }
    data.Length = lengthValue
    key:SetData(data)
end

--- [Trim To Timeline Length] — for every audio key with Data.Length == 0,
--- set Data.Length = Engine.Length - key.Time; ONE undo pair covers all.
local function trimClicked()
    local engine = _services.Engine
    if engine == nil then
        return
    end
    local L = _services.L

    local changes, tracks = {}, {}
    for _, track in ipairs(engine:GetTracksOfKind("Audio")) do
        for _, key in ipairs(track:GetKeys()) do
            local data = (type(key.Data) == "table") and key.Data or nil
            local oldLength = (data ~= nil) and (tonumber(data.Length) or 0) or 0
            if oldLength > 0 then
                continue -- already trimmed; leave it alone
            end
            -- Clamp: a key past the end (imported project) still gets a
            -- tiny audible window instead of a zero/negative one.
            local newLength = math.max(0.05, engine.Length - key.Time)
            table.insert(changes, { Track = track, Key = key, Old = oldLength, New = newLength })
            if Util.IndexOf(tracks, track) == nil then
                table.insert(tracks, track)
            end
        end
    end
    if #changes == 0 then
        toast(string.format("%s: %s", L.Get("TrimToLength"), L.Get("None")), "info")
        return
    end

    -- Apply first, then push the single command ([Rule 6]: one entry, the
    -- whole trim gesture is one undo step).
    local function applyAll(field)
        for _, change in ipairs(changes) do
            applyTrimLength(change, change[field])
        end
    end
    applyAll("New")
    if not engine.Undo.Busy then
        engine.Undo:Push({
            Name = L.Get("TrimToLength"),
            Undo = function()
                applyAll("Old")
                fireTracks(tracks)
            end,
            Redo = function()
                applyAll("New")
                fireTracks(tracks)
            end,
        })
    end

    fireTracks(tracks)
    toast(string.format("%s (%d)", L.Get("TrimToLength"), #changes), "success")
end

-- ============================================================== builders

--- Label + NumberBox row used by the add-sound editor.
local function makeNumberRow(parent, title, initial, minValue, maxValue, step, order, precision)
    local UiLib = _services.UiLib
    local row = UiLib.Row(parent, { Height = 24, LayoutOrder = order })
    UiLib.Label(title, {
        Size = UDim2.new(0, 92, 1, 0), TextSize = 12, TextColor3 = "Text",
        TextXAlignment = Enum.TextXAlignment.Left, Parent = row, LayoutOrder = 1,
    })
    return UiLib.NumberBox({
        Parent = row, Size = UDim2.new(1, -92, 0, 24), Value = initial,
        Min = minValue, Max = maxValue, Step = step, Precision = precision or 2, LayoutOrder = 2,
    })
end

--- One audio track row: icon, name, duration/key count sub-label and the
--- [▶] [pause] [stop] [Delete Track] action cluster.
local function buildTrackRow(track, index)
    local UiLib = _services.UiLib
    local L = _services.L

    local row = UiLib.Frame({
        Size = UDim2.new(1, 0, 0, ROW_HEIGHT),
        BackgroundColor3 = (index % 2 == 0) and "TrackRowAlt" or "TrackRow",
        BackgroundTransparency = 1, CornerRadius = 4, Parent = _sectTracks, LayoutOrder = index,
    })
    UiLib.Label(Icons.Get("Audio"), {
        Size = UDim2.new(0, 18, 0, 18), Position = UDim2.new(0, 6, 0, 4), TextSize = 14,
        TextColor3 = Config.TRACK_KINDS.Audio.Color, Parent = row,
    })
    rowLabel(row, tostring(track.Name or "Audio"), {
        Position = UDim2.new(0, 28, 0, 3), Size = UDim2.new(1, -ROW_ACTION_AREA, 0, 17),
        TextSize = 13, FontWeight = "Bold",
    })
    rowLabel(row, durationText(track), {
        Position = UDim2.new(0, 28, 0, 21), Size = UDim2.new(1, -ROW_ACTION_AREA, 0, 14),
        TextSize = 11, FontWeight = "Mono", TextColor3 = "SubText",
    })

    UiLib.IconButton("Play", {
        Size = UDim2.new(0, 24, 0, 24), Position = UDim2.new(1, -188, 0, 10), TextSize = 14,
        BackgroundColorTransparency = 1, TextColor3 = "Accent", Parent = row,
        OnClick = function() previewClicked(track) end,
    })
    UiLib.IconButton("Pause", {
        Size = UDim2.new(0, 24, 0, 24), Position = UDim2.new(1, -160, 0, 10), TextSize = 14,
        BackgroundColorTransparency = 1, TextColor3 = "Text", Parent = row,
        OnClick = function() audioCall("PauseAll") end,
    })
    UiLib.IconButton("Stop", {
        Size = UDim2.new(0, 24, 0, 24), Position = UDim2.new(1, -132, 0, 10), TextSize = 12,
        BackgroundColorTransparency = 1, TextColor3 = "Text", Parent = row,
        OnClick = function() audioCall("StopAll") end,
    })
    UiLib.Button(L.Get("DeleteTrack"), {
        Size = UDim2.new(0, 92, 0, 24), Position = UDim2.new(1, -96, 0, 10), TextSize = 11,
        TextColor3 = "Error", Parent = row,
        OnClick = function() deleteTrackClicked(track) end,
    })
    return row
end

--- ADD SOUND section: SoundId TextBox (validated on commit), Volume /
--- Speed / Offset NumberBoxes, Loop checkbox and the primary place button.
local function rebuildAddSection()
    if _sectAdd == nil or _services == nil then
        return
    end
    local UiLib = _services.UiLib
    local L = _services.L

    UiLib.Label(L.Get("SoundId"), {
        Size = UDim2.new(1, 0, 0, 16), TextSize = 12, TextColor3 = "SubText",
        TextXAlignment = Enum.TextXAlignment.Left, Parent = _sectAdd, LayoutOrder = 1,
    })
    _soundIdBox = UiLib.TextBox({
        Placeholder = "rbxassetid://…", Size = UDim2.new(1, 0, 0, 26), TextSize = 13,
        FontWeight = "Mono", Parent = _sectAdd, LayoutOrder = 2, OnCommit = commitSoundIdText,
        OnChanged = function(text) _soundIdDraft = text end,
    })

    _volumeBox = makeNumberRow(_sectAdd, L.Get("Volume"), 1, 0, 10, 0.1, 3, 2)
    _speedBox = makeNumberRow(_sectAdd, L.Get("PlaybackSpeed"), 1, 0.05, 16, 0.05, 4, 2)
    _offsetBox = makeNumberRow(_sectAdd, L.Get("Offset"), 0, -Config.MAX_LENGTH, Config.MAX_LENGTH, 0.1, 5, 2)

    local loopRow = UiLib.Row(_sectAdd, { Height = 24, LayoutOrder = 6 })
    _loopCheck = UiLib.Checkbox({
        Parent = loopRow, Size = UDim2.new(0, 220, 0, 20), Checked = false, Label = L.Get("Looping"),
    })

    -- (accent styling with explicit tokens — UiLib.Button forwards unknown
    -- prop keys like "Primary" into applyProps, which would error)
    UiLib.Button(L.Get("PlaceKey"), {
        Size = UDim2.new(1, 0, 0, 30), TextSize = 13,
        BackgroundColor3 = "Accent", TextColor3 = "AccentText",
        Parent = _sectAdd, LayoutOrder = 7, OnClick = placeKeyClicked,
    })
end

--- TRACK LIST section: one row per Audio track, rebuilt on every Refresh.
local function rebuildTracksSection()
    if _sectTracks == nil or _services == nil then
        return
    end
    clearContent(_sectTracks)

    local tracks = {}
    local engine = _services.Engine
    if engine ~= nil then
        local ok, list = pcall(function() return engine:GetTracksOfKind("Audio") end)
        if ok and type(list) == "table" then
            tracks = list
        end
    end
    if #tracks == 0 then
        hintLabel(_sectTracks, _services.L.Get("NoTracks"), 1, 32)
        return
    end
    -- Legend for the per-row icon cluster: [▶] = PreviewFromPlayhead,
    -- [‖] = Pause, [■] = StopAll (icon buttons carry no ToolTip property).
    hintLabel(_sectTracks, string.format("%s · %s · %s",
        _services.L.Get("PreviewFromPlayhead"), _services.L.Get("Pause"),
        _services.L.Get("StopAll")), 1)
    for index, track in ipairs(tracks) do
        buildTrackRow(track, index + 1)
    end
end

--- MASTER section: volume slider 0-2 → Audio:SetMasterVolume, plus the
--- trim helper that fills Data.Length on every untrimmed audio key.
local function rebuildMasterSection()
    if _sectMaster == nil or _services == nil then
        return
    end
    local UiLib = _services.UiLib
    local audio = _services.Audio

    clearContent(_sectMaster)

    _masterSlider = UiLib.Slider({
        Parent = _sectMaster, Size = UDim2.new(1, 0, 0, 24), LayoutOrder = 2,
        Min = 0, Max = MASTER_MAX, Value = (audio ~= nil) and audio:GetMasterVolume() or 1,
        OnChanged = function(value)
            if audio ~= nil then
                local ok, err = pcall(function() audio:SetMasterVolume(value) end)
                if not ok then
                    logWarn("SetMasterVolume failed: " .. tostring(err))
                end
            end
        end,
    })

    UiLib.Button(_services.L.Get("TrimToLength"), {
        Size = UDim2.new(1, 0, 0, 26), TextSize = 12,
        Parent = _sectMaster, LayoutOrder = 3, OnClick = trimClicked,
    })
end

--- Coalesce signal bursts (a trim touches many tracks at once) into a
--- single deferred refresh, mirroring the RigPanel pattern.
local function queueRefresh()
    if _refreshQueued or _destroyed then
        return
    end
    _refreshQueued = true
    task.defer(function()
        _refreshQueued = false
        if not _destroyed then
            AudioPanel:Refresh()
        end
    end)
end

-- ============================================================== lifecycle

function AudioPanel.Init(pluginRef, services)
    -- [Rule 1] the plugin reference arrives as a parameter; the global
    -- `plugin` is only ever touched inside MainPlugin.server.luau.
    _pluginRef = pluginRef
    _services = services
    _maid = Maid.new("AudioPanelUI")
end

function AudioPanel.Start()
    -- Subscriptions attach in Build (the panel can be rebuilt on demand);
    -- Start keeps the lifecycle protocol complete and idempotent.
end

function AudioPanel:Build(parent)
    if _services == nil then
        logWarn("Build called before Init")
        return nil
    end
    if _root ~= nil then
        _root:Destroy()
        _root = nil
    end
    _destroyed = false

    -- Nil-safety: default to the widget root when the entry script builds
    -- panels without an explicit container (same default ExportDialog uses).
    if parent == nil then
        local widget = _services.Widget
        parent = (widget ~= nil) and widget.Root or nil
    end

    local UiLib = _services.UiLib
    local L = _services.L

    _root = UiLib.Frame({
        Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = parent,
    })

    -- scrollable body holding the three sections
    local body = UiLib.Frame({
        Size = UDim2.fromScale(1, 1),
        BackgroundTransparency = 1, Parent = _root,
        Padding = {
            Left = UDim.new(0, 8), Right = UDim.new(0, 8),
            Top = UDim.new(0, 6), Bottom = UDim.new(0, 6),
        },
    })
    local list = UiLib.ScrollList(body)

    -- section frames persist for the panel lifetime; Refresh() only
    -- rebuilds their content children (add/master inputs keep user state).
    _sectAdd = UiLib.Section(list.Frame, L.Get("Add") .. " " .. L.Get("SoundId"))
    _sectAdd.Parent.LayoutOrder = 1
    _sectTracks = UiLib.Section(list.Frame, L.Get("Tracks"))
    _sectTracks.Parent.LayoutOrder = 2
    _sectMaster = UiLib.Section(list.Frame, L.Get("MasterVolume"))
    _sectMaster.Parent.LayoutOrder = 3

    rebuildAddSection()
    rebuildMasterSection()

    -- Refresh triggers (contract): TrackAdded / TrackRemoved / KeysChanged /
    -- ProjectChanged. Everything funnels through the deferred queueRefresh.
    local engine = _services.Engine
    if engine ~= nil then
        for _, signalName in ipairs({ "TrackAdded", "TrackRemoved", "ProjectChanged" }) do
            _maid:GiveTask(engine[signalName]:Connect(function()
                queueRefresh()
            end))
        end
        _maid:GiveTask(engine.KeysChanged:Connect(function(track)
            if track == nil or track.Kind == "Audio" then
                queueRefresh()
            end
        end))
    end

    -- Async length probes: duration labels start at the 0 fallback and
    -- upgrade when Audio.SoundLengthResolved lands (the Audio module's own
    -- informational signal, defined in AudioController.luau).
    local audio = _services.Audio
    if audio ~= nil and audio.SoundLengthResolved ~= nil then
        _maid:GiveTask(audio.SoundLengthResolved:Connect(function()
            queueRefresh()
        end))
    end

    self:Refresh()
    return _root
end

function AudioPanel:Refresh()
    if _root == nil or _services == nil or _destroyed then
        return
    end
    rebuildTracksSection()
    if _masterSlider ~= nil then
        local audio = _services.Audio
        _masterSlider.SetValue((audio ~= nil) and audio:GetMasterVolume() or 1)
    end
end

function AudioPanel.Destroy()
    _destroyed = true
    if _maid ~= nil then
        _maid:Clean()
    end
    if _root ~= nil then
        pcall(function() _root:Destroy() end)
        _root = nil
    end
    _sectAdd, _sectTracks, _sectMaster = nil, nil, nil
    _soundIdBox, _volumeBox, _speedBox, _offsetBox, _loopCheck = nil, nil, nil, nil, nil
    _masterSlider = nil
    _soundIdDraft, _committedSoundId = "", nil
    _refreshQueued = false
end

return AudioPanel
