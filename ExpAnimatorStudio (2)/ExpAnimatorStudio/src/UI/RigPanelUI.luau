--[[
    ExpAnimator Studio — RigPanelUI
    ------------------------------------------------------------------
    Right-hand rig panel: rig binding, per-rig joint/bone picker, FK/IK
    posing mode with IK chain controls, and the pose library. Pure view
    layer — every mutation flows through Rigs / Posing / IK / PoseLib /
    Engine so the Edit-vs-Play posing split (Section 1, Rule 3) and the
    undo coverage (Rule 6) stay centralized in their owner modules.
    License: MIT (see repository root)
]]

local Config = require(script.Parent.Parent.Core.Config)
local Maid = require(script.Parent.Parent.Core.Maid)
local Util = require(script.Parent.Parent.Core.Util)

local RigPanel = {}
RigPanel.Name = "RigPanel"

-- ============================================================== state

local _pluginRef = nil -- [Rule 1] captured reference; the global is never touched here
local _services = nil
local _maid = nil
local _destroyed = false
local _refreshQueued = false

local _root = nil
local _headerIcon = nil
local _headerName = nil
local _headerCount = nil
local _sectRigs = nil      -- section CONTENT frames (kept across refreshes)
local _sectJoints = nil
local _sectMode = nil
local _sectPoses = nil
local _posesBox = nil

local _rigRowById = {}       -- [rigId] -> row button (highlight map)
local _jointRowByTarget = {} -- ["M:Name" | "B:Name"] -> row button

local _activeRigId = nil     -- first bound rig or last row-clicked (task spec 2)
local _activeJoint = nil     -- "M:Name" | "B:Name"
local _ikChainIndex = nil
local _mode = "FK"           -- local fallback until services.Posing exists

local _connRigsInvalidated = nil
local _connJointActivated = nil

local HEADER_HEIGHT = 30
local POSE_BUTTON_AREA = 164 -- reserved width of the Apply/Stamp/Delete cluster

-- forward declarations (mutually recursive rebuild helpers)
local rebuildRigs, rebuildJoints, rebuildMode, rebuildPoses
local setActiveRig, selectJoint, setMode

-- ============================================================== helpers

local function logWarn(message)
    warn("[ExpAnimator Studio] RigPanel: " .. tostring(message))
end

--- Toast via the export dialog when it exists, console fallback otherwise.
--- kinds: "info" | "success" | "error".
local function toast(text, kind)
    local dialog = _services ~= nil and _services.ExportDialog or nil
    if dialog ~= nil and type(dialog.Toast) == "function" then
        local ok, err = pcall(function()
            dialog:Toast(tostring(text), kind or "info")
        end)
        if not ok then
            logWarn("toast failed: " .. tostring(err))
        end
    else
        logWarn(text)
    end
end

--- Destroy every child of a section content frame except its layout/padding
--- (rebuild-safety: the section frames themselves survive across refreshes).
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

local function rigCountsText(rig)
    return string.format("%d %s / %d %s",
        tonumber(rig.JointCount) or 0, _services.L.Get("Joints"),
        tonumber(rig.BoneCount) or 0, _services.L.Get("Bones"))
end

--- Status text for the active IK chain's pole hint ("Pole: auto" until set).
local function poleStatusText(chain)
    if chain == nil then
        return ""
    end
    if chain.Pole == nil then
        return _services.L.Get("PoleHint")
    end
    return string.format("Pole: (%s, %s, %s)",
        Util.FormatNumber(chain.Pole.X, 1),
        Util.FormatNumber(chain.Pole.Y, 1),
        Util.FormatNumber(chain.Pole.Z, 1))
end

--- Left-aligned truncated label pinned inside a row (name/subtext pattern).
local function rowLabel(parent, text, props)
    props = props or {}
    return _services.UiLib.Label(text, {
        Position = props.Position, Size = props.Size,
        TextSize = props.TextSize or 12, FontWeight = props.FontWeight,
        TextColor3 = props.TextColor3 or "Text",
        TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
        Parent = parent,
    })
end

--- Muted hint label used for empty states inside section content
--- (`mono` renders the pole-status line in the code font).
local function hintLabel(parent, text, order, height, mono)
    return _services.UiLib.Label(text, {
        Size = UDim2.new(1, 0, 0, height or 18), TextSize = mono and 11 or 12,
        FontWeight = mono and "Mono" or nil, TextColor3 = "SubText",
        TextWrapped = (height or 18) > 20,
        TextXAlignment = Enum.TextXAlignment.Left, Parent = parent, LayoutOrder = order,
    })
