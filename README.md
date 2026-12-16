# GISInternals MSVC Runtime

Manage the Microsoft Visual C++ v14 Redistributable (VC Redist) for Windows x86 and x64 applications that use GISInternals packages.

**Status** — The read-only runtime check has an initial implementation. The consumer minimums and tested Microsoft installer metadata still need verification. No binary package has been published.

## Proposed deployment policy

Installed applications use the shared v14 runtime by default. Check each required architecture independently. Keep a working newer runtime. Preserve the shared installation when removing, upgrading or rolling back any GISInternals package, including the runtime wrapper itself.

Track the required minimum, the tested Microsoft installer and the runtime DLLs loaded by a native probe separately. A package manager entry alone cannot establish that an application can start.

Portable builds may use an independently verified app-local DLL set.

The [interim findings and Windows test plan](docs/vcredist-investigation.md) cover two open questions. Why did PostgreSQL setup fail with older runtimes present? Which process removed a runtime still needed by another application?

## How the pieces fit together

`gisinternals-zlib` is the first planned build to use the runtime check. Its package records its target, toolset, CRT linkage and runtime requirements. The application packager combines these requirements across all shipped executables, DLLs and plugins. Build tools on the CI runner have their own requirements.

This repository provides one set of selection rules for every consumer. The proposed dependency ID is `GISInternals.Runtime.VC14`. A release identifies the recipe version separately from the exact Microsoft runtime version and file hashes.

The MapConform installer project owns the decision to use an installed Redistributable or stage an app-local runtime. Its test project verifies MapServer and runs the OGC tests.

## Windows targets

| Target | PE machine | Reference build | Manifest |
| --- | --- | --- | --- |
| `win-x86` | I386 | Release, MSVC v143, `/MD` | `manifests/vc14/win-x86.json` |
| `win-x64` | AMD64 | Release, MSVC v143, `/MD` | `manifests/vc14/win-x64.json` |

Select the target from the application process architecture. A 32-bit process on 64-bit Windows needs the x86 runtime. Keep the two staging directories separate.

## Check the shared runtime

Run the inventory from the repository root in Windows PowerShell 5.1 or PowerShell 7. Both targets are checked by default. Windows PowerShell 5.1 is suitable for the initial inventory on a clean Windows image. The registry check runs even if the native probe or the target runtime is missing.

```powershell
.\scripts\Test-Vc14Runtime.ps1 -JsonPath .\vc14-inventory.json
.\scripts\Test-Vc14Runtime.ps1 -Target win-x86
```

Build the probes on Windows with Visual Studio 2022 C++ tools (v143 and a Windows SDK) and CMake 3.21 or later. Each Release `/MD` executable is staged alone in `artifacts/probes/<target>/`. Copy only those executables into the same directory layout when checking a different machine. Pass `-ProbeRoot` to both scripts to use a different location.

```powershell
.\scripts\Build-Vc14Probe.ps1 -Target win-x86,win-x64
.\scripts\Test-Vc14Runtime.ps1 -Target win-x86,win-x64 -JsonPath .\vc14-report.json
```

PaqBerth and other process-based callers can use the same local entry point and read the process exit code. With `-JsonPath -` (the default), JSON goes to stdout. The per-target summary goes to stderr in either mode.

```powershell
powershell.exe -NoProfile -NonInteractive -File .\scripts\Test-Vc14Runtime.ps1 -Target win-x64 -JsonPath .\vc14-win-x64.json
```

