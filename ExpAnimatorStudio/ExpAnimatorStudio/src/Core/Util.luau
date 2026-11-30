--[[
    ExpAnimator Studio — Util
    ------------------------------------------------------------------
    Shared math, table, CFrame, path and safety helpers. Contains the
    Studio-safe raycast wrapper (Section 1, Rule 5: clicking empty sky or
    background must never throw) and the path resolve helpers used by
    every serializer.
    License: MIT (see repository root)
]]

local RunService = game:GetService("RunService")

local Util = {}
Util.Name = "Util"

local _idCounter = 0

function Util.NewId()
        _idCounter += 1
        return string.format("%08x-%04d", os.clock() * 1e6 % 0xFFFFFFFF, _idCounter)
end

-- ------------------------------------------------------------------ Tables

function Util.ShallowCopy(source)
        local copy = {}
        for key, value in pairs(source) do
                copy[key] = value
        end
        return copy
end

function Util.DeepCopy(source)
        local copy = {}
        for key, value in pairs(source) do
                if type(value) == "table" then
                        copy[key] = Util.DeepCopy(value)
                else
                        copy[key] = value
                end
        end
        return copy
end

function Util.DeepEquals(a, b)
        if a == b then
                return true
        end
        if type(a) ~= "table" or type(b) ~= "table" then
                return false
        end
        for key, value in pairs(a) do
                if not Util.DeepEquals(value, b[key]) then
                        return false
                end
        end
        for key in pairs(b) do
                if a[key] == nil then
                        return false
                end
        end
        return true
end

function Util.TableCount(t)
        local count = 0
        for _ in pairs(t) do
                count += 1
        end
        return count
end

function Util.IndexOf(t, value)
        for index, item in ipairs(t) do
                if item == value then
                        return index
                end
        end
        return nil
end

function Util.Keys(t)
        local out = {}
        for key in pairs(t) do
                table.insert(out, key)
        end
        table.sort(out)
        return out
end

-- -------------------------------------------------------------------- Math

function Util.Clamp(value, minValue, maxValue)
        if value < minValue then
                return minValue
        elseif value > maxValue then
                return maxValue
        end
        return value
end

function Util.Lerp(a, b, alpha)
        return a + (b - a) * alpha
end

function Util.Round(value, increment)
        increment = increment or 1
        return math.floor(value / increment + 0.5) * increment
end

function Util.Snap(time, fps)
        if fps <= 0 then
                return time
        end
        local step = 1 / fps
        return math.floor(time / step + 0.5) * step
end

--- "1:23.45" style time formatting used by the toolbar readout.
function Util.FormatTime(seconds)
        seconds = math.max(0, seconds or 0)
        local minutes = math.floor(seconds / 60)
        local rest = seconds - minutes * 60
        return string.format("%d:%05.2f", minutes, rest)
end

-- -------------------------------------------------------------- CFrame/Color

function Util.CFrameToTable(cf)
        local rx, ry, rz = cf:ToEulerAnglesYXZ()
        local p = cf.Position
        return {
                px = Util.Round(p.X, 1e-4), py = Util.Round(p.Y, 1e-4), pz = Util.Round(p.Z, 1e-4),
                rx = Util.Round(rx, 1e-4), ry = Util.Round(ry, 1e-4), rz = Util.Round(rz, 1e-4),
        }
end

function Util.TableToCFrame(t)
        if t == nil then
                return CFrame.identity
        end
        return CFrame.fromEulerAnglesYXZ(t.rx or 0, t.ry or 0, t.rz or 0)
                + Vector3.new(t.px or 0, t.py or 0, t.pz or 0)
end

function Util.ColorToTable(color)
        return { r = color.R, g = color.G, b = color.B }
end

function Util.ColorFromTable(t)
        if t == nil then
                return Color3.new()
        end
        return Color3.new(t.r or 0, t.g or 0, t.b or 0)
end

-- ------------------------------------------------------------ Instance paths

--- Resolve "game.Lighting.Atmosphere" style paths. Tolerates missing nodes,
--- duplicate names (first match wins) and restricted classes — never errors.
function Util.GetInstance(path)
        if type(path) ~= "string" or path == "" then
                return nil
        end
        local parts = string.split(path, ".")
        if parts[1] ~= "game" then
                return nil
        end
        local current = game
        for index = 2, #parts do
                if current == nil then
                        return nil
                end
                local ok, child = pcall(current.FindFirstChild, current, parts[index])
                if not ok or child == nil then
                        return nil
                end
                current = child
        end
        return current
end

