--[[
    ExpAnimator Studio — Localization
    ------------------------------------------------------------------
    Zero-dependency string table for the whole UI. English is the
    complete reference locale; es / zh / de cover the high-traffic
    strings and fall back to English per key, so a missing translation
    can never produce a blank label.
    License: MIT (see repository root)
]]

local Localization = {}
Localization.Name = "L"

local LOCALES

-- English reference strings -------------------------------------------------
local EN = {
        -- Toolbar
        New = "New", Open = "Open", Save = "Save", Undo = "Undo", Redo = "Redo",
        Play = "Play", Pause = "Pause", Stop = "Stop", Loop = "Loop",
        Speed = "Speed", Length = "Length", FPS = "FPS", Snap = "Snap",
        Graph = "Graph", IKMode = "IK", FKMode = "FK", CameraPreview = "Camera Preview",
        Frustum = "Frustum", Path = "Path", Export = "Export", Help = "Help",
        TogglePlay = "Play / Pause",

        -- Timeline
        Tracks = "Tracks", AddTrack = "Add Track", DeleteTrack = "Delete Track",
        DuplicateKey = "Duplicate", SetKeyTime = "Set Time", Easing = "Easing",
        GroupRigs = "RIGS", GroupCamera = "CAMERA", GroupAudio = "AUDIO",
        GroupEnvironment = "ENVIRONMENT", GroupEvents = "EVENTS", GroupProperties = "PROPERTIES",
        NoTracks = "No tracks yet — bind a rig or add a camera key to begin.",
        Markers = "Markers",
        ContextMenuCopy = "Copy Keys", ContextMenuPaste = "Paste Keys",
        ContextMenuDelete = "Delete Keys", ContextMenuSelectAll = "Select All In View",
        ContextMenuAddMarker = "Add Marker Here",

        -- Inspector
        Inspector = "Inspector", Time = "Time", Value = "Value",
        Position = "Position", Rotation = "Rotation",
        CaptureFromViewport = "Capture From Viewport", ApplyToTrack = "Apply To Track",
        EasingStyle = "Easing Style", EasingDirection = "Direction", Interpolation = "Interpolation",
        EasingPreview = "Preview", SoundId = "Sound ID", Volume = "Volume",
        PlaybackSpeed = "Speed", Offset = "Offset", Looping = "Looped",
        EventName = "Event Name", ColorRed = "Red", ColorGreen = "Green", ColorBlue = "Blue",
        MultiKeys = "%d keys selected",
        FOV = "Field of View",

        -- Rig panel
        AddRig = "Add Rig From Selection", RemoveRig = "Remove", ResetBindPose = "Reset Bind Pose",
        Joints = "Joints", Bones = "Bones", Mode = "Posing Mode",
        IKChain = "IK Chain", PoleHint = "Pole: auto",
        PoseLibrary = "Pose Library", SavePose = "Save Pose", ApplyPose = "Apply",
        StampPose = "Stamp", CopyPose = "Copy Pose", PastePose = "Paste Pose",
        DeletePose = "Delete", PoseNamePlaceholder = "pose name…",
        NoRigsBound = "Select a rig model in the Explorer and press “Add Rig”.",
        BindPoseReset = "Bind pose restored.",

        -- Camera panel
        KeyFromView = "Key From View", FocusNearestKey = "Focus Nearest Key",
        ClearCameraKeys = "Clear Camera Keys", KeyCount = "%d camera keys",

        -- Audio panel
        PlaceKey = "Place Sound Key At Playhead", MasterVolume = "Master Volume",
        Duration = "Duration", TrimToLength = "Trim To Timeline Length",
        PreviewFromPlayhead = "Preview", StopAll = "Stop All",
        InvalidSoundId = "Sound ID must look like rbxassetid://123456789",

        -- Export dialog
        ExportAnimation = "Animation", ExportRuntime = "Runtime Cutscene",
        ExportProject = "Project", ExportImport = "Import",
        CreateKeyframeSequence = "Create KeyframeSequence",
        BuildRuntimeBundle = "Build Runtime Bundle",
        Priority = "Priority", Rig = "Rig", Name = "Name", Parent = "Parent",
        RuntimeNote = "Place CutsceneRunner in ServerScriptService and CutsceneClient in StarterPlayerScripts.",
        SaveProject = "Save Project File", OpenProject = "Open Project File",
        Autosave = "Autosave", RestoreAutosave = "Restore Autosave",
        ImportKFS = "Import Selected KeyframeSequence",
        PasteJsonHint = "Paste exported project JSON here…", PasteLoad = "Load From Paste",
        KfsCreated = "KeyframeSequence “%s” created in %s",
        BundleBuilt = "Runtime bundle “%s” built. %s",
        ImportDone = "Imported %d keys across %d tracks.",
        NothingSelected = "Nothing usable selected.",
        -- Used by Exporter fallback paths (referenced before they were defined;
        -- missing keys would render as raw key names in the UI/warnings).
        ExportManualCopy = "KeyframeSequence “%s” was placed in the “%s” workspace folder — copy it out manually to keep it.",
        ExportNoRuntimeSources = "Runtime templates are unavailable — the plugin build is missing its runtime sources.",
        ExportNoCutsceneSerializer = "CutsceneSerializer is unavailable — cannot build the runtime config.",

        -- Toasts / statuses
        RigBound = "Rig “%s” bound (%d joints, %d bones).",
        NotARig = "Selection is not a rig (needs a Humanoid or AnimationController).",
        SavedTo = "Saved: %s", SaveFailed = "Save failed: %s",
        LoadedProject = "Loaded project “%s”.", LoadFailed = "Load failed: %s",
        NothingToUndo = "Nothing to undo.", NothingToRedo = "Nothing to redo.",
        ProjectReset = "New project created.",

        -- Common
        OK = "OK", Cancel = "Cancel", Close = "Close", Seconds = "s",
        Enabled = "Enabled", Disabled = "Disabled", None = "None", Select = "Select…",
        Add = "Add", Refresh = "Refresh", Settings = "Settings",
}

