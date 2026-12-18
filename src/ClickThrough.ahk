#Requires AutoHotkey v2.0
#SingleInstance Off
;==================================================================
;  ClickThrough —— 窗口穿透浮层 & 截图置顶贴图
;
;  把任意窗口浮在游戏画面上：正常显示、正常播放，
;  鼠标点击完全穿透到下面的窗口，全程不抢焦点；
;  同时支持框选截图并置顶为悬浮贴图（可缩放、调透明度、穿透）。
;
;  https://github.com/axuanya7/ClickThrough   ·   MIT License
;
;  Ctrl+Alt+1   选择底层窗口（点击落到的那个，一般是游戏）
;  Ctrl+Alt+2   选择顶层窗口（浮在上面看的那个）
;  Ctrl+Alt+D   锁定 / 解锁（置顶 + 鼠标穿透 + 不抢焦点）
;  Ctrl+Alt+S   不透明度 0% → 自定义 → 100%（三档循环）
;  Ctrl+Alt+A   框选截图并置顶贴图
;  Ctrl+Alt+V   把剪贴板图片置顶贴图
;  Ctrl+Alt+H   显示 / 隐藏全部贴图
;  Ctrl+Shift+1~9  单独切换历史第 1~9 张贴图的置顶显示 / 隐藏
;  Ctrl+Shift+0    一键切换当前显示贴图的鼠标穿透
;  Ctrl+Alt+Q   退出脚本（弹确认框）
;
;  三道保险：
;    1. 热键走系统级 RegisterHotKey，不用低级键盘钩子
;    2. OnExit：退出时自动摘掉穿透样式并清理贴图
;    3. 看门狗子进程：主进程被强杀或卡死，自动解锁
;
;  热键全部失灵时：再双击一次本程序，它会把这次启动当成求救信号，
;  顺手解开粘住的窗口并弹窗告诉你。
;==================================================================

APPNAME     := "ClickThrough"
AppVer      := "@@VERSION@@"
RepoSlug    := "axuanya7/ClickThrough"
RepoWeb     := "https://github.com/axuanya7/ClickThrough"
if InStr(AppVer, "@@")
    AppVer := "0.0.0-dev"                   ; 直接跑源码（未经过 build.ps1）时的版本号

Dir         := A_ScriptDir
IniFile     := Dir "\overlay-config.ini"
HeartFile   := Dir "\overlay-heartbeat.txt"
LogFile     := Dir "\overlay-log.txt"

TopExe      := IniRead(IniFile, "target", "top_exe", "")
TopTitle    := IniRead(IniFile, "target", "top_title", "")
BottomExe   := IniRead(IniFile, "target", "bottom_exe", "")
BottomTitle := IniRead(IniFile, "target", "bottom_title", "")

alphaCustom := LoadAlphaCustom()        ; 中间档不透明度（1–99）
alphas      := [0, Round(alphaCustom * 255 / 100), 255]
alphaIdx    := 3                        ; 1=0% · 2=自定义 · 3=100%
lockedHwnd  := 0
WatchdogPid := 0
MainMutex   := 0
SettingsGui := 0
SettingsUi  := 0
Updating    := false

PinWindows  := Map()
PinsHidden  := false
Snipping    := false
PinMsgHooksInstalled := false
PinHistDir  := Dir "\pin-history"
PinMetaFile := PinHistDir "\pin-meta.ini"
PinHistory  := []
PinHistMax  := 30
SelectedHistId := ""

if (A_Args.Length > 0) {
    switch A_Args[1] {
        case "--watchdog":
            wdMainPid := (A_Args.Length >= 2 && IsInteger(A_Args[2])) ? Integer(A_Args[2]) : 0
            WatchdogMode(wdMainPid)
        case "--restart":
            oldPid := (A_Args.Length >= 2 && IsInteger(A_Args[2])) ? Integer(A_Args[2]) : 0
            WaitForOldExit(oldPid)
            MainMode()
        case "--unlock":   UnlockMode()
        case "--settings": SettingsMode()
        case "--check-update":
            CheckUpdate(true)
            ExitApp()
        default:           MainMode()
    }
} else {
    MainMode()
}

WaitForOldExit(oldPid) {
    if !oldPid
        return
    waited := 0
    while (ProcessExist(oldPid) && waited < 5000) {
        Sleep(100)
        waited += 100
    }
}

;==================================================================
;  主模式
;==================================================================
MainMode() {
    global IniFile, TopExe, TopTitle, BottomExe, BottomTitle, WatchdogPid, MainMutex, APPNAME, AppVer

    MainMutex := DllCall("CreateMutexW", "Ptr", 0, "Int", 0, "WStr", "Local\ClickThroughMain", "Ptr")
    if (A_LastError = 183) {
        ; 已有实例 → 把这次启动当成求救信号
        n := CleanupAll()
        MsgBox(APPNAME " 已经在运行中。`n`n已顺带帮你解锁 " n " 个窗口。`n`n（故意这么设计：热键失灵、窗口点不动时，再双击一次本程序也能救回来）", APPNAME, "Iconi T8")
        ExitApp()
    }

    TrimLogFile()
    LoadPinHistory()
    OnExit(OnExitHandler)

    n := CleanupAll()
    Log("启动 v" AppVer (A_IsAdmin ? " [管理员]" : " [普通]") " · 清扫残留 " n " 个窗口")
    Log("当前配置 · 顶层=" (TopExe = "" ? "未设置" : TopExe " | " TopTitle) " · 底层=" (BottomExe = "" ? "未设置" : BottomExe " | " BottomTitle))

    Heartbeat()
    SetTimer(Heartbeat, 2000)

    try {
        ; 编译成 exe 后 A_AhkPath 与 A_ScriptFullPath 都指向 exe 自身，
        ; 编译版只传 exe 本身，并把主进程 PID 传给看门狗用于存活检测。
        myPid := ProcessExist()
        wdCmd := A_IsCompiled
            ? '"' A_ScriptFullPath '" --watchdog ' myPid
            : '"' A_AhkPath '" "' A_ScriptFullPath '" --watchdog ' myPid
        Run(wdCmd, , , &WatchdogPid)
        Log("看门狗已拉起 pid=" WatchdogPid)
    } catch as e {
        Log("看门狗启动失败: " e.Message)
    }

    Reg("^!1", PickBottom, "Ctrl+Alt+1")
    Reg("^!2", PickTop,    "Ctrl+Alt+2")
    Reg("^!d", ToggleOverlay, "Ctrl+Alt+D")
    Reg("^!s", ToggleAlpha,   "Ctrl+Alt+S")
    Reg("^!a", (*) => StartScreenSnip(),      "Ctrl+Alt+A")
    Reg("^!v", (*) => PinFromClipboard(),     "Ctrl+Alt+V")
    Reg("^!h", (*) => ToggleAllPinsVisible(), "Ctrl+Alt+H")
    loop 9 {
        idx := A_Index
        Reg("^+" idx, ((n, *) => TogglePinSlot(n)).Bind(idx), "Ctrl+Shift+" idx)
    }
    Reg("^+0", (*) => ToggleVisiblePinsClickThrough(), "Ctrl+Shift+0")
    Reg("^!q", QuitApp,       "Ctrl+Alt+Q")

    BuildTrayMenu()

    if (IniRead(IniFile, "app", "auto_lock", "0") = "1") {
        Log("按设置自动锁定")
        SetTimer(DoAutoLock, -1500)
    }

    if (TopExe = "")
        Tip("ClickThrough 就绪 · Ctrl+Alt+2 选窗口 · Ctrl+Alt+A 截图置顶")
    else
        Tip("ClickThrough 就绪 · Ctrl+Alt+D 锁定 · Ctrl+Alt+A 截图置顶")
}

DoAutoLock(*) {
    global TopExe
    if (TopExe = "") {
        Log("自动锁定跳过 · 未设置顶层窗口")
        return
    }
    ToggleOverlay()
}

BuildTrayMenu() {
    global APPNAME, AppVer
    A_IconTip := APPNAME " v" AppVer (A_IsAdmin ? "（管理员）" : "") " · 窗口穿透与贴图"
    m := A_TrayMenu
    m.Delete()

    hdr := APPNAME " v" AppVer (A_IsAdmin ? "（管理员）" : "（普通权限）")
    m.Add(hdr, (*) => OpenSettings())
    m.Disable(hdr)
    m.Add()
    m.Add("系统设置(&S)…", (*) => OpenSettings(1))
    m.Add("截图置顶与历史(&P)…", (*) => OpenSettings(2))
    if !A_IsAdmin
        m.Add("以管理员身份重启(&R)", RestartAsAdmin)
    m.Add("检查更新(&U)…", (*) => CheckUpdate(true))
    m.Add()
    m.Add("选择底层窗口`tCtrl+Alt+1", PickBottom)
    m.Add("选择顶层窗口`tCtrl+Alt+2", PickTop)
    m.Add("锁定 / 解锁`tCtrl+Alt+D", ToggleOverlay)
    m.Add("不透明度 0%/自定义/100%`tCtrl+Alt+S", ToggleAlpha)
    m.Add()
    m.Add("截图并置顶贴图`tCtrl+Alt+A", (*) => StartScreenSnip())
    m.Add("贴剪贴板图片`tCtrl+Alt+V", (*) => PinFromClipboard())
    m.Add("显示 / 隐藏全部贴图`tCtrl+Alt+H", (*) => ToggleAllPinsVisible())
    m.Add("切换当前贴图穿透`tCtrl+Shift+0", (*) => ToggleVisiblePinsClickThrough())
    m.Add("取消全部贴图穿透", (*) => ClearAllPinsClickThrough())
    m.Add("关闭全部贴图", (*) => CloseAllPins())
    m.Add()
    m.Add("打开日志", (*) => OpenLog())
    m.Add("关于", (*) => About())
    m.Add()
    m.Add("退出`tCtrl+Alt+Q", QuitApp)
    m.Default := "系统设置(&S)…"
    m.ClickCount := 2
}

Reg(key, fn, label) {
    try {
        Hotkey(key, fn)
        Log("热键 " label " 注册成功")
    } catch as e {
        Log("热键 " label " 注册失败: " e.Message)
    }
}

RestartAsAdmin(*) {
    global APPNAME
    if A_IsAdmin {
        Tip("当前已经是管理员权限")
        return
    }
    myPid := ProcessExist()
    cmd := A_IsCompiled
        ? '*RunAs "' A_ScriptFullPath '" --restart ' myPid
        : '*RunAs "' A_AhkPath '" "' A_ScriptFullPath '" --restart ' myPid
    try {
        Run(cmd)
    } catch as e {
        Log("提权重启取消或失败: " e.Message)
        return
    }
    Log("正在以管理员身份重启")
    ExitApp()
}

;==================================================================
;  权限与窗口辅助
;==================================================================
IsProcessElevated(pid) {
    if !pid
        return false
    ; PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
    hProc := DllCall("OpenProcess", "UInt", 0x1000, "Int", 0, "UInt", pid, "Ptr")
    if !hProc
        return (A_LastError = 5)
    hToken := 0
    ; TOKEN_QUERY = 0x0008
    if !DllCall("advapi32\OpenProcessToken", "Ptr", hProc, "UInt", 0x0008, "Ptr*", &hToken) {
        err := A_LastError
        DllCall("CloseHandle", "Ptr", hProc)
        return (err = 5)
    }
    elevated := 0
    retLen := 0
    ; TokenElevation = 20
    DllCall("advapi32\GetTokenInformation", "Ptr", hToken, "Int", 20, "UInt*", &elevated, "UInt", 4, "UInt*", &retLen)
    DllCall("CloseHandle", "Ptr", hToken)
    DllCall("CloseHandle", "Ptr", hProc)
    return elevated != 0
}

IsWindowCloaked(hwnd) {
    cloaked := 0
    ; DWMWA_CLOAKED = 14
    hr := DllCall("dwmapi\DwmGetWindowAttribute", "Ptr", hwnd, "UInt", 14, "UInt*", &cloaked, "UInt", 4, "Int")
    return (hr = 0 && cloaked != 0)
}

;==================================================================
;  选择窗口
;==================================================================
PickBottom(*) {
    PickWindow("bottom")
}

PickTop(*) {
    PickWindow("top")
}

PickWindow(which, onPicked := 0) {
    label := (which = "top") ? "顶层窗口（浮在上面看，穿透不抢焦点）" : "底层窗口（游戏，点击穿透后落到它上面）"

    g := Gui("+AlwaysOnTop +OwnDialogs +Resize", "选择窗口 —— " label)
    g.BackColor := "F5F6F8"
    g.SetFont("s10", "Microsoft YaHei UI")
    g.MarginX := 14
    g.MarginY := 12

    hint := (which = "top")
        ? "挑一个要浮在游戏上面的窗口（浏览器、文档、播放器等）。锁定后它会置顶，鼠标点击直接穿透。"
        : "挑一个接收点击的底层窗口（通常是游戏本体）。锁定时会先激活它，确保点击落到它身上。"
    g.Add("Text", "x14 y12 w812 c555555", hint)

    g.Add("Text", "x14 y42 w44", "筛选：")
    edSearch := g.Add("Edit", "x60 y39 w520")
    try SendMessage(0x1501, true, StrPtr("输入进程名或窗口标题关键词…"), edSearch.Hwnd) ; EM_SETCUEBANNER
    btnRefresh := g.Add("Button", "x590 y38 w86", "刷新列表")
    txtCount := g.Add("Text", "x688 y42 w138 Right c6B7280", "共 0 个窗口")

    lv := g.Add("ListView", "x14 y74 w812 h380 Grid -Multi", ["HWND", "权限", "进程", "标题"])
    lv.ModifyCol(1, 100)
    lv.ModifyCol(2, 72)
    lv.ModifyCol(3, 170)
    lv.ModifyCol(4, 450)

    okBtn := g.Add("Button", "Default w120 x14 y466", "选这个")
    cancelBtn := g.Add("Button", "w100 x144 y466", "取消")
    g.Add("Text", "x260 y471 w566 Right c6B7280", "提示：若顶层窗口为「管理员」权限，ClickThrough 也需以管理员运行")

    selfPid := ProcessExist()

    LoadList(*) {
        kw := StrLower(Trim(edSearch.Value))
        lv.Opt("-Redraw")
        lv.Delete()
        cnt := 0
        for hwnd in WinGetList() {
            try {
                if !DllCall("IsWindowVisible", "Ptr", hwnd)
                    continue
                if IsWindowCloaked(hwnd)
                    continue
                title := WinGetTitle(hwnd)
                if (title = "" || title = "Program Manager")
                    continue
                pid := WinGetPID(hwnd)
                if (pid = selfPid)
                    continue
                exe := ProcessGetName(pid)
                if (kw != "" && !InStr(StrLower(exe), kw) && !InStr(StrLower(title), kw))
                    continue
                priv := IsProcessElevated(pid) ? "管理员" : "普通"
                lv.Add(, Format("0x{:X}", hwnd), priv, exe, title)
                cnt++
            }
        }
        lv.Opt("+Redraw")
        txtCount.Value := "共 " cnt " 个窗口"
    }

    doPick(*) {
        row := lv.GetNext()
        if !row {
            try g.Opt("-AlwaysOnTop")          ; 否则提示框会被选择器自己压住
            MsgBox("先在列表里点一行。", "选择窗口", "Iconi T3")
            try g.Opt("+AlwaysOnTop")
            return
        }
        hwnd := Integer(lv.GetText(row, 1))
        if !WinExist(hwnd) {
            try g.Opt("-AlwaysOnTop")
            MsgBox("这个窗口已经关闭了，请刷新后重选。", "选择窗口", "Icon! T4")
            try g.Opt("+AlwaysOnTop")
            LoadList()
            return
        }
        exe := WinGetProcessName(hwnd)
        title := WinGetTitle(hwnd)
        g.Destroy()
        SaveTarget(which, hwnd)
        if (which = "top" && !A_IsAdmin && IsProcessElevated(WinGetPID(hwnd)))
            Tip("提示：" exe " 以管理员运行，锁定时需要管理员权限")
        else
            Tip("已选择：" exe " — " title)
        if IsObject(onPicked)
            onPicked.Call()
    }

    edSearch.OnEvent("Change", LoadList)
    btnRefresh.OnEvent("Click", LoadList)
    okBtn.OnEvent("Click", doPick)
    cancelBtn.OnEvent("Click", (*) => g.Destroy())
    lv.OnEvent("DoubleClick", doPick)
    g.OnEvent("Close", (*) => g.Destroy())
    g.OnEvent("Escape", (*) => g.Destroy())

    LoadList()
    g.Show("w840 h510")
}

