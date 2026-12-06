#!/usr/bin/env bash
# Kurztest Secret-Zeilen (lokal: bash git-hooks/selftest-secret-lines.sh)
set -u
HOOK_DIR="$(cd "$(dirname "$0")" && pwd)"
export HOOK_DIR
# shellcheck source=scan-lib.sh
. "${HOOK_DIR}/scan-lib.sh"
HOOK_LABEL=selftest
shopt -s nocasematch
load_scan_patterns
fail=0
must_ok() {
  _check_secret_assignment_in_line "$1" "$2" 1 || { echo "expected OK: $2" >&2; fail=1; }
}
must_ok phototag/admin_auth.py 'UPDATE admin_users SET totp_secret=?, x=1'
must_ok tests/t.py 'r = f(x, password=PW)'
must_ok ui.js 'return { password: field(form, "x").value };'
must_ok ui.js 'todo.push("aktuelles Passwort = das vorläufige.");'
must_ok tty.py 'def prompt_password(prompt: str = "Kennwort: ") -> str:'
exit "$fail"