end

local function getRigList()
    if _services == nil or _services.Rigs == nil then
        return {}
    end
    local ok, rigs = pcall(function() return _services.Rigs.GetRigs() end)
    if ok and type(rigs) == "table" then
        return rigs
    end
    return {}
end

local function findRig(rigId)
    if rigId == nil then
        return nil
    end
    for _, rig in ipairs(getRigList()) do
        if rig.Id == rigId then
            return rig
        end
    end
    return nil
end

--- Posing mode: Posing:GetMode is authoritative once the module exists;
--- otherwise the panel keeps its own fallback choice.
local function currentMode()
    local posing = _services ~= nil and _services.Posing or nil
    if posing ~= nil then
        local ok, mode = pcall(function() return posing:GetMode() end)
        if ok and (mode == "FK" or mode == "IK") then
            _mode = mode
            return mode
        end
    end
    return _mode
end

-- ============================================================== painting

local function paintHeader()
    if _headerName == nil or _services == nil then
        return
    end
    local rig = findRig(_activeRigId)
    if rig ~= nil then
        _headerName.Text = tostring(rig.Name or "?")
        _headerCount.Text = rigCountsText(rig)
    else
        _headerName.Text = _services.L.Get("None")
        _headerCount.Text = ""
    end
end

--- Shared painter: the row keyed by activeId wears a SelectionSoft fill,
--- every other row stays transparent (task spec 1b highlight behavior).
local function paintHighlight(map, activeId)
    local theme = _services ~= nil and _services.Theme or nil
    if theme == nil then
        return
    end
    for key, row in pairs(map) do
        if row.Parent ~= nil then
            if key == activeId then
                row.BackgroundColor3 = theme:Get("SelectionSoft")
                row.BackgroundTransparency = 0
            else
                row.BackgroundTransparency = 1
            end
        end
    end
end

local function paintRigHighlight()
    paintHighlight(_rigRowById, _activeRigId)
end

local function paintJointHighlight()
    paintHighlight(_jointRowByTarget, _activeJoint)
end

-- ============================================================== subscriptions

--- Connect Posing.JointActivated once the Posing module has been built.
--- Safe to call repeatedly (idempotent until the connection exists).
local function connectPosingSignal()
    if _connJointActivated ~= nil or _destroyed then
        return
    end
    local posing = _services ~= nil and _services.Posing or nil
    if posing == nil or posing.JointActivated == nil then
        return -- Posing not built yet; retried on every Refresh
    end
    _connJointActivated = posing.JointActivated:Connect(function(rigId, target)
        if _destroyed or _root == nil then
            return
        end
        if rigId ~= nil and rigId ~= _activeRigId then
            -- Another view activated a joint on a different rig: follow it.
            _activeRigId = rigId
            _activeJoint, _ikChainIndex = nil, nil
            paintHeader()
            rebuildRigs()
            rebuildMode()
            rebuildPoses()
        end
        if type(target) == "string" then
            _activeJoint = target
            paintJointHighlight()
        end
    end)
end

--- Coalesce RigsInvalidated bursts (bind/unbind/link may fire several
--- signals in one frame) into a single deferred refresh.
local function queueRefresh()
    if _refreshQueued or _destroyed then
        return
    end
    _refreshQueued = true
    task.defer(function()
        _refreshQueued = false
        if not _destroyed then
            RigPanel:Refresh()
        end
    end)
end

--- Validate the active rig against the bound set; fall back to the first
--- bound rig (task spec 2) and keep Posing informed.
local function syncActiveRig()
    local rigs = getRigList()
    for _, rig in ipairs(rigs) do
        if rig.Id == _activeRigId then
            return
        end
    end
    _activeRigId, _activeJoint, _ikChainIndex = nil, nil, nil
    local first = rigs[1]
    if first ~= nil then
        _activeRigId = first.Id
        local posing = _services ~= nil and _services.Posing or nil
        if posing ~= nil then
            pcall(function() posing:SetActiveRig(_activeRigId) end)
        end
    end
end

-- ============================================================== click handlers

local function bindRigClicked()
    -- [Rule 1] no global plugin access — the selection arrives through the
    -- Selections service inside RigController.BindRig(nil).
    local ok, rigId, err = pcall(function()
        return _services.Rigs.BindRig(nil)
    end)
    if not ok then
        logWarn("BindRig error: " .. tostring(rigId))
        toast(_services.L.Get("NotARig"), "error")
        return
    end
    if rigId == nil then
        toast(err ~= nil and tostring(err) or _services.L.Get("NotARig"), "error")
        return
    end
    local rig = findRig(rigId)
    if rig ~= nil then
        toast(_services.L.Get("RigBound", tostring(rig.Name or "?"),
            tonumber(rig.JointCount) or 0, tonumber(rig.BoneCount) or 0), "success")
    end
    if _activeRigId == nil then
        -- First bound rig becomes active; the deferred RigsInvalidated
        -- refresh rebuilds every section with the new state.
        setActiveRig(rigId, false)
    end
