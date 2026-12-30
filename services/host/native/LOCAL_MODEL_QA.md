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

## Fresh machine receipt coordination (replaces manual screenshot confirmation)

Two manual screenshot-only attempts did not establish the dual runtime
evidence for the actual model helper: one lacked coordinated evidence, the
other reached a premature selection click and cancelled. Neither executed a
model or established a successful external receiver confirmation. The user
subsequently supplied the official lightweight artifact; its exact
491,400,064 bytes and SHA256 were verified by the owning root agent, and a
later conservative memory observation was 4.56 GiB, above 3.96 GiB at that
instant only. The candidate still rechecks capacity.

The new independent helper reuses the existing temporary local dummy
receivers but accepts **no manual screenshot/done** as a grant. The receiver
creates its private 0700 test directory and 0600 FIFO + receipt/stderr files;
it preopens the FIFO read/write before printing the single manual
LaunchServices command, preventing ordinary FIFO reader/writer open deadlock.
The OS's documented open --stdin/--stdout/--stderr options pass inherited
descriptors; no IPC networking or new filesystem entitlement is added to the
app. The user launches it manually. It accepts only a private same-owner
single-link read-only FIFO and write-only private regular stdout, fresh
64-hex nonce and exact fixed compiled artifact. If the actual LaunchServices
descriptor transport violates these constraints, fail closed; there is no
automatic alternative input, screenshot fallback, or model dispatch.

1. Run the receiver in an interactive terminal with the *new* signed
   AxisLocalModelQA app path and optional --manual-window-5m. It starts only
   five disposable local dummy sockets, establishes positive traffic of
   one each, prints the manual open command, and waits. It never opens or
   controls the app itself. Ctrl+C or stop cancels independently.
2. User opens the app using that command and clicks **step 1**. The app
   verifies actual entitlement/known-proxy absence and five exact
   EPERM/EACCES results. It writes a compact fixed-format synthetic receipt,
   not arbitrary user text. Step 2 remains disabled. The receiver validates
   nonce, model hash, exact receipt shape/order, positive baseline and a
   zero-extra-traffic settle interval, then writes exactly one fresh grant
   into the FIFO. The app verifies the exact grant and that the writer
   remains live, then enables step 2. No screenshot coordination is needed.
3. User explicitly chooses the one fixed read-only artifact and waits for
   its own FD/size/hash/available-memory receipt. The receiver independently
   observes SELECTED; selecting another file, cancellation, insufficient
   resources or a failed receipt is terminal. User explicitly clicks step 3.
   The app records RUN before invoking the engine; it checks the live FIFO
   before selection/run and in model load/progress/decode callbacks. The
   receiver remains armed until RESULT and a final zero-extra-traffic settle.
   Successful result means actual bounded generated bytes trim to exact 42,
   positive count <=32, EOG, exact receipt sequence and no extra traffic.
   The encoded output comes only from the fixed synthetic prompt and is
   bounded; receiver prints only acceptance/count, never arbitrary output.
   No user conversation/file path/credential or model content is emitted.
4. Initial deadline is 120s or the explicitly selected 300s window. One
   separate 300s post-grant window allows selection and rechecks; RUN has
   at most the remaining time or 135s, whichever is shorter. The model
   process retains its own 120s inference-only hard wall alarm. Receiver
   error, invalid/missing receipt, extra traffic, EOF, cancel, or timeout
   closes the FIFO writer first, cleans only its own private fixture, and
   refuses success. This protocol prevents accidental premature selection/
   stale session grants; it does not claim tamper resistance from a malicious
   process with the same user privileges.

Synthetic validation: the private FIFO/file descriptor test passed exact
nonce+digest grant, wrong nonce, extra control data and writer closure
checks. The independent JavaScript state-machine suite passed three
tests covering correct ordered receipt/grant/result, wrong nonce/digest,
wrong probe result/resource bound, duplicate grant, premature/out-of-order
actions, terminal cancellation and wrong/truncated/non-generated answer.
Both compile-time resource policies passed. The revised signed app built
and was verified without launching; **actual LaunchServices inheritance,
selection, and inference remain unverified until the explicit next test.**

### Actual inherited-FD session and separate container smoke

The next actual manually launched model-helper session ended approximately
30 seconds later with the receiver's fixed
RECEIVER_RECEIPT_FAILED (malformed, unexpected or unverified runtime evidence).
No grant, selected, or run receipt was observed. The owning root agent did
not advance and no model ran. The temporary receiver directory was cleaned,
so the precise transport/metadata/stderr/protocol cause cannot be inferred.
The FD receiver now reports a fixed failure stage, protocol state and stdout/
stderr byte counts only. It still rejects any unexpected output/metadata and
does not log raw receipt or stderr contents.

