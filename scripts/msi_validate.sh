#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG_ROOT="${FLASHKV_LOG_ROOT:-$HOME/logs/flashkv-msi}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
RUN_DIR="$LOG_ROOT/$STAMP"
mkdir -p "$RUN_DIR"
LOG_FILE="$RUN_DIR/validation.log"
RESULT_FILE="$RUN_DIR/result.txt"

finish() {
    rc=$?
    trap - EXIT
    if [[ "$rc" -eq 0 ]]; then
        printf 'PASS\n' > "$RESULT_FILE"
    else
        printf 'FAIL exit=%s\n' "$rc" > "$RESULT_FILE"
    fi
    echo "RESULT: $(cat "$RESULT_FILE")"
    echo "LOG: $LOG_FILE"
    exit "$rc"
}
trap finish EXIT

exec > >(tee "$LOG_FILE") 2>&1
cd "$ROOT"

echo "=== ASM-FlashKV local validation ==="
echo "UTC: $STAMP"
echo "REPO: $ROOT"
echo "COMMIT: $(git rev-parse HEAD)"
echo "KERNEL: $(uname -sr)"
echo "ARCH: $(uname -m)"
echo "NASM: $(nasm -v)"
echo "LD: $(ld --version | head -n 1)"
echo
echo "=== BUILD ==="
make clean all
echo
echo "=== CORRECTNESS TESTS ==="
make check
echo
echo "=== STATIC ELF INSPECTION ==="
make inspect
echo
echo "ALL VALIDATION STEPS PASSED"
