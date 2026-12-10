' AudioFollowHeadset - settings (no console window at all).
Dim fso, sh, dir, vbs
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
vbs = fso.BuildPath(dir, "bin\settings.vbs")
If Not fso.FileExists(vbs) Then
    MsgBox "Launcher not found:" & vbCrLf & vbs, 16, "AudioFollowHeadset"
    WScript.Quit 1
End If
sh.Run "wscript.exe """ & vbs & """", 0, False