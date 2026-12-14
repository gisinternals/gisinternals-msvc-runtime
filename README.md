# GISInternals MSVC Runtime

Select, verify and stage the Microsoft Visual C++ runtime for Windows x86 and x64 applications that use GISInternals packages.

**Status** — Design proposal for `gisinternals/gisinternals-msvc-runtime`. The first milestone is a verified runtime manifest for each target. No binary package has been published.

## How the pieces fit together

A library package such as `gisinternals-zlib` records its target, toolset, CRT linkage and runtime requirements. The application packager combines these requirements across all shipped executables, DLLs and plugins. Build tools on the CI runner have their own requirements.

This repository provides one set of selection rules for every consumer. The proposed dependency ID is `GISInternals.Runtime.VC14`. A release identifies the recipe version separately from the exact Microsoft runtime version and file hashes.

MapConform is the first planned consumer. Its installer project owns the decision to use an installed Redistributable or stage an app-local runtime. Its test project verifies MapServer and runs the OGC tests.

## Windows targets

| Target | PE machine | Reference build | Manifest |
| --- | --- | --- | --- |
| `win-x86` | I386 | Release, MSVC v143, `/MD` | `manifests/vc14/win-x86.json` |
| `win-x64` | AMD64 | Release, MSVC v143, `/MD` | `manifests/vc14/win-x64.json` |

Select the target from the application process architecture. A 32-bit process on 64-bit Windows needs the x86 runtime. Keep the two staging directories separate.

## Proposed repository layout

| Path | Responsibility |
| --- | --- |
| `profiles/` | Record the exact compiler, linker and Windows SDK versions used for verification. |
| `manifests/vc14/` | Pin the Microsoft source, runtime version, target and approved files with versions and SHA-256 hashes. |
| `scripts/` | Discover eligible inputs, verify a locked manifest and stage files in a clean directory. |
| `tests/` | Build and run small native probes and exercise failure cases. |
| `.github/workflows/verify.yml` | Run both targets using the same scripts available to local builds and PaqBerth. |

## First release checklist

- [ ] Identify the newest MSVC toolset used by any shipped module. Check that the selected runtime meets that requirement.
- [ ] Read release DLLs from an approved Microsoft distribution. Check provenance, architecture, version and digest. Reject debug files. Include OpenMP only when required.
- [ ] Run an x86 and an x64 probe. Record the full path and version of each loaded runtime module.
- [ ] For app-local deployment, place the selected DLLs beside the executable. Verify the loaded paths even on machines with a newer system runtime. Fail verification if a required local file is missing, altered or built for the other architecture.
- [ ] Publish the recipe, manifests, checksums and test results. Consumers pin the recipe revision and target manifest digest.

## Redistribution and servicing

Keep Microsoft binaries out of source control and public CI artifacts. Before shipping any Microsoft file, verify redistribution rights for the exact license, file and delivery channel. Permission to ship files with an application does not establish permission to publish a standalone runtime feed.

Windows supplies the Universal CRT on supported modern systems. Leave `msvcrt.dll` and the system UCRT untouched. Developers obtain MSVC headers and libraries from their build tools and Windows SDK.

For each app-local release, the application publisher tracks Microsoft security fixes, updates the manifest, reruns the tests and ships the updated runtime with the application.

## Microsoft references

- [Visual Studio 2022 redistribution list](https://learn.microsoft.com/en-us/visualstudio/releases/2022/redistribution#visual-c-runtime-files)
- [Visual C++ deployment and servicing](https://learn.microsoft.com/en-us/cpp/windows/deployment-in-visual-cpp)
- [MSVC binary compatibility](https://learn.microsoft.com/en-us/cpp/porting/binary-compat-2015-2017)
- [Universal CRT deployment](https://learn.microsoft.com/en-us/cpp/windows/universal-crt-deployment)
