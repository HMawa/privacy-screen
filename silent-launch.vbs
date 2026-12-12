' Privacy Screen - Silent launcher (fallback, prefer silent-launch.exe)
' Arguments are forwarded to privacy-screen.ps1 with Windows command-line quoting.
Option Explicit
Dim fso, sh, dir, cmd, i
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\privacy-screen.ps1"" -HideConsole"
For i = 0 To WScript.Arguments.Count - 1
    cmd = cmd & " " & QuoteArg(WScript.Arguments(i))
Next
sh.Run cmd, 0, False

' Quote one argument: wrap in double quotes when it contains spaces, tabs or quotes;
' double internal backslashes before a quote or at the end; write inner quotes as \"
Function QuoteArg(s)
    Dim out, bs, i, c
    If Len(s) > 0 And InStr(s, " ") = 0 And InStr(s, vbTab) = 0 And InStr(s, """") = 0 Then
        QuoteArg = s
        Exit Function
    End If
    out = """"
    bs = 0
    For i = 1 To Len(s)
        c = Mid(s, i, 1)
        If c = "\" Then
            out = out & c
            bs = bs + 1
        ElseIf c = """" Then
            out = out & String(bs + 1, "\") & """"
            bs = 0
        Else
            out = out & c
            bs = 0
        End If
    Next
    out = out & String(bs, "\") & """"
    QuoteArg = out
End Function
