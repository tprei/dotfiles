#Requires AutoHotkey v2.0
#SingleInstance Force
#UseHook

A_MenuMaskKey := "vkE8"
SetCapsLockState "Off"

GlazeWM := A_ProgramFiles "\glzr.io\GlazeWM\cli\glazewm.exe"
OmpFork := A_AppData "\dotfiles\omp-fork.ps1"
CapsPressedAt := 0

GroupAdd "Terminals", "ahk_exe tern.exe"
GroupAdd "Terminals", "ahk_exe WindowsTerminal.exe"
GroupAdd "Terminals", "ahk_exe alacritty.exe"
GroupAdd "Terminals", "ahk_exe wezterm-gui.exe"

GroupAdd "Riot", "ahk_exe League of Legends.exe"
GroupAdd "Riot", "ahk_exe LeagueClient.exe"
GroupAdd "Riot", "ahk_exe LeagueClientUx.exe"
GroupAdd "Riot", "ahk_exe LeagueClientUxRender.exe"
GroupAdd "Riot", "ahk_exe Riot Client.exe"
GroupAdd "Riot", "ahk_exe RiotClientServices.exe"
GroupAdd "Riot", "ahk_exe RiotClientUx.exe"
GroupAdd "Riot", "ahk_exe RiotClientUxRender.exe"

StartGlazeWM()

#HotIf !WinActive("ahk_group Riot")
*CapsLock::
{
    global CapsPressedAt
    if !CapsPressedAt
        CapsPressedAt := A_TickCount
}

*CapsLock up::
{
    global CapsPressedAt
    pressedAt := CapsPressedAt
    CapsPressedAt := 0
    if pressedAt && A_TickCount - pressedAt <= 1000 && A_PriorKey = "CapsLock" && WinActive("ahk_group Terminals")
        Send "{Esc}"
}
#HotIf

HotIf (*) => GetKeyState("CapsLock", "P") && !WinActive("ahk_group Riot")
Loop Parse "abcdegimoqrsuvxyz089"
    Hotkey "*" A_LoopField, (*) => ""
HotIf

#HotIf GetKeyState("CapsLock", "P") && !WinActive("ahk_group Riot")
*f::
{
    output := A_Temp "\dotfiles-omp-fork-" DllCall("GetCurrentProcessId", "UInt") ".txt"
    try {
        RunWait A_ComSpec ' /d /c powershell.exe -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "' OmpFork '" > "' output '" 2>&1',, "Hide"
        TrayTip Trim(FileRead(output)), "omp fork"
    } finally {
        if FileExist(output)
            FileDelete output
        KeyWait "f"
    }
}

*w::Glaze "close"
*t::Glaze "set-tiling"
*Space::Send "^{Space}"

1::Glaze "focus --workspace 1"
2::Glaze "focus --workspace 2"
3::Glaze "focus --workspace 3"
4::Glaze "focus --workspace 4"
5::Glaze "focus --workspace 5"
6::Glaze "focus --workspace 6"
7::Glaze "focus --workspace 7"
*p::Glaze "focus --prev-workspace"
*n::Glaze "focus --next-workspace"
+1::Glaze "move --workspace 1"
+2::Glaze "move --workspace 2"
+3::Glaze "move --workspace 3"
+4::Glaze "move --workspace 4"
+5::Glaze "move --workspace 5"
+6::Glaze "move --workspace 6"
+7::Glaze "move --workspace 7"
h::Glaze "focus --direction left"
j::Glaze "focus --direction down"
k::Glaze "focus --direction up"
l::Glaze "focus --direction right"
+h::Glaze "move --direction left"
+j::Glaze "move --direction down"
+k::Glaze "move --direction up"
+l::Glaze "move --direction right"
#HotIf

StartGlazeWM() {
    static previousMonitor := 0
    if GlazeWMRunning()
        return
    monitor := ReadyGlazeMonitor()
    if !monitor || monitor != previousMonitor {
        previousMonitor := monitor
        SetTimer StartGlazeWM, -1000
        return
    }
    if !GlazeWMRunning()
        Run '"' GlazeWM '" start',, "Hide"
}

GlazeWMRunning() {
    static mutexName := "Global\325d0ed7-7f60-4925-8d1b-aa287b26b218"
    mutex := DllCall("Kernel32\OpenMutexW", "UInt", 0x100000, "Int", false, "WStr", mutexName, "Ptr")
    if !mutex
        return A_LastError = 5
    DllCall("Kernel32\CloseHandle", "Ptr", mutex)
    return true
}

ReadyGlazeMonitor() {
    static match := Buffer(A_PtrSize)
    static visitMonitor := CallbackCreate(ProbeGlazeMonitor, "F")
    NumPut("Ptr", 0, match)
    DllCall("User32\EnumDisplayMonitors", "Ptr", 0, "Ptr", 0, "Ptr", visitMonitor, "Ptr", match)
    return NumGet(match, "Ptr")
}

ProbeGlazeMonitor(monitor, _dc, _rect, match) {
    static info := Buffer(104)
    static device := Buffer(840)
    NumPut("UInt", info.Size, info)
    if !DllCall("User32\GetMonitorInfoW", "Ptr", monitor, "Ptr", info)
        return true
    if DllCall("Shcore\GetDpiForMonitor", "Ptr", monitor, "Int", 0, "UInt*", &dpiX := 0, "UInt*", &dpiY := 0)
        return true
    Loop {
        NumPut("UInt", device.Size, device)
        if !DllCall("User32\EnumDisplayDevicesW", "Ptr", info.Ptr + 40, "UInt", A_Index - 1, "Ptr", device, "UInt", 1)
            return true
        if NumGet(device, 324, "UInt") & 1 {
            NumPut("Ptr", monitor, match)
            return false
        }
    }
}

Glaze(command) => Run('"' GlazeWM '" command ' command,, "Hide")
