---
name: windows-vm-troubleshooter
description: Deep, evidence-based diagnosis of a Windows machine or Azure Windows VM that keeps crashing, freezing, rebooting unexpectedly, disconnecting over RDP, or where Docker Desktop / WSL won't start. Correlates Windows event logs (Kernel-Power 41, 6008, bugchecks, 1074, resource exhaustion), RDP disconnect codes and brute-force logons, Docker backend crash logs and NUL-corrupted config files, and Azure Resource Health / Activity Log / NSG exposure into a root-cause report. USE FOR: VM keeps crashing, VM freezing, unexpected reboot, why did my machine restart, Kernel-Power 41, RDP keeps disconnecting, remote desktop drops, Docker Desktop not starting, docker engine pipe not found, backend crashed daemon.json \x00, full health check of my VM, check all errors on my machine. DO NOT USE FOR: Linux VMs, AKS / App Service / Functions / Container Apps (use azure-diagnostics), Copilot session issues (use troubleshoot), Azure cost or compliance.
---

# Windows VM Troubleshooter

Runs a read-only collector that gathers and correlates the evidence, then interprets it against a catalogue of
known signatures. The goal is a **root-cause chain backed by timestamps**, not a list of every error.

## Files
- `scripts/Invoke-VmDiagnostics.ps1` - read-only collector. Writes `report.md` and `data.json`.
- `scripts/Repair-DockerCorruptConfig.ps1` - repairs Docker NUL-corrupted state files (backup, delete, restart). Supports `-WhatIf`.
- `scripts/DockerCorruption.ps1` - shared corruption detector (dot-sourced).
- `references/known-issues.md` - **read this before interpreting results.** Signature, meaning and fix, including benign noise to dismiss.

## Workflow

1. **Run the collector.** It is read-only. Elevation is needed for the Security log; `az login` is needed for the Azure checks. It takes about 3-6 minutes because the Security log can hold 20k+ events.
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.agents\skills\windows-vm-troubleshooter\scripts\Invoke-VmDiagnostics.ps1" -Days 14
   ```
   Use `initial_wait` of 420+ seconds. Options: `-Days N`, `-OutDir`, `-SkipAzure`, `-SkipDocker`, `-SkipSecurity` (faster).
   The console prints the report path, the probable root causes and the findings table.

2. **Read `report.md`** (use `view`; it is usually under 20 KB). Sections: Probable root causes, Findings (with evidence and fix), Timeline, Warnings before each unclean reboot, Top recurring errors.

3. **Interpret with `references/known-issues.md`.** Build the causal chain by timestamp, for example:
   host degraded → silent freeze (KP41, bugcheck 0, no dump) → user portal restart → Docker files NUL-filled → Docker backend crash.
   Explicitly dismiss benign noise (Netvsc 51, BitLocker 24641, TPM 1040, WU 1074 at 03:00, missing Docker license files).

4. **Drill deeper only where the report is ambiguous.** Useful follow-ups:
   - Events around a specific time: `Get-WinEvent -FilterHashtable @{LogName='System','Application'; StartTime=$t.AddMinutes(-30); EndTime=$t}`
   - Docker: the latest `backend crashed` line in `%LOCALAPPDATA%\Docker\log\host\com.docker.backend.exe.log`. Check `Docker Desktop.exe.log` for UI-side errors.
   - Azure: the `com-microsoft-azure-resourcehealth` MCP tool (`resourcehealth_availability-status_get`) for current state. History comes from `az rest` on `.../providers/Microsoft.ResourceHealth/availabilityStatuses?api-version=2023-10-01-preview`.
   - If something new turns up, add it to `references/known-issues.md` so the next run knows it.

5. **Report to the user.** Lead with the root cause(s) and the evidence: timestamps, event IDs, counts. Then cover secondary issues, then what was dismissed as noise and why. Give fixes ordered by impact, each with its side effects.

## Remediation rules
- **Default to read-only.** Ask before any change unless the user explicitly asked you to fix it.
- **Docker corruption:** run `Repair-DockerCorruptConfig.ps1 -WhatIf` first, then the real run (pass `-Confirm:$false` once the user has approved). It backs up every file. Tell the user to sign in to Docker Hub again if `login-info.json` was reset.
- **Always confirm first, because these disrupt the session:**
  - `az vm redeploy`: restarts the VM, wipes temp D:, may change a dynamic public IP, and kills this session.
  - NSG/RDP changes: can lock the user out. Prefer Bastion/JIT; a static IP allow-list breaks for users whose IP changes.
  - Restarts and `wsl --shutdown` while the user has work open.
- Stop processes **only by PID** (`Stop-Process -Id`), never by name.
- Never print secrets from config files (`config.json` auths, tokens).

## PowerShell / tooling gotchas (Windows PowerShell 5.1)
- Don't pass JMESPath `--query` containing `{}`/`,`/`()` to `az` from PowerShell; `az.cmd` mangles it. Use `-o json | ConvertFrom-Json`.
- `az network bastion` needs an extension and prompts interactively (EOF error). Avoid it or pre-install it.
- `Get-Content` strings carry PSProvider note properties, so `ConvertTo-Json` runs out of memory on them. Use `[IO.File]::ReadAllText`.
- `wsl.exe` prints UTF-16 output. Set `$env:WSL_UTF8 = '1'`.
- `Get-WinEvent -FilterHashtable` throws "parameter is incorrect" for unregistered ProviderNames. Filter in the pipeline instead.
- Use `-MaxEvents` on Security log queries; brute-force VMs log more than 10k events per day.
