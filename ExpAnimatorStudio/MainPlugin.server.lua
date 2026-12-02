--!strict
-- ExpAnimator Studio — MainPlugin: the ONLY file allowed to touch `plugin`
local ModulesFolder = script:WaitForChild("Modules")

local Constants = require(ModulesFolder:WaitForChild("Constants"))
local TimelineEngine = require(ModulesFolder:WaitForChild("TimelineEngine"))
local RigController = require(ModulesFolder:WaitForChild("RigController"))
local ProjectManager = require(ModulesFolder:WaitForChild("ProjectManager"))
local ViewportGizmos = require(ModulesFolder:WaitForChild("ViewportGizmos"))
local EasyWeld = require(ModulesFolder:WaitForChild("EasyWeld"))
local CharacterInserter = require(ModulesFolder:WaitForChild("CharacterInserter"))
local PoseLibrary = require(ModulesFolder:WaitForChild("PoseLibrary"))
local CutscenePlayerTemplate = require(ModulesFolder:WaitForChild("CutscenePlayerTemplate"))
local Exporter = require(ModulesFolder:WaitForChild("Exporter"))
local CurveEditorUI = require(ModulesFolder:WaitForChild("CurveEditorUI"))
local ToolsDrawerUI = require(ModulesFolder:WaitForChild("ToolsDrawerUI"))
local TimelineUI = require(ModulesFolder:WaitForChild("TimelineUI"))
local ProjectHubUI = require(ModulesFolder:WaitForChild("ProjectHubUI"))

local plugin = script:FindFirstAncestorOfClass("Plugin") or _G.plugin
assert(plugin, "ExpAnimator Studio must run as a Studio plugin")

-- =====================================================================
-- Widget
-- =====================================================================
local info = DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Bottom, false, false, 1280, 460, 980, 380)
local widget = nil
if plugin.CreateDockWidgetPluginGuiAsync then
	local ok, result = pcall(function()
		return plugin:CreateDockWidgetPluginGuiAsync("ExpAnimatorStudioMain2", info)
	end)
	if ok then
		widget = result
	end
end
if not widget then
	widget = plugin:CreateDockWidgetPluginGui("ExpAnimatorStudioMain2", info)
end
widget.Title = "ExpAnimator Studio"
widget.Name = "ExpAnimatorStudio"

-- =====================================================================
-- ctx
-- =====================================================================
local Theme = Constants.Theme

local toastLabel = Instance.new("TextLabel")
toastLabel.Name = "Toast"
toastLabel.Size = UDim2.new(0, 420, 0, 22)
toastLabel.Position = UDim2.new(0.5, -210, 1, -28)
toastLabel.BackgroundColor3 = Theme.Panel
toastLabel.BackgroundTransparency = 0.15
toastLabel.TextColor3 = Theme.Text
toastLabel.Font = Theme.FontMain
toastLabel.TextSize = 12
toastLabel.TextXAlignment = Enum.TextXAlignment.Left
toastLabel.Text = ""
toastLabel.BorderSizePixel = 0
toastLabel.Visible = false
toastLabel.Active = false
toastLabel.ZIndex = 500
toastLabel.Parent = widget
local toastCorner = Instance.new("UICorner")
toastCorner.CornerRadius = UDim.new(0, 4)
toastCorner.Parent = toastLabel

local lastToast = 0
local function Notify(message: string, kind: string?)
	toastLabel.Text = (kind == "danger" and "✖ " or kind == "warn" and "⚠ " or "✔ ") .. message
	toastLabel.TextColor3 = kind == "danger" and Color3.fromRGB(255, 120, 120)
		or (kind == "warn" and Color3.fromRGB(255, 200, 100) or Theme.Text)
	toastLabel.Visible = true
	lastToast = os.clock()
	task.delay(3, function()
		if lastToast <= os.clock() - 2.9 then
			toastLabel.Visible = false
		end
	end)
end

local Changed = Instance.new("BindableEvent")
local FrameChanged = Instance.new("BindableEvent")
local RigChanged = Instance.new("BindableEvent")

local AudioHost = Instance.new("Frame")
AudioHost.Name = "AudioHost"
AudioHost.Size = UDim2.new(0, 0, 0, 0)
AudioHost.Position = UDim2.new(0, 0, 0, 0)
AudioHost.BackgroundTransparency = 1
AudioHost.Visible = false
AudioHost.Parent = widget

local ctx = {
	Widget = widget,
	Theme = Theme,
	AudioHost = AudioHost,
	Notify = Notify,
	Core = { Changed = Changed, FrameChanged = FrameChanged, RigChanged = RigChanged },
	-- per-user settings that survive Studio restarts
	Settings = {
		Get = function(key)
			local ok, v = pcall(function()
				return plugin:GetSetting("ExpAnim_" .. key)
			end)
			return ok and v or nil
		end,
		Set = function(key, value)
			pcall(function()
				plugin:SetSetting("ExpAnim_" .. key, value)
			end)
		end,
	},
}
ctx.AddSelected = function()
	TimelineUI._AddSelected()