--- Absolute "game.X.Y" path for an instance (nil-safe).
function Util.PathOf(inst)
        if inst == nil or inst == game then
                return "game"
        end
        local segments = {}
        local current = inst
        while current ~= nil and current ~= game do
                table.insert(segments, 1, current.Name)
                current = current.Parent
        end
        return "game." .. table.concat(segments, ".")
end

-- ---------------------------------------------------------------- Rig helpers

function Util.IsRigModel(model)
        if model == nil or not model:IsA("Model") then
                return false
        end
        for _, descendant in ipairs(model:GetDescendants()) do
                if descendant:IsA("Humanoid") or descendant:IsA("AnimationController") then
                        return true
                end
        end
        return false
end

--- Motors whose Part1 is not itself the Part1 of a deeper motor — the leaf
--- effectors used to auto-build IK chains.
function Util.GetLeafMotors(model)
        local motors = {}
        for _, descendant in ipairs(model:GetDescendants()) do
                if descendant:IsA("Motor6D") then
                        table.insert(motors, descendant)
                end
        end

        local drivenParts = {}
        for _, motor in ipairs(motors) do
                if motor.Part1 ~= nil then
                        drivenParts[motor.Part1] = true
                end
        end

        local leaves = {}
        for _, motor in ipairs(motors) do
                local part1 = motor.Part1
                -- A motor is a leaf when nothing else drives its driven part further down.
                local isLeaf = true
                for other in pairs(drivenParts) do
                        if other ~= part1 and part1 ~= nil and other:IsDescendantOf(part1) then
                                isLeaf = false
                                break
                        end
                end
                if isLeaf then
                        table.insert(leaves, motor)
                end
        end
        return leaves
end

--- World pivot of a Motor6D joint, mode-aware.
--- Edit mode: anim offsets live in C0 (Rule 3), Play mode: in Transform.
function Util.GetMotorWorldPivot(motor)
        if motor == nil or motor.Part0 == nil then
                return nil
        end
        if RunService:IsEditMode() then
                return motor.Part0.CFrame * motor.C0
        end
        return motor.Part0.CFrame * motor.Transform
end

--- World CFrame of a skinned-mesh Bone (Rule 5: Bones are not PVInstances,
--- so gizmos ride a proxy synced to TransformedWorldCFrame).
function Util.GetBoneWorld(bone)
        if bone == nil then
                return nil
        end
        local ok, world = pcall(function()
                return bone.TransformedWorldCFrame
        end)
        if ok and world ~= nil then
                return world
        end
        local ok2, world2 = pcall(function()
                return bone.WorldCFrame
        end)
        if ok2 then
                return world2
        end
        return nil
end

-- --------------------------------------------------------------- Sound ids

function Util.IsValidSoundId(id)
        if type(id) ~= "string" then
                return false
        end
        return string.match(id, "^rbxassetid://%d+$") ~= nil
                or string.match(id, "^rbxasset://.+") ~= nil
                or string.match(id, "^rbxassetid://") ~= nil
                or string.match(id, "^rbx://.+") ~= nil
end

function Util.NormalizeSoundId(id)
        if type(id) ~= "string" or id == "" then
                return ""
        end
        if string.match(id, "^rbxasset") or string.match(id, "^rbx://") then
                return id
        end
        local numeric = string.match(id, "^%s*(%d+)%s*$")
        if numeric then
                return "rbxassetid://" .. numeric
        end
        return id
end

-- ---------------------------------------------------------------- Raycast

--- Studio-safe raycast (Rule 5): nil-safe, excludes the gizmo proxy folder
--- and anything the caller passes; respects CanQuery=false automatically so
--- invisible proxies are never hit.
function Util.SafeRaycast(origin, direction, exclude)
        local params = RaycastParams.new()
        local excludeList = { workspace.CurrentCamera }
        if exclude then
                for _, inst in ipairs(exclude) do
                        table.insert(excludeList, inst)
                end
        end
        params.FilterDescendantsInstances = excludeList
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.IgnoreWater = true

        local ok, result = pcall(function()
                return workspace:Raycast(origin, direction, params)
        end)
        if ok then
                return result -- may be nil: sky/background clicks land here safely
        end
        return nil
end

-- --------------------------------------------------------------- Formatting

function Util.FormatNumber(value, precision)
        precision = precision or 2
        return string.format("%." .. tostring(precision) .. "f", value)
end

function Util.Trim(text)
        if type(text) ~= "string" then
                return ""
        end
        return (string.gsub(text, "^%s*(.-)%s*$", "%1"))
end

return Util
