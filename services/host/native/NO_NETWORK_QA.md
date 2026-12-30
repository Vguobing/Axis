# Local inference isolation: empirical gate (synthetic only, 2026-12-30)

**Not passed. Do not enable or run any real model on the strength of these tests.**

These standalone QA files are not packaged with the Axis host. They never
load a real GGUF, issue a model prompt to a model, use the existing Ollama
service, install an app, or alter system/network settings. The only input is
an exact bounded synthetic byte sequence. Source/test artifacts are kept
separate from production routes.

## What was actually observed

| Explicit isolated route | Signed file verification | All five disposable positive receiver checks | Runtime observation | Gate |
| --- | --- | --- | --- | --- |
| `scripts/native-no-network-helper-test.sh` | ad-hoc signed, strict verification; signed XML contains only App Sandbox true | TCP IPv4/IPv6, UDP IPv4/IPv6 and Unix socket all received exactly one positive baseline | signed CLI terminated by **SIGTRAP** before fixed main-entry marker; no stdout/stderr and zero additional receiver traffic | **FAIL / no runtime proof** |
| `scripts/native-no-network-helper-test.sh --additional-seatbelt` | ad-hoc signed independent synthetic build, explicit deprecated deny-default sandbox-exec profile | all five baseline counts exactly one | wrapped process terminated by **SIGABRT** before main-entry marker; no stdout/stderr and zero additional receiver traffic | **FAIL / no runtime proof** |
| `scripts/build-native-no-network-helper-app-qa.sh` | independent AppKit bundle built, strict/deep signature and precise App Sandbox entitlement verified; two fixed synthetic signed resources | not started | bundle has not been launched or clicked | **Build/sign only; run-time QA pending** |

The absence of traffic from a process that never entered its main function
is **not** proof of network denial. We do not know the detailed internal OS
launch-failure cause. No unsigned, unconfined or weakened-policy fallback was
attempted. The two CLI routes are opt-in gates; the ordinary Node suite skips
the probe with an explicit reason instead of reporting a false pass or blocking
unrelated tests. Do not repeatedly run the known failed routes or weaken
isolation to get a green status.

## Next manual QA (requires explicit user approval)

1. Build the dedicated disposable signed candidate using
   `scripts/build-native-no-network-helper-app-qa.sh`. It outputs a private
   temporary app path and hashes; this command **does not launch anything**.
2. Only after explicit user approval, start
   `node scripts/native-no-network-helper-app-qa-receivers.mjs /private/tmp/axis-offline-app-qa.XXXXXX/AxisOfflineHelperQA.app`
   with that exact path. The harness first verifies the app signature and all
   five live local positive baselines, then prints a command that the user
   may manually run to open the QA app with exact temporary receiver params.
   It never launches the app itself. No task starts if an argument is
   absent or malformed. Wait no more than 120 seconds; type `stop` or
   Ctrl+C to cancel independently.
3. In the QA app, explicitly click **运行一次合成隔离验证** once. There is no
   automatic dispatch or repeat. Inspect runtime entitlement result, each
   local TCP4/TCP6/UDP4/UDP6/Unix outcome, and the synthetic read-only
   resource checks. Only EPERM/EACCES is accepted as network denial;
   ECONNREFUSED/timeout/no route is not proof. It stops on any failed
   probe and marks later probes not executed. If the OS refuses to open
   the app or requires permissions beyond the approved action, stop.
4. After visually confirming the complete app result, type `done` in the
   receiver harness. It checks independently that all five counts remain
   exactly one, with no additional connection or datagram. It stops at
   any extra traffic, on cancellation or timeout, and cleans only its
   disposable receiver directory. A receiver-only success without the
   app result is insufficient. Both runtime and receiver evidence are
   required. Close the dedicated QA app after this one test.

This app embeds synthetic resources, not a real model. It demonstrates an
explicit local interaction with an additional process; it has not established
DNS, arbitrary Mach/XPC proxy denial, production helper identity/IPC ACL,
a hardened release signature, immutable real-model bytes, GPU memory limits,
or actual inference. The deprecated additional Seatbelt route is not a
production design. Production preference remains a dedicated signed,
network-disabled native helper or an isolated VM without network devices.
Any real model experiment remains separately gated.

Official references:
- [Apple App Sandbox configuration](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox)
- [Apple XPC privilege isolation](https://developer.apple.com/documentation/xpc)
- [Apple virtualization network devices](https://developer.apple.com/documentation/virtualization/vzvirtualmachineconfiguration/networkdevices)
