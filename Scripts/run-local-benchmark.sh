#!/bin/zsh
# Internal dev-only local ASR benchmark runner.
# Runs the full model/cleanup/dictionary/cross-check matrix via a Frazia Dev build
# and opens the generated HTML report (never included in production releases).
set -euo pipefail
ROOT="${0:A:h:h}"

resolve_app_bin() {
  if [[ -n "${FRAZIA_DEV_BIN:-}" ]]; then
    print -r -- "$FRAZIA_DEV_BIN"
    return
  fi

  local primary="$ROOT/build/Frazia Dev.app/Contents/MacOS/Frazia"
  local bench="$ROOT/build/Frazia Dev Bench.app/Contents/MacOS/Frazia"

  if [[ -x "$bench" && -x "$primary" ]]; then
    if [[ "$bench" -nt "$primary" ]]; then
      print -r -- "$bench"
    else
      print -r -- "$primary"
    fi
  elif [[ -x "$bench" ]]; then
    print -r -- "$bench"
  else
    print -r -- "$primary"
  fi
}

APP_BIN="$(resolve_app_bin)"

if [[ ! -x "$APP_BIN" ]]; then
  print -u2 "Missing dev build at $APP_BIN. Run ./build.sh first."
  exit 1
fi

if [[ $# -lt 1 ]]; then
  print -u2 "Usage: $0 <audio-file-or-dir> [extra --benchmark-matrix flags...]"
  print -u2 "Example:"
  print -u2 "  $0 ~/Desktop/test1.m4a --reference ~/Desktop/test1.txt --custom-words ~/Desktop/words.txt --compare-words --languages ru,auto --cross-check --compare-whisper-chunking"
  exit 2
fi

INPUT="$1"
shift
OUT_DIR="${FRAZIA_BENCH_OUT:-$HOME/Library/Application Support/VoiceHelper-Dev/Benchmarks/$(date +%Y%m%d-%H%M%S)}"

"$APP_BIN" \
  --benchmark-matrix "$INPUT" \
  --output "$OUT_DIR" \
  "$@"

if [[ -f "$OUT_DIR/report.html" ]]; then
  print "Report written to: $OUT_DIR/report.html"
  if [[ "${FRAZIA_BENCH_OPEN:-1}" != "0" ]]; then
    open "$OUT_DIR/report.html"
  fi
fi
