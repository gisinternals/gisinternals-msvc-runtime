# Shared VC++ runtime on Windows — interim findings

**15 December 2026 · Open investigation**

The observations below come from one Windows deployment environment using Chocolatey packages. Controlled reproduction is pending. The reviewed upstream sources describe possible execution paths. The actual installer arguments, binaries and removal commands still need to be matched to the failing runs.

**Working decision.** For installed applications, manage the Microsoft Visual C++ v14 Redistributable as a shared prerequisite. Check each required architecture before starting a consumer. Preserve the shared runtime when removing, upgrading or rolling back any GISInternals package, including the runtime wrapper itself.

## What was observed

| Sequence | Reported outcome |
| --- | --- |
| Install SQL Server 2022 Express, then PostgreSQL 18.2 | PostgreSQL setup failed with v14 `14.29.30139.0` present before setup. |
| Install SQL Server Management Studio (SSMS), then PostgreSQL 18.2 | PostgreSQL setup failed with `14.32.31326.0` present before setup. |
| Install pgAdmin 4 9.9, then PostgreSQL or SQL Server, then remove pgAdmin | The x64 runtime was reported missing and the remaining database service failed to restart. In the SQL Server case, the x86 runtime remained installed. |
| Install PostgreSQL or SSMS, then SQL Server, then remove the first product | SQL Server failed to restart after the shared v14 runtime disappeared. |

The PostgreSQL installer included `14.44.35211.0`. The pgAdmin installer included `14.40.33810.0` for x64. SSMS also installed a separate v12 runtime, outside the scope of this investigation.

### One sequence completed successfully

The operator preinstalled v14 `14.50.35719.0` for x86 and x64, then performed these steps.

| Operation | Order |
| --- | --- |
| Install | PostgreSQL → pgAdmin → SQL Server → SSMS |
| Remove | pgAdmin → PostgreSQL → SSMS → SQL Server |

After each step, the operator restarted every remaining PostgreSQL and SQL Server service successfully. This gives us a regression case for that sequence. SQL queries, other orders and removal of the shared runtime wrapper still need testing.

Treat `14.50.35719.0` as a reference for reproduction only. The observations establish neither a minimum version for PostgreSQL nor a regression in backward compatibility. Both failing setup runs began with a runtime older than the one bundled with PostgreSQL. [Microsoft’s compatibility guidance](https://learn.microsoft.com/en-us/cpp/porting/binary-compat-2015-2017) ties the required runtime to the newest toolset used by a shipped component.

## Two questions to resolve

### 1. Why did PostgreSQL setup fail?

The [EDB 18.2-1 installer](https://github.com/EnterpriseDB/edb-installers/blob/e6f61089bfc763add9556dcfe92cd5b85a0d4ce8/server/pgserver.xml.in#L1750-L1835) compares the x64 registry version with its bundled version. A strictly greater value can suppress both x86 and x64 installers. The [install_runtimes option](https://github.com/EnterpriseDB/edb-installers/blob/e6f61089bfc763add9556dcfe92cd5b85a0d4ce8/server/installer.xml.in#L2275-L2292) defaults to enabled. This check alone does not explain the failures with older versions.

Repeat the same PostgreSQL installation from a clean VM snapshot, then after SQL Server, after SSMS and after preinstalling the reference runtime only. Where possible, test the exact older runtimes without the database products to isolate the effect of the runtime version.

For each run, record the effective installer options, both raw version strings in `install-postgresql.log`, the launch and exit code of each architecture’s installer, and the first failing process. Correlate with the [Microsoft installer logs](https://learn.microsoft.com/en-us/cpp/windows/troubleshoot-vc-redistributable-installation-issues). If a restart is requested, repeat verification after reboot. Extracting an installer does not establish that it ran.

### 2. Which process removed the shared runtime?

The [pgAdmin 9.9 installation step](https://github.com/pgadmin-org/pgadmin4/blob/REL-9_9/pkg/win32/installer.iss.in#L61-L62) invokes VC Redist and its [InstallVC check](https://github.com/pgadmin-org/pgadmin4/blob/REL-9_9/pkg/win32/installer.iss.in#L234-L237) returns true. We found no explicit runtime removal step in that script.

Chocolatey’s [Automatic Uninstaller](https://docs.chocolatey.org/en-us/choco/features/auto-uninstaller/) can associate software added during setup with the package being installed. It can [run after the package uninstall script](https://github.com/chocolatey/choco/blob/c89a4055761cab13b5b5a20d623900f1c31cb156/src/chocolatey/infrastructure.app/services/ChocolateyPackageService.cs#L1576-L1591). This is a plausible explanation. The initiating process remains unidentified.

On a disposable Windows x64 VM, install pgAdmin followed by SQL Server without preinstalling v14. Confirm that SQL Server restarts and answers `SELECT 1`. Save the Chocolatey package’s `.registry` snapshot, uninstall script and feature settings before removal. Restore the same working VM snapshot for each case.

| Case | Remove pgAdmin using | What to check |
| --- | --- | --- |
| A | The native Windows uninstaller | Can the native uninstall reproduce the loss? |
| B | Chocolatey with Automatic Uninstaller enabled | Does Chocolatey launch a separate runtime removal command? |
| C | The same Chocolatey command with `--skip-autouninstaller` | Does the package script alone cause the loss? |

Confirm that pgAdmin itself is gone in every case. [Skipping automatic removal](https://docs.chocolatey.org/en-us/choco/commands/uninstall/) may remove only the package record. If that happens, record the intermediate state and run the native uninstaller separately.

Match the Chocolatey log to a [process trace](https://learn.microsoft.com/en-us/sysinternals/downloads/procmon) showing parent processes, commands and timestamps. A recorded registry entry alone cannot identify the caller. Recheck both architectures, restart SQL Server and repeat the query.

## When to update this note

For each case, record the OS build, Chocolatey version, installer hashes, runtime versions before and after, loaded DLL paths, service restart and query results. Keep raw logs private. Publish only sanitized evidence.

Close each question independently once a controlled run identifies the failing step or removal command. Record the fix and a passing regression test. If a failure cannot be reproduced, document the tested configuration and leave its cause open.
