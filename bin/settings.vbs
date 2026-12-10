' AudioFollowHeadset - opens the settings window without a console.
Dim fso, sh, dir, gui
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
gui = fso.BuildPath(dir, "AudioFollowHeadset.Gui.ps1")
If Not fso.FileExists(gui) Then
    MsgBox "GUI not found:" & vbCrLf & gui, 16, "AudioFollowHeadset"
    WScript.Quit 1
End If
sh.Run "powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & gui & """", 0, False