end
ctx.OnHubShown = function()
	ViewportGizmos.SetPicking(false)
	ViewportGizmos.Unbind()
end
ctx.OnProjectOpened = function()
	task.defer(function()
		pcall(function()
			TimelineUI.AutoFit()
			TimelineUI:Refresh()
		end)
	end)
end

-- =====================================================================
-- Init order
-- =====================================================================
TimelineEngine:Init(plugin, ctx)
RigController:Init(plugin, ctx)
ProjectManager:Init(plugin, ctx, { TimelineEngine = TimelineEngine })
ViewportGizmos:Init(plugin, ctx, { TimelineEngine = TimelineEngine, RigController = RigController })
TimelineEngine:SetGizmos(ViewportGizmos)
EasyWeld:Init(plugin, ctx, { TimelineEngine = TimelineEngine, RigController = RigController })
CharacterInserter:Init(plugin, ctx, { RigController = RigController })
PoseLibrary:Init(plugin, ctx, { RigController = RigController, TimelineEngine = TimelineEngine })
Exporter:Init(plugin, ctx, { TimelineEngine = TimelineEngine, RigController = RigController, CutscenePlayerTemplate = CutscenePlayerTemplate })
CurveEditorUI:Init(plugin, ctx, { TimelineEngine = TimelineEngine, parentFrame = nil })
ToolsDrawerUI:Init(plugin, ctx, {
	TimelineEngine = TimelineEngine,
	RigController = RigController,
	PoseLibrary = PoseLibrary,
	EasyWeld = EasyWeld,
	CharacterInserter = CharacterInserter,
	Exporter = Exporter,
	ViewportGizmos = ViewportGizmos,
	parentFrame = nil,
})
ProjectHubUI:Init(plugin, ctx, { TimelineEngine = TimelineEngine, ProjectManager = ProjectManager })
TimelineUI:Init(plugin, ctx, {
	TimelineEngine = TimelineEngine,
	ProjectManager = ProjectManager,
	ProjectHubUI = ProjectHubUI,
	CurveEditorUI = CurveEditorUI,
	ToolsDrawerUI = ToolsDrawerUI,
	ViewportGizmos = ViewportGizmos,
	Exporter = Exporter,
})

-- Build UI when the widget first opens (parentFrames need real sizes)
local built = false
local function BuildOnce()
	if built then
		return true
	end
	built = true
	-- container frames inside the widget for ToolsDrawer + CurveEditor are built by TimelineUI:Build
	local ok, err = pcall(function()
		TimelineUI:Build(widget)
		ProjectHubUI.Build(widget)
		-- start on the project screen
		ProjectHubUI.Show()
	end)
	if not ok then
		built = false
		warn("[ExpAnimator] UI build failed: " .. tostring(err))
		Notify("UI error: " .. tostring(err), "danger")
		return false
	end
	return true
end

-- =====================================================================
-- Toolbar button (single toggle)
-- =====================================================================
local toolbarButton = plugin:CreateToolbar("ExpAnimator Studio"):CreateButton(
	"ExpAnimator",
	"Toggle ExpAnimator Studio panel",
	""
)
toolbarButton.ClickableWhenViewportHidden = true

local function SyncButton()
	toolbarButton:SetActive(widget.Enabled)
end

toolbarButton.Click:Connect(function()
	BuildOnce()
	widget.Enabled = not widget.Enabled
	SyncButton()
end)

widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	if widget.Enabled then
		BuildOnce()
	end
	SyncButton()
end)

-- =====================================================================
-- v2: single toolbar button only — every action lives inside the panel.
-- (The old PluginActions created a wall of toolbar buttons, so they were
--  removed on purpose. Do not re-add them.)
-- =====================================================================

-- =====================================================================
-- Cleanup
-- =====================================================================
local cleaned = false
local function Cleanup()
	if cleaned then
		return
	end
	cleaned = true
	pcall(function()
		ProjectHubUI.AutoSaveNow()
	end)
	ProjectHubUI:Cleanup()
	TimelineEngine:Stop()
	TimelineEngine:Cleanup()
	ViewportGizmos.Cleanup()
	TimelineUI:Cleanup()
	ToolsDrawerUI:Cleanup()
	RigController:Cleanup()
	Changed:Destroy()
	FrameChanged:Destroy()
	RigChanged:Destroy()
end

plugin.Unloading:Connect(Cleanup)
plugin.Deactivation:Connect(function()
	-- Studio took the mouse back (another tool was picked): stop limb picking,
	-- keep the gizmo handles visible
	ViewportGizmos.OnDeactivated()
end)

-- closing the panel gives the viewport mouse back to Studio
widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	if not widget.Enabled then
		ViewportGizmos.SetPicking(false)
		ViewportGizmos.Unbind()
	end
end)

Notify("ExpAnimator Studio ready", "ok")