-- Partial translations (fall back to EN per key) -----------------------------
local ES = {
        New = "Nuevo", Open = "Abrir", Save = "Guardar", Undo = "Deshacer", Redo = "Rehacer",
        Play = "Reproducir", Pause = "Pausa", Stop = "Detener", Loop = "Bucle",
        Speed = "Velocidad", Length = "Duración", Snap = "Ajuste",
        CameraPreview = "Vista de cámara", Path = "Ruta", Export = "Exportar",
        Tracks = "Pistas", AddTrack = "Añadir pista", DeleteTrack = "Eliminar pista",
        DuplicateKey = "Duplicar", SetKeyTime = "Definir tiempo", Easing = "Suavizado",
        Inspector = "Inspector", Time = "Tiempo", Value = "Valor",
        Position = "Posición", Rotation = "Rotación",
        CaptureFromViewport = "Capturar del viewport", ApplyToTrack = "Aplicar a la pista",
        EasingStyle = "Tipo de suavizado", EasingDirection = "Dirección", Interpolation = "Interpolación",
        SoundId = "ID de sonido", Volume = "Volumen", Looping = "En bucle",
        AddRig = "Añadir rig desde la selección", RemoveRig = "Quitar",
        ResetBindPose = "Restaurar pose base", Joints = "Articulaciones", Bones = "Huesos",
        PoseLibrary = "Biblioteca de poses", SavePose = "Guardar pose", ApplyPose = "Aplicar",
        StampPose = "Estampar", CopyPose = "Copiar pose", PastePose = "Pegar pose",
        KeyFromView = "Clave desde la vista", ClearCameraKeys = "Borrar claves de cámara",
        PlaceKey = "Colocar clave de sonido en el cabezal", MasterVolume = "Volumen general",
        Duration = "Duración", OK = "Aceptar", Cancel = "Cancelar", Close = "Cerrar",
        Seconds = "s", Enabled = "Activado", Disabled = "Desactivado", None = "Ninguno",
        NotARig = "La selección no es un rig (necesita un Humanoid o AnimationController).",
        NoRigsBound = "Selecciona un modelo de rig en el Explorer y pulsa “Añadir rig”.",
        GroupRigs = "RIGS", GroupCamera = "CÁMARA", GroupAudio = "AUDIO",
        GroupEnvironment = "ENTORNO", GroupEvents = "EVENTOS", GroupProperties = "PROPIEDADES",
}

