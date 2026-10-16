# Dradron: closes Windows alert boxes shown by a command Dradron is running.
#
# A program started by a tool (Godot, Gradle, ...) can stop at a modal alert box and wait for
# someone to click OK, which would stall the agent. While the command runs, this watches the
# windows of its whole process tree; any standard dialog (window class #32770) is read
# (title and text), written to the log for the agent, and closed.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File dialog_watcher.ps1 -RootPid <pid> -Log <file>
# Exits on its own when the root process ends.
param([int]$RootPid, [string]$Log)

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class DradronDialogs {
    delegate bool EnumProc(IntPtr hwnd, IntPtr lparam);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hwnd, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr w, IntPtr l);
    const uint WM_CLOSE = 0x0010;

    static string ClassOf(IntPtr h) { var s = new StringBuilder(64); GetClassName(h, s, 64); return s.ToString(); }
    static string TextOf(IntPtr h) { var s = new StringBuilder(4096); GetWindowText(h, s, 4096); return s.ToString(); }

    // Logs, then closes, the visible dialogs owned by the given processes (logged first so the
    // message is kept even if the program exits right after its dialog closes).
    public static int CloseDialogs(HashSet<uint> pids, string log) {
        int found = 0;
        EnumWindows((h, l) => {
            uint pid;
            GetWindowThreadProcessId(h, out pid);
            if (!pids.Contains(pid) || !IsWindowVisible(h) || ClassOf(h) != "#32770") return true;
            var texts = new List<string>();
            EnumChildWindows(h, (c, l2) => {
                if (ClassOf(c) == "Static") { var t = TextOf(c).Trim(); if (t.Length > 0) texts.Add(t); }
                return true;
            }, IntPtr.Zero);
            var line = TextOf(h) + ": " + string.Join(" ", texts).Replace("\r", " ").Replace("\n", " ");
            System.IO.File.AppendAllText(log, line + Environment.NewLine, new UTF8Encoding(false));
            found++;
            PostMessage(h, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
            return true;
        }, IntPtr.Zero);
        return found;
    }
}
"@

while ($true) {
    $all = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId)
    if (-not ($all | Where-Object { $_.ProcessId -eq $RootPid })) { break }
    # The root and all of its descendants.
    $tree = New-Object 'System.Collections.Generic.HashSet[uint32]'
    [void]$tree.Add([uint32]$RootPid)
    $grew = $true
    while ($grew) {
        $grew = $false
        foreach ($p in $all) {
            if ($tree.Contains([uint32]$p.ParentProcessId) -and $tree.Add([uint32]$p.ProcessId)) { $grew = $true }
        }
    }
    [void][DradronDialogs]::CloseDialogs($tree, $Log)
    Start-Sleep -Milliseconds 700
}