SaveTarget(which, hwnd) {
    global IniFile, TopExe, TopTitle, BottomExe, BottomTitle, lockedHwnd
    exe := ProcessGetName(WinGetPID(hwnd))
    title := WinGetTitle(hwnd)
    if (which = "top") {
        if (lockedHwnd && lockedHwnd != hwnd && WinExist(lockedHwnd)) {
            ClearClickThrough(lockedHwnd)
            lockedHwnd := 0
            Heartbeat()
        }
        TopExe := exe
        TopTitle := title
        IniWrite(exe, IniFile, "target", "top_exe")
        IniWrite(title, IniFile, "target", "top_title")
        Log("设定顶层窗口: " exe " | " title)
    } else {
        BottomExe := exe
        BottomTitle := title
        IniWrite(exe, IniFile, "target", "bottom_exe")
        IniWrite(title, IniFile, "target", "bottom_title")
        Log("设定底层窗口: " exe " | " title)
    }
    RefreshSettingsStatus()
}

SwapTargets(*) {
    global IniFile, TopExe, TopTitle, BottomExe, BottomTitle, lockedHwnd
    if (TopExe = "" && BottomExe = "") {
        Tip("顶层和底层窗口都还没设置")
        return
    }
    if (lockedHwnd && WinExist(lockedHwnd)) {
        ClearClickThrough(lockedHwnd)
        lockedHwnd := 0
        Heartbeat()
    }
    tmpExe := TopExe, tmpTitle := TopTitle
    TopExe := BottomExe, TopTitle := BottomTitle
    BottomExe := tmpExe, BottomTitle := tmpTitle

    IniWrite(TopExe, IniFile, "target", "top_exe")
    IniWrite(TopTitle, IniFile, "target", "top_title")
    IniWrite(BottomExe, IniFile, "target", "bottom_exe")
    IniWrite(BottomTitle, IniFile, "target", "bottom_title")
    Log("互换顶层与底层窗口 · 顶层=" TopExe " · 底层=" BottomExe)
    RefreshSettingsStatus()
    Tip("已互换顶层与底层窗口")
}

ClearBottomTarget(*) {
    global IniFile, BottomExe, BottomTitle
    BottomExe := ""
    BottomTitle := ""
    IniWrite("", IniFile, "target", "bottom_exe")
    IniWrite("", IniFile, "target", "bottom_title")
    Log("已清空底层窗口")
    RefreshSettingsStatus()
    Tip("已清空底层窗口")
}

;==================================================================
;  系统设置窗口
;==================================================================
OpenSettings(initialTab := 1) {
    global SettingsGui, SettingsUi, IniFile, APPNAME, AppVer, alphaCustom

    if (SettingsGui) {
        try {
            if (initialTab = 1 || initialTab = 2)
                SettingsUi.tab.Choose(initialTab)
            RefreshSettingsStatus()
            RefreshPinHistoryUi()
            WinActivate(SettingsGui)
            return
        } catch {
            SettingsGui := 0
            SettingsUi := 0
        }
    }

    g := Gui("+AlwaysOnTop +OwnDialogs -MaximizeBox", APPNAME " 系统设置")
    SettingsGui := g
    g.BackColor := "F5F6F8"
    g.SetFont("s10", "Microsoft YaHei UI")
    g.MarginX := 16
    g.MarginY := 12

    ;--- 顶部统一状态栏 ---
    g.SetFont("s13 Bold", "Microsoft YaHei UI")
    g.Add("Text", "x16 y10 w130 c111827", APPNAME)
    g.SetFont("s9", "Microsoft YaHei UI")
    g.Add("Text", "x142 y16 w74 c6B7280", "v" AppVer)

    txtLockStatus := g.Add("Text", "x222 y15 w126 c6B7280", "○ 未锁定")
    txtPrivStatus := g.Add("Text", "x352 y15 w106 cD97706", A_IsAdmin ? "● 管理员模式" : "● 普通权限")
    btnAdmin := g.Add("Button", "x462 y10 w88 h26", "提权重启")
    if A_IsAdmin
        btnAdmin.Visible := false
    txtPinCount := g.Add("Text", "x558 y15 w186 Right c2563EB", "贴图：显示 0 / 历史 0")

    ;--- 双分区 Tab3 ---
    g.SetFont("s10", "Microsoft YaHei UI")
    tab := g.Add("Tab3", "x16 y46 w728 h464", ["  窗口穿透  ", "  截图置顶  "])

    ;==================== 分区 1：窗口穿透 ====================
    tab.UseTab(1)

    g.SetFont("s9 Bold", "Microsoft YaHei UI")
    g.Add("GroupBox", "x32 y84 w696 h180 c374151", "穿透目标窗口（Ctrl+Alt+D 锁定/解锁）")

    g.SetFont("s9", "Microsoft YaHei UI")
    g.Add("Text", "x46 y110 w360 c111827", "顶层窗口 —— 浮在上面看（点击直接穿透到下层）")
    g.SetFont("s10", "Microsoft YaHei UI")
    edTop := g.Add("Edit", "x46 y130 w564 ReadOnly BackgroundWhite", "")
    btnTop := g.Add("Button", "x620 y129 w92 h26", "选择…")

    g.SetFont("s9", "Microsoft YaHei UI")
    g.Add("Text", "x46 y166 w420 c111827", "底层窗口 —— 点击穿透后落到的窗口（可选，如游戏）")
    g.SetFont("s10", "Microsoft YaHei UI")
    edBottom := g.Add("Edit", "x46 y186 w564 ReadOnly BackgroundWhite", "")
    btnBottom := g.Add("Button", "x620 y185 w92 h26", "选择…")

    g.SetFont("s9", "Microsoft YaHei UI")
    btnSwap := g.Add("Button", "x46 y224 w138 h26", "⇅ 互换顶层 / 底层")
    btnClearBottom := g.Add("Button", "x192 y224 w96 h26", "清空底层")
    g.Add("Text", "x300 y229 w412 Right c6B7280", "快捷键：Ctrl+Alt+1 选底层 · Ctrl+Alt+2 选顶层")

    g.SetFont("s9 Bold", "Microsoft YaHei UI")
    g.Add("GroupBox", "x32 y274 w696 h114 c374151", "透明度与启动选项")

    g.SetFont("s9", "Microsoft YaHei UI")
    g.Add("Text", "x46 y302 w124 c111827", "中间档不透明度：")
    slAlpha := g.Add("Slider", "x170 y298 w276 Range1-99 ToolTip", alphaCustom)
    edAlpha := g.Add("Edit", "x454 y299 w48 Number Center", alphaCustom)
    g.Add("Text", "x506 y302 w20 c6B7280", "%")
    bAlpha := g.Add("Button", "x534 y298 w74 h26", "应用")
    g.Add("Text", "x614 y302 w98 Right c6B7280", "Ctrl+Alt+S 循环")

    cbAutoStart := g.Add("CheckBox", "x46 y344 w160", "开机自动启动")
    cbAutoLock  := g.Add("CheckBox", "x216 y344 w290", "启动后自动锁定（需先设置顶层窗口）")
    g.Add("Text", "x516 y346 w196 Right c6B7280", "三档：0% → 自定义 → 100%")

    g.SetFont("s9 Bold", "Microsoft YaHei UI")
    g.Add("GroupBox", "x32 y398 w696 h94 c374151", "快捷控制")

    g.SetFont("s10", "Microsoft YaHei UI")
    bLock := g.Add("Button", "x46 y428 w196 h36", "立即锁定 (Ctrl+Alt+D)")
    g.SetFont("s9", "Microsoft YaHei UI")
    g.Add("Text", "x256 y430 w456 c4B5563", "提示：锁定后会置顶顶层窗口并使其鼠标穿透；`n若目标窗口为管理员权限，请点击右上角「提权重启」。")

    ;==================== 分区 2：截图置顶 ====================
    tab.UseTab(2)

    g.SetFont("s9", "Microsoft YaHei UI")
    bSnip       := g.Add("Button", "x32 y82 w148 h28", "框选截图 (Ctrl+Alt+A)")
    bPinClip    := g.Add("Button", "x186 y82 w136 h28", "贴剪贴板 (Ctrl+Alt+V)")
    bPinImport  := g.Add("Button", "x328 y82 w84 h28", "导入图片…")
    bToggleAll  := g.Add("Button", "x418 y82 w160 h28", "隐藏/显示全部 (Ctrl+Alt+H)")
    bToggleClk  := g.Add("Button", "x584 y82 w144 h28", "穿透开关 (Ctrl+Shift+0)")

    lvHist := g.Add("ListView", "x32 y118 w404 h274 Grid -Multi", ["快捷键", "状态", "名称 / 时间", "尺寸"])
    lvHist.ModifyCol(1, 84)
    lvHist.ModifyCol(2, 56)
    lvHist.ModifyCol(3, 160)
    lvHist.ModifyCol(4, 78)

    bHistUp     := g.Add("Button", "x32 y398 w66 h26", "↑ 上移")
    bHistDown   := g.Add("Button", "x104 y398 w66 h26", "↓ 下移")
    bHistTop    := g.Add("Button", "x176 y398 w68 h26", "移到 #1")
    bHistRename := g.Add("Button", "x250 y398 w68 h26", "改备注")
    bHistDel    := g.Add("Button", "x324 y398 w54 h26", "删除")
    bHistClear  := g.Add("Button", "x384 y398 w52 h26", "清空")

    g.SetFont("s9 Bold", "Microsoft YaHei UI")
    g.Add("GroupBox", "x446 y112 w282 h314 c374151", "图片预览与单张操作")

    g.SetFont("s9", "Microsoft YaHei UI")
    picPreview := g.Add("Picture", "x456 y134 w262 h184 +0xE Border", "")
    txtPreviewEmpty := g.Add("Text", "x460 y210 w254 Center c6B7280", "暂无截图记录`n按 Ctrl+Alt+A 框选或 Ctrl+Alt+V 贴图")
    txtHistMeta := g.Add("Text", "x456 y324 w262 c4B5563", "未选中记录")

    bHistToggle   := g.Add("Button", "x456 y348 w128 h28", "显示 / 隐藏")
    bHistClick    := g.Add("Button", "x590 y348 w128 h28", "鼠标穿透")
    bHistCopy     := g.Add("Button", "x456 y382 w84 h28", "复制图片")
    bHistSave     := g.Add("Button", "x545 y382 w84 h28", "另存 PNG")
    bHistCloseAll := g.Add("Button", "x634 y382 w84 h28", "关闭全部")

    cbCopyOnSnip      := g.Add("CheckBox", "x32 y436 w170", "框选后复制到剪贴板")
    cbPinDefaultClick := g.Add("CheckBox", "x210 y436 w150", "呼出默认鼠标穿透")
    cbPinSingleMode   := g.Add("CheckBox", "x368 y436 w240", "快捷键呼出仅显示单张（互斥）")
    g.Add("Text", "x32 y466 w696 c6B7280", "Ctrl+Shift+1~9 开关对应贴图 · Ctrl+Shift+0 切换穿透 · 贴图：拖动 / 滚轮缩放 / Ctrl+滚轮透明度 / 双击隐藏 / 右键更多")

    tab.UseTab()

    ;--- 底部公共操作栏 ---
    g.SetFont("s10", "Microsoft YaHei UI")
    bLog   := g.Add("Button", "x16 y520 w100 h32", "打开日志")
    bUpd   := g.Add("Button", "x126 y520 w104 h32", "检查更新")
    bAbout := g.Add("Button", "x240 y520 w88 h32", "关于")
    bClose := g.Add("Button", "x644 y520 w100 h32 Default", "关闭")

    SettingsUi := {
        gui: g,
        tab: tab,
        edTop: edTop,
        edBottom: edBottom,
        txtLockStatus: txtLockStatus,
        txtPrivStatus: txtPrivStatus,
        btnAdmin: btnAdmin,
        txtPinCount: txtPinCount,
        bLock: bLock,
        lvHist: lvHist,
        picPreview: picPreview,
        txtPreviewEmpty: txtPreviewEmpty,
        txtHistMeta: txtHistMeta,
        bHistToggle: bHistToggle,
        bHistClick: bHistClick,
        bHistCopy: bHistCopy,
        bHistSave: bHistSave,
        bHistUp: bHistUp,
        bHistDown: bHistDown,
        bHistTop: bHistTop,
        bHistRename: bHistRename,
        bHistDel: bHistDel,
        bHistClear: bHistClear,
        bHistCloseAll: bHistCloseAll,
        bToggleAll: bToggleAll,
        previewHbm: 0,
        histRowIds: []
    }

    onClose(*) {
        global SettingsGui, SettingsUi
        if IsObject(SettingsUi) && SettingsUi.previewHbm {
            try SendMessage(0x0172, 0, 0, SettingsUi.picPreview.Hwnd)
            try DllCall("DeleteObject", "Ptr", SettingsUi.previewHbm)
            SettingsUi.previewHbm := 0
        }
        SettingsGui := 0
        SettingsUi := 0
        g.Destroy()
    }

    cbAutoStart.Value       := IsAutoStartEnabled()
    cbAutoLock.Value        := (IniRead(IniFile, "app", "auto_lock", "0") = "1")
    cbCopyOnSnip.Value      := (IniRead(IniFile, "pin", "copy_on_snip", "1") = "1")
    cbPinDefaultClick.Value := (IniRead(IniFile, "pin", "default_clickthrough", "0") = "1")
    cbPinSingleMode.Value   := (IniRead(IniFile, "pin", "single_mode", "0") = "1")

    slAlpha.OnEvent("Change", (*) => (edAlpha.Value := slAlpha.Value))
    edAlpha.OnEvent("Change", (*) => (
        RegExMatch(Trim(edAlpha.Value), "^\d{1,2}$") && Integer(edAlpha.Value) >= 1 && Integer(edAlpha.Value) <= 99
            ? (slAlpha.Value := Integer(edAlpha.Value))
            : 0
    ))

    btnAdmin.OnEvent("Click", RestartAsAdmin)
    btnTop.OnEvent("Click", (*) => PickWindow("top", RefreshSettingsStatus))
    btnBottom.OnEvent("Click", (*) => PickWindow("bottom", RefreshSettingsStatus))
    btnSwap.OnEvent("Click", SwapTargets)
    btnClearBottom.OnEvent("Click", ClearBottomTarget)

    cbAutoStart.OnEvent("Click", (ctrl, *) => (!SetAutoStart(ctrl.Value) ? (ctrl.Value := IsAutoStartEnabled()) : 0))
    cbAutoLock.OnEvent("Click", (ctrl, *) => SetAutoLock(ctrl.Value))
    cbCopyOnSnip.OnEvent("Click", (ctrl, *) => SetPinBoolOpt("copy_on_snip", ctrl.Value, "框选后复制剪贴板"))
    cbPinDefaultClick.OnEvent("Click", (ctrl, *) => SetPinBoolOpt("default_clickthrough", ctrl.Value, "呼出默认鼠标穿透"))
    cbPinSingleMode.OnEvent("Click", (ctrl, *) => SetPinBoolOpt("single_mode", ctrl.Value, "快捷键单张互斥模式"))
    bAlpha.OnEvent("Click", (*) => RunNormalThenRestore(g, () => SetAlphaCustom(edAlpha.Value)))

    bSnip.OnEvent("Click", (*) => (g.Hide(), Sleep(160), StartScreenSnip(), (SettingsGui ? g.Show() : 0)))
    bPinClip.OnEvent("Click", (*) => PinFromClipboard())
    bPinImport.OnEvent("Click", (*) => ImportImageToHistory())
    bToggleAll.OnEvent("Click", (*) => ToggleAllPinsVisible())
    bToggleClk.OnEvent("Click", (*) => ToggleVisiblePinsClickThrough())

    lvHist.OnEvent("ItemSelect", (*) => OnHistoryRowChanged())
    lvHist.OnEvent("Click", (*) => OnHistoryRowChanged())
    lvHist.OnEvent("DoubleClick", (*) => (
        (item := GetSelectedHistoryItem()) ? TogglePinByHist(item) : 0
    ))
    lvHist.OnEvent("ContextMenu", (*) => ShowHistoryListMenu())
    bHistUp.OnEvent("Click", (*) => (
        (item := GetSelectedHistoryItem()) ? MoveHistoryItem(item, -1) : Tip("请先选择一条历史截图")
    ))
    bHistDown.OnEvent("Click", (*) => (
        (item := GetSelectedHistoryItem()) ? MoveHistoryItem(item, 1) : Tip("请先选择一条历史截图")
    ))
    bHistTop.OnEvent("Click", (*) => (
        (item := GetSelectedHistoryItem()) ? MoveHistoryItem(item, "top") : Tip("请先选择一条历史截图")
    ))
    bHistRename.OnEvent("Click", (*) => (
        (item := GetSelectedHistoryItem()) ? RenameHistoryItem(item) : Tip("请先选择一条历史截图")
    ))
    bHistDel.OnEvent("Click", (*) => (
        (item := GetSelectedHistoryItem()) ? DeleteHistoryItem(item) : Tip("请先选择一条历史截图")
    ))
    bHistClear.OnEvent("Click", (*) => ClearPinHistory())
    bHistToggle.OnEvent("Click", (*) => (
        (item := GetSelectedHistoryItem()) ? TogglePinByHist(item) : Tip("请先选择一条历史截图")
    ))
    bHistClick.OnEvent("Click", (*) => (
        (item := GetSelectedHistoryItem()) ? ToggleHistClickThrough(item) : Tip("请先选择一条历史截图")
    ))
    bHistCopy.OnEvent("Click", (*) => (
        (item := GetSelectedHistoryItem()) ? CopyHistToClipboard(item) : Tip("请先选择一条历史截图")
    ))
    bHistSave.OnEvent("Click", (*) => (
        (item := GetSelectedHistoryItem()) ? SaveHistToPng(item) : Tip("请先选择一条历史截图")
    ))
    bHistCloseAll.OnEvent("Click", (*) => CloseAllPins())

    bLock.OnEvent("Click", (*) => (
        RunNormalThenRestore(g, () => ToggleOverlay(), false),
        (lockedHwnd ? 0 : (SettingsGui ? WinActivate(g) : 0))
    ))
    bLog.OnEvent("Click", (*) => OpenLog())
    bUpd.OnEvent("Click", (*) => RunNormalThenRestore(g, () => CheckUpdate(true)))
    bAbout.OnEvent("Click", (*) => RunNormalThenRestore(g, () => About()))
    bClose.OnEvent("Click", onClose)
    g.OnEvent("Close", onClose)
    g.OnEvent("Escape", onClose)

    if (initialTab = 1 || initialTab = 2)
        tab.Choose(initialTab)
    RefreshSettingsStatus()
    RefreshPinHistoryUi()
    g.Show("w760 h566")
}