local ZH = {
        New = "新建", Open = "打开", Save = "保存", Undo = "撤销", Redo = "重做",
        Play = "播放", Pause = "暂停", Stop = "停止", Loop = "循环",
        Speed = "速度", Length = "时长", FPS = "帧率", Snap = "吸附",
        Graph = "曲线", IKMode = "IK", FKMode = "FK", CameraPreview = "相机预览",
        Frustum = "视锥", Path = "路径", Export = "导出",
        TogglePlay = "播放 / 暂停",
        Tracks = "轨道", AddTrack = "添加轨道", DeleteTrack = "删除轨道",
        DuplicateKey = "复制关键帧", SetKeyTime = "设置时间", Easing = "缓动",
        GroupRigs = "角色", GroupCamera = "相机", GroupAudio = "音频",
        GroupEnvironment = "环境", GroupEvents = "事件", GroupProperties = "属性",
        NoTracks = "还没有轨道——绑定角色或添加相机关键帧即可开始。",
        Markers = "标记",
        Inspector = "检查器", Time = "时间", Value = "值",
        Position = "位置", Rotation = "旋转",
        CaptureFromViewport = "从视口捕获", ApplyToTrack = "应用到轨道",
        EasingStyle = "缓动样式", EasingDirection = "方向", Interpolation = "插值",
        EasingPreview = "预览", SoundId = "声音 ID", Volume = "音量",
        PlaybackSpeed = "速度", Offset = "偏移", Looping = "循环",
        EventName = "事件名称", ColorRed = "红", ColorGreen = "绿", ColorBlue = "蓝",
        AddRig = "从所选添加角色", RemoveRig = "移除", ResetBindPose = "重置绑定姿势",
        Joints = "关节", Bones = "骨骼", Mode = "摆姿模式",
        IKChain = "IK 链", PoseLibrary = "姿势库", SavePose = "保存姿势",
        ApplyPose = "应用", StampPose = "打点", CopyPose = "复制姿势",
        PastePose = "粘贴姿势", DeletePose = "删除", PoseNamePlaceholder = "姿势名称…",
        NoRigsBound = "在资源管理器中选择角色模型，然后点击“添加角色”。",
        BindPoseReset = "已恢复绑定姿势。",
        KeyFromView = "从当前视角打点", FocusNearestKey = "聚焦最近关键帧",
        ClearCameraKeys = "清空相机关键帧", FOV = "视场角",
        PlaceKey = "在播放头放置声音关键帧", MasterVolume = "总音量",
        Duration = "时长", TrimToLength = "裁剪至时间线长度",
        PreviewFromPlayhead = "试听", StopAll = "全部停止",
        InvalidSoundId = "声音 ID 需形如 rbxassetid://123456789",
        ExportAnimation = "动画", ExportRuntime = "运行时分镜",
        ExportProject = "工程", ExportImport = "导入",
        CreateKeyframeSequence = "生成 KeyframeSequence",
        BuildRuntimeBundle = "生成运行时包",
        Priority = "优先级", Rig = "角色", Name = "名称", Parent = "父级",
        RuntimeNote = "将 CutsceneRunner 放入 ServerScriptService，CutsceneClient 放入 StarterPlayerScripts。",
        SaveProject = "保存工程文件", OpenProject = "打开工程文件",
        Autosave = "自动保存", RestoreAutosave = "恢复自动保存",
        ImportKFS = "导入所选 KeyframeSequence",
        PasteJsonHint = "在此粘贴导出的工程 JSON…", PasteLoad = "从粘贴载入",
        KfsCreated = "KeyframeSequence “%s” 已创建于 %s",
        BundleBuilt = "运行时包 “%s” 已生成。%s",
        ImportDone = "已导入 %d 个关键帧，覆盖 %d 条轨道。",
        NothingSelected = "没有可用选项。",
        RigBound = "角色 “%s” 已绑定（%d 关节，%d 骨骼）。",
        NotARig = "所选对象不是角色（需要 Humanoid 或 AnimationController）。",
        NothingToUndo = "没有可撤销的操作。", NothingToRedo = "没有可重做的操作。",
        ProjectReset = "已新建工程。",
        OK = "确定", Cancel = "取消", Close = "关闭", Seconds = "秒",
        Enabled = "启用", Disabled = "停用", None = "无", Select = "请选择…",
        Add = "添加", Refresh = "刷新", Settings = "设置",
}