end

local function resetBindPoseClicked(rigId)
    -- [Rule 3] restore semantics live in RigController: C0 returns to the
    -- frozen restC0 snapshot, bone.Transform to identity. The snapshot is
    -- never rewritten — this panel only triggers the restore.
    local ok, err = pcall(function() _services.Rigs.ResetBindPose(rigId) end)
    if not ok then
        logWarn("ResetBindPose failed: " .. tostring(err))
        toast(tostring(err), "error")
        return
    end
    toast(_services.L.Get("BindPoseReset"), "success")
end

local function removeRigClicked(rigId)
    if _services.IK ~= nil then
        -- Release a possibly-active IK gizmo before the rig disappears
        -- ([Rule 5] hygiene: no orphaned handles or proxy parts).
        pcall(function() _services.IK:EndDrag() end)
    end
    local ok, err = pcall(function() _services.Rigs.UnbindRig(rigId) end)
    if not ok then
        logWarn("UnbindRig failed: " .. tostring(err))
        toast(tostring(err), "error")
        return
    end
    if _activeRigId == rigId then
        _activeRigId, _activeJoint, _ikChainIndex = nil, nil, nil
    end
    -- UnbindRig fires Engine.RigsInvalidated, driving the deferred refresh
    -- of every section (including the new active-rig fallback).
end

local function beginIKDrag()
    local rig = findRig(_activeRigId)
    if rig == nil or _ikChainIndex == nil or _services.IK == nil then
        logWarn("IK drag needs an active rig and chain")
        return
    end
    -- [Rule 3] every drag frame re-solves the chain and applies through
    -- RigController:ApplyPose (Edit: C0 = restC0 * anim, Play: Transform).
    -- [Rule 5] the end-effector handle rides the CoreGui proxy part owned
    -- by GizmoManager; release is wired inside IK itself.
    local ok, started, err = pcall(function()
        return _services.IK:BeginDrag(rig.Id, _ikChainIndex)
    end)
    if not ok then
        logWarn("BeginDrag error: " .. tostring(started))
        return
    end
    if started ~= true then
        logWarn("BeginDrag declined for chain " .. tostring(_ikChainIndex) .. ": " .. tostring(err))
    end
end

local function setPoleFromCamera()
    local rig = findRig(_activeRigId)
    if rig == nil or _ikChainIndex == nil or _services.IK == nil then
        logWarn("Pole hint needs an active rig and chain")
        return
    end
    local camera = workspace.CurrentCamera
    if camera == nil then
        logWarn("No CurrentCamera available for the pole hint")
        return
    end
    -- Spec: park the pole 10 studs in front of the current camera view.
    local focus = camera.CFrame.Position + camera.CFrame.LookVector * 10
    local ok, err = pcall(function()
        _services.IK:SetPoleHint(rig.Id, _ikChainIndex, focus)
    end)
    if not ok then
        logWarn("SetPoleHint failed: " .. tostring(err))
        toast(tostring(err), "error")
        return
    end
    toast(string.format("Pole: (%s, %s, %s)", Util.FormatNumber(focus.X, 1),
        Util.FormatNumber(focus.Y, 1), Util.FormatNumber(focus.Z, 1)), "success")
    rebuildMode()
end

local function applyPoseClicked(rigId, poseName)
    -- NOTE: PoseLibrary functions are dot-defined — colon calls would pass
    -- the module table as rigId and break every pose lookup.
    local ok, applied, err = pcall(function()
        return _services.PoseLib.ApplyToRig(rigId, poseName)
    end)
    if not ok then
        logWarn("ApplyToRig failed: " .. tostring(applied))
        toast(tostring(applied), "error")
        return
    end
    if applied == false then
        toast(tostring(err or poseName), "error")
        return
    end
    toast(_services.L.Get("ApplyPose") .. ": " .. poseName, "success")
end

