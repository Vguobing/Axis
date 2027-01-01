#!/usr/bin/env bash
# SDK compile/link real receiver and actual guard rejection. No app launch,
# signature, model, real ledger, user DB, or OS-container path is touched.
set -euo pipefail
cd "$(dirname "$0")/.."
qa=$(mktemp -d /tmp/axis-real-receiver-test.XXXXXX);trap 'rm -rf "$qa"' EXIT
base=services/host/native
flags=(-Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations -mmacosx-version-min=12.0)
xcrun clang "${flags[@]}" -fobjc-arc -D AXIS_REAL_RECEIVER_NO_MAIN=1 -c "$base/local_chat_real_receiver.m" -o "$qa/receiver.o"
xcrun clang "${flags[@]}" -c "$base/local_chat_contract.c" -o "$qa/contract.o"
xcrun clang "${flags[@]}" -D AXIS_LOCAL_MODEL_PROFILE_LIGHT=1 -c tests/native-local-chat-real-receiver-deny-test.c -o "$qa/test.o"
arch=$(uname -m); xcrun swiftc -warnings-as-errors -parse-as-library -target "$arch-apple-macos12.0" -module-cache-path "$qa/cache" "$base/AxisLocalChatXPCManifest.swift" "$base/AxisLocalChatRealReceiverLedger.swift" "$qa/receiver.o" "$qa/contract.o" "$qa/test.o" -framework Foundation -framework Security -framework CoreFoundation -o "$qa/test"
"$qa/test"
# The schema/transaction implementation is derived without relabeling from
# the independently tested native synthetic authority. Confirm exact reviewed
# schema parity and failure rollback in an isolated in-memory database only.
python3 - "$base/AxisLocalChatRealReceiverLedger.swift" "$base/AxisLocalChatReceiverLedger.swift" <<'PY'
import re,sqlite3,sys,pathlib
schema=lambda p: re.findall(r'^    "(CREATE TABLE.*)"[, ]*$',pathlib.Path(p).read_text(),re.M)
a,b=map(schema,sys.argv[1:]);assert len(a)==5 and a==b
c=sqlite3.connect(':memory:');c.execute('PRAGMA foreign_keys=ON');c.executescript(';'.join(a))
c.execute("INSERT INTO requests VALUES('x','approval','instance','binding','input','approve','nonce','dispatch_committed','burned')");c.execute("INSERT INTO messages(request,role,body) VALUES('x','user','isolated schema check')");c.execute("INSERT INTO events(request,kind,source) VALUES('x','dispatch_committed','schema-test-only')");c.commit()
try:
    c.execute('BEGIN IMMEDIATE');c.execute("UPDATE requests SET state='completed' WHERE request='x'");c.execute("INSERT INTO messages(request,role,body) VALUES('x','assistant','not a model result')");c.execute("INSERT INTO events(request,kind,source) VALUES('x','dispatch_committed','schema-test-only')")
    raise AssertionError('duplicate event accepted')
except sqlite3.IntegrityError: c.rollback()
assert c.execute('SELECT state FROM requests').fetchone()==('dispatch_committed',)
assert c.execute("SELECT count(*) FROM messages WHERE role='assistant'").fetchone()==(0,)
assert c.execute('SELECT count(*) FROM receipts').fetchone()==(0,)
print('PASS exact reviewed real/synthetic schema parity; isolated in-memory duplicate-event transaction rollback (not real ledger execution)')
PY
