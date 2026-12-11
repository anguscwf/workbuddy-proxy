' Launch WorkBuddy in debug mode with NO console at all.
' wscript.exe is a GUI host (no console), so the child process it creates
' inherits nothing -- that was the flaw of the previous PowerShell route.
Option Explicit

Dim sh, exe, argLine

Set sh = CreateObject("WScript.Shell")

exe = "C:\Users\anguscui\AppData\Local\Programs\WorkBuddy\WorkBuddy.exe"
argLine = "--remote-debugging-address=127.0.0.1 --remote-debugging-port=9222"

If Not CreateObject("Scripting.FileSystemObject").FileExists(exe) Then
    WScript.Quit 4
End If

' 1 = normal window, False = do not wait for it to finish
sh.Run """" & exe & """ " & argLine, 1, False
WScript.Quit 0
