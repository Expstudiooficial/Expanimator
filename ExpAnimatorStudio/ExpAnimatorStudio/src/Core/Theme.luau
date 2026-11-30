--[[
    ExpAnimator Studio — Theme
    ------------------------------------------------------------------
    Studio ThemeService-aware palette (Section 1, engineering standard:
    plugin UI must follow the user's dark/light Studio theme). Every GUI
    element created through UiLib binds its colors here, so a theme
    switch restyles the whole editor live.
    License: MIT (see repository root)
]]

local StudioThemeService = settings().Studio.Theme

local Signal = require(script.Parent.Signal)
local Maid = require(script.Parent.Maid)

local Theme = {}
Theme.Name = "Theme"

Theme.ThemeChanged = Signal.new()

local DARK_ACCENT = Color3.fromRGB(23, 162, 232)   -- #17A2E8 electric cyan
local LIGHT_ACCENT = Color3.fromRGB(11, 113, 192)  -- #0B71C0

-- token -> { Enum.StudioStyleGuideColor, Enum.StudioStyleGuideModifier? }
-- or { Fixed = Color3-on-dark, FixedLight = Color3-on-light }
local TOKENS = {
	MainBackground = { Enum.StudioStyleGuideColor.MainBackground },
	SecondBackground = { Enum.StudioStyleGuideColor.MainBackground, Enum.StudioStyleGuideModifier.Selected },
	ThirdBackground = { Enum.StudioStyleGuideColor.InputFieldBackground },
	Titlebar = { Enum.StudioStyleGuideColor.Titlebar },
	Border = { Enum.StudioStyleGuideColor.Border },
	Text = { Enum.StudioStyleGuideColor.DefaultText },
	SubText = { Enum.StudioStyleGuideColor.SubText },
	DisabledText = { Enum.StudioStyleGuideColor.Dimension },
	InputBackground = { Enum.StudioStyleGuideColor.InputFieldBackground },
	InputText = { Enum.StudioStyleGuideColor.InputFieldBorder },
	Hover = { Enum.StudioStyleGuideColor.Button, Enum.StudioStyleGuideModifier.Hover },
	Pressed = { Enum.StudioStyleGuideColor.Button, Enum.StudioStyleGuideModifier.Pressed },
	Button = { Enum.StudioStyleGuideColor.Button },
	ButtonText = { Enum.StudioStyleGuideColor.ButtonText },
	Accent = { Fixed = DARK_ACCENT, FixedLight = LIGHT_ACCENT },
	AccentText = { Fixed = Color3.fromRGB(255, 255, 255) },
	Playhead = { Fixed = Color3.fromRGB(255, 106, 61), FixedLight = Color3.fromRGB(214, 68, 22) },
	Keyframe = { Fixed = Color3.fromRGB(255, 170, 70), FixedLight = Color3.fromRGB(198, 124, 33) },
	KeyframeSelected = { Fixed = Color3.fromRGB(120, 255, 214), FixedLight = Color3.fromRGB(0, 148, 118) },
	TrackRow = { Fixed = Color3.fromRGB(30, 32, 38), FixedLight = Color3.fromRGB(246, 247, 249) },
	TrackRowAlt = { Fixed = Color3.fromRGB(26, 28, 33), FixedLight = Color3.fromRGB(238, 240, 243) },
	GroupHeader = { Fixed = Color3.fromRGB(38, 41, 48), FixedLight = Color3.fromRGB(224, 227, 232) },
	Grid = { Fixed = Color3.fromRGB(255, 255, 255), FixedLight = Color3.fromRGB(0, 0, 0) },
	GridStrong = { Fixed = Color3.fromRGB(120, 126, 138), FixedLight = Color3.fromRGB(110, 116, 128) },
	Marker = { Fixed = Color3.fromRGB(255, 210, 90), FixedLight = Color3.fromRGB(178, 140, 20) },
	Error = { Enum.StudioStyleGuideColor.ErrorText },
	Warning = { Enum.StudioStyleGuideColor.WarningText },
	Success = { Fixed = Color3.fromRGB(88, 200, 120), FixedLight = Color3.fromRGB(24, 130, 62) },
	SelectionSoft = { Fixed = Color3.fromRGB(60, 90, 130), FixedLight = Color3.fromRGB(190, 214, 240) },
	GraphCurve = { Fixed = Color3.fromRGB(96, 170, 250), FixedLight = Color3.fromRGB(20, 90, 180) },
	GraphTangent = { Fixed = Color3.fromRGB(255, 170, 70), FixedLight = Color3.fromRGB(198, 124, 33) },
}

local _maid = Maid.new("ThemeBinds")
local _binds = {} -- [instance] = { {Prop=, Token=} }

function Theme.Init(pluginRef, services)
	Theme._services = services
	Theme._pluginRef = pluginRef
end

function Theme.Start()
	-- ThemeChanged lives on the Studio Theme object; guard for safety across
	-- Studio versions, and reconnect on theme swap (some builds swap the object).
	local ok, conn = pcall(function()
		return StudioThemeService:GetPropertyChangedSignal("Name"):Connect(function() end)
	end)
	if ok and conn then
		conn:Disconnect()
	end

	local themeChanged = StudioThemeService.ThemeChanged
	if themeChanged then
		_maid:GiveTask(themeChanged:Connect(function()
			Theme._restyleAll()
			Theme.ThemeChanged:Fire()
		end))
	end
end

function Theme:IsDark()
	local ok, name = pcall(function()
		return StudioThemeService.Name or StudioThemeService:GetTheme()
	end)
	if ok and type(name) == "string" then
		return name ~= "Light"
	end
	return true
end

--- Resolve a palette token to a Color3. Unknown tokens fall back to the
--- main background instead of erroring (UI must never hard-crash).
function Theme:Get(token)
	local entry = TOKENS[token]
	if entry == nil then
		return StudioThemeService:GetColor(Enum.StudioStyleGuideColor.MainBackground)
	end

	if entry.Fixed then
		if self:IsDark() then
			return entry.Fixed
		end
		return entry.FixedLight or entry.Fixed
	end

	local modifier = entry[2]
	if modifier then
		return StudioThemeService:GetColor(entry[1], modifier)
	end
	return StudioThemeService:GetColor(entry[1])
end

--- Bind an instance property to a token; the property re-applies on theme
--- switches. Returns a cleanup function.
function Theme:Bind(inst, prop, token)
	local list = _binds[inst]
	if list == nil then
		list = {}
		_binds[inst] = list
		-- Auto-unbind when the instance dies (widget panels come and go).
		_maid:GiveTask(inst.Destroying:Connect(function()
			_binds[inst] = nil
		end))
	end
	table.insert(list, { Prop = prop, Token = token })

	local ok, value = pcall(Theme.Get, Theme, token)
	if ok then
		inst[prop] = value
	end

	return function()
		local current = _binds[inst]
		if current == nil then
			return
		end
		for index = #current, 1, -1 do
			if current[index].Prop == prop and current[index].Token == token then
				table.remove(current, index)
			end
		end
	end
end

--- Bind many properties at once: Theme:BindAll(inst, {BackgroundColor3 = "MainBackground", TextColor3 = "Text"})
function Theme:BindAll(inst, map)
	for prop, token in pairs(map) do
		self:Bind(inst, prop, token)
	end
end

function Theme:_restyleAll()
	for inst, list in pairs(_binds) do
		if inst.Parent ~= nil or inst:IsDescendantOf(game) then
			for _, bind in ipairs(list) do
				local ok, value = pcall(Theme.Get, Theme, bind.Token)
				if ok then
					inst[bind.Prop] = value
				end
			end
		else
			_binds[inst] = nil
		end
	end
end

function Theme:Destroy()
	_maid:Clean()
	table.clear(_binds)
	Theme.ThemeChanged:Destroy()
end

return Theme
