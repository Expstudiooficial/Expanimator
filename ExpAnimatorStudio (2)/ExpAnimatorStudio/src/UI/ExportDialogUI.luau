--[[
    ExpAnimator Studio — ExportDialogUI
    ------------------------------------------------------------------
    Modal export / import overlay: four tabs (Animation, Runtime
    Cutscene, Project, Import) driven purely by injected services —
    Exporter builds the instances, Projects / Importer handle project
    IO, and every mutation goes through the injected modules so undo
    coverage and owner rules stay centralized (Section 1, Rules 1/6).
    The overlay blocks input through a full-size backdrop TextButton
    and renders above sibling panels (below UiLib popups, ZIndex 50).
    License: MIT (see repository root)
]]

local Config = require(script.Parent.Parent.Core.Config)
local Maid = require(script.Parent.Parent.Core.Maid)
local Util = require(script.Parent.Parent.Core.Util)

local ExportDialog = {}
ExportDialog.Name = "ExportDialog"

-- ============================================================== state

local _pluginRef = nil -- [Rule 1] captured reference; the global is never touched here
local _services = nil
local _maid = nil
local _destroyed = false

local _root = nil       -- overlay Frame (the Build product)
local _dialog = nil     -- centered dialog card
local _toastLabel = nil
local _toastKind = nil
local _toastToken = 0   -- guards stale hide timers against newer toasts
local _tabButtons = {}  -- [tabName] = button instance
local _tabFrames = {}   -- [tabName] = content Frame
local _currentTab = nil

-- Animation tab widgets.
local _rigOptionsRow = nil -- rebuilt on every Open (rig list is dynamic)
local _rigDropdown = nil
local _animNameBox = nil
local _priorityDropdown = nil
local _loopCheck = nil

-- Runtime Cutscene / Project / Import tab widgets.
local _cutsceneNameBox = nil
local _parentDropdown = nil
local _autosaveLabel = nil
local _pasteBox = nil

local OVERLAY_Z = 40        -- above every panel, below UiLib.Popup (ZIndex 50)
local TOAST_SECONDS = 3.5
local PRIORITY_DEFAULT = "Core"

-- Localization key per tab title (Config.EXPORT_TABS entries).
local TAB_KEYS = {
    ["Animation"] = "ExportAnimation",
    ["Runtime Cutscene"] = "ExportRuntime",
    ["Project"] = "ExportProject",
    ["Import"] = "ExportImport",
}

-- ============================================================== helpers

local function logWarn(message)
    warn("[ExpAnimator Studio] ExportDialog: " .. tostring(message))
end

--- Internal toast paint: text + theme token for the given kind
--- ("info" | "success" | "error"). Colors resolve live via Theme:Get
--- so no Bind bookkeeping is created per toast.
local function paintToast(text, kind)
    if _toastLabel == nil or _toastKind == nil then
        return
    end
    local token = (kind == "success" and "Success")
        or (kind == "error" and "Error") or "Accent"
    _toastLabel.Text = tostring(text or "")
    _toastKind.BackgroundColor3 = _services.Theme:Get(token)
    _toastLabel.Parent.Visible = true
end

--- Label row helper: caption above an input, matching the panel look.
local function fieldLabel(parent, text, order)
    return _services.UiLib.Label(text, {
        Size = UDim2.new(1, 0, 0, 16), TextSize = 12, TextColor3 = "SubText",
        TextXAlignment = Enum.TextXAlignment.Left, Parent = parent, LayoutOrder = order,
    })
end

--- Left caption + Dropdown row shared by the option rows below.
local function dropdownRow(parent, caption, order, value, options)
    local UiLib = _services.UiLib
    UiLib.Label(caption, {
        Size = UDim2.new(0, 92, 1, 0), TextSize = 12, TextColor3 = "Text",
        TextXAlignment = Enum.TextXAlignment.Left, Parent = parent, LayoutOrder = 1,
    })
    return UiLib.Dropdown({
        Parent = parent, Width = 200, LayoutOrder = 2, Value = value, Options = options,
    })
