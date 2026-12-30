# Local inference isolation: empirical gate (synthetic only, 2026-12-30)

**The standalone AppKit synthetic runtime gate passed on 2026-12-30 15:19 CST. Do not enable or run a real model on the strength of this synthetic test alone.**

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
| Original AppKit bundle (explicit manual user test) | independent bundle built, strict/deep verification, precise App Sandbox entitlement | all five receiver positive baselines passed | actual user launched and clicked; displayed **未通过：继承了代理环境**. The code had reached the proxy-presence check after the runtime entitlement check. No negative socket probes executed; receiver explicitly cancelled | **Partial runtime evidence only; no egress proof** |
| Updated AppKit bundle (process-local scrub) | rebuilt, strict/deep signature and same single App Sandbox entitlement verified; same two synthetic resource hashes | not started | build only; updated app not launched or clicked | **Build/sign only; runtime QA pending** |

The absence of traffic from a process that never entered its main function
is **not** proof of network denial. We do not know the detailed internal OS
launch-failure cause. No unsigned, unconfined or weakened-policy fallback was
attempted. The two CLI routes are opt-in gates; the ordinary Node suite skips
the probe with an explicit reason instead of reporting a false pass or blocking
unrelated tests. Do not repeatedly run the known failed routes or weaken
isolation to get a green status.


### Proxy inheritance correction (same day)

The original standalone app received a known proxy environment variable
from its launch context. We did **not** inspect or log its value, change VPN,
global proxy settings, terminal/parent environment, or user network access.
The revised app removes only a fixed list of known proxy environment names
from **its own process** at main entry, before creating NSApplication or
receiving any QA input. Each removal is checked; only absence is tested
without dereferencing/logging a value. The button-time gate rechecks all
known names and rejects a failed scrub or any reintroduced value rather than
automatically trying again. All network probes continue to use literal
local sockets, no proxy client or DNS lookup. This environmental cleanup is
defense in depth, not evidence of OS-level isolation.

The independent scripts/native-no-network-proxy-env-test.sh regression
passed with only synthetic process variables, including empty values,
late reintroduction denial, idempotence and unchanged unrelated variables.
A synthetic parent variable remained unchanged after child completion.
This test never launches the QA app, uses a network socket, or invokes a
model. The previous CLI/Seatbelt launch failures are unchanged.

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
   process-local proxy scrub status, each local TCP4/TCP6/UDP4/UDP6/Unix outcome, and the synthetic read-only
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

## Actual user-operated re-test, 15:19 CST
The revised signed AppKit app entered the runtime, confirmed its effective App Sandbox entitlement and process-local proxy-variable scrub (no system network change). The user provided UI evidence: TCP IPv4/IPv6, UDP IPv4/IPv6 and Unix proxy **each returned EPERM**; synthetic model resource was read-only and its FD write rejected; the synthetic prompt matched exact bytes. The independent receiver harness had confirmed all five positive baselines, then returned RECEIVER_ONLY_PASS and exit 0 after the visible complete result: no additional connection/datagram. **This proves the defined five-probe synthetic gate passed on the real Mac.** No inference, model download, actual model file or system/VPN change occurred. Production helper egress, indirect DNS/Mach/XPC channels, fixed artifact identity, model selection, resource containment, real inference, and integration are distinct remaining gates.
