--[[
    ExpAnimator Studio — CameraPanelUI
    ------------------------------------------------------------------
    Right-hand camera panel (contract §8): [Key From View], the
    Preview / Frustum / Path toggles, [Focus Nearest Key], the FOV and
    key-count readouts and the undo-aware [Clear Camera Keys] danger
    action. Pure view layer — mutations flow through Camera / Frustum /
    MotionPath / Engine so undo coverage (Section 1, Rule 6) stays
    centralized; the global `plugin` is never touched (Rule 1) and no
    UserInputService is used on this widget surface (Rule 2).
    License: MIT (see repository root)
]]

local Maid = require(script.Parent.Parent.Core.Maid)
local Util = require(script.Parent.Parent.Core.Util)
local KeyframeModel = require(script.Parent.Parent.Animation.KeyframeModel)

local CameraPanel = {}
CameraPanel.Name = "CameraPanel"

-- ================================================================== constants

--- Frozen camera target path (contract §5) — recognizes camera tracks and
--- anchors the FOV/key-count readouts.
local CAMERA_TARGET_PATH = "game.Workspace.CurrentCamera"

local DEFAULT_FOV = 70
local HEADER_HEIGHT = 30

-- ====================================================================== state

local _pluginRef = nil -- [Rule 1] captured reference; the global is never read here
local _services = nil
local _maid = nil
local _destroyed = false
local _signalsConnected = false
local _refreshQueued = false

local _root = nil
local _section = nil        -- section CONTENT frame (persists across refreshes)

-- widget references re-styled in place by Refresh (never rebuilt per tick)
local _previewCheck = nil
local _frustumCheck = nil
local _pathCheck = nil
local _fovLabel = nil
local _keyCountLabel = nil

-- ===================================================================== helpers

local function logWarn(message)
    warn("[ExpAnimator Studio] CameraPanel: " .. tostring(message))
end