A separate **synthetic-only** candidate is available via
scripts/build-native-offline-container-receipt-qa.sh. It contains no libllama,
model, model picker or inference path. Its unique signed bundle has only
App Sandbox. On one manually approved launch and click, it checks its actual
runtime sandbox, own process proxy cleanup and five local negative probes.
It creates exactly its **own** sandbox Data/axis-qa-receipts-v1/<fresh nonce>
private directory with no-follow descriptor operations and atomic bounded
0600 synthetic files. The receiver uses the verified bundle ID and fresh
nonce to resolve only that precise directory; it does not enumerate other
containers or read user content. It checks owner, type, canonical path,
permissions, link count, bounded ASCII and exact state/nonce. Before sending
one grant, all five dummy positive baselines must still be exactly one with
zero additional traffic. The app verifies grant and short fresh heartbeat,
then atomically writes synthetic ACK. The receiver's final settle window
confirms the ACK and no extra traffic. Stop/timeout/access denial/TCC
denial is failure, never a bypass or screenshot fallback. Cleanup removes
only known synthetic files and the empty nonce directory, not any container.

For the next explicitly approved **smoke only** test, invoke the existing
manual receiver with the exact newly signed AxisOfflineReceiptQA temporary
bundle path and optional --manual-window-5m. It prints one manual open
command; the user clicks only **运行一次合成验证**. No file selection and no
model prompt. Expected final receiver result is RECEIVER_CONTAINER_SMOKE_PASS
with the explicit NO MODEL marker. The existing model-helper candidate is
unchanged and remains blocked until an actual receipt transport is proved;
do not run it to test this separate synthetic channel.

The C disposable-directory synthetic test passed fresh session exclusivity,
atomic receipt, exact grant, absent/wrong heartbeat and symlink refusal.
The Node tests (container + existing receipt state machine) passed 5/5.
The minimal synthetic AppKit candidate compiled and passed strict/deep
signature and exact entitlement checks, without launching it or accessing
the actual sandbox container. This is **not** runtime proof; the next manual
smoke establishes whether the intended container receipt path is actually
accessible under system policy.

### Actual container smoke passed; model-specific integration candidate

The owning root agent observed the actual separately signed, manually
launched **synthetic-only** container smoke receiver exit 0 with exact lines:

- RECEIVER_CONTAINER_GRANT_PASS: five exact denials and zero extra local traffic, fresh synthetic grant
- RECEIVER_CONTAINER_SMOKE_PASS: isolated synthetic receipt/grant/ack, zero extra traffic; NO MODEL

This proves the selected app-container mechanism under the tested smoke
conditions, not an inference result or automatic proof for a different
binary. The new, separately built light-model candidate uses the same
private nonce-scoped app-owned container mechanism with a distinct signed
container-model-v1 marker, fixed-light profile, exact hash-bound protocol,
one-shot numbered receipts and short heartbeat. It never automatically
falls back to the failed FD transport.

The receiver first independently validates five actual denial receipts and
positive baseline/zero-extra local traffic, then sends GRANT (step 2 stays
disabled until this). Following the user's explicit single-file selection,
same-FD SHA256/size and resource checks, the app emits SELECTED and waits for
receiver READY (step 3 stays disabled). Following the user's explicit click
to run once it emits RUN and waits for receiver RUN_GRANT; only then can
the backend initialize. These are three distinct single-use control files,
not three user interactions. The receiver remains alive through the helper's
120-second run with its own 135-second bounded result window, active dummy
socket monitoring and short fresh heartbeat during selection/run; app
refuses stale/missing/mismatched heartbeat or failed state, including in
CPU progress/decode callbacks. Unexpected traffic, errors, missing result,
expired state, or TCC access refusal fail closed. Receipt result contains
only the validated exact synthetic 42, actual positive bounded generated
token count and EOG; arbitrary generated text does not enter this channel.

Run the existing manual receiver with the **new** signed lightweight
container-model candidate path and optional --manual-window-5m. The
receiver creates the disposable local listeners and prints one manual
launch command, no FD redirection. Click step 1 and await automated GRANT;
choose the user-approved exact fixed local lightweight file in step 2;
click step 3 only after automated READY, actual selection evidence and resource
check. The receiver then validates RUN and sends its one-use grant. No
screenshots or manual done are accepted as machine proof. Cleanup only
removes known synthetic artifacts in the nonce directory, without deleting
the container itself or altering global settings.

