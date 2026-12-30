# First fixed local-model QA candidate (not launched, not integrated)

## Evidence and current refusal

Only the specifically authorized local Ollama library model manifest and
its referenced main model blob were examined. The installed
`qwen2.5-coder:7b` manifest SHA256 is
`dae161e27b0e90dd1856c8bb3209201fd6736d8eb66298e75ed87571486f4364`.
The declared and actual model artifact size is 4,683,074,048 bytes; the
content hash was read on a read-only non-symlink descriptor and matched
`60e05f2100071479f596b964f89f510f057ce397ea22f2833a0cfe029bfc2463`.
The GGUF magic and device/inode/size/mtime/ctime/link count remained stable
during that hash. No model weight bytes or private path are embedded here.
The existing artifact is owner-writable, not physically immutable.

Machine metadata: ARM64 16 GiB RAM; a read-only observation of memory pressure
showed 44% free and VM free+inactive approximately 3.6 GiB at that time.
That is not a hard process allocation guarantee. Today's installed 7B is the
smallest matching cached main GGUF in the authorized Ollama library inventory
(another 7B vision and 8B were larger). Do not launch a 7B generation at the
observed resource level. No smaller artifact was downloaded.

## Explicit lightweight profile (separate build)

After the user separately chose the lightweight model for this local QA,
the official current LFS pointer confirmed exact size 491,400,064 bytes and
SHA256 1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32.
The official file's last modification is upload revision
bf1da6ca8f02b444067db175f02a14e74f49c5c0 (Apache-2.0).
Official [weight commit](https://huggingface.co/Qwen/Qwen2.5-Coder-0.5B-Instruct-GGUF/commit/bf1da6ca8f02b444067db175f02a14e74f49c5c0)
and [Git LFS pointer](https://huggingface.co/Qwen/Qwen2.5-Coder-0.5B-Instruct-GGUF/raw/main/qwen2.5-coder-0.5b-instruct-q4_k_m.gguf)
provide the public metadata. The candidate's optional, explicitly selected
build flag --light-fixed bakes in **only** that exact official filename,
size and hash. The existing default 7B candidate and its identity remain
unchanged; no runtime switching, fallback or alternate prompt is introduced.
For 0.5B the same conservative weight + 1.5 GiB runtime + 2 GiB OS reserve
formula is approximately 3.96 GiB available. Resource rechecks remain
mandatory, not a guarantee or hard OS cap.

### Acquisition outcome

The user explicitly approved downloading only this public lightweight
artifact. Local direct anonymous official metadata HTTPS returned connection
refused. After separate approval of the user's **existing**, validated,
credential-free literal-loopback HTTPS proxy for this public asset only,
the single logical pinned asset GET reached the initial HTTPS service,
but its redirect was outside the predeclared exact official HTTPS/CDN host
allowlist. The downloader refused the redirect, did not fetch redirected
asset bytes, and removed its own incomplete private staging directory.
No model file was published or loaded. No retry, mirror, alternative CDN
allowlist expansion, VPN or proxy modification occurred. This is an asset
acquisition blocker, not a failure of the lightweight model profile or
evidence of isolated inference. A manually obtained official pinned weight
must still pass exact file identity, size, full SHA256, and every runtime
gate before actual use.

The lightweight candidate and default 7B policy synthetic tests both
passed; a separately signed build was produced but not launched. The
model remains absent from this QA staging and no inference has run.

## Standalone candidate

`scripts/build-native-local-model-qa.sh` compiles, links, stages and signs
only the independent temporary AppKit candidate and the installed CPU
runtime binary libraries. It does not launch a process, download weights,
copy them, invoke Ollama, or modify actual Axis, model files or permissions.
The staged executable has no mutable Homebrew dynamic-library dependency;
the exact bundled libllama, GGML, OMP, and Apple baseline CPU plugin are
individually signed, verified and hashed. No CLI/server implementation is
used. The app bundle's only entitlements are App Sandbox and explicit
user-selected single-file read-only. It has no network client/server,
broader filesystem access or inheritance entitlement.

The earlier synthetic-only AppKit two-part isolation test passed, but that
is **not** runtime proof for this separately signed and linked model helper.
This candidate must independently pass all five EPERM/EACCES literal
loopback/Unix probe checks and external zero-extra receiver traffic.
No step is automatic. The user manually clicks isolation once, confirms
the external result, explicitly chooses the *one specific existing local
weight file* in NSOpenPanel, and separately approves a single bounded
synthetic question. No security-scoped bookmark or persistent grant is kept.
A wrong file/name/size/type/symlink, failed lock, unreadable or changed
metadata, invalid digest, resource uncertainty or other failed gate is fatal.

- The resource gate estimates free+inactive pages using Mach host statistics
  and actual RAM via sysctl. It requires raw weight 4.36 GiB + runtime/context
  1.5 GiB + system reserve 2 GiB (approximately **7.86 GiB** conservative
  available); a failed/unknown estimate means no backend or load. The UI
  displays capacity before and after verification and immediately before
  backend init. If the selected file's metadata is correct but resources
  are too low, the UI closes the FD and explicitly says its full digest
  has not been reverified by the helper, rather than pretending it was.
  This is a conservative estimate, not a hard macOS memory limit.
- A fixed 60-second process alarm applies only during the optional read-only
  hash, not during UI waiting or chooser. Actual invocation has one 120-second
  per-process wall alarm and CPU resource limit, 2 threads, 512 context,
  128 batch, 32 generated tokens, 8192-byte output maximum, no tools or
  subprocesses. The alarm kills only this dedicated process. Runtime
  callbacks check memory reserve and footprint; they cannot guarantee a
  hard macOS allocation ceiling.
- The fixed content hash is checked with the same held read-only FD,
  shared non-blocking advisory lock and stable stat metadata before/after
  reading. Installed libllama exposes FILE* loading; its selected load mode
  is non-mmap / non-lazy with a CPU plugin, then full same-FD hash verified
  again before generating. This protects ordinary concurrent replacement
  and cooperative mutation; it is not a hardened immutable model snapshot
  against malicious same-user writes. The file is never chmod'd or copied.
- Real output must be actual generated text, nonzero token count <=32, EOG
  termination and exact integer 42 (surrounding ASCII whitespace allowed)
  from the fixed synthetic prompt. A wrong or truncated answer is reported
  as generated but acceptance failed, unconfirmed or refused as appropriate.
  No auto-retry, alternate model, hidden provider or fake answer.

## Tests and remaining gates

`scripts/native-local-model-policy-test.sh` passed pure synthetic policy
checks for available-memory boundary/unknown/overestimate, file-stat identity
and exact bounded output, without libllama loading or model file access.
The candidate compiles against installed libllama 1.0.0 headers and links
against the bundled libraries; signature and exact entitlements passed.
No new app was launched, no PowerBox was exercised, and no actual inference
was run.

Only once the owner has approved this separate app's runtime isolation test,
use the existing bounded receiver instruction with its dedicated temporary
AxisLocalModelQA app path. The receiver harness starts local dummy listeners,
checks five positive baselines, prints (but never runs) the command and
waits at most 120 seconds. After its zero-extra-traffic record and the UI's
matching runtime proof, verify selected file and capacity. **Do not click the
real model execution step while capacity is below the required estimate.**
A subsequently approved run is one synthetic question only.

If a smaller alternative is wanted later, Qwen's official
[Qwen2.5-Coder-0.5B-Instruct Q4_K_M GGUF](https://huggingface.co/Qwen/Qwen2.5-Coder-0.5B-Instruct-GGUF/blob/main/qwen2.5-coder-0.5b-instruct-q4_k_m.gguf)
is 491 MB at weight commit `bf1da6ca8f02b444067db175f02a14e74f49c5c0`
and SHA256 `1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32`.
It was not present in the inspected Ollama library and is not a fallback or configured production model. A later user-approved acquisition is tracked separately from actual inference; the exact identity, isolation, and resource gates still apply.
