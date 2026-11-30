# Known issue signatures

Catalogue of error signatures seen on Windows dev VMs (Azure, Windows 11, Docker Desktop on WSL2), what
they actually mean, and the fix. Use it to interpret `report.md` / `data.json` from `Invoke-VmDiagnostics.ps1`.
Always correlate by **timestamp** - most of these are symptoms of one upstream cause.

## 1. Unexpected reboots / freezes

| Signature | Meaning | Action |
|---|---|---|
| System **Kernel-Power 41** with `BugcheckCode=0`, plus **EventLog 6008** "previous system shutdown ... was unexpected", **no** minidump / MEMORY.DMP | The OS did **not** blue-screen. It froze, lost power, or was hard-reset (e.g. user clicked *Restart* in the Azure portal after a hang). | Find the *last sign of life* (last event before boot). On Azure, correlate with Resource Health (section 2). On physical hardware check power, thermals and firmware. |
| Kernel-Power 41 with **non-zero** BugcheckCode, WER-SystemErrorReporting **1001**, dump files present | Real BSOD. | `!analyze -v` in WinDbg on the dump; update or roll back the faulting driver. |
| **User32 1074** by `MoUsoCoreWorker.exe` / `TrustedInstaller.exe` (usually around 03:00) | Planned Windows Update restart. **Benign.** | Set Active Hours if disruptive. |
| User32 1074 by `svchost.exe` "shutdown" right after an Azure Activity Log *Restart Virtual Machine* | Guest-agent-driven restart from the portal/CLI. | Symptom of the user recovering from a hang. |
| Long gap (minutes to hours) between last sign of life and the next boot | VM was hung and nobody restarted it until later. | Treat the start of the gap as the incident time. |

### Boot-time noise after an unclean shutdown (consequences, not causes)
- **Hyper-V-Netvsc 51** "Failed NetVsc VF association" - every boot on Azure VMs with Accelerated Networking. Benign.
- **BitLocker-Driver 24641** "unexpected error ... retrieve the BitLocker volume master key during restart" - after unclean reboots.
- **TPM-WMI 1040** "Pre-attestation health checks ... critical component has failed" - attestation noise on VMs.
- **Windows Firewall 2042** "Config Read Failed" - transient at boot.
- **Hyper-V-Hypervisor 129**, **Kernel-Boot 153** (VBS enabled) - informational.
- **WindowsUpdateClient 20** `0x80073D02` - Store app update failed because the app was running. Benign.

## 2. Azure platform (Resource Health / Activity Log)

| Signature | Meaning | Action |
|---|---|---|
| Resource Health **Degraded** - "The Physical Host in which your VM is running is potentially degraded ... redeploy your VM before <date> UTC" | The host hardware is failing. Explains recurring silent freezes (KP41 with bugcheck 0). | `az vm redeploy -g <rg> -n <vm>` moves the VM to a new host. It restarts the VM, **wipes the temp D: disk**, and a dynamic public IP may change. **Confirm with the user first.** |
| Resource Health **Unavailable / Unplanned** | Platform-side outage of the VM. | Correlate with in-guest last sign of life. If it recurs, redeploy or open a support case with the timestamps. |
| **Customer Initiated** "Rebooted by user" / "Reboot initiated from inside the machine" | Restarts by the user/portal or Windows Update. | Not a root cause. |
| Activity Log **Restart Virtual Machine** by a user shortly after an Unplanned event | User recovering from a hang. | Symptom. |
| IMDS scheduled events with `EventType` Freeze/Reboot/Redeploy | Upcoming platform maintenance. | Save work; plan for NotBefore. |

Tooling notes: the Resource Health REST field is spelled **`occuredTime`** (sic). The IMDS scheduled-events
endpoint can time out on first call; that's not a failure.

## 3. RDP disconnects and attacks

LocalSessionManager/Operational **Event 40** reason codes:

| Code | Meaning |
|---|---|
| `0` | No additional info (often a normal disconnect) |
| `5` | Client connection replaced by a new one (reconnect) - normal |
| `11` / `12` | User-initiated disconnect / logoff |
| `0x80070040` (2147942464) | Network name no longer available - **network drop** |
| `0x80070079` (2147942521) | Semaphore timeout - **network timeout** |
| `0x80072746` (2147952454) | Connection reset by peer - **network drop** |
| `0x80004004` (2147500036) | Operation aborted (client closed or aborted) |

RdpCoreTS/Operational: **226** "transitioning from StateUnknown ... Event_Disconnect (0x80070040)", **142/143**
"TCP socket READ/WRITE operation failed, error 64" = the TCP connection died (client network, VPN, or listener load).
**140** "failed because the user name or password is not correct" from unknown IPs = brute force.

| Signature | Meaning | Action |
|---|---|---|
| Security **4625** in the thousands per day from many public IPs, usernames like Administrator/admin/user/the hostname | Internet-wide RDP brute force. NSG rule allows 3389 from `*`/`Internet`. | Azure Bastion or Just-In-Time VM access, or restrict the NSG source. Verify 4624 type 10/3 successful logons are only from the user's IPs. **Confirm before changing the NSG** - it can lock the user out. |
| Security log retains only 1-2 days (20 MB default) | Brute force rolls the log, destroying forensics. | `wevtutil sl Security /ms:268435456` |
| User's own 4624 source IP changes daily | Dynamic or mobile client IP. A static NSG allow-list will break. | Prefer Bastion/JIT. |