end

--- { Value = id, Text = name } option list from the current rig binding.
local function rigOptions()
    local options = {}
    local rigs = _services.Rigs
    if rigs ~= nil then
        local ok, list = pcall(function() return rigs.GetRigs() end)
        if ok and type(list) == "table" then
            for _, rig in ipairs(list) do
                if rig ~= nil and rig.Id ~= nil then
                    table.insert(options, {
                        Value = rig.Id,
                        Text = tostring(rig.Name or rig.Id),
                    })
                end
            end
        end
    end
    return options
end

--- Rebuild the rig dropdown row with the CURRENT rig list. Called on
--- every Open so newly bound rigs appear without a dialog rebuild.
local function rebuildRigOptions()
    if _rigOptionsRow == nil or _services == nil then
        return
    end
    for _, child in ipairs(_rigOptionsRow:GetChildren()) do
        child:Destroy()
    end
    local options = rigOptions()
    _rigDropdown = dropdownRow(_rigOptionsRow, _services.L.Get("Rig"), 2,
        (#options > 0 and options[1].Value or nil), options)
end

--- Relay a pcall to a service method and toast its (ok, message) pair.
--- Used by the Project / Import tab buttons whose services already
--- localize every failure message.
local function relayToast(kind, serviceName, methodName, ...)
    local service = _services[serviceName]
    if service == nil or type(service[methodName]) ~= "function" then
        logWarn(methodName .. ": " .. serviceName .. " service missing")
        return
    end
    local ok, message = pcall(service[methodName], ...)
    -- NOTE: Importer/Projects/Exporter entry points are dot-defined; do NOT
    -- inject `service` as a first argument or parameterized calls (e.g.
    -- ImportExpProject(json)) would receive the module table instead.
    ExportDialog:Toast(tostring(message), (ok == true) and kind or "error")
end

-- ============================================================== click handlers

--- Animation tab — [Create KeyframeSequence]. Exporter handles the
--- History.Record / persist prompt / parenting internally ([Rule 6]);
--- this panel only validates input, selects the result and toasts.
local function createKfsClicked()
    local exporter = _services.Exporter
    if exporter == nil or type(exporter.ExportKeyframeSequence) ~= "function" then
        logWarn("Create: Exporter service missing")
        return
    end
    if _rigDropdown == nil or _rigDropdown.Value == nil then
        ExportDialog:Toast(_services.L.Get("Select"), "error")
        return
    end
    local name = Util.Trim(_animNameBox ~= nil and _animNameBox.Text or "")
    local priority = (_priorityDropdown ~= nil and _priorityDropdown.Value) or PRIORITY_DEFAULT
    local loop = (_loopCheck ~= nil and _loopCheck.IsChecked() or false)

    local ok, keyframeSequence, err = pcall(function()
        return exporter.ExportKeyframeSequence(_rigDropdown.Value, name, priority, loop)
    end)
    if not ok or keyframeSequence == nil then
        ExportDialog:Toast(tostring(keyframeSequence or err or "export failed"), "error")
        return
    end
    -- Select the product so the user can immediately act on it;
    -- Selections:Select is the pcall-safe Rule 5 wrapper.
    local selections = _services.Selections
    if selections ~= nil and type(selections.Select) == "function" then
        pcall(selections.Select, selections, { keyframeSequence })
    end
    local parentName = (keyframeSequence.Parent ~= nil) and keyframeSequence.Parent.Name or "?"
    ExportDialog:Toast(_services.L.Get("KfsCreated", tostring(keyframeSequence.Name), parentName), "success")
end

--- Map a Config.RUNTIME_PARENT_CHOICES entry to a live service instance
--- (BuildRuntimeBundle parents the bundle Folder under it directly).
local function parentFolderFor(choice)
    local ok, inst = pcall(game.GetService, game, tostring(choice))
    return (ok and inst) or nil
end

--- Runtime Cutscene tab — [Build Bundle]. Exporter assembles the Folder
--- (Config StringValue + scripts); a nil parent target falls back to
--- ServerStorage inside Exporter itself.
local function buildBundleClicked()
    local exporter = _services.Exporter
    if exporter == nil or type(exporter.BuildRuntimeBundle) ~= "function" then
        logWarn("Bundle: Exporter service missing")
        return
    end
    local name = Util.Trim(_cutsceneNameBox ~= nil and _cutsceneNameBox.Text or "")
    if name == "" then
        name = "ExpCutscene"
    end
    local target = parentFolderFor(_parentDropdown ~= nil and _parentDropdown.Value or nil)

    local ok, bundle, err = pcall(function()
        return exporter.BuildRuntimeBundle(name, target)
    end)
    if not ok or bundle == nil then
        ExportDialog:Toast(tostring(bundle or err or "bundle build failed"), "error")
        return
    end
    ExportDialog:Toast(_services.L.Get("BundleBuilt", name,
        _services.L.Get("RuntimeNote")), "success")
end

--- Project tab — [Save Project]. Projects.Save surfaces a localized
--- (ok, message) pair; the last success text is readable via
--- LastSaveSummary, refreshed into the status label right after.
local function saveProjectClicked()
    relayToast("success", "Projects", "Save")
    local projects = _services.Projects
    if _autosaveLabel ~= nil and projects ~= nil
        and type(projects.LastSaveSummary) == "function" then
        _autosaveLabel.Text = tostring(projects.LastSaveSummary())
    end
end

--- Import tab — [Load From Paste] pre-check: empty paste boxes should
--- not fire a doomed ImportExpProject call.
local function importJsonClicked()
    local json = Util.Trim(_pasteBox ~= nil and _pasteBox.Text or "")
    if json == "" then
        ExportDialog:Toast(_services.L.Get("PasteJsonHint"), "error")
        return
    end
    relayToast("success", "Importer", "ImportExpProject", json)
end

-- ============================================================== tab content

--- Tab 1 — Animation: rig dropdown, name, priority, loop, create button.
local function buildAnimationTab(content)
    local UiLib = _services.UiLib
    local L = _services.L

    _rigOptionsRow = UiLib.Row(content, { Height = 26, LayoutOrder = 1 })
    rebuildRigOptions()

    fieldLabel(content, L.Get("Name"), 2)
    _animNameBox = UiLib.TextBox({
        Placeholder = "ExpAnimation", Size = UDim2.new(1, 0, 0, 26), TextSize = 13,
        Parent = content, LayoutOrder = 3,
    })

    local priorityOptions = {}
    for _, choice in ipairs(Config.ANIMATION_PRIORITIES) do
        table.insert(priorityOptions, { Value = choice, Text = choice })
    end
    _priorityDropdown = dropdownRow(
        UiLib.Row(content, { Height = 26, LayoutOrder = 4 }),
        L.Get("Priority"), 2, PRIORITY_DEFAULT, priorityOptions)

    _loopCheck = UiLib.Checkbox({
        Parent = UiLib.Row(content, { Height = 24, LayoutOrder = 5 }),
        Size = UDim2.new(0, 220, 0, 20), Checked = false, Label = L.Get("Looping"),
    })

    -- (accent styling with explicit tokens — UiLib.Button forwards unknown
    -- prop keys like "Primary" into applyProps, which would error)
    UiLib.Button(L.Get("CreateKeyframeSequence"), {
        Size = UDim2.new(1, 0, 0, 30), TextSize = 13,
        BackgroundColor3 = "Accent", TextColor3 = "AccentText",
        Parent = content, LayoutOrder = 6, OnClick = createKfsClicked,
    })
end

--- Tab 2 — Runtime Cutscene: name, parent dropdown, build button.
local function buildRuntimeTab(content)
    local UiLib = _services.UiLib
    local L = _services.L

    fieldLabel(content, L.Get("Name"), 1)
    _cutsceneNameBox = UiLib.TextBox({
        Placeholder = "ExpCutscene", Size = UDim2.new(1, 0, 0, 26), TextSize = 13,
        Parent = content, LayoutOrder = 2,
    })

    local parentOptions = {}
    for _, choice in ipairs(Config.RUNTIME_PARENT_CHOICES) do
        table.insert(parentOptions, { Value = choice, Text = choice })
    end
    _parentDropdown = dropdownRow(
        UiLib.Row(content, { Height = 26, LayoutOrder = 3 }),
        L.Get("Parent"), 2, Config.RUNTIME_PARENT_CHOICES[1], parentOptions)

    UiLib.Label(L.Get("RuntimeNote"), {
        Size = UDim2.new(1, 0, 0, 46), TextSize = 11, TextColor3 = "SubText",
        TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left,
        Parent = content, LayoutOrder = 4,
    })

    -- (accent styling with explicit tokens — see the Animation tab note)
    UiLib.Button(L.Get("BuildRuntimeBundle"), {
        Size = UDim2.new(1, 0, 0, 30), TextSize = 13,
        BackgroundColor3 = "Accent", TextColor3 = "AccentText",
        Parent = content, LayoutOrder = 5, OnClick = buildBundleClicked,
    })
end

--- Tab 3 — Project: Save / Open / autosave status / Restore autosave.
local function buildProjectTab(content)
    local UiLib = _services.UiLib
    local L = _services.L

    UiLib.Button(L.Get("SaveProject"), {
        Size = UDim2.new(1, 0, 0, 28), TextSize = 13,
        BackgroundColor3 = "Accent", TextColor3 = "AccentText",
        Parent = content, LayoutOrder = 1, OnClick = saveProjectClicked,
    })
    UiLib.Button(L.Get("OpenProject"), {
        Size = UDim2.new(1, 0, 0, 28), TextSize = 13, Parent = content, LayoutOrder = 2,
        OnClick = function() relayToast("success", "Importer", "ImportProjectFile") end,
    })

    UiLib.Separator(content)
    fieldLabel(content, L.Get("Autosave"), 4)
    _autosaveLabel = UiLib.Label("", {
        Size = UDim2.new(1, 0, 0, 34), TextSize = 12, TextColor3 = "SubText",
        TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left,
        Parent = content, LayoutOrder = 5,
    })
    UiLib.Button(L.Get("RestoreAutosave"), {
        Size = UDim2.new(1, 0, 0, 28), TextSize = 13, Parent = content, LayoutOrder = 6,
        OnClick = function() relayToast("success", "Projects", "RestoreAutosave") end,
    })
end

--- Tab 4 — Import: selected KeyframeSequence or pasted project JSON.
local function buildImportTab(content)
    local UiLib = _services.UiLib
    local L = _services.L

    -- (accent styling with explicit tokens — see the Animation tab note)
    UiLib.Button(L.Get("ImportKFS"), {
        Size = UDim2.new(1, 0, 0, 28), TextSize = 13,
        BackgroundColor3 = "Accent", TextColor3 = "AccentText",
        Parent = content, LayoutOrder = 1,
        -- Importer resolves the current (Rule 5 filtered) selection itself.
        OnClick = function() relayToast("success", "Importer", "ImportKeyframeSequence") end,
    })

    UiLib.Separator(content)
    fieldLabel(content, L.Get("PasteJsonHint"), 3)
    _pasteBox = UiLib.TextBox({
        Placeholder = L.Get("PasteJsonHint"), Size = UDim2.new(1, 0, 0, 90), TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Left, Parent = content, LayoutOrder = 4,
    })
    UiLib.Button(L.Get("PasteLoad"), {
        Size = UDim2.new(1, 0, 0, 28), TextSize = 13, Parent = content, LayoutOrder = 5,
        OnClick = importJsonClicked,
    })
end

-- ============================================================== tabs

--- Show one tab's content frame and restyle the tab button strip.
local function selectTab(tabName)
    if _root == nil or _services == nil then
        return
    end
    _currentTab = tabName
    for name, frame in pairs(_tabFrames) do
        frame.Visible = (name == tabName)
    end
    -- Tab restyling resolves tokens live (Theme:Bind appends a new entry
    -- per call, so it is wrong for repeated re-styling).
    local theme = _services.Theme
    for name, button in pairs(_tabButtons) do
        local active = (name == tabName)
        button.TextColor3 = theme:Get(active and "AccentText" or "SubText")
        button.BackgroundColor3 = theme:Get(active and "Accent" or "SecondBackground")
    end
    if tabName == "Project" and _autosaveLabel ~= nil then
        local projects = _services.Projects
        local summary = (projects ~= nil and type(projects.LastSaveSummary) == "function")
            and projects.LastSaveSummary() or ""
        _autosaveLabel.Text = (summary ~= nil and summary ~= "") and tostring(summary)
            or _services.L.Get("None")
    end
end

-- ============================================================== lifecycle

function ExportDialog.Init(pluginRef, services)
    -- [Rule 1] the plugin reference arrives as a parameter; the global
    -- `plugin` is only ever touched inside MainPlugin.server.luau.
    _pluginRef = pluginRef
    _services = services
    _maid = Maid.new("ExportDialogUI")
end

function ExportDialog.Start()
    -- The overlay is built on demand by Build; Start keeps the lifecycle
    -- protocol complete and idempotent.
end

--- Build the overlay. `parent` defaults to services.Widget.Root so the
--- dialog works both when the entry script parents it explicitly and
--- when a standalone caller passes nil.
function ExportDialog:Build(parent)
    if _services == nil then
        logWarn("Build called before Init")
        return nil
    end
    if _root ~= nil then
        _root:Destroy()
        _root = nil
    end
    _destroyed = false

    local UiLib = _services.UiLib
    local L = _services.L

    _root = UiLib.Frame({
        Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1,
        Visible = false, ZIndex = OVERLAY_Z,
        Parent = parent or (_services.Widget ~= nil and _services.Widget.Root or nil),
    })

    -- Full-size backdrop button: swallows every click so input cannot
    -- leak onto panels underneath (Rule 2 surface input).
    local backdrop = Instance.new("TextButton")
    backdrop.Name = "Backdrop"
    backdrop.Text = ""
    backdrop.BackgroundTransparency = 1
    backdrop.Size = UDim2.fromScale(1, 1)
    backdrop.ZIndex = OVERLAY_Z
    backdrop.Selectable = false
    backdrop.AutoButtonColor = false
    backdrop.Parent = _root
    _maid:GiveTask(backdrop.Activated:Connect(function()
        ExportDialog:Close()
    end))

    -- Centered dialog card.
    _dialog = UiLib.Frame({
        Size = UDim2.new(0, 340, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
        BackgroundColor3 = "SecondBackground", CornerRadius = 6,
        Stroke = { Color = "Border" }, ZIndex = OVERLAY_Z,
        Parent = _root, Padding = 8, List = { Padding = UDim.new(0, 6) },
    })

    -- Header: title + close button.
    local header = UiLib.Row(_dialog, { Height = 24, LayoutOrder = 1 })
    header.ZIndex = OVERLAY_Z
    UiLib.Label(L.Get("Export"), {
        Size = UDim2.new(1, -28, 1, 0), TextSize = 14, FontWeight = "Bold",
        TextColor3 = "Text", TextXAlignment = Enum.TextXAlignment.Left,
        ZIndex = OVERLAY_Z, Parent = header, LayoutOrder = 1,
    })

    UiLib.IconButton("Close", {
        Size = UDim2.new(0, 24, 0, 24), TextSize = 14, ZIndex = OVERLAY_Z,
        BackgroundColorTransparency = 1, TextColor3 = "SubText",
        Parent = header, LayoutOrder = 2, OnClick = function() ExportDialog:Close() end,
    })

    -- Tab strip + content frames, one pair per Config.EXPORT_TABS entry.
    local tabBar = UiLib.Row(_dialog, { Height = 24, LayoutOrder = 2 })
    tabBar.ZIndex = OVERLAY_Z
    local builders = {
        ["Animation"] = buildAnimationTab,
        ["Runtime Cutscene"] = buildRuntimeTab,
        ["Project"] = buildProjectTab,
        ["Import"] = buildImportTab,
    }
    _tabButtons = {}
    _tabFrames = {}
    for index, tabName in ipairs(Config.EXPORT_TABS) do
        _tabButtons[tabName] = UiLib.Button(L.Get(TAB_KEYS[tabName] or tabName), {
            Size = UDim2.new(1 / #Config.EXPORT_TABS, -6, 0, 24), TextSize = 11,
            ZIndex = OVERLAY_Z, Parent = tabBar, LayoutOrder = index,
            OnClick = function() selectTab(tabName) end,
        })
        local content = UiLib.Frame({
            Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1, Visible = false, ZIndex = OVERLAY_Z,
            Parent = _dialog, LayoutOrder = 2 + index, List = { Padding = UDim.new(0, 4) },
        })
        _tabFrames[tabName] = content
        if builders[tabName] ~= nil then
            builders[tabName](content)
        end
    end

    -- Toast strip pinned at the bottom, hidden until Toast() fires.
    local toastFrame = UiLib.Frame({
        Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundTransparency = 1, Visible = false, ZIndex = OVERLAY_Z,
        Parent = _dialog, LayoutOrder = 100,
    })
    _toastKind = UiLib.Label("", {
        Size = UDim2.new(0, 4, 1, 0), TextSize = 12, BackgroundColor3 = "Accent",
        ZIndex = OVERLAY_Z, Parent = toastFrame, LayoutOrder = 1,
    })
    _toastLabel = UiLib.Label("", {
        Size = UDim2.new(1, -12, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, TextSize = 12,
        TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left,
        ZIndex = OVERLAY_Z, Parent = toastFrame, LayoutOrder = 2,
    })

    selectTab(Config.EXPORT_TABS[1])
    return _root
end

--- Open the overlay, optionally landing on a specific tab (a
--- Config.EXPORT_TABS entry). Refreshes the dynamic rig list.
function ExportDialog:Open(tabName)
    if _root == nil or _destroyed then
        return
    end
    rebuildRigOptions()
    local known = (Util.IndexOf(Config.EXPORT_TABS, tabName) ~= nil)
    selectTab((known and tabName) or _currentTab or Config.EXPORT_TABS[1])
    _root.Visible = true
end

--- Hide the overlay (it stays built for cheap re-open).
function ExportDialog:Close()
    if _root ~= nil then
        _root.Visible = false
    end
end

--- Show a transient message inside the dialog card.
--- kinds: "info" | "success" | "error". The toast auto-hides after a
--- few seconds; a monotonic token discards stale hide timers.
function ExportDialog:Toast(text, kind)
    if _root == nil or _destroyed or _toastLabel == nil then
        logWarn(tostring(text))
        return
    end
    _toastToken = _toastToken + 1
    local token = _toastToken
    paintToast(text, kind)
    task.delay(TOAST_SECONDS, function()
        if _toastLabel ~= nil and token == _toastToken and not _destroyed then
            _toastLabel.Parent.Visible = false
        end
    end)
end

function ExportDialog.Destroy()
    _destroyed = true
    if _maid ~= nil then
        _maid:Clean()
    end
    if _root ~= nil then
        pcall(function() _root:Destroy() end)
        _root = nil
    end
    _dialog, _toastLabel, _toastKind = nil, nil, nil
    _tabButtons, _tabFrames, _currentTab = {}, {}, nil
    _rigOptionsRow, _rigDropdown, _animNameBox = nil, nil, nil
    _priorityDropdown, _loopCheck = nil, nil
    _cutsceneNameBox, _parentDropdown = nil, nil
    _autosaveLabel, _pasteBox = nil, nil
end

return ExportDialog