local function stampPoseClicked(rigId, poseName)
    -- [Rule 6] stamping writes keys at the playhead through PoseLib's
    -- undo-aware pipeline — the panel never mutates tracks directly.
    local ok, stamped, err = pcall(function()
        return _services.PoseLib.StampToTimeline(rigId, poseName)
    end)
    if not ok then
        logWarn("StampToTimeline failed: " .. tostring(stamped))
        toast(tostring(stamped), "error")
        return
    end
    if stamped == false then
        toast(tostring(err or poseName), "error")
        return
    end
    toast(_services.L.Get("StampPose") .. ": " .. poseName, "success")
end

local function deletePoseClicked(poseName)
    local ok, deleted, err = pcall(function()
        return _services.PoseLib.DeletePose(poseName)
    end)
    if not ok then
        logWarn("DeletePose failed: " .. tostring(deleted))
        toast(tostring(deleted), "error")
        return
    end
    if deleted == false then
        toast(tostring(err or poseName), "error")
        return
    end
    rebuildPoses()
end

local function savePoseClicked()
    local rig = findRig(_activeRigId)
    if rig == nil then
        toast(_services.L.Get("NoRigsBound"), "error")
        return
    end
    local box = _posesBox
    local name = (box ~= nil) and Util.Trim(box.Text) or ""
    if name == "" then
        toast(_services.L.Get("PoseNamePlaceholder"), "info")
        return
    end
    local ok, saved, err = pcall(function()
        return _services.PoseLib.SavePose(rig.Id, name)
    end)
    if not ok then
        logWarn("SavePose error: " .. tostring(saved))
        toast(_services.L.Get("SaveFailed", tostring(saved)), "error")
        return
    end
    if saved == false then
        toast(_services.L.Get("SaveFailed", tostring(err or "?")), "error")
        return
    end
    if box ~= nil and box.Parent ~= nil then
        box.Text = ""
    end
    toast(_services.L.Get("SavedTo", name), "success")
    rebuildPoses()
end

local function copyPoseClicked()
    local rig = findRig(_activeRigId)
    if rig == nil then
        toast(_services.L.Get("NoRigsBound"), "error")
        return
    end
    local ok, err = pcall(function() _services.PoseLib.CopyPose(rig.Id) end)
    if not ok then
        logWarn("CopyPose failed: " .. tostring(err))
        toast(tostring(err), "error")
        return
    end
    toast(_services.L.Get("CopyPose"), "success")
end

local function pastePoseClicked()
    local rig = findRig(_activeRigId)
    if rig == nil then
        toast(_services.L.Get("NoRigsBound"), "error")
        return
    end
    -- [Rule 6] stampToTimeline = true: the pasted pose lands as keys at the
    -- playhead via the undo-aware PoseLib/Engine path.
    local ok, err = pcall(function() _services.PoseLib.PastePose(rig.Id, true) end)
    if not ok then
        logWarn("PastePose failed: " .. tostring(err))
        toast(tostring(err), "error")
        return
    end
    toast(_services.L.Get("PastePose"), "success")
    rebuildPoses()
end

-- ============================================================== row builders

local function buildRigRow(rig, index)
    local UiLib = _services.UiLib
    local rigId = rig.Id
    local row = UiLib.Button("", {
        Size = UDim2.new(1, 0, 0, 34), BackgroundColor3 = "TrackRowAlt",
        BackgroundTransparency = 1, CornerRadius = 4, AutoButtonColor = false,
        TextSize = 12, Parent = _sectRigs, LayoutOrder = index,
        OnClick = function()
            setActiveRig(rigId, true)
        end,
    })
    rowLabel(row, tostring(rig.Name or "?"), {
        Position = UDim2.new(0, 8, 0, 3), Size = UDim2.new(1, -68, 0, 15),
        TextSize = 13, FontWeight = "Bold",
    })
    rowLabel(row, rigCountsText(rig), {
        Position = UDim2.new(0, 8, 0, 18), Size = UDim2.new(1, -68, 0, 12),
        TextSize = 11, TextColor3 = "SubText",
    })
    UiLib.IconButton("Loop", {
        Size = UDim2.new(0, 24, 0, 24), Position = UDim2.new(1, -56, 0, 5),
        BackgroundColorTransparency = 1, TextColor3 = "Text", TextSize = 15,
        ToolTip = _services.L.Get("ResetBindPose"), Parent = row,
        OnClick = function()
            resetBindPoseClicked(rigId)
        end,
    })
    UiLib.IconButton("Trash", {
        Size = UDim2.new(0, 24, 0, 24), Position = UDim2.new(1, -28, 0, 5),
        BackgroundColorTransparency = 1, TextColor3 = "Error", TextSize = 15,
        ToolTip = _services.L.Get("RemoveRig"), Parent = row,
        OnClick = function()
            removeRigClicked(rigId)
        end,
    })
    return row
