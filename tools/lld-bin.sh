#!/bin/sh
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ -n "$LLVM24_ROOT" ] && [ -x "$LLVM24_ROOT/lib/llvm-24/bin/ld64.lld" ]; then
  export LD_LIBRARY_PATH="$LLVM24_ROOT/lib/x86_64-linux-gnu:$LLVM24_ROOT/lib/llvm-24/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  exec "$LLVM24_ROOT/lib/llvm-24/bin/ld64.lld" "$@"
fi
export LD_LIBRARY_PATH="$ROOT/tools/lldroot/usr/lib/x86_64-linux-gnu:$ROOT/tools/lldroot/usr/lib/llvm-24/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$ROOT/tools/lldroot/usr/lib/llvm-24/bin/ld64.lld" "$@"
