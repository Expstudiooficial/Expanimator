--[[
    ExpAnimator Studio — GizmoManager
    ------------------------------------------------------------------
    Owner of Section 1, Rule 5 — every viewport adornment in the suite.

    ENFORCED RULES:
      * Handles / ArcHandles / SphereHandleAdornment / WireframeHandleAdornment
        are parented STRICTLY to CoreGui (never StarterGui).
      * PVInstance-adornee workaround: Bones cannot be adorned directly
        (they inherit from Attachment), so all Bone / joint-pivot gizmos
        ride ONE reusable invisible proxy Part per role, parented to
        workspace.CurrentCamera, with Archivable=false, Anchored=true,
        CanCollide=false, CanQuery=false, CanTouch=false, Transparency=1,
        Size=Vector3.one. CanQuery=false also keeps it invisible to
        SafeRaycast. Destroyed on deselect / unload.
      * WireframeHandleAdornments (motion paths, frustums) adorn
        workspace.Terrain with identity CFrame so local == world space,
        and use AlwaysOnTop = true together with ZIndex = -1 to dodge
        Studio's half-brightness dimming of ZIndex >= 0 lines.
    License: MIT (see repository root)
]]

local CoreGui = game:GetService("CoreGui")

local Maid = require(script.Parent.Parent.Core.Maid)
local Signal = require(script.Parent.Parent.Core.Signal)
local Config = require(script.Parent.Parent.Core.Config)

local GizmoManager = {}
GizmoManager.Name = "Gizmos"

GizmoManager.ProxySynced = Signal.new()

local _maid = Maid.new("GizmoManager")
local _folder = nil          -- CoreGui container
local _proxies = {}          -- [roleName] -> Part
local _handles = {}          -- ordered array: Handles / ArcHandles / SphereHandleAdornment
local _wires = {}            -- ordered array: WireframeHandleAdornments (owner-managed lifetime)
local _services = nil
local _pluginRef = nil

-- ============================================================== lifecycle

function GizmoManager.Init(pluginRef, services)
        _pluginRef = pluginRef
        _services = services
end

function GizmoManager.Start()
        _folder = Instance.new("Folder")
        _folder.Name = Config.COREGUI_FOLDER
        -- [Rule 5] CoreGui is the only legal parent for plugin adornments.
        local ok = pcall(function()
                _folder.Parent = CoreGui
        end)
        if not ok then
                warn("[ExpAnimator Studio] Could not parent gizmo folder to CoreGui — gizmos will be unavailable.")
                _folder = nil
        end
end

function GizmoManager.Destroy()
        GizmoManager.CleanupAll()
        _maid:Clean()
        GizmoManager.ProxySynced:Destroy()
end

-- ================================================================ proxies

--- Acquire (or return the existing) invisible proxy part for a role.
--- Callers sync it manually: proxy.CFrame = bone.TransformedWorldCFrame etc.
function GizmoManager.AcquireProxy(roleName)
        local existing = _proxies[roleName]
        if existing ~= nil and existing.Parent ~= nil then
                return existing
        end

        local camera = workspace.CurrentCamera
        if camera == nil then
                warn("[ExpAnimator Studio] AcquireProxy: no CurrentCamera to host the proxy part.")
                return nil
        end

        local proxy = Instance.new("Part")
        proxy.Name = Config.PROXY_NAMES[roleName] or ("ExpProxy_" .. roleName)
        proxy.Archivable = false            -- [Rule 5]
        proxy.Anchored = true               -- [Rule 5]
        proxy.CanCollide = false            -- [Rule 5]
        proxy.CanQuery = false              -- [Rule 5] + invisible to raycasts
        proxy.CanTouch = false              -- [Rule 5]
        proxy.Transparency = 1              -- [Rule 5]
        proxy.Size = Vector3.one            -- [Rule 5]
        proxy.Massless = true
        proxy.CFrame = CFrame.identity
        proxy.Parent = camera               -- [Rule 5] inside workspace.CurrentCamera

        _proxies[roleName] = proxy
        return proxy
end

function GizmoManager.GetProxy(roleName)
        local proxy = _proxies[roleName]
        if proxy ~= nil and proxy.Parent ~= nil then
                return proxy
        end
        return nil
end

--- Sync a proxy to a Bone's world transform (Rule 5 bone workaround).
function GizmoManager.SyncProxyToBone(roleName, bone)
        local proxy = _proxies[roleName]
        if proxy == nil or bone == nil then
                return
        end
        local world = bone.TransformedWorldCFrame
        if world ~= nil then
                proxy.CFrame = world
                GizmoManager.ProxySynced:Fire(roleName)
        end
end

function GizmoManager.ReleaseProxy(roleName)
        local proxy = _proxies[roleName]
        if proxy ~= nil then
                proxy:Destroy()
                _proxies[roleName] = nil
        end
end

function GizmoManager.ReleaseAllProxies()
        for roleName in pairs(_proxies) do
                GizmoManager.ReleaseProxy(roleName)
        end
end