local DE = {
        New = "Neu", Open = "Öffnen", Save = "Speichern", Undo = "Widerrufen", Redo = "Wiederholen",
        Play = "Abspielen", Pause = "Pause", Stop = "Stopp", Loop = "Schleife",
        Speed = "Tempo", Length = "Länge", Snap = "Rasten",
        Tracks = "Spuren", AddTrack = "Spur hinzufügen", DeleteTrack = "Spur löschen",
        Inspector = "Inspektor", Time = "Zeit", Value = "Wert",
        Position = "Position", Rotation = "Rotation",
        EasingStyle = "Easing-Stil", EasingDirection = "Richtung",
        AddRig = "Rig aus Auswahl hinzufügen", RemoveRig = "Entfernen",
        ResetBindPose = "Bindpose zurücksetzen", Joints = "Gelenke", Bones = "Knochen",
        PoseLibrary = "Posenbibliothek", SavePose = "Pose speichern", ApplyPose = "Anwenden",
        KeyFromView = "Key aus Ansicht", OK = "OK", Cancel = "Abbrechen", Close = "Schließen",
        Enabled = "Aktiv", Disabled = "Inaktiv", None = "Keine", Seconds = "s",
}

LOCALES = { en = EN, es = ES, zh = ZH, de = DE }

Localization._locale = "en"

function Localization.Init(pluginRef, services)
        Localization._services = services
        -- Rule 1: modules never touch the global `plugin`; the reference arrives here.
        Localization._pluginRef = pluginRef
end

function Localization.Start()
        -- Restore last chosen locale from per-user plugin settings (zero-dep storage).
        local ok, saved = pcall(function()
                return Localization._pluginRef:GetSetting("ExpAnimator_Locale")
        end)
        if ok and saved ~= nil and LOCALES[saved] ~= nil then
                Localization._locale = saved
        end
end

function Localization.SetLocale(locale)
        if LOCALES[locale] == nil then
                return false
        end
        Localization._locale = locale
        pcall(function()
                Localization._pluginRef:SetSetting("ExpAnimator_Locale", locale)
        end)
        return true
end

function Localization.GetLocale()
        return Localization._locale
end

function Localization.Available()
        local names = {}
        for name in pairs(LOCALES) do
                table.insert(names, name)
        end
        table.sort(names)
        return names
end

--- Get a localized string; args are forwarded to string.format.
--- Fallback chain: current locale → English → key itself (never nil).
function Localization.Get(key, ...)
        local table_ = LOCALES[Localization._locale]
        local value = table_ ~= nil and table_[key] or nil
        if value == nil then
                value = EN[key]
        end
        if value == nil then
                return key
        end
        if select("#", ...) > 0 then
                local ok, formatted = pcall(string.format, value, ...)
                if ok then
                        return formatted
                end
        end
        return value
end

return Localization
