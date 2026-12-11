#!/bin/bash
# Protocol-level smoke test. No GUI needed beyond a logged-in session.
set -uo pipefail
BIN="${1:?path to skyfree}"
fail=0

init() {
    printf '%s\n' '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}'
    printf '%s\n' '{"jsonrpc":"2.0","method":"notifications/initialized"}'
}

echo "== version"; "$BIN" --version || fail=1
echo "== doctor"; "$BIN" --doctor >/dev/null 2>&1; rc=$?
if [ $rc -eq 2 ]; then echo "   accessibility missing (expected before the grant)"; fi

echo "== initialize"
out=$(init | "$BIN" 2>/dev/null | head -1)
echo "$out" | grep -q '"name": "skyfree"\|"name":"skyfree"' && echo "   ok" || { echo "   FAIL"; fail=1; }

echo "== tools/list"
count=$( { init; printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}'; } \
    | "$BIN" 2>/dev/null | grep -o '"name":"[a-z_]*"' | wc -l | tr -d ' ')
echo "   tools=$count"
[ "${count:-0}" -ge 12 ] && echo "   ok" || { echo "   FAIL (expected 12+)"; fail=1; }

echo "== unknown tool returns an error"
err=$( { init; printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"nope","arguments":{}}}'; } \
    | "$BIN" 2>/dev/null | tail -1)
echo "$err" | grep -q 'unknown tool' && echo "   ok" || { echo "   FAIL: $err"; fail=1; }

echo "== parse error is reported"
err=$(printf '%s\n' 'not json' | "$BIN" 2>/dev/null | head -1)
echo "$err" | grep -q 'parse error' && echo "   ok" || { echo "   FAIL"; fail=1; }

echo "== list_apps"
out=$( { init; printf '%s\n' '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_apps","arguments":{}}}'; } \
    | "$BIN" 2>/dev/null | tail -1)
echo "$out" | grep -q 'pid=' && echo "   ok" || { echo "   FAIL"; fail=1; }

if [ $fail -eq 0 ]; then echo; echo "smoke: PASS"; else echo; echo "smoke: FAIL"; fi
exit $fail
