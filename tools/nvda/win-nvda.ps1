# Windows-side helper of bindings/csharp/win-nvda-check.sh (tracker 01M8XMDMMP). Copied next to the portable NVDA
# and run with -File, so no quoting crosses the WSL interop boundary.
#   win-nvda.ps1 nvda <work dir>                 start the portable NVDA (config <root>\cfg, the plugin in its scratchpad); prints its PID
#   win-nvda.ps1 edge <profile dir> <url>        start headed Edge on a throwaway profile; prints the browser process's PID
#   win-nvda.ps1 kill <profile dir>              end what this check started: our NVDA by image path, our Edge by profile in its command line
#   win-nvda.ps1 dialogs                         closes any dialog (#32770) owned by our NVDA and prints `dialog <hwnd> of nvda pid <pid>` per dialog (the check fails on any)
#   win-nvda.ps1 target <exe> <work dir>         start the win32 drive's window (a win32-verify build holding the "nvda target" test) with PRISM_NVDA_DIR set; prints its PID
#   win-nvda.ps1 stopid <pid>                    end a process this check started (the target)
#   win-nvda.ps1 locked                          prints 1 while the desktop is locked (LogonUI runs): NVDA then hides every object below the lock screen
#   win-nvda.ps1 running                         prints the PIDs of any NVDA already running (the check refuses to share the machine with one)
param([string]$Action, [string]$A, [string]$B)
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
switch ($Action) {
  "nvda" {
    $env:PRISM_NVDA_DIR = $A
    $p = Start-Process "$root\portable\nvda.exe" -ArgumentList "-c", "$root\cfg", "--minimal", "--log-file=$A\nvda.log", "--log-level=100" -PassThru
    $p.Id
  }
  "edge" {
    $edge = "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"
    if (-not (Test-Path $edge)) { $edge = "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe" }
    # The occlusion flags keep a window other windows cover "visible" to Chromium: a hidden tab has no accessibility tree.
    $p = Start-Process $edge -ArgumentList "--user-data-dir=$A", "--no-first-run", "--no-default-browser-check", "--disable-features=CalculateNativeWinOcclusion", "--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding", "--new-window", $B -WindowStyle Normal -PassThru
    $p.Id
  }
  "kill" {
    if ($A -notlike "$root\*") { "refusing: the profile must be under $root"; return }
    Get-Process nvda -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$root\portable\*" } | Stop-Process -Force
    Get-Process nvdaHelperRemoteLoader -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$root\portable\*" } | Stop-Process -Force
    Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" | Where-Object { $_.CommandLine -like "*$A*" } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  }
  "dialogs" {
    # Any dialog (#32770) owned by an NVDA of ours: a failure to report, and closed so none stays on the user's screen.
    Add-Type -Namespace P -Name W -MemberDefinition '[DllImport("user32.dll")] public static extern IntPtr FindWindowEx(IntPtr p, IntPtr a, string c, string t); [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid); [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);'
    $ids = @(Get-Process nvda -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$root\portable\*" } | ForEach-Object { $_.Id })
    $h = [IntPtr]::Zero
    while (($h = [P.W]::FindWindowEx([IntPtr]::Zero, $h, "#32770", $null)) -ne [IntPtr]::Zero) {
      $owner = [uint32]0
      [void][P.W]::GetWindowThreadProcessId($h, [ref]$owner)
      if ($ids -contains [int]$owner) { "dialog $h of nvda pid $owner"; [void][P.W]::PostMessage($h, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) }
    }
  }
  "target" {
    $env:PRISM_NVDA_DIR = $B
    $p = Start-Process $A -PassThru -WindowStyle Normal
    $p.Id
  }
  "stopid" {
    Stop-Process -Id ([int]$A) -Force -ErrorAction SilentlyContinue
  }
  "locked" {
    if (Get-Process logonui -ErrorAction SilentlyContinue) { "1" }
  }
  "running" {
    Get-Process nvda -ErrorAction SilentlyContinue | ForEach-Object { $_.Id }
  }
}
