' One-click WB channel repair, GUI host only, no console and no cmd.exe.
Option Explicit

Dim sh, psExe, psScript, cmdLine

Set sh = CreateObject("WScript.Shell")

psExe = "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"
psScript = "C:\Users\anguscui\projects\workbuddy-proxy\scripts\repair-wb-channel.ps1"

If Not CreateObject("Scripting.FileSystemObject").FileExists(psScript) Then
    MsgBox "Repair script not found: " & psScript, 16, "WB Channel Repair"
    WScript.Quit 4
End If

cmdLine = """" & psExe & """ -NoProfile -Sta -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & psScript & """ -AllowLaunch"

' 0 = hidden window, False = do not wait; the script shows its own result dialog.
sh.Run cmdLine, 0, False
WScript.Quit 0
