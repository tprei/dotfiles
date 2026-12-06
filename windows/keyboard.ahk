#Requires AutoHotkey v2.0
#SingleInstance Force
#UseHook

A_MenuMaskKey := "vkE8"
SetCapsLockState "AlwaysOff"

GlazeWM := A_ProgramFiles "\glzr.io\GlazeWM\cli\glazewm.exe"
OmpFork := A_AppData "\dotfiles\omp-fork.ps1"
CapsPressedAt := 0

GroupAdd "Terminals", "ahk_exe tern.exe"
GroupAdd "Terminals", "ahk_exe WindowsTerminal.exe"
GroupAdd "Terminals", "ahk_exe alacritty.exe"
GroupAdd "Terminals", "ahk_exe wezterm-gui.exe"

if !ProcessExist("glazewm.exe")
    Run '"' GlazeWM '" start',, "Hide"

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

HotIf (*) => GetKeyState("CapsLock", "P")
Loop Parse "abcdeghijklmnopqrstuvwxyz0123456789"
    Hotkey "*" A_LoopField, (*) => ""
HotIf

#HotIf GetKeyState("CapsLock", "P")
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
#HotIf

*LWin::return
*LWin Up::return

#HotIf GetKeyState("LWin", "P")
1::Glaze "focus --workspace 1"
2::Glaze "focus --workspace 2"
3::Glaze "focus --workspace 3"
4::Glaze "focus --workspace 4"
5::Glaze "focus --workspace 5"
6::Glaze "focus --workspace 6"
7::Glaze "focus --workspace 7"
p::Glaze "focus --prev-workspace"
n::Glaze "focus --next-workspace"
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

Glaze(command) => Run('"' GlazeWM '" command ' command,, "Hide")