The C temporary-directory channel regression passed all three grants,
wrong nonce/name, missing heartbeat and same-owner private/no-follow
checks; the Node protocol/container suite passed 6/6, including out-of-order
selection/run/result, second grants, and rejection of noncanonical result.
Both fixed-profile policy tests passed. New candidate compiled and passed
strict/deep signature verification with the exact two entitlements. It has
**not** been launched or loaded a model on this turn. Await actual runtime
sandbox/receiver proof, explicit file choice, live resource and actual
one-shot inference result before claiming any model completion.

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

### 16:12 actual first lightweight-model run (failed exact-answer acceptance)
Actual signed candidate, separately verified: five local OS denials and receiver grant; exact model size/hash, resource threshold and READY; user explicitly clicked run once, receiver RUN_GRANT. The app returned `output_not_exact` only after `axis_run_local_model_fd` returned successfully and receiver remained live; receiver exit 1. This is evidence of actual model generation, not the exact complete 42/EOG result. No arbitrary generated text was exported. No automatic retries or model substitution. The authorized synthetic run did not access the project, real Axis journal or cloud APIs. Diagnose formatting/answer behavior before a further explicit run.

### Follow-up source correction (no second actual run)

The installed libllama 1.0.0 formatter is a heuristic C convenience
interface, not a Jinja evaluator. Qwen's official
[no-tools ChatML example](https://qwen.readthedocs.io/en/v2.5/run_locally/llama.cpp.html#interactive-mode)
and [control-token explanation](https://qwen.readthedocs.io/en/v2.5/getting_started/concepts.html#control-tokens-chat-template)
specify the default system role before the user and generation turn. The
[official upstream formatter implementation](https://github.com/ggml-org/llama.cpp/blob/master/src/llama-chat.cpp)
only emits messages explicitly supplied in the ChatML branch. The
[fixed official GGUF card](https://huggingface.co/Qwen/Qwen2.5-Coder-0.5B-Instruct-GGUF)
also recommends that default system content.

The independent `scripts/native-local-model-formatter-test.sh` confirmed
the actual installed C formatter's user-only output lacked the default
system turn, whereas two explicit messages produced the exact documented
no-tools structure. It invokes only the public literal formatter (no
model file, backend initialization or inference). The corrected candidate
supplies the default system message and, before tokenization, requires
the full formatted input to match that public literal exactly. Existing
special-token parsing, no additional synthetic BOS, greedy sampler,
resource bounds, artifact identity, original arithmetic prompt, strict
42 and EOG checks are unchanged. This is a verified template discrepancy,
**not proof that it caused the earlier actual output failure**; 0.5B
quantization/model capability and termination remain plausible.

For a future explicitly authorized actual one-shot run, a nonpassing
bounded generation can emit a distinct terminal DIAGNOSTIC receipt:
generated count (1–32), EOG bit, UTF-8 validity bit, and one fixed answer
class (exact42, other_integer, contains42, other, empty, invalid_utf8).
No source/generated text, numeric answer apart from the predefined
success marker, or arbitrary bytes are returned. The receiver requires
the exact current nonce/digest, RUN_GRANT, consistent termination,
canonical syntax, no competing FAIL, final settle and zero extra local
traffic. Diagnosis always exits nonzero; exact42 without EOG is still
failure. Malformed/success-shaped diagnostics, early/repeated/foreign
receipts and arbitrary text are rejected.

Source-only verification: installed formatter unit PASS; both fixed
resource/output policy profiles PASS; independent C private mailbox
regression PASS; Node receipt and channel suites 8/8 PASS (including
diagnostic contradictions and replay). No second model run, download,
cloud API or application UI launch occurred. A fresh runtime test requires
new explicit authorization and actual isolation/selection/run evidence.

### Actual second explicit retest
The user explicitly authorized a new single run. The corrected official ChatML candidate passed its independently observed five denial gate, exact weight/hash/size and resource check, explicit file choice/READY and RUN_GRANT. Actual terminal diagnostic: `generated_tokens=10; eog=1; utf8=1; answer_class=contains42; zero extra traffic; exact answer NOT confirmed` (exit 1). This demonstrates complete local generation and termination of this particular fixed synthetic question under observed constraints; it does not pass the exact answer test, prove arbitrary outputs are correct, or activate a production engine. No arbitrary text was emitted into the receipt or Axis journal. Do not automatically retry, weaken the test or infer the text. Technical execution evidence and model-output quality must be tracked separately.
