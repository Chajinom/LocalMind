#!/bin/zsh
set -u

# Runs the Reto B SwiftPM agent benchmark against a local llama-server binary.
# Usage:
#   ./benchmarks/scripts/run_reto_b_pilot.sh KEY WORKSPACE MODEL_PATH
#
# Useful environment overrides:
#   PILOT_BIN                  llama-server binary to launch
#   PILOT_SERVER_CONTEXT       server context size (default 32768)
#   PILOT_HARNESS_CONTEXT      harness context budget (default = server context)
#   PILOT_THINKING=1           enable model thinking mode
#   PILOT_MAX_ITERATIONS=45    agent iteration cap
#   PILOT_MIN_P=0              recommended for MiniCPM5
#   PILOT_OUT_ROOT             output directory for logs/reports

KEY="${1:?usage: run_reto_b_pilot.sh KEY WORKSPACE MODEL_PATH}"
WORKSPACE="${2:?missing benchmark workspace}"
MODEL_PATH="${3:?missing GGUF model path}"

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CORE="${LOCALMIND_CORE:-$REPO_ROOT/Packages/LocalMindCore}"
OUT_ROOT="${PILOT_OUT_ROOT:-$REPO_ROOT/benchmarks/results/live}"
mkdir -p "$OUT_ROOT"

if [ -z "${PILOT_BIN:-}" ]; then
  if [ -x "/Applications/LocalMind.app/Contents/Resources/engine/bin/llama-server-next" ]; then
    BIN="/Applications/LocalMind.app/Contents/Resources/engine/bin/llama-server-next"
  elif [ -x "/Applications/LocalMind.app/Contents/Resources/engine/bin/llama-server" ]; then
    BIN="/Applications/LocalMind.app/Contents/Resources/engine/bin/llama-server"
  elif [ -x "/opt/homebrew/bin/llama-server" ]; then
    BIN="/opt/homebrew/bin/llama-server"
  else
    echo "error: no llama-server binary found; set PILOT_BIN" >&2
    exit 64
  fi
else
  BIN="$PILOT_BIN"
fi

SOCK="/tmp/lm-pilot-${KEY}.sock"
SERVER_LOG="$OUT_ROOT/pilot_${KEY}.server.log"
TEST_LOG="$OUT_ROOT/pilot_${KEY}.test.log"
REPORT_OUT="$OUT_ROOT/pilot_${KEY}.TELEMETRY_REPORT.md"
META_OUT="$OUT_ROOT/pilot_${KEY}.meta.json"
SERVER_CTX="${PILOT_SERVER_CONTEXT:-32768}"
HARNESS_CTX="${PILOT_HARNESS_CONTEXT:-$SERVER_CTX}"

SAMPLING_ARGS=()
if [ -n "${PILOT_MIN_P:-}" ]; then SAMPLING_ARGS+=(--min-p "$PILOT_MIN_P"); fi
if [ -n "${PILOT_TOP_P:-}" ]; then SAMPLING_ARGS+=(--top-p "$PILOT_TOP_P"); fi
if [ -n "${PILOT_TOP_K:-}" ]; then SAMPLING_ARGS+=(--top-k "$PILOT_TOP_K"); fi
if [ -n "${PILOT_PRESENCE_PENALTY:-}" ]; then SAMPLING_ARGS+=(--presence-penalty "$PILOT_PRESENCE_PENALTY"); fi

rm -f "$SOCK"
: > "$SERVER_LOG"
: > "$TEST_LOG"

"$BIN" \
  -m "$MODEL_PATH" \
  --host "$SOCK" --port 0 --jinja \
  -fa on -fit on -np 1 --no-warmup \
  -c "$SERVER_CTX" -ctk q8_0 -ctv q8_0 -kvu "${SAMPLING_ARGS[@]}" \
  > "$SERVER_LOG" 2>&1 &
SERVER_PID=$!

cleanup() {
  if kill -0 "$SERVER_PID" 2>/dev/null; then
    kill "$SERVER_PID" 2>/dev/null || true
    for i in {1..30}; do
      kill -0 "$SERVER_PID" 2>/dev/null || break
      sleep 0.2
    done
    kill -9 "$SERVER_PID" 2>/dev/null || true
  fi
  rm -f "$SOCK"
}
trap cleanup EXIT INT TERM

ready=0
for i in {1..300}; do
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "server died before becoming ready" | tee -a "$TEST_LOG"
    exit 2
  fi
  if [ -S "$SOCK" ]; then
    code=$(curl -sS --unix-socket "$SOCK" -o /dev/null -w '%{http_code}' http://localhost/health 2>/dev/null || true)
    if [ "$code" = "200" ]; then ready=1; break; fi
  fi
  sleep 0.4
done
if [ "$ready" != "1" ]; then
  echo "server did not become ready" | tee -a "$TEST_LOG"
  exit 3
fi

START=$(date +%s)
(
  cd "$CORE" && \
  LOCALMIND_PILOT_SWIFT=1 \
  LOCALMIND_PILOT_SOCK="$SOCK" \
  LOCALMIND_PILOT_SWIFT_WORKSPACE="$WORKSPACE" \
  LOCALMIND_PILOT_CONTEXT="$HARNESS_CTX" \
  LOCALMIND_PILOT_THINKING="${PILOT_THINKING:-0}" \
  LOCALMIND_PILOT_MAX_ITERATIONS="${PILOT_MAX_ITERATIONS:-30}" \
  swift test --filter AutopilotAndRelayTests/testLiveMiniDevinSwiftPMPilot
) > "$TEST_LOG" 2>&1
TEST_CODE=$?
END=$(date +%s)

if [ -f "$WORKSPACE/TELEMETRY_REPORT.md" ]; then
  cp "$WORKSPACE/TELEMETRY_REPORT.md" "$REPORT_OUT"
fi

python3 - "$META_OUT" "$KEY" "$WORKSPACE" "$MODEL_PATH" "$SERVER_CTX" "$HARNESS_CTX" "$START" "$END" "$TEST_CODE" "$SERVER_PID" <<'PY'
import json,sys
path,key,workspace,model,server_ctx,harness_ctx,start,end,code,pid=sys.argv[1:]
json.dump({
 'key':key,'workspace':workspace,'model_path':model,'server_context':int(server_ctx),'harness_context':int(harness_ctx),
 'start_epoch':int(start),'end_epoch':int(end),'elapsed_s':int(end)-int(start),
 'swift_test_exit':int(code),'server_pid':int(pid)
},open(path,'w'),indent=2)
PY

echo "pilot_${KEY} exit=$TEST_CODE elapsed=$((END-START))s report=$REPORT_OUT"
exit "$TEST_CODE"