SetPinBoolOpt(key, on, label) {
    global IniFile
    IniWrite(on ? 1 : 0, IniFile, "pin", key)
    Log(label " " (on ? "已开启" : "已关闭"))
}

RefreshSettingsStatus() {
    global SettingsUi, TopExe, TopTitle, BottomExe, BottomTitle, lockedHwnd, PinWindows, PinHistory
    if !IsObject(SettingsUi)
        return
    try {
        SettingsUi.edTop.Value := (TopExe = "") ? "（未设置 —— 点右边「选择…」或按 Ctrl+Alt+2 挑一个）" : TopExe "   —   " TopTitle
        SettingsUi.edBottom.Value := (BottomExe = "") ? "（未设置 —— 可选，锁定时会先激活它）" : BottomExe "   —   " BottomTitle

        isLocked := (lockedHwnd && WinExist(lockedHwnd) && (WinGetExStyle(lockedHwnd) & 0x20))
        if isLocked {
            SettingsUi.txtLockStatus.Value := "● 已锁定穿透"
            SettingsUi.txtLockStatus.SetFont("c059669")
            SettingsUi.bLock.Text := "立即解锁 (Ctrl+Alt+D)"
        } else {
            SettingsUi.txtLockStatus.Value := "○ 未锁定"
            SettingsUi.txtLockStatus.SetFont("c6B7280")
            SettingsUi.bLock.Text := "立即锁定 (Ctrl+Alt+D)"
        }

        if A_IsAdmin {
            SettingsUi.txtPrivStatus.Value := "● 管理员模式"
            SettingsUi.txtPrivStatus.SetFont("c059669")
            SettingsUi.btnAdmin.Visible := false
        } else {
            SettingsUi.txtPrivStatus.Value := "● 普通权限"
            SettingsUi.txtPrivStatus.SetFont("cD97706")
            SettingsUi.btnAdmin.Visible := true
        }

        visCnt := 0
        for _, pin in PinWindows {
            if !pin.hidden
                visCnt++
        }
        SettingsUi.txtPinCount.Value := "贴图：显示 " visCnt " / 历史 " PinHistory.Length
        SettingsUi.bToggleAll.Text := (visCnt > 0 ? "隐藏全部 (Ctrl+Alt+H)" : "显示全部 (Ctrl+Alt+H)")
    }
}

FindHistoryById(id) {
    global PinHistory
    for item in PinHistory {
        if (item.id = id)
            return item
    }
    return 0
}

GetSelectedHistoryItem() {
    global SettingsUi, SelectedHistId
    if !IsObject(SettingsUi)
        return 0
    row := SettingsUi.lvHist.GetNext()
    if (row > 0 && row <= SettingsUi.histRowIds.Length) {
        SelectedHistId := SettingsUi.histRowIds[row]
        return FindHistoryById(SelectedHistId)
    }
    return SelectedHistId != "" ? FindHistoryById(SelectedHistId) : 0
}

OnHistoryRowChanged() {
    item := GetSelectedHistoryItem()
    UpdateHistoryPreview(item)
}

RefreshPinHistoryUi() {
    global SettingsUi, PinHistory, PinWindows, SelectedHistId
    if !IsObject(SettingsUi)
        return
    try {
        lv := SettingsUi.lvHist
        lv.Opt("-Redraw")
        lv.Delete()
        SettingsUi.histRowIds := []

        selRow := 0
        for idx, item in PinHistory {
            hotkeyText := (idx <= 9) ? "Ctrl+Shift+" idx : "#" idx
            stateText := "未显示"
            if (item.hwnd && PinWindows.Has(item.hwnd)) {
                pin := PinWindows[item.hwnd]
                if pin.hidden
                    stateText := "已隐藏"
                else if pin.clickThrough
                    stateText := "穿透中"
                else
                    stateText := "显示中"
            }
            nameText := (item.note != "") ? item.note : (item.timeStr " (" item.source ")")
            lv.Add(, hotkeyText, stateText, nameText, item.w "×" item.h)
            SettingsUi.histRowIds.Push(item.id)
            if (item.id = SelectedHistId)
                selRow := idx
        }
        if (selRow = 0 && PinHistory.Length > 0) {
            selRow := 1
            SelectedHistId := PinHistory[1].id
        } else if (PinHistory.Length = 0) {
            SelectedHistId := ""
        }
        if (selRow > 0)
            lv.Modify(selRow, "Select Focus Vis")
        lv.Opt("+Redraw")
        UpdateHistoryPreview(selRow > 0 ? PinHistory[selRow] : 0)
    }
}

UpdateHistoryPreview(item) {
    global SettingsUi, PinWindows, PinHistory
    if !IsObject(SettingsUi)
        return
    try {
        oldHbm := SettingsUi.previewHbm
        if (IsObject(item) && FileExist(item.path)) {
            pBmp := Gdip.LoadFile(item.path)
            if pBmp {
                newHbm := Gdip.RenderPreviewHBitmap(pBmp, 262, 184)
                Gdip.Dispose(pBmp)
                if newHbm {
                    SettingsUi.picPreview.Visible := true
                    SettingsUi.txtPreviewEmpty.Visible := false
                    SendMessage(0x0172, 0, newHbm, SettingsUi.picPreview.Hwnd)
                    SettingsUi.previewHbm := newHbm
                    if oldHbm
                        DllCall("DeleteObject", "Ptr", oldHbm)
                }
            }
            idx := GetHistoryIndex(item.id)
            slotTag := (idx > 0 && idx <= 9) ? "Ctrl+Shift+" idx : "#" idx
            isShown := (item.hwnd && PinWindows.Has(item.hwnd) && !PinWindows[item.hwnd].hidden)
            isClick := (item.hwnd && PinWindows.Has(item.hwnd) && PinWindows[item.hwnd].clickThrough)
            SettingsUi.txtHistMeta.Value := slotTag " · " item.w "×" item.h " · " item.source
            SettingsUi.bHistToggle.Text := isShown ? "隐藏贴图" : "显示置顶"
            SettingsUi.bHistClick.Text := isClick ? "取消穿透" : "鼠标穿透"
            for b in [SettingsUi.bHistToggle, SettingsUi.bHistClick, SettingsUi.bHistCopy, SettingsUi.bHistSave, SettingsUi.bHistRename, SettingsUi.bHistDel, SettingsUi.bHistClear, SettingsUi.bHistCloseAll]
                b.Enabled := true
            SettingsUi.bHistUp.Enabled   := (idx > 1)
            SettingsUi.bHistTop.Enabled  := (idx > 1)
            SettingsUi.bHistDown.Enabled := (idx > 0 && idx < PinHistory.Length)
            return
        }
        SendMessage(0x0172, 0, 0, SettingsUi.picPreview.Hwnd)
        SettingsUi.previewHbm := 0
        if oldHbm
            DllCall("DeleteObject", "Ptr", oldHbm)
        SettingsUi.picPreview.Visible := false
        SettingsUi.txtPreviewEmpty.Visible := true
        SettingsUi.txtHistMeta.Value := "暂无历史记录"
        SettingsUi.bHistToggle.Text := "显示 / 隐藏"
        SettingsUi.bHistClick.Text := "鼠标穿透"
        for b in [SettingsUi.bHistToggle, SettingsUi.bHistClick, SettingsUi.bHistCopy, SettingsUi.bHistSave, SettingsUi.bHistUp, SettingsUi.bHistDown, SettingsUi.bHistTop, SettingsUi.bHistRename, SettingsUi.bHistDel, SettingsUi.bHistClear]
            b.Enabled := false
        SettingsUi.bHistCloseAll.Enabled := (PinWindows.Count > 0)
    }
}

; 我们的窗口是置顶的，直接弹 MsgBox 会被压在下面（+OwnDialogs 只解决归属，不解决置顶带）。
; 所以弹窗前先把自己降级成普通窗口，弹完再恢复。
RunNormalThenRestore(gui, fn, reactivate := true) {
    try gui.Opt("-AlwaysOnTop")
    try fn.Call()
    try gui.Opt("+AlwaysOnTop")
    if reactivate
        try WinActivate(gui)
}

IsAutoStartEnabled() {
    global APPNAME
    key := "HKCU\Software\Microsoft\Windows\CurrentVersion\Run"
    try {
        val := RegRead(key, APPNAME)
        return (val != "")
    } catch {
        return false
    }
}

SetAutoStart(on) {
    global IniFile, APPNAME
    key := "HKCU\Software\Microsoft\Windows\CurrentVersion\Run"
    try {
        if (on) {
            cmd := A_IsCompiled ? '"' A_ScriptFullPath '"' : '"' A_AhkPath '" "' A_ScriptFullPath '"'
            RegWrite(cmd, "REG_SZ", key, APPNAME)
        } else {
            try RegDelete(key, APPNAME)
        }
    } catch as e {
        Log("开机自启写入失败: " e.Message)
        MsgBox("写入开机自启失败：`n" e.Message, APPNAME, "Icon! T8")
        return false
    }
    IniWrite(on ? 1 : 0, IniFile, "app", "autostart")
    Log("开机自启 " (on ? "已开启" : "已关闭"))
    return true
}

SetAutoLock(on) {
    global IniFile
    IniWrite(on ? 1 : 0, IniFile, "app", "auto_lock")
    Log("启动自动锁定 " (on ? "已开启" : "已关闭"))
}

About() {
    global AppVer, RepoWeb
    MsgBox("ClickThrough  v" AppVer "`n`n"
        . "1. 窗口穿透：把任意窗口浮在游戏上层，鼠标点击完全穿透到下层窗口，全程不抢焦点。`n"
        . "2. 截图贴图：框选截图或粘贴剪贴板图片，置顶悬浮显示，支持历史管理与快捷键开关。`n`n"
        . "穿透热键：Ctrl+Alt+1/2 选窗口 · D 锁定解锁 · S 调透明度 · Q 退出`n"
        . "贴图热键：Ctrl+Alt+A 截图 · V 贴剪贴板 · H 显隐全部 · Ctrl+Shift+1~9 开关单张 · Ctrl+Shift+0 切换穿透`n`n"
        . RepoWeb "`n`nMIT License", "关于 ClickThrough", "Iconi T25")
}

OpenLog() {
    global LogFile
    if !FileExist(LogFile) {
        Tip("还没有日志文件，运行一会儿再看")
        return
    }
    Run('notepad.exe "' LogFile '"')
}

;==================================================================
;  锁定 / 解锁
;==================================================================
ToggleOverlay(*) {
    global TopExe, TopTitle, BottomExe, BottomTitle, lockedHwnd, alphas, alphaIdx, APPNAME
    modified := false
    try {
        ; 已经锁定 → 解锁
        if (lockedHwnd && WinExist(lockedHwnd) && (WinGetExStyle(lockedHwnd) & 0x20)) {
            ClearClickThrough(lockedHwnd)
            Log("解锁 hwnd=" Format("0x{:X}", lockedHwnd))
            lockedHwnd := 0
            Heartbeat()
            RefreshSettingsStatus()
            Tip("已解锁 · 可以操作了")
            return
        }
        ; 兜底：可能残留，按配置扫一遍
        m := CleanupByConfig()
        if (m > 0) {
            lockedHwnd := 0
            Heartbeat()
            RefreshSettingsStatus()
            Log("解锁（扫描）" m " 个窗口")
            Tip("已解锁")
            return
        }

        if (TopExe = "") {
            MsgBox("还没选顶层窗口。`n`n按 Ctrl+Alt+2 选一个要浮在上面的窗口，或右键托盘图标 → 系统设置。", APPNAME, "Icon! T6")
            return
        }

        hwnd := FindTopWindow()
        if !hwnd {
            MsgBox("找不到已设置的顶层窗口（" TopExe "）。`n`n请确认该窗口已打开且未最小化到托盘，或按 Ctrl+Alt+2 重新选择。", APPNAME, "Icon! T6")
            return
        }

        ; 先把底层窗口（游戏）顶到前面，保证穿透的点击落在它身上
        bh := FindBottomWindow()
        if (bh && bh != hwnd) {
            try WinActivate(bh)
            Sleep(80)
        }

        WinSetAlwaysOnTop(true, hwnd)
        modified := true
        WinSetExStyle("+0x80000", hwnd)      ; WS_EX_LAYERED     —— 穿透与透明度的前提
        alphaIdx := 3
        SetAlpha(hwnd, alphas[alphaIdx])
        WinSetExStyle("+0x20", hwnd)         ; WS_EX_TRANSPARENT —— 鼠标穿透
        WinSetExStyle("+0x8000000", hwnd)    ; WS_EX_NOACTIVATE  —— 不抢焦点

        lockedHwnd := hwnd
        Heartbeat()
        RefreshSettingsStatus()
        Log("锁定 hwnd=" Format("0x{:X}", hwnd) " 标题=" WinGetTitle(hwnd))
        Tip("已锁定 · 鼠标穿透到下层（Ctrl+Alt+D 解锁）")
    } catch as e {
        Log("异常: " e.Message " (code=" e.Number ") @" e.Line " top=" TopExe " admin=" A_IsAdmin)
        if modified
            CleanupByConfig()
        lockedHwnd := 0
        Heartbeat()
        RefreshSettingsStatus()

        if (e.Number = 5) {
            if !A_IsAdmin {
                r := MsgBox("修改顶层窗口样式被系统拒绝：(5) 拒绝访问。`n`n"
                    . "原因：顶层窗口「" TopExe "」以管理员权限运行，而 ClickThrough 当前是普通权限（Windows UIPI 限制）。`n`n"
                    . "另请确认没有把顶层（浮在上面的浏览器/文档）和底层（游戏）选反。`n`n"
                    . "是否立即以管理员身份重启 ClickThrough？",
                    APPNAME " 权限不足", "Icon! YesNo Default1 T20")
                if (r = "Yes")
                    RestartAsAdmin()
            } else {
                MsgBox("修改顶层窗口被拒绝：(5) 拒绝访问。`n`n"
                    . "ClickThrough 已经是管理员权限，但目标窗口「" TopExe "」仍受系统或反作弊保护无法修改。`n`n"
                    . "如果这是游戏窗口，请检查是否把顶层和底层窗口选反了（可在系统设置里点「互换顶层/底层」）。",
                    APPNAME, "Icon! T12")
            }
        } else {
            MsgBox("锁定出错" (modified ? "，已强制恢复" : "") "：`n" e.Message, APPNAME, "Icon! T10")
        }
    }
}

ToggleAlpha(*) {
    global alphas, alphaIdx, alphaCustom, lockedHwnd
    hwnd := 0
    if (lockedHwnd && WinExist(lockedHwnd) && (WinGetExStyle(lockedHwnd) & 0x20))
        hwnd := lockedHwnd
    else {
        for h in WinGetList() {
            try {
                if (WinGetExStyle(h) & 0x80000) && (WinGetExStyle(h) & 0x20) && (WinGetExStyle(h) & 0x8000000) {
                    if !PinWindows.Has(h) {
                        hwnd := h
                        break
                    }
                }
            }
        }
    }
    if !hwnd {
        Tip("先按 Ctrl+Alt+D 锁定，再调透明度")
        return
    }
    alphaIdx := Mod(alphaIdx, 3) + 1
    SetAlpha(hwnd, alphas[alphaIdx])
    Tip(alphaIdx = 2 ? "不透明度 " alphaCustom "%（自定义）"
                     : "不透明度 " Round(alphas[alphaIdx] / 255 * 100) "%")
}