-- ================================================================ handles

local function register(inst)
        table.insert(_handles, inst)
        return inst
end

--- Translation gizmo. props: {Adornee = PVInstance, Transparency?}
function GizmoManager.GetHandles(props)
        if _folder == nil then
                return nil
        end
        local handles = Instance.new("Handles")
        handles.Name = "ExpHandles"
        handles.Adornee = props.Adornee
        handles.Color = props.Color or BrickColor.new("White")
        handles.Transparency = props.Transparency or 0
        handles.LineThickness = props.LineThickness or 0.15
        -- Enum.HandsStyle only has Movement / Rotate (UseLocalSpace is a bool
        -- property, not an enum member — indexing it throws and would break
        -- every translation gizmo).
        handles.Style = props.Style or Enum.HandsStyle.Movement
        handles.ManualSelectionOnly = false
        handles.ShowHoverOutline = false
        handles.Visible = true
        handles.Parent = _folder
        return register(handles)
end

--- Rotation gizmo. props: {Adornee = PVInstance, ArcLength?}
function GizmoManager.GetArcHandles(props)
        if _folder == nil then
                return nil
        end
        local arcs = Instance.new("ArcHandles")
        arcs.Name = "ExpArcHandles"
        arcs.Adornee = props.Adornee
        arcs.Color = props.Color or BrickColor.new("White")
        arcs.Transparency = props.Transparency or 0
        -- ShowHoverOutline is not present on every Studio build's ArcHandles:
        -- a cosmetic preference must never fail the whole drag session.
        pcall(function()
                arcs.ShowHoverOutline = false
        end)
        arcs.Visible = true
        arcs.Parent = _folder
        return register(arcs)
end

--- Point highlight / pickup target. props: {Adornee, Radius, Color3, ClickCallback}
function GizmoManager.SphereAdornment(props)
        if _folder == nil then
                return nil
        end
        local sphere = Instance.new("SphereHandleAdornment")
        sphere.Name = "ExpSphere"
        sphere.Adornee = props.Adornee
        sphere.Radius = props.Radius or 0.5
        sphere.Color3 = props.Color3 or Color3.fromRGB(120, 255, 214)
        sphere.Transparency = props.Transparency or 0.4
        sphere.AlwaysOnTop = true
        sphere.ZIndex = -1                  -- [Rule 5] dodge line dimming
        sphere.Visible = true
        sphere.Parent = _folder
        if type(props.ClickCallback) == "function" then
                sphere.MouseButton1Down:Connect(function()
                        props.ClickCallback()
                end)
        end
        return register(sphere)
end

--- World-space wireframe layer (motion paths, frustums, IK debug).
--- Adorned to workspace.Terrain with identity CFrame => AddLine/AddPath
--- coordinates are raw world-space (Rule 5).
--- Wireframes are tracked SEPARATELY from _handles: their lifetime is owned
--- by the module that created them (MotionPath / Frustum destroy their own
--- overlay), so the frozen contract holds — ReleaseHandles() tears down only
--- Handles / ArcHandles / Sphere adornments, never a sibling's wireframe.
function GizmoManager.CreateWireframe(props)
        if _folder == nil or workspace.Terrain == nil then
                return nil
        end
        local wire = Instance.new("WireframeHandleAdornment")
        wire.Name = props.Name or "ExpWireframe"
        wire.Adornee = props.Adornee or workspace.Terrain
        wire.CFrame = CFrame.identity
        wire.Size = Vector3.one
        wire.Color3 = props.Color3 or Color3.fromRGB(23, 162, 232)
        wire.Transparency = props.Transparency or 0
        wire.LineThickness = props.LineThickness or 0.03
        -- [Rule 5] AlwaysOnTop + ZIndex = -1 avoids Studio's dimmed-line bug.
        wire.AlwaysOnTop = props.AlwaysOnTop ~= false
        wire.ZIndex = props.AlwaysOnTop == false and 0 or -1
        wire.Visible = true
        wire.Parent = _folder
        table.insert(_wires, wire)
        return wire
end

--- Destroy all live handles/adornments (deselect + unload path).
--- Wireframes are intentionally NOT touched (see CreateWireframe).
function GizmoManager.ReleaseHandles()
        for index = #_handles, 1, -1 do
                local inst = _handles[index]
                if inst ~= nil then
                        pcall(function()
                                inst:Destroy()
                        end)
                end
                _handles[index] = nil
        end
end

-- ================================================================ cleanup

--- plugin.Unloading path: destroy every CoreGui artifact we ever made.
function GizmoManager.CleanupAll()
        GizmoManager.ReleaseHandles()
        GizmoManager.ReleaseAllProxies()
        for index = #_wires, 1, -1 do
                local wire = _wires[index]
                if wire ~= nil then
                        pcall(function()
                                wire:Destroy()
                        end)
                end
                _wires[index] = nil
        end
        if _folder ~= nil then
                pcall(function()
                        _folder:Destroy()
                end)
                _folder = nil
        end
end

return GizmoManager