The check reads `HKLM\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\<architecture>` in the 32-bit view for x86 and the 64-bit view for x64. The report retains the raw value types and contents, and distinguishes a missing key, `Installed = 0`, access or read errors, malformed data and disagreeing version fields. [Microsoft's redistributable registry guidance](https://learn.microsoft.com/en-us/cpp/windows/redistributing-visual-cpp-files)

The Release probe exercises the C and C++ runtime and reports the full paths and fixed file versions of loaded VC14 and UCRT modules. Verification requires a consistent registration at or above the minimum and a successful matching probe. The checker requires `msvcp140.dll`, `vcruntime140.dll` and `ucrtbase.dll` in the target system directory (`System32`, or `SysWOW64` for x86 on 64-bit Windows). Loaded VC14 file versions must meet the minimum. The UCRT has its own Windows file version. A missing executable, failed launch, timeout or unreadable or non-shared module evidence leaves the target unverified. A loader failure can appear as a process status such as `0xC0000135`. [Windows file system redirector](https://learn.microsoft.com/en-us/windows/win32/winprog64/file-system-redirector)

### Manifest and report

The checked-in target manifests leave both metadata entries empty. Supply a directory of reviewed manifests using `-ManifestRoot` when a consumer minimum is known. Each version-1 manifest has a `target`, a boolean `testFixture` marker, a `requiredMinimum` entry (`version` and `source`) and a nullable `testedInstaller` entry (`version`, `source` and `sha256`). Record the minimum's basis in the consumer's toolchain and the tested installer's Microsoft provenance separately. All version comparisons use numeric components. A tested installer older than the minimum is visible in the report and has no effect on a machine that meets the minimum. [Microsoft's MSVC compatibility guidance](https://learn.microsoft.com/en-us/cpp/porting/binary-compat-2015-2017)

The version-1 JSON report carries both manifest entries, registry and probe evidence, version comparisons, a verdict and a suggested next action for each target. See the [synthetic, sanitized sample report](docs/samples/vc14-report.fixture.json). Use `-ManifestRoot .\tests\fixtures\manifests -AllowTestFixtures` to exercise the decision path with synthetic metadata. A passing fixture is marked `FixturePass` with `verified: false`.

| Exit code | Meaning |
| --- | --- |
| `0` | Every requested target is verified. |
| `1` | At least one target is reported missing, not installed or below the minimum. |
| `2` | At least one target has unavailable registry evidence or an unverified probe. |
| `3` | Machine checks passed, and at least one target used synthetic metadata or lacked a usable minimum. |
| `4` | The command failed to produce the report. |

For a mixed result, exit code `1` takes precedence over `2`, which takes precedence over `3`. Read the per-target records for the individual outcomes.

### Run the tests

```powershell
pwsh -NoProfile -File ./tests/Test-Vc14Decision.ps1
.\scripts\Build-Vc14Probe.ps1
.\tests\Test-Vc14Windows.ps1
```

The decision fixtures run without Windows. The last two commands require 64-bit Windows and Visual Studio tools. Routine [GitHub Actions verification](.github/workflows/verify.yml) runs the fixtures and checks both probe targets from 32-bit and 64-bit Windows PowerShell.

On GitHub, select **Actions → Check missing VC++ runtime → Run workflow** to check the missing-runtime case. The workflow builds both probes, then mounts the checkout read-only in a container from the runner's cached Windows Server Core 2022 image. It passes when both registry keys are absent and both probes fail with a Windows DLL-not-found error. The job log includes the image ID and inventory JSON. [Missing-runtime workflow](.github/workflows/verify-missing-runtime.yml)

Use disposable Windows VM snapshots to verify older and newer installations and compare the reported module paths and versions. The [database reproduction plan](docs/vcredist-investigation.md) remains separate and open.

## Watch upstream updates

The [Watch upstream updates workflow](.github/workflows/watch-upstreams.yml) runs daily at 07:17 Europe/Budapest. Start it manually from the Actions tab. Each run compares current metadata with the latest usable snapshot from a successful scheduled or manual run on the same branch. The first run with no usable snapshot establishes a baseline. GitHub retains each report for 30 days.

- zlib observations record the latest stable release tag, exact commit and a digest of the release notes. The build remains pinned by the [zlib source lock](https://github.com/gisinternals/gisinternals-zlib/blob/main/zlib-source.json).
- Microsoft observations record the Visual Studio 2022 and Visual Studio Stable channel versions and catalog references. Separate HEAD requests record the VC14 x86 and x64 installer URLs and available response headers. A channel version describes Visual Studio. The installer headers identify changes in distribution metadata. The required runtime minimum and tested installer remain in the verification manifests. [Microsoft channel URIs](https://learn.microsoft.com/en-us/visualstudio/install/command-line-parameter-examples#using---channeluri) · [Microsoft VC Redist links](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist)

Run the same collector locally with Python 3 and network access. The first command writes a baseline. The second writes a comparison against it.

```sh
python3 scripts/Watch-UpstreamUpdates.py --output-dir artifacts/upstream-baseline
python3 scripts/Watch-UpstreamUpdates.py --previous artifacts/upstream-baseline/snapshot.json --output-dir artifacts/upstream-current
python3 -m unittest discover -s tests -p test_upstream_monitor.py
```

Each report contains `snapshot.json`, `changes.json` and `summary.md`. The JSON uses schema version 1. The comparison status is `baseline`, `unchanged` or `changed`. A metadata collection error fails the run. Review any reported change before updating a source lock or verification manifest.

The workflow authenticates its upstream GitHub API requests with its read-only GitHub token. If anonymous requests reach the API rate limit during local use, supply a token in `UPSTREAM_GITHUB_TOKEN`.

## Development

The Windows CI verified the x86 and x64 probes, and the separate Server Core check confirmed that both targets report missing registration and a DLL load failure when the shared runtime is absent. [Windows CI](https://github.com/gisinternals/gisinternals-msvc-runtime/actions/runs/49544745182) · [Server Core check](https://github.com/gisinternals/gisinternals-msvc-runtime/actions/runs/49546873021)

The next step is to [verify the minimum shared VC14 runtime for zlib](https://github.com/gisinternals/gisinternals-msvc-runtime/issues/1), using the [zlib-specific DLL test](https://github.com/gisinternals/gisinternals-zlib/issues/1). Follow or discuss the work in [GitHub Issues](https://github.com/gisinternals/gisinternals-msvc-runtime/issues). Maintainers use a [local CaseThread project](eng/ticketing/README.md) for implementation tasks.

## Proposed repository layout

| Path | Responsibility |
| --- | --- |
| `profiles/` | Record the exact compiler, linker and Windows SDK versions used for verification. |
| `manifests/vc14/` | Pin the Microsoft source, runtime version, target and approved files with versions and SHA-256 hashes. |
| `scripts/` | Detect installed runtimes, verify approved inputs and prepare isolated staging directories. |
| `tests/` | Build and run small native probes and exercise failure cases. |
| `.github/workflows/verify.yml` | Run both targets using the same scripts available to local builds and PaqBerth. |

## First release checklist

- [ ] Identify the newest MSVC toolset used by any shipped module. Check that the selected runtime meets that requirement.
- [ ] Read release DLLs from an approved Microsoft distribution. Check provenance, architecture, version and digest. Reject debug files. Include OpenMP only when required.
- [ ] Detect x86 and x64 independently without requiring the runtime being checked. Test missing, older, equal and newer versions.
- [ ] Run an x86 and an x64 probe. Record the full path and version of each loaded runtime module.
- [ ] Verify that the built Chocolatey wrapper includes `tools/.skipAutoUninstall`. Limit cleanup to files the package owns. Test removal, upgrade and rollback with both pre-existing and newly installed runtimes.
- [ ] Restart a remaining consumer and run a functional check after each operation on a disposable Windows VM.
- [ ] For app-local deployment, place the selected DLLs beside the executable. Verify the loaded paths even on machines with a newer system runtime. Fail verification if a required local file is missing, altered or built for the other architecture.
- [ ] Publish the recipe, manifests, checksums and test results. Consumers pin the recipe revision and target manifest digest.

## Redistribution and servicing

The [MIT license](LICENSE) covers the original GISInternals code and documentation. Microsoft files remain subject to Microsoft license terms.

Keep Microsoft binaries out of source control and public CI artifacts. Before shipping any Microsoft file, verify redistribution rights for the exact license, file and delivery channel. Permission to ship files with an application does not establish permission to publish a standalone runtime feed.

Windows supplies the Universal CRT on supported modern systems. Leave `msvcrt.dll` and the system UCRT untouched. Developers obtain MSVC headers and libraries from their build tools and Windows SDK.

For each app-local release, the application publisher tracks Microsoft security fixes, updates the manifest, reruns the tests and ships the updated runtime with the application.

## Microsoft references

- [Visual Studio 2022 redistribution list](https://learn.microsoft.com/en-us/visualstudio/releases/2022/redistribution#visual-c-runtime-files)
- [Visual C++ deployment and servicing](https://learn.microsoft.com/en-us/cpp/windows/deployment-in-visual-cpp)
- [MSVC binary compatibility](https://learn.microsoft.com/en-us/cpp/porting/binary-compat-2015-2017)
- [Universal CRT deployment](https://learn.microsoft.com/en-us/cpp/windows/universal-crt-deployment)
