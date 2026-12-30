# Native inference receipt boundary (disposable fixture only)

## Observed runtime versus product status

The separately signed, manually launched fixed lightweight QA candidate was
actually tested twice. First run: receiver established five independent
local socket denials, verified the fixed artifact/hash and resource gate,
then a single explicitly approved dispatch; terminal `output_not_exact`.
Second run after a corrected official ChatML system prefix: positive dummy
baselines and five local socket denials, same pinned 491400064-byte
lightweight artifact, available 5766660096 bytes vs required 4249496448,
explicit RUN_GRANT. Receiver exit 1:
`RECEIVER_CONTAINER_MODEL_DIAGNOSTIC_FAIL: generated_tokens=10; eog=1; utf8=1; answer_class=contains42; zero extra traffic; exact answer NOT confirmed`.
This supports successful **technical generation and EOG** for the separate
helper, but strict answer quality failed. No arbitrary text was exported.
No additional real execution is authorized or attempted by this fixture.
Zero extra observed receiver traffic and the five sandbox probes are
specific runtime evidence, not a general claim of egress-proof security.

The existing execution ledger allows only a fixed 7B logical model and
completion requires an output digest. Its existing v4 publication fixture
requires exact content. A diagnostic from the 0.5B helper must never be
passed off as 7B, used as an output digest, fake content, or a production
workspace answer. A native protocol can preserve two different dimensions:

* Technical: prepared / dispatch_committed / completed / not_dispatched /
  unknown, separate from answer quality. A complete terminal receipt may
  describe a normal end-of-generation or a bounded token-limit result.
* Quality: not_evaluated / pass / fail. The fixed exact 42 + valid EOG
  remains the only pass. Diagnostic counts, UTF-8 flag and answer class
  are finite metadata, not an assistant message.

## Isolation and lifecycle

`native_inference_receipt_fixture.mjs` owns its own private temporary
SQLite file; there is no caller path/DB parameter, no provider, actual
model or launcher, real project, user data, network or HTTP route. Its
separate test-only schema version 5 is outside the production AxisStore
version allowlist. It does not create or modify existing workspace
messages or use the v4 fixture marker.

The synthetic in-process owner approves the exact journal, actor,
project, session, engine (`llama-cpp-local`), lightweight logical model
ID (`qwen2.5-coder:0.5b-instruct-q4_k_m`), hash, bytes, fixed prompt
digest, request and unique approval. Unclaimed requests are cancellable
with known non-dispatch. A committed claim returns one fresh in-memory
opaque capability only after SQLite commit. A trusted **synthetic**
receiver supplies canonical protocol lines and synthetic baseline counts.
The actual native container receiver protocol parser gates PROBE,
SELECTED, RUN and final RESULT/DIAGNOSTIC in order; no new claim is
issued on replay. The metadata receipt and audit event are committed
in one SQLite transaction. Failed final event insertion rolls back the
completion; a separate best-effort durable unknown replaces the claim,
not completion. Cancellation/revocation or a close/reopen boundary after
claim becomes unknown rather than stopped; old capability invalid.
Unclaimed preparations are fenced as not-dispatched on reopen.
Late results cannot resurrect terminal receipts. This is a file-backed
SQLite close/reopen test with an in-process epoch, not a demonstrated
process-crash recovery or multi-process locking implementation.

Every receipt is explicitly `synthetic_native_receipt_fixture` and
`published:false`, including exact QA success. There is no arbitrary
answer content, actual receipt import, import by user-facing API, or
same-user tamper-resistance assertion. Baseline counts supplied by a
fixture are **not** evidence of a real sandbox, receiver, or model.

## Production connection gates still missing

1. Add an explicit versioned production model registry/ledger migration
   with correct 0.5B ID and pinned artifact; do not rewrite historic 7B
   entries or use model names as authority. Require backup/migration
   review, client compatibility and revocation/anti-rollback policy.
2. Implement a trusted native launcher that binds verified bundled
   code identity, exact private helper protocol revision, fresh nonce,
   current authoritative request+approval+scope, exact prompt digest,
   model identity, and the actual machine runtime's sandbox/receiver
   proof. The fixture deliberately has no such launcher. No app launch
   from a network request or arbitrary user path, no fallback/auto retry.
3. Durable dispatch claim, then synchronous one-use dispatch start;
   distinguish claim from observed run and confirmed receipt. Persist
   enough trusted metadata to recover unknown without re-execution;
   implement process lifecycle fencing and timeout/abort semantics.
4. A real general-purpose inference result requires a separate approved
   output consent/publication protocol and source provenance. Revalidate
   exact current scope before a single SQLite transaction commits any
   actual answer and event. Fixed QA synthetic answers/diagnostics may
   never populate a user's conversation as real output.
5. Real product gate: explicit owner-authorized actual end-to-end
   app/helper run, true receiver/runtime proof, exact artifact and
   scope, bounded prompt/output, failure/quality handling, rollback,
   revocation, restart and independent review. No completion/quality
   claim from source-only fixture tests.

## Verification

`node --test tests/native_inference_receipt_fixture.test.mjs tests/native-offline-container-receipt.test.mjs tests/inference_execution_ledger.test.mjs tests/inference_publication_workspace_fixture.test.mjs`
passed 33/33 (7 new receipt tests plus existing tests). Tested exact
light artifact, quality-failure/technical-completion distinction and
fixed QA success with no publication, wrong scope and owner, duplicate
request/approval, revoke/cancel, close/reopen and late results,
invalid/malformed/extra-traffic/foreign evidence, token-limit and UTF-8
quality failure, contradiction, atomic terminal event rollback.
