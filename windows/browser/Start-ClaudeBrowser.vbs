' Launch Start-ClaudeBrowser.ps1 without a console window.
' The hidden powershell process is the watchdog, so it must outlive this script.
Dim sh, fso, herePath, ps1Path

Set sh  = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")

herePath = fso.GetParentFolderName(WScript.ScriptFullName)
ps1Path  = herePath & "\Start-ClaudeBrowser.ps1"

If Not fso.FileExists(ps1Path) Then
  MsgBox "missing: " & ps1Path, 16, "Dedicated Browser"
  WScript.Quit 1
End If

sh.Run "powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & ps1Path & """", 0, False