QuitApp(*) {
    r := MsgBox("确定退出 ClickThrough？`n`n退出后热键与贴图都会关闭，想再用得重新启动。",
                "退出确认", "Icon? YesNo Default2 T15")
    if (r = "Yes")
        ExitApp()
}

;==================================================================
;  找窗口 / 清理
;==================================================================
FindWindowByConfig(exe, title) {
    if (exe = "")
        return 0
    selfPid := ProcessExist()
    candidates := []
    for h in WinGetList("ahk_exe " exe) {
        try {
            if !DllCall("IsWindowVisible", "Ptr", h)
                continue
            if IsWindowCloaked(h)
                continue
            t := WinGetTitle(h)
            if (t = "")
                continue
            if (WinGetPID(h) = selfPid)
                continue
            candidates.Push({ hwnd: h, title: t })
        }
    }
    if (title != "") {
        for c in candidates {
            if (c.title = title)
                return c.hwnd
        }
        for c in candidates {
            if InStr(c.title, title)
                return c.hwnd
        }
    }
    return candidates.Length ? candidates[1].hwnd : 0
}

FindTopWindow() {
    global TopExe, TopTitle
    return FindWindowByConfig(TopExe, TopTitle)
}

FindBottomWindow() {
    global BottomExe, BottomTitle
    return FindWindowByConfig(BottomExe, BottomTitle)
}

CleanupByConfig() {
    global TopExe
    n := 0
    if (TopExe = "")
        return 0
    for hwnd in WinGetList("ahk_exe " TopExe) {
        try {
            if (WinGetExStyle(hwnd) & 0x20) {
                ClearClickThrough(hwnd)
                n++
            }
        }
    }
    return n
}

CleanupAll() {
    global lockedHwnd
    n := 0
    if (lockedHwnd && WinExist(lockedHwnd)) {
        try {
            if (WinGetExStyle(lockedHwnd) & 0x20) {
                ClearClickThrough(lockedHwnd)
                n++
            }
        }
    }
    n += CleanupByConfig()
    lockedHwnd := 0
    return n
}

ClearClickThrough(hwnd) {
    try DllCall("SetLayeredWindowAttributes", "Ptr", hwnd, "UInt", 0, "UChar", 255, "UInt", 2)
    try WinSetExStyle("-0x20", hwnd)
    try WinSetExStyle("-0x8000000", hwnd)
    try WinSetExStyle("-0x80000", hwnd)
    try WinSetAlwaysOnTop(false, hwnd)
    try WinSetTransparent("Off", hwnd)
    try WinRedraw(hwnd)
}

SetAlpha(hwnd, a) {
    try {
        DllCall("SetLayeredWindowAttributes", "Ptr", hwnd, "UInt", 0, "UChar", a, "UInt", 2)
        WinRedraw(hwnd)
    }
}

LoadAlphaCustom() {
    global IniFile
    v := Trim(IniRead(IniFile, "app", "alpha_custom", "50"))
    if (RegExMatch(v, "^\d{1,2}$") && (v + 0 >= 1) && (v + 0 <= 99))
        return v + 0
    return 50
}

SetAlphaCustom(v) {
    global IniFile, alphas, alphaIdx, alphaCustom, lockedHwnd, APPNAME
    v := Trim(v)
    if !(RegExMatch(v, "^\d{1,2}$") && (v + 0 >= 1) && (v + 0 <= 99)) {
        MsgBox("中间档不透明度要填 1–99 的整数（0 和 100 已经是另外两档）。", APPNAME, "Icon! T5")
        return
    }
    alphaCustom := v + 0
    alphas[2] := Round(alphaCustom * 255 / 100)
    IniWrite(alphaCustom, IniFile, "app", "alpha_custom")
    Log("中间档不透明度设为 " alphaCustom "%")
    if (alphaIdx = 2 && lockedHwnd && WinExist(lockedHwnd))
        SetAlpha(lockedHwnd, alphas[2])
    Tip("中间档不透明度 " alphaCustom "% · 已保存")
}

;==================================================================
;  看门狗模式（由主进程自动拉起，别手动开）
;==================================================================
WatchdogMode(mainPid := 0) {
    A_IconHidden := true          ; 看门狗不占托盘，只留主进程一个图标
    Log("看门狗启动 mainPid=" mainPid)
    SetTimer(() => WatchdogCheck(mainPid), 1500)
}

ReadHeartLockedHwnd() {
    global HeartFile
    try {
        txt := Trim(FileRead(HeartFile, "UTF-8"))
        parts := StrSplit(txt, "|")
        if (parts.Length >= 2 && IsInteger(parts[2]))
            return Integer(parts[2])
    }
    return 0
}

WatchdogCheck(mainPid := 0) {
    global HeartFile, IniFile
    exe := IniRead(IniFile, "target", "top_exe", "")
    hbHwnd := ReadHeartLockedHwnd()

    stuckList := []
    if (hbHwnd && WinExist(hbHwnd)) {
        try {
            if (WinGetExStyle(hbHwnd) & 0x20)
                stuckList.Push(hbHwnd)
        }
    }
    if (exe != "") {
        for hwnd in WinGetList("ahk_exe " exe) {
            try {
                if (hwnd != hbHwnd && (WinGetExStyle(hwnd) & 0x20))
                    stuckList.Push(hwnd)
            }
        }
    }

    hasStuck := stuckList.Length > 0
    if IsMainAlive(mainPid, hasStuck)
        return

    if hasStuck {
        for hwnd in stuckList
            ClearClickThrough(hwnd)
        Log("看门狗救援 · 主进程失联，已解锁 " stuckList.Length " 个窗口")
        try FileDelete(HeartFile)
        ExitApp()
    }

    Log("看门狗退出 · 主进程已结束")
    ExitApp()
}

IsMainAlive(mainPid := 0, hasStuck := false) {
    global HeartFile
    if (mainPid > 0) {
        if !ProcessExist(mainPid)
            return false
        if !hasStuck
            return true
        ; 主进程还在，但如果卡死超过 15 秒且有锁定窗口，则触发救援
        if !FileExist(HeartFile)
            return true
        try {
            age := DateDiff(A_Now, FileGetTime(HeartFile, "M"), "Seconds")
            return age < 15
        }
        return true
    }
    if !FileExist(HeartFile)
        return false
    try {
        age := DateDiff(A_Now, FileGetTime(HeartFile, "M"), "Seconds")
        return age < 10
    }
    return false
}

;==================================================================
;  一次性解锁模式（兜底）
;==================================================================
UnlockMode() {
    log := ""
    n := 0
    for hwnd in WinGetList() {
        try {
            ex := WinGetExStyle(hwnd)
            ; 只处理"确实被本程序锁过"的窗口：LAYERED + TRANSPARENT + NOACTIVATE 三个齐全，
            ; 免得把别的程序自己的透明浮层（比如各种游戏内覆盖层）也顺手改掉。
            if (ex & 0x80000) && (ex & 0x20) && (ex & 0x8000000) {
                ClearClickThrough(hwnd)
                log .= Format("解锁  hwnd=0x{:X}  旧样式={:#010x}  标题={}`n", hwnd, ex, WinGetTitle(hwnd))
                n++
            }
        }
    }
    if (n = 0)
        log := "没有发现处于穿透状态的窗口，无需处理。`n"
    else
        log .= "`n共解锁 " n " 个窗口。`n"

    try {
        f := FileOpen(A_ScriptDir "\unlock-log.txt", "w", "UTF-8")
        f.Write(log)
        f.Close()
    }
    MsgBox(log, "解锁结果", "Iconi T8")
    ExitApp()
}

;==================================================================
;  单独打开设置窗口（--settings，也方便装完直接调设置）
;==================================================================
SettingsMode() {
    global SettingsGui
    LoadPinHistory()
    OpenSettings(1)
    SetTimer(WatchSettingsClosed, 400)
}

WatchSettingsClosed(*) {
    global SettingsGui
    if (!SettingsGui)
        ExitApp()
}

;==================================================================
;  截图置顶贴图模块（参考开源 AHK v2 ScreenSnip / ScreenPinKit 思路）
;  无外部依赖：纯 Win32 GDI + GDI+ 实现冻结屏幕框选、高画质缩放、
;  置顶贴图、拖拽、滚轮缩放、Ctrl+滚轮调透明度、单张穿透与导出。
;==================================================================
DpiEnter() {
    prev := 0
    try prev := DllCall("SetThreadDpiAwarenessContext", "Ptr", -3, "Ptr") ; PER_MONITOR_AWARE
    return prev
}

DpiLeave(prev) {
    if prev
        try DllCall("SetThreadDpiAwarenessContext", "Ptr", prev, "Ptr")
}

GetVirtualScreen(&vx, &vy, &vw, &vh) {
    prev := DpiEnter()
    vx := DllCall("GetSystemMetrics", "Int", 76, "Int")   ; SM_XVIRTUALSCREEN
    vy := DllCall("GetSystemMetrics", "Int", 77, "Int")   ; SM_YVIRTUALSCREEN
    vw := DllCall("GetSystemMetrics", "Int", 78, "Int")   ; SM_CXVIRTUALSCREEN
    vh := DllCall("GetSystemMetrics", "Int", 79, "Int")   ; SM_CYVIRTUALSCREEN
    DpiLeave(prev)
}

class Gdip {
    static Token := 0
    static hModule := 0

    static Startup() {
        if this.Token
            return
        if !this.hModule
            this.hModule := DllCall("LoadLibrary", "Str", "gdiplus", "Ptr")
        si := Buffer(24, 0)
        NumPut("UInt", 1, si, 0)
        DllCall("gdiplus\GdiplusStartup", "UPtr*", &token := 0, "Ptr", si.Ptr, "Ptr", 0)
        this.Token := token
    }

    static Shutdown() {
        if this.Token {
            DllCall("gdiplus\GdiplusShutdown", "UPtr", this.Token)
            this.Token := 0
        }
        if this.hModule {
            DllCall("FreeLibrary", "Ptr", this.hModule)
            this.hModule := 0
        }
    }