end

--- One joint/bone picker row. kindMeta comes from Config.TRACK_KINDS
--- (Motor icon for joints, Bone icon for bones — task spec 1b).
local function buildTargetRow(target, kindMeta, order)
    local UiLib = _services.UiLib
    local row = UiLib.Button("", {
        Size = UDim2.new(1, 0, 0, 22), BackgroundColor3 = "TrackRowAlt",
        BackgroundTransparency = 1, CornerRadius = 3, AutoButtonColor = false,
        TextSize = 12, Parent = _sectJoints, LayoutOrder = order,
        OnClick = function()
            selectJoint(target)
        end,
    })
    UiLib.Label(_services.Icons.Get(kindMeta.Icon), {
        Position = UDim2.new(0, 6, 0, 0), Size = UDim2.new(0, 18, 1, 0),
        TextSize = 12, TextColor3 = kindMeta.Color, Parent = row,
    })
    rowLabel(row, string.sub(target, 3), {
        Position = UDim2.new(0, 28, 0, 0), Size = UDim2.new(1, -34, 1, 0),
    })
    return row
end

local function buildPoseRow(rigId, pose, order)
    local UiLib = _services.UiLib
    local poseName = tostring(pose.Name or "?")
    local row = UiLib.Frame({
        Size = UDim2.new(1, 0, 0, 28), BackgroundColor3 = "TrackRow",
        BackgroundTransparency = 1, CornerRadius = 4,
        Parent = _sectPoses, LayoutOrder = order,
    })
    rowLabel(row, poseName, {
        Position = UDim2.new(0, 6, 0, 2), Size = UDim2.new(1, -POSE_BUTTON_AREA, 0, 13),
    })
    rowLabel(row, string.format("%s · %d",
        tostring(pose.RigName or "?"), tonumber(pose.JointCount) or 0), {
        Position = UDim2.new(0, 6, 0, 15), Size = UDim2.new(1, -POSE_BUTTON_AREA, 0, 11),
        TextSize = 10, TextColor3 = "SubText",
    })
    local actions = {
        { Key = "ApplyPose", Width = 48, Offset = -POSE_BUTTON_AREA + 8, Danger = false,
            OnClick = function()
                applyPoseClicked(rigId, poseName)
            end },
        { Key = "StampPose", Width = 54, Offset = -104, Danger = false,
            OnClick = function()
                stampPoseClicked(rigId, poseName)
            end },
        { Key = "DeletePose", Width = 50, Offset = -50, Danger = true,
            OnClick = function()
                deletePoseClicked(poseName)
            end },
    }
    for _, action in ipairs(actions) do
        UiLib.Button(_services.L.Get(action.Key), {
            Size = UDim2.new(0, action.Width, 0, 22), Position = UDim2.new(1, action.Offset, 0, 3),
            TextSize = 11, TextColor3 = action.Danger and "Error" or "ButtonText",
            Parent = row, OnClick = action.OnClick,
        })
    end
    return row
end

-- ============================================================== rebuilders

rebuildRigs = function()
    if _sectRigs == nil or _services == nil then
        return
    end
    clearContent(_sectRigs)
    local UiLib = _services.UiLib
    local rigs = getRigList()

    -- Primary accent styling is applied with explicit tokens (UiLib.Button
    -- forwards unknown prop keys like "Primary" into applyProps, which would
    -- error on TextButton).
    UiLib.Button(_services.L.Get("AddRig"), {
        Size = UDim2.new(1, 0, 0, 26), TextSize = 13,
        BackgroundColor3 = "Accent", TextColor3 = "AccentText",
        Parent = _sectRigs, LayoutOrder = 0, OnClick = bindRigClicked,
    })

    _rigRowById = {}
    if #rigs == 0 then
        hintLabel(_sectRigs, _services.L.Get("NoRigsBound"), 1, 30)
        return
    end
    for index, rig in ipairs(rigs) do
        _rigRowById[rig.Id] = buildRigRow(rig, index)
    end
    paintRigHighlight()
end