--- Toast via the export dialog when it exists, console fallback otherwise
--- (pcall-guarded: the dialog belongs to another module's lifecycle).
local function toast(text, kind)
    local dialog = _services ~= nil and _services.ExportDialog or nil
    if dialog ~= nil and type(dialog.Toast) == "function" then
        local ok, err = pcall(dialog.Toast, dialog, tostring(text), kind or "info")
        if not ok then
            logWarn("toast failed: " .. tostring(err))
        end
    else
        logWarn(tostring(text))
    end
end

--- A track belongs to this panel when it is one of the two frozen camera
--- channels (Kind "Camera"/"Number" on the frozen path, contract §5).
local function isCameraTrack(track)
    return track ~= nil
        and (track.Kind == "Camera" or track.Kind == "Number")
        and track.TargetPath == CAMERA_TARGET_PATH
        and (track.Property == "CFrame" or track.Property == "FieldOfView")
end

local function countKeys(track)
    if track == nil then
        return 0
    end
    local ok, count = pcall(track.KeyCount, track)
    if ok and type(count) == "number" then
        return count
    end
    return 0
end

--- Resolve one of the two camera channels (contract §5) through the frozen
--- Camera contract getter (pcall-guarded: boot ordering or a missing module
--- must degrade the panel, never crash a signal handler).
---   "CFrame" -> Camera:GetCFrameTrack() (Kind "Camera")
---   "FieldOfView" -> Camera:GetFovTrack() (Kind "Number")
local function resolveCameraChannel(channel)
    local getter = (channel == "CFrame") and "GetCFrameTrack" or "GetFovTrack"

    local camera = _services ~= nil and _services.Camera or nil
    if camera == nil or type(camera[getter]) ~= "function" then
        return nil
    end
    local ok, track = pcall(function()
        return camera[getter](camera)
    end)
    if ok then
        return track
    end
    return nil
end

--- MotionPath belongs to another module owner; its presence and calls are
--- type/pcall-guarded everywhere (contract §5 exposes SetVisible only).
local function safePathVisible()
    local path = _services ~= nil and _services.MotionPath or nil
    if path == nil or type(path.IsVisible) ~= "function" then
        return false
    end
    local ok, visible = pcall(function()
        return path:IsVisible()
    end)
    return ok and visible == true
end

--- FOV readout source (contract §8): while preview is enabled show the
--- SAMPLED fov at the playhead; otherwise the live editor camera's FOV.
--- Falls back to 70 whenever neither source can be read.
local function currentFovDisplay()
    local camera = _services ~= nil and _services.Camera or nil
    local previewing = false
    if camera ~= nil and type(camera.IsPreviewEnabled) == "function" then
        local ok, enabled = pcall(camera.IsPreviewEnabled, camera)
        previewing = ok and enabled == true
    end

    if previewing then
        local fovTrack = resolveCameraChannel("FieldOfView")
        if fovTrack ~= nil then
            local engine = _services.Engine
            local playhead = (engine ~= nil and tonumber(engine.Playhead)) or 0
            local ok, value = pcall(fovTrack.Sample, fovTrack, playhead)
            if ok and type(value) == "number" then
                return math.clamp(value, 1, 120)
            end
        end
        return DEFAULT_FOV
    end

    local okCamera, liveFov = pcall(function()
        local cam = workspace.CurrentCamera
        return cam ~= nil and cam.FieldOfView or nil
    end)
    if okCamera and type(liveFov) == "number" then
        return math.clamp(liveFov, 1, 120)
    end
    return DEFAULT_FOV
end

--- Nearest camera-CFrame key to the playhead (nil when the track is empty).
local function findNearestKey()
    local track = resolveCameraChannel("CFrame")
    if track == nil then
        return nil
    end
    local ok, keys = pcall(track.GetKeys, track)
    if not ok or type(keys) ~= "table" then
        return nil
    end
    local engine = _services.Engine
    local playhead = (engine ~= nil and tonumber(engine.Playhead)) or 0
    local nearest, bestDelta = nil, math.huge
    for _, key in ipairs(keys) do
        local delta = math.abs(key.Time - playhead)
        if delta < bestDelta then
            nearest, bestDelta = key, delta
        end
    end
    return nearest
end

-- ================================================================ clear keys

--- Fallback for Engine builds missing ClearTrackKeysWithUndo: remove every
--- key of `track` and push ONE undo command (Undo/Redo pair) so the clear
--- stays reversible (Rule 6 parity with the engine's own operation).
--- Skips the push during undo/redo replay (UndoStack.Busy contract).
local function clearTrackKeysFallback(track)
    if track == nil then
        return 0
    end
    local ok, keys = pcall(track.GetKeys, track)
    if not ok or type(keys) ~= "table" or #keys == 0 then
        return 0
    end

    local serialized = {}
    for _, key in ipairs(keys) do
        table.insert(serialized, key:Serialize())
    end
    for _, key in ipairs(keys) do
        pcall(track.RemoveKey, track, key)
    end
    -- Engine.KeysChanged is the refresh heartbeat for key edits; the
    -- fallback path bypasses Engine ops, so fire it manually.
    pcall(function()
        _services.Engine.KeysChanged:Fire(track)
    end)

    local undo = _services.Engine.Undo
    if undo ~= nil and undo.Busy ~= true then
        pcall(function()
            undo:Push({
                Name = "Clear " .. tostring(track.Name),
                Undo = function()
                    for _, s in ipairs(serialized) do
                        track:AddKey(s.Time, KeyframeModel.DeserializeValue(s.Value), s)
                    end
                    _services.Engine.KeysChanged:Fire(track)
                end,
                Redo = function()
                    for _, key in ipairs(track:GetKeys()) do
                        track:RemoveKey(key)
                    end
                    _services.Engine.KeysChanged:Fire(track)
                end,
            })
        end)
    end
    return #serialized
end

local function onClearCameraKeys()
    local engine = _services ~= nil and _services.Engine or nil
    if engine == nil then
        return
    end
    local cframeTrack = resolveCameraChannel("CFrame")
    local fovTrack = resolveCameraChannel("FieldOfView")
    local removed = countKeys(cframeTrack) + countKeys(fovTrack)
    if removed == 0 then
        toast(_services.L.Get("KeyCount", 0), "info")
        return
    end

    if type(engine.ClearTrackKeysWithUndo) == "function" then
        -- [Rule 6] the engine's frozen undo-aware clear (one command per
        -- track); pcall guards the calls themselves. nil tracks are safe —
        -- the engine method guards its own argument.
        for _, track in ipairs({ cframeTrack, fovTrack }) do
            pcall(function()
                engine:ClearTrackKeysWithUndo(track)
            end)
        end
    else
        -- Engine without the frozen method: clear locally, one undo pair.
        clearTrackKeysFallback(cframeTrack)
        clearTrackKeysFallback(fovTrack)
    end

    toast(string.format("%s (%d)", _services.L.Get("ClearCameraKeys"), removed), "info")
    CameraPanel:Refresh()
end

-- ===================================================================== actions

local function onKeyFromView()
    local camera = _services ~= nil and _services.Camera or nil
    local engine = _services ~= nil and _services.Engine or nil
    if camera == nil or engine == nil then
        logWarn("Key From View unavailable (Camera/Engine missing)")
        return
    end
    local playhead = tonumber(engine.Playhead) or 0
    local ok, err = pcall(function() camera:KeyFromView(playhead) end)
    if not ok then
        logWarn("KeyFromView failed: " .. tostring(err))
        return
    end
    toast(string.format("%s @ %s", _services.L.Get("KeyFromView"),
        Util.FormatTime(playhead)), "info")
    CameraPanel:Refresh()
end

local function onFocusNearestKey()
    local key = findNearestKey()
    if key == nil then
        toast(_services.L.Get("KeyCount", 0), "info")
        return
    end
    local camera = _services ~= nil and _services.Camera or nil
    local ok = false
    if camera ~= nil and type(camera.FocusKey) == "function" then
        ok = pcall(function()
            camera:FocusKey(key)
        end)
    else
        -- Contract parity: FocusKey(key) IS Engine:SetPlayhead(key.Time).
        ok = pcall(function()
            _services.Engine:SetPlayhead(key.Time)
        end)
    end
    if not ok then
        logWarn("FocusNearestKey: focus failed")
        return
    end
    toast(string.format("%s @ %s", _services.L.Get("FocusNearestKey"),
        Util.FormatTime(key.Time)), "info")
end

-- ============================================================== subscriptions

--- Coalesce signal bursts (project load fires several) into one deferred
--- refresh so a burst costs a single repaint.
local function queueRefresh()
    if _refreshQueued or _destroyed then
        return
    end
    _refreshQueued = true
    task.defer(function()
        _refreshQueued = false
        if not _destroyed then
            CameraPanel:Refresh()
        end
    end)
end

--- Shared toggle dispatcher: pcall-guarded contract call per service name
--- (Camera:EnablePreview / Frustum:SetVisible / MotionPath:SetVisible).
--- Missing modules degrade to a toast instead of erroring.
local function callToggleMethod(serviceField, methodName, checked)
    local service = _services[serviceField]
    if service == nil or type(service[methodName]) ~= "function" then
        if serviceField == "MotionPath" then
            toast(_services.L.Get("Path") .. " — module unavailable", "info")
        end
        return
    end
    local ok, err = pcall(function()
        service[methodName](service, checked)
    end)
    if not ok then
        logWarn(serviceField .. ":" .. methodName .. " failed: " .. tostring(err))
    end
end

--- Checkbox sync helper: SetChecked never fires OnChanged, so syncing here
--- cannot create feedback loops.
local function syncToggle(check, ok, value)
    if check ~= nil and ok then
        check.SetChecked(value == true)
    end
end

--- Wire the Engine subscriptions once (idempotent; called from Start AND
--- Build so the panel works whichever ordering MainPlugin uses).
local function connectEngineSignals()
    if _signalsConnected or _services == nil or _maid == nil then
        return
    end
    local engine = _services.Engine
    if engine == nil then
        return
    end
    _signalsConnected = true

    -- Camera-track-only refreshers (contract §8): TrackAdded / TrackRemoved
    -- / KeysChanged carry a track argument; StateChanged / ProjectChanged
    -- fire bare and always qualify.
    for _, signalName in ipairs({ "TrackAdded", "TrackRemoved", "KeysChanged" }) do
        _maid:GiveTask(engine[signalName]:Connect(function(track)
            if isCameraTrack(track) then
                queueRefresh()
            end
        end))
    end
    for _, signalName in ipairs({ "StateChanged", "ProjectChanged" }) do
        _maid:GiveTask(engine[signalName]:Connect(function()
            queueRefresh()
        end))
    end

    -- Playhead movement: cheap label-only updates (no rebuilds while
    -- playing) plus preview re-sync so Engine:Stop's internal
    -- Camera:DisablePreview is mirrored in the checkbox immediately.
    _maid:GiveTask(engine.PlayheadChanged:Connect(function()
        if _root == nil or _destroyed then
            return
        end
        if _fovLabel ~= nil then
            _fovLabel.Text = string.format("%s: %s°", _services.L.Get("FOV"),
                Util.FormatNumber(currentFovDisplay(), 1))
        end
        if _previewCheck ~= nil and _services.Camera ~= nil then
            local okPreview, enabledNow = pcall(_services.Camera.IsPreviewEnabled, _services.Camera)
            syncToggle(_previewCheck, okPreview, enabledNow)
        end
    end))

    -- Widget visibility: resync toggles when the window reopens.
    local widget = _services.Widget
    if widget ~= nil and widget.VisibilityChanged ~= nil then
        _maid:GiveTask(widget.VisibilityChanged:Connect(function(visible)
            if visible then
                queueRefresh()
            end
        end))
    end
end

-- ====================================================================== build

function CameraPanel:Build(parent)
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
    _root = UiLib.Frame({
        Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = parent,
    })

    -- ------------------------------------------------------------- header
    local header = UiLib.Frame({
        Size = UDim2.new(1, 0, 0, HEADER_HEIGHT), BackgroundColor3 = "SecondBackground",
        BorderSizePixel = 0, Parent = _root,
        Padding = { Left = UDim.new(0, 8), Right = UDim.new(0, 8) },
        List = {
            FillDirection = Enum.FillDirection.Horizontal,
            Padding = UDim.new(0, 6),
            VerticalAlignment = Enum.VerticalAlignment.Center,
        },
    })
    UiLib.Label(_services.Icons.Get("Camera"), {
        Size = UDim2.new(0, 16, 0, 16), TextSize = 14, TextColor3 = "Accent", Parent = header,
    })
    UiLib.Label(_services.L.Get("GroupCamera"), {
        Size = UDim2.new(1, -24, 0, 16), TextSize = 14, FontWeight = "Bold",
        TextColor3 = "Text", TextXAlignment = Enum.TextXAlignment.Left, Parent = header,
    })

    -- --------------------------------------------------------------- body
    local body = UiLib.Frame({
        Size = UDim2.new(1, 0, 1, -HEADER_HEIGHT), Position = UDim2.new(0, 0, 0, HEADER_HEIGHT),
        BackgroundTransparency = 1, Parent = _root,
        Padding = {
            Left = UDim.new(0, 8), Right = UDim.new(0, 8),
            Top = UDim.new(0, 6), Bottom = UDim.new(0, 6),
        },
    })
    local scroll = UiLib.ScrollList(body).Frame

    _section = UiLib.Section(scroll, _services.L.Get("GroupCamera"))
    _section.Parent.LayoutOrder = 1

    -- [Key From View] — primary action (contract §8)
    -- (accent styling with explicit tokens — UiLib.Button forwards unknown
    -- prop keys like "Primary" into applyProps, which would error)
    UiLib.Button(_services.L.Get("KeyFromView"), {
        Size = UDim2.new(1, 0, 0, 28), TextSize = 14,
        BackgroundColor3 = "Accent", TextColor3 = "AccentText",
        LayoutOrder = 1, Parent = _section, OnClick = onKeyFromView,
    })

    -- Preview toggle → Camera:EnablePreview (Rule 6 snapshot/restore owner)
    _previewCheck = UiLib.Checkbox({
        Size = UDim2.new(1, 0, 0, 22), Checked = false,
        Label = _services.L.Get("CameraPreview"), LayoutOrder = 2, Parent = _section,
        OnChanged = function(checked)
            callToggleMethod("Camera", "EnablePreview", checked)
            CameraPanel:Refresh()
        end,
    })

    -- Frustum toggle → Frustum:SetVisible
    _frustumCheck = UiLib.Checkbox({
        Size = UDim2.new(1, 0, 0, 22), Checked = false,
        Label = _services.L.Get("Frustum"), LayoutOrder = 3, Parent = _section,
        OnChanged = function(checked)
            callToggleMethod("Frustum", "SetVisible", checked)
        end,
    })

    -- Path toggle → MotionPath:SetVisible (pcall-guard: other module owner)
    _pathCheck = UiLib.Checkbox({
        Size = UDim2.new(1, 0, 0, 22), Checked = false,
        Label = _services.L.Get("Path"), LayoutOrder = 4, Parent = _section,
        OnChanged = function(checked)
            callToggleMethod("MotionPath", "SetVisible", checked)
        end,
    })

    UiLib.Separator(_section).LayoutOrder = 5

    -- [Focus Nearest Key] — playhead jumps to the closest camera key
    UiLib.Button(_services.L.Get("FocusNearestKey"), {
        Size = UDim2.new(1, 0, 0, 24), TextSize = 13,
        LayoutOrder = 6, Parent = _section, OnClick = onFocusNearestKey,
    })

    -- FOV readout: live camera FOV, or the sampled value while previewing
    _fovLabel = UiLib.Label("", {
        Size = UDim2.new(1, 0, 0, 18), TextSize = 12, FontWeight = "Mono",
        TextColor3 = "SubText", TextXAlignment = Enum.TextXAlignment.Left,
        LayoutOrder = 7, Parent = _section,
    })

    -- Key count readout via L.Get("KeyCount", n)
    _keyCountLabel = UiLib.Label("", {
        Size = UDim2.new(1, 0, 0, 18), TextSize = 12, FontWeight = "Mono",
        TextColor3 = "SubText", TextXAlignment = Enum.TextXAlignment.Left,
        LayoutOrder = 8, Parent = _section,
    })

    UiLib.Separator(_section).LayoutOrder = 9

    -- [Clear Camera Keys] — danger action: red text on the standard button
    -- surface (TextColor3 token string is theme-bound by UiLib.applyProps)
    UiLib.Button(_services.L.Get("ClearCameraKeys"), {
        Size = UDim2.new(1, 0, 0, 26), TextSize = 13,
        BackgroundColor3 = "Button", TextColor3 = "Error",
        LayoutOrder = 10, Parent = _section, OnClick = onClearCameraKeys,
    })

    connectEngineSignals()
    self:Refresh()
    return _root
end

-- ==================================================================== refresh

function CameraPanel:Refresh()
    if _root == nil or _services == nil or _destroyed then
        return
    end

    -- key count on the camera CFrame channel (L.Get("KeyCount", n))
    if _keyCountLabel ~= nil then
        _keyCountLabel.Text = _services.L.Get("KeyCount", countKeys(resolveCameraChannel("CFrame")))
    end

    -- FOV readout (live camera FOV, or sampled while previewing)
    if _fovLabel ~= nil then
        _fovLabel.Text = string.format("%s: %s°", _services.L.Get("FOV"),
            Util.FormatNumber(currentFovDisplay(), 1))
    end

    -- toggle sync (SetChecked never fires OnChanged — no feedback loops)
    local camera = _services.Camera
    if camera ~= nil then
        local okPreview, previewEnabled = pcall(camera.IsPreviewEnabled, camera)
        syncToggle(_previewCheck, okPreview, previewEnabled)
    end
    local frustum = _services.Frustum
    if frustum ~= nil and type(frustum.IsVisible) == "function" then
        local okVisible, frustumVisible = pcall(frustum.IsVisible, frustum)
        syncToggle(_frustumCheck, okVisible, frustumVisible)
    end
    if _pathCheck ~= nil then
        _pathCheck.SetChecked(safePathVisible())
    end
end

-- =================================================================== lifecycle

function CameraPanel.Init(pluginRef, services)
    -- [Rule 1] pluginRef arrives as a parameter; the global is never read here.
    _pluginRef = pluginRef
    _services = services
    _maid = Maid.new("CameraPanelUI")
    _destroyed = false
end

function CameraPanel.Start()
    connectEngineSignals()
end

function CameraPanel.Destroy()
    _destroyed = true
    if _maid ~= nil then
        _maid:Clean()
    end
    _signalsConnected, _refreshQueued = false, false
    if _root ~= nil then
        pcall(function()
            _root:Destroy()
        end)
        _root = nil
    end
    _section = nil
    _previewCheck, _frustumCheck, _pathCheck = nil, nil, nil
    _fovLabel, _keyCountLabel = nil, nil
end

return CameraPanel