    static CaptureScreen(&vx := 0, &vy := 0, &vw := 0, &vh := 0) {
        this.Startup()
        prev := DpiEnter()
        GetVirtualScreen(&vx, &vy, &vw, &vh)
        hdcScreen := DllCall("GetDC", "Ptr", 0, "Ptr")
        hdcMem    := DllCall("CreateCompatibleDC", "Ptr", hdcScreen, "Ptr")
        bi := Buffer(40, 0)
        NumPut("UInt", 40, bi, 0)
        NumPut("Int",  vw, bi, 4)
        NumPut("Int",  vh, bi, 8)
        NumPut("UShort", 1,  bi, 12)
        NumPut("UShort", 32, bi, 14)
        hbm := DllCall("CreateDIBSection", "Ptr", hdcScreen, "Ptr", bi.Ptr, "UInt", 0, "Ptr*", &ppv := 0, "Ptr", 0, "UInt", 0, "Ptr")
        hOld := DllCall("SelectObject", "Ptr", hdcMem, "Ptr", hbm, "Ptr")
        ; SRCCOPY (0x00CC0020) | CAPTUREBLT (0x40000000)
        DllCall("gdi32\BitBlt", "Ptr", hdcMem, "Int", 0, "Int", 0, "Int", vw, "Int", vh, "Ptr", hdcScreen, "Int", vx, "Int", vy, "UInt", 0x40CC0020)
        DllCall("SelectObject", "Ptr", hdcMem, "Ptr", hOld)
        DllCall("DeleteDC", "Ptr", hdcMem)
        DllCall("ReleaseDC", "Ptr", 0, "Ptr", hdcScreen)
        pBitmap := 0
        DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "Ptr", hbm, "Ptr", 0, "UPtr*", &pBitmap)
        DllCall("DeleteObject", "Ptr", hbm)
        DpiLeave(prev)
        return pBitmap
    }

    static CloneCrop(pSrc, x, y, w, h) {
        this.Startup()
        pOut := 0
        ; PixelFormat32bppARGB = 0x26200A
        DllCall("gdiplus\GdipCloneBitmapAreaI", "Int", x, "Int", y, "Int", w, "Int", h, "Int", 0x26200A, "UPtr", pSrc, "UPtr*", &pOut)
        return pOut
    }

    static ScaleBitmap(pSrc, dstW, dstH) {
        this.Startup()
        pOut := 0
        DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", dstW, "Int", dstH, "Int", 0, "Int", 0x26200A, "Ptr", 0, "UPtr*", &pOut)
        if !pOut
            return 0
        pGfx := 0
        DllCall("gdiplus\GdipGetImageGraphicsContext", "UPtr", pOut, "UPtr*", &pGfx)
        DllCall("gdiplus\GdipSetInterpolationMode", "UPtr", pGfx, "Int", 7) ; HighQualityBicubic
        DllCall("gdiplus\GdipSetSmoothingMode",     "UPtr", pGfx, "Int", 4)
        DllCall("gdiplus\GdipSetPixelOffsetMode",   "UPtr", pGfx, "Int", 2)
        DllCall("gdiplus\GdipDrawImageRectI", "UPtr", pGfx, "UPtr", pSrc, "Int", 0, "Int", 0, "Int", dstW, "Int", dstH)
        DllCall("gdiplus\GdipDeleteGraphics", "UPtr", pGfx)
        return pOut
    }

    static MakeDimmedBitmap(pSrc, w, h, dimAlpha := 130) {
        this.Startup()
        pOut := 0
        DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", w, "Int", h, "Int", 0, "Int", 0x26200A, "Ptr", 0, "UPtr*", &pOut)
        if !pOut
            return 0
        pGfx := 0
        DllCall("gdiplus\GdipGetImageGraphicsContext", "UPtr", pOut, "UPtr*", &pGfx)
        DllCall("gdiplus\GdipDrawImageRectI", "UPtr", pGfx, "UPtr", pSrc, "Int", 0, "Int", 0, "Int", w, "Int", h)
        pBrush := 0
        DllCall("gdiplus\GdipCreateSolidFill", "UInt", (dimAlpha << 24), "UPtr*", &pBrush)
        DllCall("gdiplus\GdipFillRectangleI", "UPtr", pGfx, "UPtr", pBrush, "Int", 0, "Int", 0, "Int", w, "Int", h)
        DllCall("gdiplus\GdipDeleteBrush", "UPtr", pBrush)
        DllCall("gdiplus\GdipDeleteGraphics", "UPtr", pGfx)
        return pOut
    }

    static CreateHBitmap(pBitmap, bg := 0xFFFFFFFF) {
        hbm := 0
        DllCall("gdiplus\GdipCreateHBITMAPFromBitmap", "UPtr", pBitmap, "Ptr*", &hbm, "UInt", bg)
        return hbm
    }

    static GetSize(pBitmap, &w, &h) {
        w := 0, h := 0
        DllCall("gdiplus\GdipGetImageWidth",  "UPtr", pBitmap, "UInt*", &w)
        DllCall("gdiplus\GdipGetImageHeight", "UPtr", pBitmap, "UInt*", &h)
    }

    static Dispose(pBitmap) {
        if pBitmap
            DllCall("gdiplus\GdipDisposeImage", "UPtr", pBitmap)
    }

    ; 统一转为不透明 32bppARGB（白底合成），彻底解决 32bpp 零 Alpha 或透明 PNG 黑屏问题
    static NormalizeOpaque(pSrc) {
        this.Startup()
        if !pSrc
            return 0
        this.GetSize(pSrc, &w, &h)
        if (w <= 0 || h <= 0)
            return 0
        pf := 0
        DllCall("gdiplus\GdipGetImagePixelFormat", "UPtr", pSrc, "Int*", &pf)
        pUse := pSrc
        needDisposeUse := false

        if (pf & 0x00040000) { ; PixelFormatAlpha
            anyAlpha := false
            anyRgb := false
            stepX := Max(1, w // 8)
            stepY := Max(1, h // 8)
            y := 0
            while (y < h && !anyAlpha) {
                x := 0
                while (x < w) {
                    px := 0
                    DllCall("gdiplus\GdipBitmapGetPixel", "UPtr", pSrc, "Int", x, "Int", y, "UInt*", &px)
                    if ((px >> 24) & 0xFF) > 0 {
                        anyAlpha := true
                        break
                    }
                    if (px & 0x00FFFFFF) != 0
                        anyRgb := true
                    x += stepX
                }
                y += stepY
            }
            if (!anyAlpha && anyRgb) {
                pFixed := 0
                ; PixelFormat24bppRGB = 0x21808，剥离损坏的全 0 Alpha 通道
                DllCall("gdiplus\GdipCloneBitmapAreaI", "Int", 0, "Int", 0, "Int", w, "Int", h, "Int", 0x21808, "UPtr", pSrc, "UPtr*", &pFixed)
                if pFixed {
                    pUse := pFixed
                    needDisposeUse := true
                }
            }
        }

        pOut := 0
        DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", w, "Int", h, "Int", 0, "Int", 0x26200A, "Ptr", 0, "UPtr*", &pOut)
        if pOut {
            pGfx := 0
            DllCall("gdiplus\GdipGetImageGraphicsContext", "UPtr", pOut, "UPtr*", &pGfx)
            DllCall("gdiplus\GdipGraphicsClear", "UPtr", pGfx, "UInt", 0xFFFFFFFF)
            DllCall("gdiplus\GdipDrawImageRectI", "UPtr", pGfx, "UPtr", pUse, "Int", 0, "Int", 0, "Int", w, "Int", h)
            DllCall("gdiplus\GdipDeleteGraphics", "UPtr", pGfx)
        }
        if needDisposeUse
            this.Dispose(pUse)
        return pOut
    }

    static LoadFile(filePath) {
        this.Startup()
        if !FileExist(filePath)
            return 0
        pFile := 0
        DllCall("gdiplus\GdipCreateBitmapFromFile", "WStr", filePath, "UPtr*", &pFile)
        if !pFile
            return 0
        pOut := this.NormalizeOpaque(pFile)
        this.Dispose(pFile)
        return pOut
    }

    static RenderPreviewHBitmap(pBitmap, boxW, boxH, bgColor := 0xFFE8ECF1) {
        this.Startup()
        this.GetSize(pBitmap, &w, &h)
        if (w <= 0 || h <= 0)
            return 0
        scale := Min((boxW - 8) / w, (boxH - 8) / h)
        drawW := Max(1, Round(w * scale))
        drawH := Max(1, Round(h * scale))
        drawX := (boxW - drawW) // 2
        drawY := (boxH - drawH) // 2

        hdcScr := DllCall("GetDC", "Ptr", 0, "Ptr")
        hdcMem := DllCall("CreateCompatibleDC", "Ptr", hdcScr, "Ptr")
        bi := Buffer(40, 0)
        NumPut("UInt", 40, bi, 0), NumPut("Int", boxW, bi, 4), NumPut("Int", boxH, bi, 8), NumPut("UShort", 1, bi, 12), NumPut("UShort", 32, bi, 14)
        hbm := DllCall("CreateDIBSection", "Ptr", hdcScr, "Ptr", bi.Ptr, "UInt", 0, "Ptr*", &ppv := 0, "Ptr", 0, "UInt", 0, "Ptr")
        DllCall("ReleaseDC", "Ptr", 0, "Ptr", hdcScr)
        if !hbm {
            DllCall("DeleteDC", "Ptr", hdcMem)
            return 0
        }
        old := DllCall("SelectObject", "Ptr", hdcMem, "Ptr", hbm, "Ptr")
        pGfx := 0
        DllCall("gdiplus\GdipCreateFromHDC", "Ptr", hdcMem, "UPtr*", &pGfx)
        DllCall("gdiplus\GdipGraphicsClear", "UPtr", pGfx, "UInt", bgColor)
        DllCall("gdiplus\GdipSetInterpolationMode", "UPtr", pGfx, "Int", 7)
        DllCall("gdiplus\GdipDrawImageRectI", "UPtr", pGfx, "UPtr", pBitmap, "Int", drawX, "Int", drawY, "Int", drawW, "Int", drawH)
        pPen := 0
        DllCall("gdiplus\GdipCreatePen1", "UInt", 0xFFCBD5E1, "Float", 1.0, "Int", 2, "UPtr*", &pPen)
        if pPen {
            DllCall("gdiplus\GdipDrawRectangleI", "UPtr", pGfx, "UPtr", pPen, "Int", drawX, "Int", drawY, "Int", drawW - 1, "Int", drawH - 1)
            DllCall("gdiplus\GdipDeletePen", "UPtr", pPen)
        }
        DllCall("gdiplus\GdipDeleteGraphics", "UPtr", pGfx)
        DllCall("SelectObject", "Ptr", hdcMem, "Ptr", old)
        DllCall("DeleteDC", "Ptr", hdcMem)
        return hbm
    }

    static FromClipboard() {
        this.Startup()
        fmtPng1 := DllCall("RegisterClipboardFormatW", "WStr", "PNG", "UInt")
        fmtPng2 := DllCall("RegisterClipboardFormatW", "WStr", "image/png", "UInt")

        if DllCall("OpenClipboard", "Ptr", 0) {
            pRaw := 0
            dropPath := ""
            try {
                ; 1. 优先读取 PNG 字节流（微信/QQ/浏览器截图常见格式，保留原始色彩与透明通道）
                pngFmt := DllCall("IsClipboardFormatAvailable", "UInt", fmtPng1) ? fmtPng1
                       : (DllCall("IsClipboardFormatAvailable", "UInt", fmtPng2) ? fmtPng2 : 0)
                if pngFmt {
                    hMem := DllCall("GetClipboardData", "UInt", pngFmt, "Ptr")
                    sz := hMem ? DllCall("GlobalSize", "Ptr", hMem, "UPtr") : 0
                    pMem := hMem ? DllCall("GlobalLock", "Ptr", hMem, "Ptr") : 0
                    if (pMem && sz > 8) {
                        pStream := DllCall("shlwapi\SHCreateMemStream", "Ptr", pMem, "UInt", sz, "Ptr")
                        DllCall("GlobalUnlock", "Ptr", hMem)
                        if pStream {
                            DllCall("gdiplus\GdipCreateBitmapFromStream", "Ptr", pStream, "UPtr*", &pRaw)
                            ObjRelease(pStream)
                        }
                    } else if pMem {
                        DllCall("GlobalUnlock", "Ptr", hMem)
                    }
                }

                ; 2. 回退 CF_DIB (8)
                if (!pRaw && DllCall("IsClipboardFormatAvailable", "UInt", 8)) {
                    hDib := DllCall("GetClipboardData", "UInt", 8, "Ptr")
                    pDib := hDib ? DllCall("GlobalLock", "Ptr", hDib, "Ptr") : 0
                    if pDib {
                        biSize := NumGet(pDib, 0, "UInt")
                        biBpp  := NumGet(pDib, 14, "UShort")
                        biComp := NumGet(pDib, 16, "UInt")
                        biClr  := NumGet(pDib, 32, "UInt")
                        tblBytes := (biBpp <= 8) ? ((biClr ? biClr : (1 << biBpp)) * 4) : (biComp = 3 ? 12 : 0)
                        DllCall("gdiplus\GdipCreateBitmapFromGdiDib", "Ptr", pDib, "Ptr", pDib + biSize + tblBytes, "UPtr*", &pRaw)
                        DllCall("GlobalUnlock", "Ptr", hDib)
                    }
                }

                ; 3. 回退 CF_BITMAP (2)
                if (!pRaw && DllCall("IsClipboardFormatAvailable", "UInt", 2)) {
                    hbm := DllCall("GetClipboardData", "UInt", 2, "Ptr")
                    if hbm
                        DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "UPtr", hbm, "Ptr", 0, "UPtr*", &pRaw)
                }

                ; 4. 回退 CF_HDROP (15，资源管理器复制的图片文件)
                if (!pRaw && DllCall("IsClipboardFormatAvailable", "UInt", 15)) {
                    hDrop := DllCall("GetClipboardData", "UInt", 15, "Ptr")
                    if hDrop {
                        buf := Buffer(1040, 0)
                        if DllCall("shell32\DragQueryFileW", "Ptr", hDrop, "UInt", 0, "Ptr", buf.Ptr, "UInt", 520, "UInt")
                            dropPath := StrGet(buf, "UTF-16")
                    }
                }
            } finally {
                DllCall("CloseClipboard")
            }

            if pRaw {
                pOut := this.NormalizeOpaque(pRaw)
                this.Dispose(pRaw)
                return pOut
            }
            if (dropPath != "" && FileExist(dropPath) && RegExMatch(dropPath, "i)\.(png|jpe?g|bmp|gif|tiff?|webp)$"))
                return this.LoadFile(dropPath)
        }

        clipText := Trim(A_Clipboard, " `t`r`n`"")
        if (clipText != "" && !InStr(clipText, "`n") && FileExist(clipText)) {
            if RegExMatch(clipText, "i)\.(png|jpe?g|bmp|gif|tiff?|webp)$")
                return this.LoadFile(clipText)
        }
        return 0
    }

    static ToClipboard(pBitmap) {
        this.Startup()
        this.GetSize(pBitmap, &w, &h)
        if (w <= 0 || h <= 0)
            return false
        hbm := this.CreateHBitmap(pBitmap, 0xFF000000)
        if !hbm
            return false
        imgSize := w * h * 4
        hDib := DllCall("GlobalAlloc", "UInt", 2, "UPtr", 40 + imgSize, "Ptr") ; GMEM_MOVEABLE
        if !hDib {
            DllCall("DeleteObject", "Ptr", hbm)
            return false
        }
        pDib := DllCall("GlobalLock", "Ptr", hDib, "Ptr")
        DllCall("RtlZeroMemory", "Ptr", pDib, "UPtr", 40)
        NumPut("UInt", 40, pDib, 0)
        NumPut("Int",  w,  pDib, 4)
        NumPut("Int",  h,  pDib, 8)
        NumPut("UShort", 1,  pDib, 12)
        NumPut("UShort", 32, pDib, 14)
        NumPut("UInt", imgSize, pDib, 20)
        hdc := DllCall("GetDC", "Ptr", 0, "Ptr")
        got := DllCall("GetDIBits", "Ptr", hdc, "Ptr", hbm, "UInt", 0, "UInt", h, "Ptr", pDib + 40, "Ptr", pDib, "UInt", 0)
        DllCall("ReleaseDC", "Ptr", 0, "Ptr", hdc)
        DllCall("GlobalUnlock", "Ptr", hDib)
        DllCall("DeleteObject", "Ptr", hbm)
        if !got {
            DllCall("GlobalFree", "Ptr", hDib)
            return false
        }
        if !DllCall("OpenClipboard", "Ptr", A_ScriptHwnd) {
            DllCall("GlobalFree", "Ptr", hDib)
            return false
        }
        DllCall("EmptyClipboard")
        res := DllCall("SetClipboardData", "UInt", 8, "Ptr", hDib, "Ptr") ; CF_DIB = 8
        DllCall("CloseClipboard")
        if !res {
            DllCall("GlobalFree", "Ptr", hDib)
            return false
        }
        return true
    }

    static SavePng(pBitmap, filePath) {
        this.Startup()
        clsid := Buffer(16, 0)
        DllCall("ole32\CLSIDFromString", "WStr", "{557CF406-1A04-11D3-9A73-0000F81EF32E}", "Ptr", clsid.Ptr)
        hr := DllCall("gdiplus\GdipSaveImageToFile", "UPtr", pBitmap, "WStr", filePath, "Ptr", clsid.Ptr, "Ptr", 0, "Int")
        return (hr = 0)
    }
}

StartScreenSnip(*) {
    global Snipping
    if Snipping
        return
    Snipping := true

    pFrozen := pDark := 0
    hbmFrozen := hbmDark := hbmBuf := 0
    hdcFrozen := hdcDark := hdcBuf := 0
    oldFrozen := oldDark := oldBuf := 0
    ov := 0
    ovHwnd := 0
    vx := vy := vw := vh := 0

    EraseHandler(wParam, lParam, msg, hwnd) {
        return (hwnd = ovHwnd) ? 1 : ""
    }
    PaintHandler(wParam, lParam, msg, hwnd) {
        if (hwnd != ovHwnd)
            return
        ps := Buffer(72, 0)
        hdc := DllCall("BeginPaint", "Ptr", hwnd, "Ptr", ps.Ptr, "Ptr")
        DllCall("gdi32\BitBlt", "Ptr", hdc, "Int", 0, "Int", 0, "Int", vw, "Int", vh, "Ptr", hdcBuf, "Int", 0, "Int", 0, "UInt", 0x00CC0020)
        DllCall("EndPaint", "Ptr", hwnd, "Ptr", ps.Ptr)
        return 0
    }
    CursorHandler(wParam, lParam, msg, hwnd) {
        if (hwnd = ovHwnd) {
            DllCall("SetCursor", "Ptr", DllCall("LoadCursor", "Ptr", 0, "Ptr", 32515, "Ptr")) ; IDC_CROSS
            return 1
        }
    }

    DrawSnipFrame(rx, ry, rw, rh, showHint := false) {
        DllCall("gdi32\BitBlt", "Ptr", hdcBuf, "Int", 0, "Int", 0, "Int", vw, "Int", vh, "Ptr", hdcDark, "Int", 0, "Int", 0, "UInt", 0x00CC0020)
        if (rw > 0 && rh > 0) {
            DllCall("gdi32\BitBlt", "Ptr", hdcBuf, "Int", rx, "Int", ry, "Int", rw, "Int", rh, "Ptr", hdcFrozen, "Int", rx, "Int", ry, "UInt", 0x00CC0020)
            hPen := DllCall("CreatePen", "Int", 0, "Int", 2, "UInt", 0xF8BD38, "Ptr") ; #38BDF8 in BGR
            hOldPen := DllCall("SelectObject", "Ptr", hdcBuf, "Ptr", hPen, "Ptr")
            hOldBrush := DllCall("SelectObject", "Ptr", hdcBuf, "Ptr", DllCall("GetStockObject", "Int", 5, "Ptr"), "Ptr")
            DllCall("Rectangle", "Ptr", hdcBuf, "Int", rx, "Int", ry, "Int", rx + rw, "Int", ry + rh)
            DllCall("SelectObject", "Ptr", hdcBuf, "Ptr", hOldPen)
            DllCall("SelectObject", "Ptr", hdcBuf, "Ptr", hOldBrush)
            DllCall("DeleteObject", "Ptr", hPen)

            label := rw " × " rh
            ty := (ry >= 26) ? (ry - 24) : (ry + 6)
            tx := Max(4, Min(rx, vw - 110))
            DllCall("SetBkMode", "Ptr", hdcBuf, "Int", 2)
            DllCall("SetBkColor", "Ptr", hdcBuf, "UInt", 0x241B14)
            DllCall("SetTextColor", "Ptr", hdcBuf, "UInt", 0xFFFFFF)
            DllCall("TextOutW", "Ptr", hdcBuf, "Int", tx, "Int", ty, "WStr", " " label " ", "Int", StrLen(label) + 2)
        } else if showHint {
            msg := "  左键拖拽框选截图并置顶  ·  右键或 Esc 取消  "
            DllCall("SetBkMode", "Ptr", hdcBuf, "Int", 2)
            DllCall("SetBkColor", "Ptr", hdcBuf, "UInt", 0x241B14)
            DllCall("SetTextColor", "Ptr", hdcBuf, "UInt", 0xFFFFFF)
            DllCall("TextOutW", "Ptr", hdcBuf, "Int", Max(20, vw // 2 - 170), "Int", 26, "WStr", msg, "Int", StrLen(msg))
        }
        hdcW := DllCall("GetDC", "Ptr", ovHwnd, "Ptr")
        DllCall("gdi32\BitBlt", "Ptr", hdcW, "Int", 0, "Int", 0, "Int", vw, "Int", vh, "Ptr", hdcBuf, "Int", 0, "Int", 0, "UInt", 0x00CC0020)
        DllCall("ReleaseDC", "Ptr", ovHwnd, "Ptr", hdcW)
    }

    GetPhysCursor(&cx, &cy) {
        pt := Buffer(8, 0)
        DllCall("GetCursorPos", "Ptr", pt.Ptr)
        cx := NumGet(pt, 0, "Int")
        cy := NumGet(pt, 4, "Int")
    }

    try {
        pFrozen := Gdip.CaptureScreen(&vx, &vy, &vw, &vh)
        if !pFrozen || vw <= 0 || vh <= 0
            return
        pDark := Gdip.MakeDimmedBitmap(pFrozen, vw, vh, 130)
        if !pDark
            return

        hbmFrozen := Gdip.CreateHBitmap(pFrozen)
        hbmDark   := Gdip.CreateHBitmap(pDark)
        prev := DpiEnter()
        hdcScreen := DllCall("GetDC", "Ptr", 0, "Ptr")
        hdcFrozen := DllCall("CreateCompatibleDC", "Ptr", hdcScreen, "Ptr")
        hdcDark   := DllCall("CreateCompatibleDC", "Ptr", hdcScreen, "Ptr")
        hdcBuf    := DllCall("CreateCompatibleDC", "Ptr", hdcScreen, "Ptr")
        hbmBuf    := DllCall("CreateCompatibleBitmap", "Ptr", hdcScreen, "Int", vw, "Int", vh, "Ptr")
        DllCall("ReleaseDC", "Ptr", 0, "Ptr", hdcScreen)
        oldFrozen := DllCall("SelectObject", "Ptr", hdcFrozen, "Ptr", hbmFrozen, "Ptr")
        oldDark   := DllCall("SelectObject", "Ptr", hdcDark,   "Ptr", hbmDark,   "Ptr")
        oldBuf    := DllCall("SelectObject", "Ptr", hdcBuf,    "Ptr", hbmBuf,    "Ptr")

        ov := Gui("-Caption +AlwaysOnTop +ToolWindow -DPIScale", "ClickThroughSnipOverlay")
        ovHwnd := ov.Hwnd
        OnMessage(0x0014, EraseHandler)
        OnMessage(0x000F, PaintHandler)
        OnMessage(0x0020, CursorHandler)
        ov.Show("x" vx " y" vy " w" vw " h" vh)
        DpiLeave(prev)

        DrawSnipFrame(0, 0, 0, 0, true)

        ; 等待按下左键开始框选
        aborted := false
        while !GetKeyState("LButton", "P") {
            if (GetKeyState("Escape", "P") || GetKeyState("RButton", "P")) {
                aborted := true
                break
            }
            Sleep(12)
        }
        if aborted
            return

        prev := DpiEnter()
        GetPhysCursor(&sx, &sy)
        DpiLeave(prev)
        sx -= vx, sy -= vy
        lastX := -99999, lastY := -99999
        rx := sx, ry := sy, rw := 0, rh := 0

        while GetKeyState("LButton", "P") {
            if (GetKeyState("Escape", "P") || GetKeyState("RButton", "P")) {
                aborted := true
                break
            }
            prev := DpiEnter()
            GetPhysCursor(&cx, &cy)
            DpiLeave(prev)
            cx -= vx, cy -= vy
            if (cx != lastX || cy != lastY) {
                lastX := cx, lastY := cy
                rx := Max(0, Min(sx, cx))
                ry := Max(0, Min(sy, cy))
                rx2 := Min(vw, Max(sx, cx))
                ry2 := Min(vh, Max(sy, cy))
                rw := rx2 - rx
                rh := ry2 - ry
                DrawSnipFrame(rx, ry, rw, rh, false)
            }
            Sleep(10)
        }
        if (aborted || rw < 8 || rh < 8)
            return

        pCrop := Gdip.CloneCrop(pFrozen, rx, ry, rw, rh)
        ; 先销毁选区遮罩，再贴出悬浮窗
        ov.Destroy()
        ov := 0
        if pCrop {
            pNorm := Gdip.NormalizeOpaque(pCrop)
            Gdip.Dispose(pCrop)
            if pNorm {
                if (IniRead(IniFile, "pin", "copy_on_snip", "1") = "1")
                    Gdip.ToClipboard(pNorm)
                item := AddPinHistory(pNorm, "snip")
                CreatePinWindow(pNorm, vx + rx, vy + ry, item)
                Log("截图置顶贴图 " rw "x" rh)
                Tip("已置顶贴图（双击/Esc 关闭 · 滚轮缩放 · 右键更多）")
            }
        }
    } finally {
        OnMessage(0x0014, EraseHandler, 0)
        OnMessage(0x000F, PaintHandler, 0)
        OnMessage(0x0020, CursorHandler, 0)
        if ov
            try ov.Destroy()
        if hdcFrozen {
            if oldFrozen
                DllCall("SelectObject", "Ptr", hdcFrozen, "Ptr", oldFrozen)
            DllCall("DeleteDC", "Ptr", hdcFrozen)
        }
        if hdcDark {
            if oldDark
                DllCall("SelectObject", "Ptr", hdcDark, "Ptr", oldDark)
            DllCall("DeleteDC", "Ptr", hdcDark)
        }
        if hdcBuf {
            if oldBuf
                DllCall("SelectObject", "Ptr", hdcBuf, "Ptr", oldBuf)
            DllCall("DeleteDC", "Ptr", hdcBuf)
        }
        if hbmFrozen
            DllCall("DeleteObject", "Ptr", hbmFrozen)
        if hbmDark
            DllCall("DeleteObject", "Ptr", hbmDark)
        if hbmBuf
            DllCall("DeleteObject", "Ptr", hbmBuf)
        Gdip.Dispose(pDark)
        Gdip.Dispose(pFrozen)
        Snipping := false
    }
}

InstallPinHooks() {
    global PinMsgHooksInstalled
    if PinMsgHooksInstalled
        return
    OnMessage(0x0014, PinOnEraseBkgnd)
    OnMessage(0x000F, PinOnPaint)
    OnMessage(0x0201, PinOnLButtonDown)
    OnMessage(0x0203, PinOnLButtonDblClk)
    OnMessage(0x020A, PinOnMouseWheel)
    OnMessage(0x0100, PinOnKeyDown)
    OnMessage(0x0232, PinOnExitSizeMove)
    PinMsgHooksInstalled := true
}

PinOnExitSizeMove(wParam, lParam, msg, hwnd) {
    global PinWindows
    if !PinWindows.Has(hwnd)
        return
    pin := PinWindows[hwnd]
    try {
        pin.gui.GetPos(&wx, &wy)
        pin.lastX := wx + pin.borderW
        pin.lastY := wy + pin.borderW
        if IsObject(pin.histItem) {
            pin.histItem.lastX := pin.lastX
            pin.histItem.lastY := pin.lastY
            SavePinHistoryMeta()
        }
    }
}

ResolvePinHwnd(hwnd) {
    global PinWindows
    if !hwnd
        return 0
    if PinWindows.Has(hwnd)
        return hwnd
    root := DllCall("GetAncestor", "Ptr", hwnd, "UInt", 2, "Ptr") ; GA_ROOT = 2
    return PinWindows.Has(root) ? root : 0
}

PinOnEraseBkgnd(wParam, lParam, msg, hwnd) {
    global PinWindows
    return PinWindows.Has(hwnd) ? 1 : ""
}

PinOnPaint(wParam, lParam, msg, hwnd) {
    global PinWindows
    if !PinWindows.Has(hwnd)
        return
    pin := PinWindows[hwnd]
    bw := pin.borderW
    totW := pin.dispW + 2 * bw
    totH := pin.dispH + 2 * bw

    ps := Buffer(72, 0)
    hdc := DllCall("BeginPaint", "Ptr", hwnd, "Ptr", ps.Ptr, "Ptr")
    rc := Buffer(16, 0)
    NumPut("Int", 0, rc, 0), NumPut("Int", 0, rc, 4), NumPut("Int", totW, rc, 8), NumPut("Int", totH, rc, 12)
    hBrush := DllCall("CreateSolidBrush", "UInt", pin.clickThrough ? 0x81B910 : 0xF8BD38, "Ptr") ; BGR: #10B981 / #38BDF8
    DllCall("FillRect", "Ptr", hdc, "Ptr", rc.Ptr, "Ptr", hBrush)
    DllCall("DeleteObject", "Ptr", hBrush)
    if pin.hdcDisp
        DllCall("gdi32\BitBlt", "Ptr", hdc, "Int", bw, "Int", bw, "Int", pin.dispW, "Int", pin.dispH, "Ptr", pin.hdcDisp, "Int", 0, "Int", 0, "UInt", 0x00CC0020)
    DllCall("EndPaint", "Ptr", hwnd, "Ptr", ps.Ptr)
    return 0
}

RepaintPin(hwnd) {
    DllCall("InvalidateRect", "Ptr", hwnd, "Ptr", 0, "Int", 0)
    DllCall("UpdateWindow", "Ptr", hwnd)
}

BuildPinSurface(pin, dispW, dispH) {
    Gdip.Startup()
    prev := DpiEnter()
    hdcScr := DllCall("GetDC", "Ptr", 0, "Ptr")
    hdcMem := DllCall("CreateCompatibleDC", "Ptr", hdcScr, "Ptr")
    bi := Buffer(40, 0)
    NumPut("UInt", 40, bi, 0), NumPut("Int", dispW, bi, 4), NumPut("Int", dispH, bi, 8), NumPut("UShort", 1, bi, 12), NumPut("UShort", 32, bi, 14)
    hbm := DllCall("CreateDIBSection", "Ptr", hdcScr, "Ptr", bi.Ptr, "UInt", 0, "Ptr*", &ppv := 0, "Ptr", 0, "UInt", 0, "Ptr")
    DllCall("ReleaseDC", "Ptr", 0, "Ptr", hdcScr)
    DpiLeave(prev)
    if !hbm {
        DllCall("DeleteDC", "Ptr", hdcMem)
        return false
    }
    old := DllCall("SelectObject", "Ptr", hdcMem, "Ptr", hbm, "Ptr")
    pGfx := 0
    DllCall("gdiplus\GdipCreateFromHDC", "Ptr", hdcMem, "UPtr*", &pGfx)
    DllCall("gdiplus\GdipGraphicsClear", "UPtr", pGfx, "UInt", 0xFFFFFFFF)
    DllCall("gdiplus\GdipSetInterpolationMode", "UPtr", pGfx, "Int", 7)
    DllCall("gdiplus\GdipSetSmoothingMode",     "UPtr", pGfx, "Int", 4)
    DllCall("gdiplus\GdipSetPixelOffsetMode",   "UPtr", pGfx, "Int", 2)
    DllCall("gdiplus\GdipDrawImageRectI", "UPtr", pGfx, "UPtr", pin.pBitmap, "Int", 0, "Int", 0, "Int", dispW, "Int", dispH)
    DllCall("gdiplus\GdipDeleteGraphics", "UPtr", pGfx)

    if pin.hdcDisp {
        if pin.oldDisp
            DllCall("SelectObject", "Ptr", pin.hdcDisp, "Ptr", pin.oldDisp)
        DllCall("DeleteDC", "Ptr", pin.hdcDisp)
    }
    if pin.hbmDisp
        DllCall("DeleteObject", "Ptr", pin.hbmDisp)

    pin.hdcDisp := hdcMem
    pin.hbmDisp := hbm
    pin.oldDisp := old
    pin.dispW := dispW
    pin.dispH := dispH
    return true
}

PinOnLButtonDown(wParam, lParam, msg, hwnd) {
    global PinWindows
    root := ResolvePinHwnd(hwnd)
    if !root
        return
    pin := PinWindows[root]
    if pin.clickThrough
        return
    PostMessage(0x00A1, 2, 0, , "ahk_id " root) ; WM_NCLBUTTONDOWN, HTCAPTION
    return 0
}

PinOnLButtonDblClk(wParam, lParam, msg, hwnd) {
    root := ResolvePinHwnd(hwnd)
    if !root
        return
    SetTimer(() => HidePin(root), -1)
    return 0
}

PinOnMouseWheel(wParam, lParam, msg, hwnd) {
    global PinWindows
    MouseGetPos(, , &hoverHwnd)
    root := ResolvePinHwnd(hoverHwnd ? hoverHwnd : hwnd)
    if !root
        return
    pin := PinWindows[root]
    delta := ((wParam >> 16) & 0xFFFF)
    if (delta >= 0x8000)
        delta -= 0x10000
    step := (delta > 0) ? 1 : -1

    if (wParam & 0x0008) { ; MK_CONTROL
        pin.alpha := Max(35, Min(255, pin.alpha + step * 25))
        DllCall("SetLayeredWindowAttributes", "Ptr", root, "UInt", 0, "UChar", pin.alpha, "UInt", 2)
        Tip("贴图不透明度 " Round(pin.alpha / 255 * 100) "%")
    } else {
        SetPinScale(root, pin.scale + step * 0.1)
    }
    return 0
}

PinOnKeyDown(wParam, lParam, msg, hwnd) {
    global SettingsUi
    if (IsObject(SettingsUi) && hwnd = SettingsUi.lvHist.Hwnd && wParam = 0x2E) { ; VK_DELETE
        SetTimer(() => ((item := GetSelectedHistoryItem()) ? DeleteHistoryItem(item) : 0), -1)
        return 0
    }
    root := ResolvePinHwnd(hwnd)
    if !root
        return
    ctrl := GetKeyState("Ctrl", "P")
    if (wParam = 0x1B) { ; VK_ESCAPE
        SetTimer(() => HidePin(root), -1)
        return 0
    } else if (ctrl && wParam = 0x43) { ; Ctrl+C
        SetTimer(() => CopyPinToClipboard(root), -1)
        return 0
    } else if (ctrl && wParam = 0x53) { ; Ctrl+S
        SetTimer(() => SavePinToPng(root), -1)
        return 0
    } else if (wParam = 0x31 || wParam = 0x61 || wParam = 0x30 || wParam = 0x60) { ; 1 / 0
        SetTimer(() => SetPinScale(root, 1.0), -1)
        return 0
    }
}

CreatePinWindow(pBitmap, x := "", y := "", histItem := 0) {
    global PinWindows, PinsHidden, IniFile
    if !pBitmap
        return 0
    InstallPinHooks()

    Gdip.GetSize(pBitmap, &w, &h)
    if (w <= 0 || h <= 0) {
        Gdip.Dispose(pBitmap)
        return 0
    }

    prev := DpiEnter()
    MonitorGetWorkArea(1, &ml, &mt, &mr, &mb)
    workW := mr - ml, workH := mb - mt

    scale := 1.0
    alpha := 255
    clickThrough := (IniRead(IniFile, "pin", "default_clickthrough", "0") = "1")
    if IsObject(histItem) {
        if (histItem.scale >= 0.25 && histItem.scale <= 4.0)
            scale := histItem.scale
        if (histItem.alpha >= 35 && histItem.alpha <= 255)
            alpha := histItem.alpha
        clickThrough := histItem.clickThrough
    }
    if ((x = "" || y = "") && scale = 1.0) {
        if (w > workW * 0.85 || h > workH * 0.85)
            scale := Max(0.25, Round(Min(workW * 0.85 / w, workH * 0.85 / h), 2))
    }
    dispW := Max(24, Round(w * scale))
    dispH := Max(24, Round(h * scale))
    if (x = "" || y = "") {
        x := ml + Max(0, (workW - dispW) // 2)
        y := mt + Max(0, (workH - dispH) // 2)
    }

    borderW := 2
    g := Gui("-Caption +AlwaysOnTop +ToolWindow -DPIScale +E0x80000", "ClickThroughPin")
    g.MarginX := 0
    g.MarginY := 0

    pin := {
        gui: g,
        pBitmap: pBitmap,
        hdcDisp: 0,
        hbmDisp: 0,
        oldDisp: 0,
        origW: w,
        origH: h,
        dispW: dispW,
        dispH: dispH,
        scale: scale,
        alpha: alpha,
        clickThrough: clickThrough,
        hidden: false,
        borderW: borderW,
        histItem: histItem,
        lastX: x,
        lastY: y
    }
    if !BuildPinSurface(pin, dispW, dispH) {
        DpiLeave(prev)
        g.Destroy()
        Gdip.Dispose(pBitmap)
        return 0
    }

    PinWindows[g.Hwnd] := pin
    DllCall("SetLayeredWindowAttributes", "Ptr", g.Hwnd, "UInt", 0, "UChar", alpha, "UInt", 2)
    if clickThrough {
        try WinSetExStyle("+0x20", g.Hwnd)
        try WinSetExStyle("+0x8000000", g.Hwnd)
    }

    g.OnEvent("ContextMenu", (guiObj, *) => ShowPinContextMenu(guiObj.Hwnd))
    g.OnEvent("Escape", (guiObj, *) => HidePin(guiObj.Hwnd))
    g.OnEvent("Close",  (guiObj, *) => ClosePin(guiObj.Hwnd))

    g.Show("NA x" (x - borderW) " y" (y - borderW) " w" (dispW + 2 * borderW) " h" (dispH + 2 * borderW))
    RepaintPin(g.Hwnd)
    DpiLeave(prev)

    if IsObject(histItem) {
        histItem.hwnd := g.Hwnd
        histItem.scale := scale
        histItem.alpha := alpha
        histItem.clickThrough := clickThrough
        histItem.lastX := x
        histItem.lastY := y
        SavePinHistoryMeta()
    }
    PinsHidden := false
    RefreshSettingsStatus()
    RefreshPinHistoryUi()
    return g.Hwnd
}

SetPinScale(hwnd, newScale) {
    global PinWindows
    if !PinWindows.Has(hwnd)
        return
    pin := PinWindows[hwnd]
    newScale := Max(0.25, Min(4.0, Round(newScale, 2)))
    newW := Max(24, Round(pin.origW * newScale))
    newH := Max(24, Round(pin.origH * newScale))
    pin.scale := newScale
    if !BuildPinSurface(pin, newW, newH)
        return

    prev := DpiEnter()
    wx := 0, wy := 0
    pin.gui.GetPos(&wx, &wy)
    pin.gui.Show("NA x" wx " y" wy " w" (newW + 2 * pin.borderW) " h" (newH + 2 * pin.borderW))
    RepaintPin(hwnd)
    DpiLeave(prev)
    if IsObject(pin.histItem) {
        pin.histItem.scale := newScale
        SavePinHistoryMeta()
    }
    Tip("贴图缩放 " Round(newScale * 100) "%")
}

SetPinAlpha(hwnd, a) {
    global PinWindows
    if !PinWindows.Has(hwnd)
        return
    pin := PinWindows[hwnd]
    pin.alpha := a
    DllCall("SetLayeredWindowAttributes", "Ptr", hwnd, "UInt", 0, "UChar", a, "UInt", 2)
    if IsObject(pin.histItem) {
        pin.histItem.alpha := a
        SavePinHistoryMeta()
    }
    Tip("贴图不透明度 " Round(a / 255 * 100) "%")
}

SetPinClickThrough(hwnd, enabled, silent := false) {
    global PinWindows
    if !PinWindows.Has(hwnd)
        return
    pin := PinWindows[hwnd]
    pin.clickThrough := enabled ? true : false
    if pin.clickThrough {
        try WinSetExStyle("+0x20", hwnd)
        try WinSetExStyle("+0x8000000", hwnd)
    } else {
        try WinSetExStyle("-0x20", hwnd)
        try WinSetExStyle("-0x8000000", hwnd)
    }
    RepaintPin(hwnd)
    if IsObject(pin.histItem) {
        pin.histItem.clickThrough := pin.clickThrough
        SavePinHistoryMeta()
    }
    if !silent
        Tip(pin.clickThrough ? "该贴图已开启鼠标穿透（Ctrl+Shift+0 可切换）" : "已取消该贴图鼠标穿透")
}

TogglePinClickThrough(hwnd) {
    global PinWindows
    if !PinWindows.Has(hwnd)
        return
    SetPinClickThrough(hwnd, !PinWindows[hwnd].clickThrough)
    RefreshPinHistoryUi()
}

ToggleVisiblePinsClickThrough(*) {
    global PinWindows
    visHwnds := []
    hasNonClick := false
    for hwnd, pin in PinWindows {
        if !pin.hidden {
            visHwnds.Push(hwnd)
            if !pin.clickThrough
                hasNonClick := true
        }
    }
    if (visHwnds.Length = 0) {
        Tip("当前没有正在显示的贴图")
        return
    }
    for hwnd in visHwnds
        SetPinClickThrough(hwnd, hasNonClick, true)
    RefreshPinHistoryUi()
    Tip(hasNonClick
        ? "已开启 " visHwnds.Length " 张贴图的鼠标穿透（Ctrl+Shift+0 取消）"
        : "已取消 " visHwnds.Length " 张贴图的鼠标穿透，现在可以拖动缩放")
}

TogglePinSlot(slotIdx) {
    global PinHistory, PinWindows, IniFile
    if (slotIdx < 1 || slotIdx > PinHistory.Length) {
        Tip("历史列表第 " slotIdx " 位还没有图片")
        return
    }
    item := PinHistory[slotIdx]
    isVis := (item.hwnd && PinWindows.Has(item.hwnd) && !PinWindows[item.hwnd].hidden)
    tag := "#" slotIdx (item.note != "" ? " · " item.note : "")
    if isVis {
        HidePin(item.hwnd)
        Tip("已隐藏 " tag)
        return
    }
    if (IniRead(IniFile, "pin", "single_mode", "0") = "1") {
        for hwnd, pin in PinWindows {
            if (!pin.hidden && hwnd != item.hwnd)
                HidePin(hwnd)
        }
    }
    ShowPinByHist(item)
    Tip("已置顶显示 " tag)
}

ClearAllPinsClickThrough(*) {
    global PinWindows
    n := 0
    for hwnd, pin in PinWindows {
        if pin.clickThrough {
            pin.clickThrough := false
            try WinSetExStyle("-0x20", hwnd)
            try WinSetExStyle("-0x8000000", hwnd)
            RepaintPin(hwnd)
            n++
        }
    }
    RefreshPinHistoryUi()
    Tip(n > 0 ? "已取消 " n " 张贴图的鼠标穿透" : "当前没有处于穿透状态的贴图")
}

HidePin(hwnd) {
    global PinWindows
    if !PinWindows.Has(hwnd)
        return
    pin := PinWindows[hwnd]
    try {
        pin.gui.GetPos(&wx, &wy)
        pin.lastX := wx + pin.borderW
        pin.lastY := wy + pin.borderW
        if IsObject(pin.histItem) {
            pin.histItem.lastX := pin.lastX
            pin.histItem.lastY := pin.lastY
        }
    }
    pin.hidden := true
    try pin.gui.Hide()
    RefreshSettingsStatus()
    RefreshPinHistoryUi()
}

ShowPin(hwnd) {
    global PinWindows, PinsHidden
    if !PinWindows.Has(hwnd)
        return
    pin := PinWindows[hwnd]
    pin.hidden := false
    try pin.gui.Show("NA")
    RepaintPin(hwnd)
    PinsHidden := false
    RefreshSettingsStatus()
    RefreshPinHistoryUi()
}

ShowPinByHist(item) {
    global PinWindows
    if !IsObject(item)
        return 0
    if (item.hwnd && PinWindows.Has(item.hwnd)) {
        ShowPin(item.hwnd)
        return item.hwnd
    }
    if !FileExist(item.path) {
        Tip("历史图片文件不存在")
        return 0
    }
    pBmp := Gdip.LoadFile(item.path)
    if !pBmp {
        Tip("读取历史图片失败")
        return 0
    }
    return CreatePinWindow(pBmp, item.lastX, item.lastY, item)
}

TogglePinByHist(item) {
    global PinWindows
    if !IsObject(item)
        return
    if (item.hwnd && PinWindows.Has(item.hwnd) && !PinWindows[item.hwnd].hidden) {
        HidePin(item.hwnd)
        Tip("已隐藏该贴图")
    } else {
        ShowPinByHist(item)
        Tip("已显示置顶贴图")
    }
}

ToggleHistClickThrough(item) {
    global PinWindows
    if !IsObject(item)
        return
    hwnd := (item.hwnd && PinWindows.Has(item.hwnd)) ? item.hwnd : ShowPinByHist(item)
    if hwnd
        TogglePinClickThrough(hwnd)
}

CopyHistToClipboard(item) {
    global PinWindows
    if !IsObject(item)
        return
    if (item.hwnd && PinWindows.Has(item.hwnd)) {
        CopyPinToClipboard(item.hwnd)
        return
    }
    pBmp := Gdip.LoadFile(item.path)
    if !pBmp {
        Tip("读取图片失败")
        return
    }
    ok := Gdip.ToClipboard(pBmp)
    Gdip.Dispose(pBmp)
    Tip(ok ? "已复制图片到剪贴板" : "复制到剪贴板失败")
}

SaveHistToPng(item) {
    global PinWindows, SettingsGui
    if !IsObject(item)
        return
    if (item.hwnd && PinWindows.Has(item.hwnd)) {
        SavePinToPng(item.hwnd)
        return
    }
    defaultName := A_Desktop "\ClickThrough_" FormatTime(A_Now, "yyyyMMdd_HHmmss") ".png"
    if SettingsGui
        try SettingsGui.Opt("-AlwaysOnTop")
    path := FileSelect("S16", defaultName, "另存贴图为 PNG", "PNG 图片 (*.png)")
    if SettingsGui
        try SettingsGui.Opt("+AlwaysOnTop")
    if (path = "")
        return
    if !RegExMatch(path, "i)\.png$")
        path .= ".png"
    try {
        FileCopy(item.path, path, true)
        Tip("已保存：" path)
    } catch as e {
        MsgBox("保存失败：" e.Message, "ClickThrough", "Icon! T6")
    }
}

DeleteHistoryItem(item) {
    global PinHistory, PinWindows, SelectedHistId, PinMetaFile
    if !IsObject(item)
        return
    if (item.hwnd && PinWindows.Has(item.hwnd))
        ClosePin(item.hwnd)
    try FileDelete(item.path)
    try IniDelete(PinMetaFile, "item_" item.id)
    removedIdx := 0
    for idx, it in PinHistory {
        if (it.id = item.id) {
            PinHistory.RemoveAt(idx)
            removedIdx := idx
            break
        }
    }
    if (SelectedHistId = item.id) {
        if (PinHistory.Length > 0) {
            nextIdx := Min(Max(1, removedIdx), PinHistory.Length)
            SelectedHistId := PinHistory[nextIdx].id
        } else {
            SelectedHistId := ""
        }
    }
    SavePinHistoryMeta()
    RefreshSettingsStatus()
    RefreshPinHistoryUi()
    Tip("已删除该条截图记录")
}

ClearPinHistory(*) {
    global PinHistory, SettingsGui, SelectedHistId, PinMetaFile, APPNAME
    if (PinHistory.Length = 0)
        return
    if SettingsGui
        try SettingsGui.Opt("-AlwaysOnTop")
    r := MsgBox("确定清空全部 " PinHistory.Length " 条截图历史记录吗？`n（将同时关闭当前显示的所有贴图）", APPNAME, "Icon? YesNo Default2 T15")
    if SettingsGui
        try SettingsGui.Opt("+AlwaysOnTop")
    if (r != "Yes")
        return
    CloseAllPins()
    for item in PinHistory
        try FileDelete(item.path)
    try FileDelete(PinMetaFile)
    PinHistory := []
    SelectedHistId := ""
    RefreshSettingsStatus()
    RefreshPinHistoryUi()
    Tip("已清空截图历史")
}

GetHistoryIndex(id) {
    global PinHistory
    for idx, it in PinHistory {
        if (it.id = id)
            return idx
    }
    return 0
}

MoveHistoryItem(item, delta) {
    global PinHistory, SelectedHistId
    if !IsObject(item)
        return
    idx := GetHistoryIndex(item.id)
    if !idx
        return
    newIdx := (delta = "top") ? 1 : Max(1, Min(PinHistory.Length, idx + delta))
    if (newIdx = idx)
        return
    PinHistory.RemoveAt(idx)
    PinHistory.InsertAt(newIdx, item)
    SelectedHistId := item.id
    SavePinHistoryMeta()
    RefreshPinHistoryUi()
    if (newIdx <= 9)
        Tip("已移至第 " newIdx " 位（快捷键 Ctrl+Shift+" newIdx "）")
}

RenameHistoryItem(item) {
    global SettingsGui
    if !IsObject(item)
        return
    if SettingsGui
        try SettingsGui.Opt("-AlwaysOnTop")
    ib := InputBox("给这条历史截图起一个备注名（留空恢复默认时间显示）：", "修改备注", "w360 h130", item.note)
    if SettingsGui
        try SettingsGui.Opt("+AlwaysOnTop")
    if (ib.Result != "OK")
        return
    item.note := Trim(ib.Value)
    SavePinHistoryMeta()
    RefreshPinHistoryUi()
}

ImportImageToHistory(*) {
    global SettingsGui
    if SettingsGui
        try SettingsGui.Opt("-AlwaysOnTop")
    path := FileSelect(3, , "选择要置顶的图片", "图片文件 (*.png; *.jpg; *.jpeg; *.bmp; *.gif; *.webp)")
    if SettingsGui
        try SettingsGui.Opt("+AlwaysOnTop")
    if (path = "" || !FileExist(path))
        return
    pBmp := Gdip.LoadFile(path)
    if !pBmp {
        Tip("读取图片失败")
        return
    }
    SplitPath(path, , , , &stem)
    item := AddPinHistory(pBmp, "file", stem)
    CreatePinWindow(pBmp, "", "", item)
    Log("导入图片置顶: " path)
    Tip("已导入并置顶（双击/Esc 隐藏，Ctrl+Shift+1~9 可切换）")
}

ShowHistoryListMenu() {
    global PinHistory, PinWindows
    item := GetSelectedHistoryItem()
    if !item
        return
    idx := GetHistoryIndex(item.id)
    isShown := (item.hwnd && PinWindows.Has(item.hwnd) && !PinWindows[item.hwnd].hidden)
    isClick := (item.hwnd && PinWindows.Has(item.hwnd) && PinWindows[item.hwnd].clickThrough)

    m := Menu()
    m.Add(isShown ? "隐藏此贴图" : "显示置顶", (*) => TogglePinByHist(item))
    m.Add(isClick ? "取消鼠标穿透" : "开启鼠标穿透", (*) => ToggleHistClickThrough(item))
    m.Add()
    m.Add("上移一位", (*) => MoveHistoryItem(item, -1))
    if (idx <= 1)
        m.Disable("上移一位")
    m.Add("下移一位", (*) => MoveHistoryItem(item, 1))
    if (idx >= PinHistory.Length)
        m.Disable("下移一位")
    m.Add("移到最前 (#1)", (*) => MoveHistoryItem(item, "top"))
    if (idx <= 1)
        m.Disable("移到最前 (#1)")
    m.Add("修改备注…", (*) => RenameHistoryItem(item))
    m.Add()
    m.Add("复制图片", (*) => CopyHistToClipboard(item))
    m.Add("另存为 PNG…", (*) => SaveHistToPng(item))
    m.Add()
    m.Add("删除此记录`tDel", (*) => DeleteHistoryItem(item))
    m.Show()
}

SavePinHistoryMeta() {
    global PinHistDir, PinMetaFile, PinHistory
    if !DirExist(PinHistDir)
        try DirCreate(PinHistDir)
    orderStr := ""
    for idx, item in PinHistory
        orderStr .= (idx > 1 ? "|" : "") item.id
    try IniWrite(orderStr, PinMetaFile, "order", "list")
    for item in PinHistory {
        sec := "item_" item.id
        try {
            IniWrite(item.note, PinMetaFile, sec, "note")
            IniWrite(item.lastX, PinMetaFile, sec, "x")
            IniWrite(item.lastY, PinMetaFile, sec, "y")
            IniWrite(Format("{:.2f}", item.scale), PinMetaFile, sec, "scale")
            IniWrite(item.alpha, PinMetaFile, sec, "alpha")
            IniWrite(item.clickThrough ? "1" : "0", PinMetaFile, sec, "click")
        }
    }
}

LoadPinHistory() {
    global PinHistDir, PinMetaFile, PinHistory, PinHistMax, IniFile
    PinHistory := []
    if !DirExist(PinHistDir)
        return
    diskMap := Map()
    diskNames := []
    loop files, PinHistDir "\pin_*.png" {
        diskMap[A_LoopFileName] := A_LoopFileFullPath
        diskNames.Push(A_LoopFileName)
    }
    ; 默认按文件名降序（最新在前）
    n := diskNames.Length
    loop n {
        i := A_Index
        loop n - i {
            j := A_Index
            if (StrCompare(diskNames[j], diskNames[j + 1]) < 0) {
                tmp := diskNames[j]
                diskNames[j] := diskNames[j + 1]
                diskNames[j + 1] := tmp
            }
        }
    }

    ordered := []
    seen := Map()
    savedOrder := IniRead(PinMetaFile, "order", "list", "")
    ; 先放磁盘上存在但不在 savedOrder 里的新文件（保持最新在前），再按 savedOrder 排列
    inOrder := Map()
    if (savedOrder != "") {
        for _, fname in StrSplit(savedOrder, "|") {
            if (fname != "" && diskMap.Has(fname))
                inOrder[fname] := true
        }
    }
    for fname in diskNames {
        if !inOrder.Has(fname) && !seen.Has(fname) {
            ordered.Push(fname)
            seen[fname] := true
        }
    }
    if (savedOrder != "") {
        for _, fname in StrSplit(savedOrder, "|") {
            if (fname != "" && diskMap.Has(fname) && !seen.Has(fname)) {
                ordered.Push(fname)
                seen[fname] := true
            }
        }
    }

    defClick := (IniRead(IniFile, "pin", "default_clickthrough", "0") = "1")
    for idx, fname in ordered {
        full := diskMap[fname]
        if (idx > PinHistMax) {
            try FileDelete(full)
            try IniDelete(PinMetaFile, "item_" fname)
            continue
        }
        timeStr := "", srcLabel := "截图", w := 0, h := 0
        if RegExMatch(fname, "^pin_(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})_\d+_(snip|clip|file)_(\d+)x(\d+)\.png$", &m) {
            timeStr := m[2] "-" m[3] " " m[4] ":" m[5] ":" m[6]
            srcLabel := (m[7] = "snip") ? "框选截图" : (m[7] = "clip" ? "剪贴板" : "本地导入")
            w := Integer(m[8]), h := Integer(m[9])
        } else {
            try timeStr := FormatTime(FileGetTime(full, "M"), "MM-dd HH:mm:ss")
            pBmp := Gdip.LoadFile(full)
            if pBmp {
                Gdip.GetSize(pBmp, &w, &h)
                Gdip.Dispose(pBmp)
            }
        }
        sec := "item_" fname
        note := IniRead(PinMetaFile, sec, "note", "")
        sx   := IniRead(PinMetaFile, sec, "x", "")
        sy   := IniRead(PinMetaFile, sec, "y", "")
        sc   := IniRead(PinMetaFile, sec, "scale", "1.0")
        al   := IniRead(PinMetaFile, sec, "alpha", "255")
        ck   := IniRead(PinMetaFile, sec, "click", "")

        PinHistory.Push({
            id: fname,
            path: full,
            timeStr: timeStr,
            source: srcLabel,
            w: w,
            h: h,
            hwnd: 0,
            lastX: IsInteger(sx) ? Integer(sx) : "",
            lastY: IsInteger(sy) ? Integer(sy) : "",
            scale: (IsFloat(sc) || IsInteger(sc)) ? Max(0.25, Min(4.0, Float(sc))) : 1.0,
            alpha: IsInteger(al) ? Max(35, Min(255, Integer(al))) : 255,
            clickThrough: (ck = "1") ? true : (ck = "0" ? false : defClick),
            note: note
        })
    }
}

AddPinHistory(pBitmap, srcTag, note := "") {
    global PinHistDir, PinHistory, PinHistMax, SelectedHistId, IniFile, PinMetaFile
    if !DirExist(PinHistDir)
        try DirCreate(PinHistDir)
    Gdip.GetSize(pBitmap, &w, &h)
    stamp := FormatTime(A_Now, "yyyyMMdd_HHmmss")
    tick := Format("{:04}", Mod(A_TickCount, 10000))
    fname := "pin_" stamp "_" tick "_" srcTag "_" w "x" h ".png"
    full := PinHistDir "\" fname
    Gdip.SavePng(pBitmap, full)

    item := {
        id: fname,
        path: full,
        timeStr: FormatTime(A_Now, "MM-dd HH:mm:ss"),
        source: (srcTag = "snip") ? "框选截图" : (srcTag = "clip" ? "剪贴板" : "本地导入"),
        w: w,
        h: h,
        hwnd: 0,
        lastX: "",
        lastY: "",
        scale: 1.0,
        alpha: 255,
        clickThrough: (IniRead(IniFile, "pin", "default_clickthrough", "0") = "1"),
        note: note
    }
    PinHistory.InsertAt(1, item)
    SelectedHistId := item.id

    while (PinHistory.Length > PinHistMax) {
        old := PinHistory[PinHistory.Length]
        if (old.hwnd && PinWindows.Has(old.hwnd))
            break
        try FileDelete(old.path)
        try IniDelete(PinMetaFile, "item_" old.id)
        PinHistory.Pop()
    }
    SavePinHistoryMeta()
    return item
}

CopyPinToClipboard(hwnd) {
    global PinWindows
    if !PinWindows.Has(hwnd)
        return
    if Gdip.ToClipboard(PinWindows[hwnd].pBitmap)
        Tip("已复制贴图到剪贴板")
    else
        Tip("复制到剪贴板失败")
}

SavePinToPng(hwnd) {
    global PinWindows
    if !PinWindows.Has(hwnd)
        return
    defaultName := A_Desktop "\ClickThrough_" FormatTime(A_Now, "yyyyMMdd_HHmmss") ".png"
    try PinWindows[hwnd].gui.Opt("-AlwaysOnTop")
    path := FileSelect("S16", defaultName, "另存贴图为 PNG", "PNG 图片 (*.png)")
    try PinWindows[hwnd].gui.Opt("+AlwaysOnTop")
    if (path = "")
        return
    if !RegExMatch(path, "i)\.png$")
        path .= ".png"
    if Gdip.SavePng(PinWindows[hwnd].pBitmap, path)
        Tip("已保存：" path)
    else
        MsgBox("保存失败：" path, "ClickThrough", "Icon! T6")
}

ShowPinContextMenu(hwnd) {
    global PinWindows
    if !PinWindows.Has(hwnd)
        return
    pin := PinWindows[hwnd]

    mAlpha := Menu()
    for pct in [100, 80, 60, 40, 20] {
        val := Round(pct * 255 / 100)
        mAlpha.Add(pct "%", ((p, v, *) => SetPinAlpha(p, v)).Bind(hwnd, val))
    }

    mScale := Menu()
    for sc in [0.5, 0.75, 1.0, 1.5, 2.0] {
        lbl := (sc = 1.0) ? "100%（原始大小）" : Round(sc * 100) "%"
        mScale.Add(lbl, ((p, s, *) => SetPinScale(p, s)).Bind(hwnd, sc))
    }

    m := Menu()
    m.Add("鼠标穿透（点击落到下层）", (*) => TogglePinClickThrough(hwnd))
    if pin.clickThrough
        m.Check("鼠标穿透（点击落到下层）")
    m.Add("不透明度", mAlpha)
    m.Add("缩放比例", mScale)
    m.Add()
    m.Add("复制到剪贴板`tCtrl+C", (*) => CopyPinToClipboard(hwnd))
    m.Add("另存为 PNG…`tCtrl+S", (*) => SavePinToPng(hwnd))
    m.Add()
    m.Add("隐藏此贴图（保留在历史）`tEsc", (*) => HidePin(hwnd))
    m.Add("关闭此贴图", (*) => ClosePin(hwnd))
    if IsObject(pin.histItem)
        m.Add("从历史记录中彻底删除", (*) => DeleteHistoryItem(pin.histItem))
    m.Add("关闭全部贴图", (*) => CloseAllPins())
    m.Show()
}

PinFromClipboard(*) {
    pBmp := Gdip.FromClipboard()
    if !pBmp {
        Tip("剪贴板里没有图片（或图片文件路径）")
        return
    }
    Gdip.GetSize(pBmp, &w, &h)
    item := AddPinHistory(pBmp, "clip")
    hwnd := CreatePinWindow(pBmp, "", "", item)
    if hwnd {
        Log("剪贴板贴图成功 " w "x" h)
        Tip("已从剪贴板置顶贴图（双击/Esc 关闭，滚轮缩放）")
    }
}

ToggleAllPinsVisible(*) {
    global PinWindows, PinHistory, PinsHidden
    visCnt := 0, hidCnt := 0
    for _, pin in PinWindows {
        if pin.hidden
            hidCnt++
        else
            visCnt++
    }
    if (visCnt > 0) {
        for hwnd in PinWindows {
            try {
                if !PinWindows[hwnd].hidden {
                    PinWindows[hwnd].gui.GetPos(&wx, &wy)
                    PinWindows[hwnd].lastX := wx + PinWindows[hwnd].borderW
                    PinWindows[hwnd].lastY := wy + PinWindows[hwnd].borderW
                    if IsObject(PinWindows[hwnd].histItem) {
                        PinWindows[hwnd].histItem.lastX := PinWindows[hwnd].lastX
                        PinWindows[hwnd].histItem.lastY := PinWindows[hwnd].lastY
                    }
                    PinWindows[hwnd].hidden := true
                    PinWindows[hwnd].gui.Hide()
                }
            }
        }
        PinsHidden := true
        RefreshSettingsStatus()
        RefreshPinHistoryUi()
        Tip("已隐藏 " visCnt " 张贴图（Ctrl+Alt+H 恢复）")
        return
    }
    if (hidCnt > 0) {
        for hwnd in PinWindows {
            try {
                PinWindows[hwnd].hidden := false
                PinWindows[hwnd].gui.Show("NA")
                RepaintPin(hwnd)
            }
        }
        PinsHidden := false
        RefreshSettingsStatus()
        RefreshPinHistoryUi()
        Tip("已显示 " hidCnt " 张贴图")
        return
    }
    if (PinHistory.Length > 0) {
        ShowPinByHist(PinHistory[1])
        Tip("已恢复显示最近一张历史贴图")
        return
    }
    Tip("当前没有贴图或历史截图")
}

ClosePin(hwnd) {
    global PinWindows
    if !PinWindows.Has(hwnd)
        return
    pin := PinWindows[hwnd]
    try {
        pin.gui.GetPos(&wx, &wy)
        if IsObject(pin.histItem) {
            pin.histItem.lastX := wx + pin.borderW
            pin.histItem.lastY := wy + pin.borderW
            pin.histItem.hwnd := 0
        }
    }
    PinWindows.Delete(hwnd)
    try pin.gui.Destroy()
    if pin.hdcDisp {
        if pin.oldDisp
            try DllCall("SelectObject", "Ptr", pin.hdcDisp, "Ptr", pin.oldDisp)
        try DllCall("DeleteDC", "Ptr", pin.hdcDisp)
    }
    if pin.hbmDisp
        try DllCall("DeleteObject", "Ptr", pin.hbmDisp)
    Gdip.Dispose(pin.pBitmap)
    RefreshSettingsStatus()
    RefreshPinHistoryUi()
}

CloseAllPins(*) {
    global PinWindows, PinsHidden
    if (PinWindows.Count = 0)
        return
    keys := []
    for hwnd in PinWindows
        keys.Push(hwnd)
    for hwnd in keys
        ClosePin(hwnd)
    PinsHidden := false
    RefreshSettingsStatus()
    RefreshPinHistoryUi()
}

;==================================================================
;  检查更新
;==================================================================
CheckUpdate(manual := true) {
    global AppVer, RepoSlug, RepoWeb, Updating, APPNAME

    if Updating
        return

    json := ""
    try {
        json := HttpGet("https://api.github.com/repos/" RepoSlug "/releases/latest")
    } catch as e {
        Log("检查更新失败: " e.Message)
        if manual {
            if InStr(e.Message, "HTTP 404")
                MsgBox("GitHub 上目前还没有发布版本，暂无更新可查。", APPNAME, "Iconi T6")
            else if InStr(e.Message, "HTTP 403")
                MsgBox("查询太频繁，被 GitHub 限流了，过一会儿再试。", APPNAME, "Iconi T8")
            else
                MsgBox("检查更新失败：`n" e.Message "`n`n也可能是网络不通。", APPNAME, "Icon! T8")
        }
        return
    }

    rel := ParseRelease(json)
    if !rel {
        if manual
            MsgBox("没能从 GitHub 的返回里读到版本信息。", APPNAME, "Iconi T6")
        return
    }

    latest := RegExReplace(rel.tag, "^[vV]")
    Log("检查更新 · 线上=" latest " 本地=" AppVer)

    if !IsNewer(latest, AppVer) {
        if manual
            MsgBox("已经是最新版本：" AppVer,  "检查更新", "Iconi T5")
        return
    }

    msg := "发现新版本 " latest "（当前 " AppVer "）"
    note := StripMarkdown(rel.body)
    if (note != "") {
        if (StrLen(note) > 400)
            note := SubStr(note, 1, 400) "…`n（完整说明见 release 页）"
        msg .= "`n`n" note
    }
    msg .= "`n`n现在下载并安装？程序会自动退出，装完再自己启动。"

    r := MsgBox(msg, "检查更新", "Iconi YesNo Default1 T60")
    if (r != "Yes")
        return

    if (rel.url = "") {
        MsgBox("这个版本没找到安装包（ClickThrough-Setup.exe），请到 release 页手动下载：`n" RepoWeb, APPNAME, "Icon! T12")
        return
    }

    dest := A_Temp "\ClickThrough-Setup.exe"
    Tip("正在下载 " latest " …")
    if !Download(rel.url, dest) {
        MsgBox("下载失败了，请到 release 页手动下载：`n" RepoWeb, APPNAME, "Icon! T12")
        return
    }
    if (FileGetSize(dest) < 100000) {
        MsgBox("下载到的文件不完整，已放弃自动升级。`n请到 release 页手动下载。", APPNAME, "Icon! T12")
        return
    }

    Log("下载完成 · 交给安装器升级: " dest)
    Updating := true
    try Run('"' dest '" /S /UPDATE /DIR="' A_ScriptDir '"')
    catch as e {
        Updating := false
        MsgBox("启动安装器失败：`n" e.Message, APPNAME, "Icon! T10")
        return
    }
    ExitApp()
}

ParseRelease(json) {
    if !RegExMatch(json, '"tag_name"\s*:\s*"([^"]+)"', &t)
        return 0
    url := ""
    if RegExMatch(json, '"browser_download_url"\s*:\s*"([^"]*ClickThrough-Setup\.exe)"', &u)
        url := u[1]
    body := ""
    if RegExMatch(json, '"body"\s*:\s*"((?:[^"\\]|\\.)*)"', &b)
        body := JsonUnescape(b[1])
    return { tag: t[1], url: url, body: body }
}

; 把 release 说明里的 markdown 标记去掉，弹窗里别满屏 ** 和 ##
StripMarkdown(s) {
    s := RegExReplace(s, "(?m)^[ \t]{0,3}#{1,6}[ \t]*", "")
    s := StrReplace(s, "``", "")
    s := StrReplace(s, "**", "")
    s := StrReplace(s, "__", "")
    s := RegExReplace(s, "(?m)^[ \t]*[-*][ \t]+", "· ")
    s := RegExReplace(s, "\[([^\]]+)\]\([^)]*\)", "$1")
    s := RegExReplace(s, "`n{3,}", "`n`n")
    return Trim(s)
}

JsonUnescape(s) {
    s := StrReplace(s, '\r\n', "`n")
    s := StrReplace(s, '\n', "`n")
    s := StrReplace(s, '\r', "`r")
    s := StrReplace(s, '\t', "`t")
    s := StrReplace(s, '\"', '"')
    s := StrReplace(s, '\/', "/")
    s := StrReplace(s, '\\', "\")
    return s
}

HttpGet(url) {
    global AppVer
    req := ComObject("WinHttp.WinHttpRequest.5.1")
    req.SetTimeouts(5000, 5000, 8000, 8000)
    req.Open("GET", url, false)
    req.SetRequestHeader("User-Agent", "ClickThrough/" AppVer)
    req.SetRequestHeader("Accept", "application/vnd.github+json")
    req.Send()
    if (req.Status != 200)
        throw Error("HTTP " req.Status)
    return req.ResponseText
}

Download(url, dest) {
    try FileDelete(dest)
    r := DllCall("urlmon\URLDownloadToFileW", "Ptr", 0, "WStr", url, "WStr", dest, "UInt", 0, "Ptr", 0, "UInt")
    return (r = 0 && FileExist(dest))
}

VerNum(s) {
    if !RegExMatch(s, "^\d+(?:\.\d+)*", &m)
        return [0]
    return StrSplit(m[0], ".")
}

IsNewer(a, b) {
    pa := VerNum(a)
    pb := VerNum(b)
    loop 3 {
        x := (A_Index <= pa.Length) ? Integer(pa[A_Index]) : 0
        y := (A_Index <= pb.Length) ? Integer(pb[A_Index]) : 0
        if (x > y)
            return true
        if (x < y)
            return false
    }
    return false
}

;==================================================================
;  杂项
;==================================================================
Heartbeat() {
    global HeartFile, lockedHwnd
    try {
        f := FileOpen(HeartFile, "w", "UTF-8")
        f.Write(A_Now "|" lockedHwnd)
        f.Close()
    }
}

TrimLogFile() {
    global LogFile
    try {
        if !FileExist(LogFile)
            return
        if (FileGetSize(LogFile) <= 262144)
            return
        txt := FileRead(LogFile, "UTF-8")
        if (StrLen(txt) > 65536) {
            tail := SubStr(txt, -65536)
            pos := InStr(tail, "`n")
            if pos
                tail := SubStr(tail, pos + 1)
            f := FileOpen(LogFile, "w", "UTF-8")
            f.Write(tail)
            f.Close()
        }
    }
}

Log(msg) {
    global LogFile
    try {
        f := FileOpen(LogFile, "a", "UTF-8")
        f.Write(FormatTime(A_Now, "MM-dd HH:mm:ss") "  " msg "`n")
        f.Close()
    }
}

Tip(msg) {
    ToolTip(msg)
    SetTimer(() => ToolTip(), -1800)
}

OnExitHandler(reason, code) {
    global WatchdogPid, HeartFile, MainMutex
    CloseAllPins()
    Gdip.Shutdown()
    n := CleanupAll()
    Log("退出(" reason ") · 解锁 " n " 个窗口")
    try FileDelete(HeartFile)
    if (WatchdogPid && ProcessExist(WatchdogPid))
        try ProcessClose(WatchdogPid)
    if MainMutex {
        try DllCall("CloseHandle", "Ptr", MainMutex)
        MainMutex := 0
    }
}