## 4. Docker Desktop / WSL

| Signature | Meaning | Action |
|---|---|---|
| `com.docker.backend.exe.log`: **"backend crashed ... loading/formatting daemon.json: parsing JSON: invalid character '\x00' looking for beginning of value"** | A Docker JSON state file is **NUL-filled** after an unclean shutdown. **Misleading message:** `daemon.json` is often fine; the corrupt files were `%APPDATA%\Docker\login-info.json`, `features-overrides.json`, `locked-directories`, and `%LOCALAPPDATA%\Docker\tasks\<pid>.json`. | `scripts\Repair-DockerCorruptConfig.ps1` (backup, delete, `wsl --shutdown`, restart). Data in `docker_data.vhdx` is preserved. The user must sign in to Docker Hub again. Then fix the cause of the unclean shutdowns. |
| `docker` CLI: "failed to connect to the docker API at npipe:////./pipe/docker_engine ... The system cannot find the file specified" | Engine not running (backend crashed or Docker not started). | Read the latest backend log crash line. |
| Docker not running, no crash in log, `settings-store.json` has `"AutoStart": false` | Simply not started after reboot. | Start it; enable auto-start if desired. |
| `wsl -l -v` shows `docker-desktop  Stopped` | Consistent with backend crash. | Follows from the above. |
| Backend: `appcast.json ... context deadline exceeded`, `api.docker.com/events ... Client.Timeout` | Outbound update/telemetry blocked or slow (proxy/firewall). | Harmless unless pulls/login fail. |
| Backend: missing `cloud-settings.json`, `registry.json`, `license.enc`, registry key | Normal for non-enterprise installs. **Ignore.** | - |
| `wsl` output looks like `N A M E` with spaces | UTF-16 output. Set `$env:WSL_UTF8=1`. | Tooling only. |

## 5. Memory and disk

| Signature | Meaning | Action |
|---|---|---|
| System **2004 Resource-Exhaustion-Detector** "low virtual memory condition", top consumers `com.docker.backend.exe` (up to 38 GB virtual), `vmmem`, `copilot-runtime.exe`, `node.exe` | Commit charge exhausted on a 16 GB VM. Can cause hangs and app crashes. | `.wslconfig` `[wsl2] memory=6GB`, restart leaky processes, bigger VM or pagefile. |
| Free RAM below 1 GB during Docker use | WSL2 uses up to 50% of RAM by default plus page cache. | Same as above. |
| 2004 events every ~5 min for 30+ min with `copilot-runtime.exe` at ~9-10 GB virtual (plus `vmmem` ~4.3 GB, `vmmemWSL` ~2 GB, `Docker Desktop.exe` up to 7.6 GB), **ending in a silent freeze** (KP41, bugcheck 0) | Long-running agent session plus WSL/Docker exhausting commit on a 16 GB VM. Seen Nov 27 00:15-00:35, after which the VM stayed hung for ~3.8 days. | Restart long-lived Copilot/agent sessions, cap WSL (`memory=6GB`), quit Docker Desktop when idle, or resize to 32 GB. |
| **Tcpip 4266** "allocate an ephemeral port number from the global UDP port space has failed" | UDP port exhaustion, about once every 1-3 days, sometimes during memory pressure. | Find the owner with `Get-NetUDPEndpoint \| Group-Object OwningProcess`; usually an agent/node process leaking sockets. |
| `docker_data.vhdx` tens of GB | Image/layer bloat (hundreds of images). | `docker system prune`, compact the vhdx. |
| disk / Ntfs / storvsc warnings (153 retried I/O, 129 reset) | Storage latency or throttling. | Check Azure disk IOPS/throughput metrics; `chkdsk /scan`. |

## Canonical causal chain seen on this VM (Nov 2026)

1. The Azure host was flagged **Degraded** 4 times (Nov 5-11), and the platform recorded **Unplanned Unavailable** events (Nov 14, Nov 22).
2. The guest froze silently: KP41 with bugcheck 0, no dumps. The user restarted it from the portal (Activity Log).
3. The unclean shutdown NUL-filled Docker state files, so the Docker backend crashed on every start with the `\x00` error.
4. Separately, RDP was open to `*` and under about 11k failed logons per day. Network-level RDP drops (0x80070040, TCP error 64) made "disconnecting" worse.

Fix order: redeploy (host), restrict RDP (Bastion/JIT), repair Docker files, cap WSL memory.

Follow-up (Nov 30): the VM was **not** redeployed. Two more silent freezes followed:
- **Nov 27 00:35:** preceded by 30 min of memory exhaustion (`copilot-runtime` ~9.6 GB). Azure logged Unplanned Unavailable at 00:41. The VM stayed hung until a user reboot on Nov 30 19:52.
- **Nov 30 ~21:47:** no memory or disk warnings. The last events were at 21:47 and the user rebooted at 21:49 (Resource Health "Rebooted by user"). This is consistent with the host problem.

Triage tip: when a VM is freezing often, run quick targeted queries (KP41/6008, Resource Health, 2004) before the full collector. The 5-minute run may not finish.