rebuildJoints = function()
    if _sectJoints == nil or _services == nil then
        return
    end
    clearContent(_sectJoints)
    _jointRowByTarget = {}

    local rig = findRig(_activeRigId)
    if rig == nil then
        hintLabel(_sectJoints, _services.L.Get("None"), 0)
        return
    end

    local jointNames = {}
    local okJoints, joints = pcall(function() return _services.Rigs.GetJointNames(rig.Id) end)
    if okJoints and type(joints) == "table" then
        jointNames = joints
    end
    local boneNames = {}
    local okBones, bones = pcall(function() return _services.Rigs.GetBoneNames(rig.Id) end)
    if okBones and type(bones) == "table" then
        boneNames = bones
    end

    local order = 0
    local groups = {
        { Names = jointNames, Key = "Joints", Meta = Config.TRACK_KINDS.Motor, Prefix = "M:" },
        { Names = boneNames, Key = "Bones", Meta = Config.TRACK_KINDS.Bone, Prefix = "B:" },
    }
    for _, group in ipairs(groups) do
        if #group.Names > 0 then
            order += 1
            hintLabel(_sectJoints, string.format("%s · %d", _services.L.Get(group.Key), #group.Names), order)
            for _, name in ipairs(group.Names) do
                order += 1
                local target = group.Prefix .. name
                _jointRowByTarget[target] = buildTargetRow(target, group.Meta, order)
            end
        end
    end
    if next(_jointRowByTarget) == nil then
        order += 1
        hintLabel(_sectJoints, _services.L.Get("None"), order)
    end
    paintJointHighlight()
end

rebuildMode = function()
    if _sectMode == nil or _services == nil then
        return
    end
    clearContent(_sectMode)
    local UiLib = _services.UiLib
    local rig = findRig(_activeRigId)
    local mode = currentMode()

    -- FK / IK toggle. [Rule 3] the mode decides whether posing ends up in
    -- C0 (Edit) or Transform (Play); the panel only forwards the choice.
    local toggleRow = UiLib.Row(_sectMode, { Height = 26, LayoutOrder = 1 })
    local toggleSpecs = {
        { Key = "FKMode", Mode = "FK", Order = 1 },
        { Key = "IKMode", Mode = "IK", Order = 2 },
    }
    for _, spec in ipairs(toggleSpecs) do
        local active = (spec.Mode == mode)
        UiLib.Button(_services.L.Get(spec.Key), {
            Size = UDim2.new(0.5, -2, 1, 0), TextSize = 13,
            BackgroundColor3 = active and "Accent" or "Button",
            TextColor3 = active and "AccentText" or "ButtonText",
            Parent = toggleRow, LayoutOrder = spec.Order,
            OnClick = function()
                setMode(spec.Mode)
            end,
        })
    end

    if rig == nil then
        if mode == "IK" then
            hintLabel(_sectMode, _services.L.Get("NoRigsBound"), 2, 26)
        end
        return
    end
    if mode ~= "IK" then
        return
    end

    -- IK chain picker (chains are auto-built from leaf motors by IK).
    local chains = {}
    local okChains, chainList = pcall(function() return _services.IK.GetChains(rig.Id) end)
    if okChains and type(chainList) == "table" then
        chains = chainList
    end

    local chainIndex = _ikChainIndex
    if _services.IK ~= nil then
        local okActive, stored = pcall(function() return _services.IK:GetActiveChain(rig.Id) end)
        if okActive and type(stored) == "number" then
            chainIndex = stored
        end
    end
    if chainIndex == nil or chains[chainIndex] == nil then
        chainIndex = (#chains > 0) and 1 or nil
    end
    _ikChainIndex = chainIndex

    if #chains == 0 then
        hintLabel(_sectMode, _services.L.Get("IKChain") .. ": " .. _services.L.Get("None"), 10)
        return
    end

    local chainRow = UiLib.Row(_sectMode, { Height = 24, LayoutOrder = 10 })
    UiLib.Label(_services.L.Get("IKChain"), {
        Size = UDim2.new(0, 62, 1, 0), TextSize = 12, TextColor3 = "SubText",
        TextXAlignment = Enum.TextXAlignment.Left, Parent = chainRow,
    })
    local options = {}
    for index, chain in ipairs(chains) do
        table.insert(options, { Value = index, Text = tostring(chain.Name or ("Chain " .. index)) })
    end
    UiLib.Dropdown({
        Parent = chainRow, Width = 148, Value = chainIndex, Options = options,
        OnChanged = function(value)
            if type(value) ~= "number" then
                return
            end
            _ikChainIndex = value
            if _services.IK ~= nil then
                local ok, err = pcall(function()
                    _services.IK:SetActiveChain(rig.Id, value)
                end)
                if not ok then
                    logWarn("SetActiveChain failed: " .. tostring(err))
                end
            end
            rebuildMode()
        end,
    })

    -- Drag + pole controls.
    local actionRow = UiLib.Row(_sectMode, { Height = 26, LayoutOrder = 11 })
    UiLib.Button("Begin IK Drag", {
        Size = UDim2.new(0, 118, 1, 0), TextSize = 12,
        Parent = actionRow, LayoutOrder = 1, OnClick = beginIKDrag,
    })
    UiLib.Button(_services.L.Get("PoleHint"), {
        Size = UDim2.new(1, -122, 1, 0), TextSize = 12, Parent = actionRow,
        LayoutOrder = 2, ToolTip = "Pole hint: click to set from the current camera view",
        OnClick = setPoleFromCamera,
    })
    hintLabel(_sectMode, poleStatusText(chains[chainIndex]), 12, 18, true)
end

rebuildPoses = function()
    if _sectPoses == nil or _services == nil then
        return
    end
    clearContent(_sectPoses)
    local UiLib = _services.UiLib
    _posesBox = nil

    local rig = findRig(_activeRigId)
    if rig == nil then
        hintLabel(_sectPoses, _services.L.Get("NoRigsBound"), 0, 30)
        return
    end

    -- name field + save button
    local nameRow = UiLib.Row(_sectPoses, { Height = 26, LayoutOrder = 1 })
    _posesBox = UiLib.TextBox({
        Placeholder = _services.L.Get("PoseNamePlaceholder"),
        Size = UDim2.new(1, -86, 1, 0), TextSize = 13, Parent = nameRow,
    })
    UiLib.Button(_services.L.Get("SavePose"), {
        Size = UDim2.new(0, 82, 1, 0), TextSize = 12,
        Parent = nameRow, OnClick = savePoseClicked,
    })

    -- clipboard row
    local clipRow = UiLib.Row(_sectPoses, { Height = 24, LayoutOrder = 2 })
    UiLib.Button(_services.L.Get("CopyPose"), {
        Size = UDim2.new(0.5, -2, 1, 0), TextSize = 12,
        Parent = clipRow, LayoutOrder = 1, OnClick = copyPoseClicked,
    })
    UiLib.Button(_services.L.Get("PastePose"), {
        Size = UDim2.new(0.5, -2, 1, 0), TextSize = 12,
        Parent = clipRow, LayoutOrder = 2, OnClick = pastePoseClicked,
    })

    -- saved pose list
    local poses = {}
    local okList, listed = pcall(function() return _services.PoseLib.ListPoses() end)
    if okList and type(listed) == "table" then
        poses = listed
    end

    if #poses == 0 then
        hintLabel(_sectPoses, _services.L.Get("None"), 3)
        return
    end
    for index, pose in ipairs(poses) do
        buildPoseRow(rig.Id, pose, 2 + index)
    end
end

-- ============================================================== selection

setActiveRig = function(rigId, rebuildDependents)
    if _activeRigId ~= rigId then
        _activeRigId = rigId
        _activeJoint, _ikChainIndex = nil, nil
        local posing = _services ~= nil and _services.Posing or nil
        if posing ~= nil then
            -- Keep Posing's rig in sync so viewport gizmos follow the panel
            -- ([Rule 3] all posing state funnels through the Posing/Rigs
            -- pipeline; this panel never writes C0/Transform itself).
            pcall(function() posing:SetActiveRig(rigId) end)
        end
        paintHeader()
    end
    paintRigHighlight()
    if rebuildDependents then
        rebuildJoints()
        rebuildMode()
        rebuildPoses()
    end
end

selectJoint = function(target)
    if type(target) ~= "string" then
        return
    end
    _activeJoint = target
    local posing = _services ~= nil and _services.Posing or nil
    if posing ~= nil then
        -- [Rule 3] the target string ("M:Name" / "B:Name") is the posing
        -- currency; Posing turns it into Rigs:ApplyPose calls. pcall keeps
        -- the panel alive while Posing is not built yet.
        local ok, err = pcall(function() posing:SetActiveJoint(target) end)
        if not ok then
            logWarn("SetActiveJoint failed: " .. tostring(err))
        end
    end
    paintJointHighlight()
end

setMode = function(mode)
    if mode ~= "FK" and mode ~= "IK" then
        return
    end
    _mode = mode
    if mode == "FK" and _services.IK ~= nil then
        -- Switching away from IK releases any live drag session.
        pcall(function() _services.IK:EndDrag() end)
    end
    local posing = _services ~= nil and _services.Posing or nil
    if posing ~= nil then
        local ok, err = pcall(function() posing:SetMode(mode) end)
        if not ok then
            logWarn("SetMode failed: " .. tostring(err))
        end
    end
    rebuildMode()
end

-- ============================================================== lifecycle

function RigPanel.Init(pluginRef, services)
    -- [Rule 1] the plugin reference arrives as a parameter; the global
    -- `plugin` is only ever touched inside MainPlugin.server.luau.
    _pluginRef = pluginRef
    _services = services
    _maid = Maid.new("RigPanelUI")
end

function RigPanel:Build(parent)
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

    -- header: active rig identity (task spec 2)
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
    _headerIcon = UiLib.Label(_services.Icons.Get("Rig"), {
        Size = UDim2.new(0, 16, 0, 16), TextSize = 14, TextColor3 = "Accent", Parent = header,
    })
    _headerName = UiLib.Label(_services.L.Get("None"), {
        Size = UDim2.new(1, -130, 0, 16), TextSize = 14, FontWeight = "Bold",
        TextColor3 = "Text", TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd, Parent = header,
    })
    _headerCount = UiLib.Label("", {
        Size = UDim2.new(0, 118, 0, 16), TextSize = 11, FontWeight = "Mono",
        TextColor3 = "SubText", TextXAlignment = Enum.TextXAlignment.Right, Parent = header,
    })

    -- scrollable body holding the four sections
    local body = UiLib.Frame({
        Size = UDim2.new(1, 0, 1, -HEADER_HEIGHT), Position = UDim2.new(0, 0, 0, HEADER_HEIGHT),
        BackgroundTransparency = 1, Parent = _root,
        Padding = {
            Left = UDim.new(0, 8), Right = UDim.new(0, 8),
            Top = UDim.new(0, 6), Bottom = UDim.new(0, 6),
        },
    })
    local list = UiLib.ScrollList(body)
    local scroll = list.Frame

    -- section frames persist for the panel lifetime; Refresh() only
    -- rebuilds their content children (task spec 6).
    _sectRigs = UiLib.Section(scroll, _services.L.Get("GroupRigs"))
    _sectRigs.Parent.LayoutOrder = 1
    _sectJoints = UiLib.Section(scroll, _services.L.Get("Joints"))
    _sectJoints.Parent.LayoutOrder = 2
    _sectMode = UiLib.Section(scroll, _services.L.Get("Mode"))
    _sectMode.Parent.LayoutOrder = 3
    _sectPoses = UiLib.Section(scroll, _services.L.Get("PoseLibrary"))
    _sectPoses.Parent.LayoutOrder = 4

    -- subscriptions (task spec 3)
    local engine = _services.Engine
    if engine ~= nil and engine.RigsInvalidated ~= nil then
        -- A rebuild must not stack a second listener on the same signal.
        if _connRigsInvalidated ~= nil then
            pcall(function()
                _connRigsInvalidated:Disconnect()
            end)
            _connRigsInvalidated = nil
        end
        _connRigsInvalidated = engine.RigsInvalidated:Connect(function()
            queueRefresh()
        end)
    end
    connectPosingSignal()

    self:Refresh()
    return _root
end

function RigPanel:Refresh()
    if _root == nil or _services == nil or _destroyed then
        return
    end
    connectPosingSignal()
    syncActiveRig()
    paintHeader()
    rebuildRigs()
    rebuildJoints()
    rebuildMode()
    rebuildPoses()
end

--- Select a joint/bone for posing. Target format: "M:Right Shoulder" or
--- "B:BoneName" (nil clears the highlight — TimelineUI passes nil when a
--- non-rig track row is selected).
function RigPanel:SelectJoint(target)
    if _root == nil or _services == nil or _destroyed then
        return
    end
    if target == nil then
        _activeJoint = nil
        paintJointHighlight()
        return
    end
    local prefix = string.sub(tostring(target), 1, 2)
    if prefix ~= "M:" and prefix ~= "B:" then
        logWarn("SelectJoint: unsupported target '" .. tostring(target) .. "'")
        return
    end
    selectJoint(tostring(target))
end

function RigPanel.Destroy()
    _destroyed = true
    for _, conn in ipairs({ _connRigsInvalidated, _connJointActivated }) do
        if conn ~= nil then
            pcall(function()
                conn:Disconnect()
            end)
        end
    end
    _connRigsInvalidated = nil
    _connJointActivated = nil
    if _root ~= nil then
        pcall(function()
            _root:Destroy()
        end)
        _root = nil
    end
    if _maid ~= nil then
        _maid:Clean()
    end
    table.clear(_rigRowById)
    table.clear(_jointRowByTarget)
    _headerIcon, _headerName, _headerCount = nil, nil, nil
    _sectRigs, _sectJoints, _sectMode, _sectPoses, _posesBox = nil, nil, nil, nil, nil
    _activeRigId, _activeJoint, _ikChainIndex = nil, nil, nil
end

return RigPanel
