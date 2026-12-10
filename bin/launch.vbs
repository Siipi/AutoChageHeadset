' AudioFollowHeadset launcher
' Starts the agent with no console window.
Dim fso, sh, dir, agent
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
agent = fso.BuildPath(dir, "AudioFollowHeadset.ps1")
If Not fso.FileExists(agent) Then
    MsgBox "Agent not found:" & vbCrLf & agent, 16, "AudioFollowHeadset"
    WScript.Quit 1
End If
sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & agent & """", 0, False
