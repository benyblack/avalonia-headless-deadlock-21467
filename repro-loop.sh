#!/usr/bin/env bash
# Linux/macOS counterpart of repro-loop.ps1.
# Loops the headless suite under low-core CPU contention until the dispatcher
# deadlock (#21467) reproduces, capturing a hang dump.
#
#   ./repro-loop.sh            # 2 cores, 200 iterations
#   CORES=1 ./repro-loop.sh    # harsher contention
set -uo pipefail
cd "$(dirname "$0")"

CORES="${CORES:-2}"
ITERATIONS="${ITERATIONS:-200}"
HANG_TIMEOUT="${HANG_TIMEOUT:-120s}"
CONFIG="${CONFIG:-Release}"

export DOTNET_CLI_USE_MSBUILD_SERVER=0
export DOTNET_PROCESSOR_COUNT="$CORES"
export DOTNET_gcServer=0

# Pin to the first $CORES logical CPUs if taskset is available; children inherit.
PIN=()
if command -v taskset >/dev/null 2>&1; then
  last=$((CORES - 1))
  PIN=(taskset -c "0-${last}")
  echo "Pinning to CPUs 0-${last} via taskset."
else
  echo "taskset not found; relying on DOTNET_PROCESSOR_COUNT=$CORES only."
fi

echo "Building once ($CONFIG)..."
dotnet build -c "$CONFIG" -nodeReuse:false || exit 1

for ((i = 1; i <= ITERATIONS; i++)); do
  echo "===== iteration ${i}/${ITERATIONS} ====="
  out="TestResults/iter-${i}"
  "${PIN[@]}" dotnet test -c "$CONFIG" --no-build -nodeReuse:false \
    --blame-hang-timeout "$HANG_TIMEOUT" --blame-hang-dump-type full \
    --results-directory "$out"
  code=$?
  if [ "$code" -ne 0 ]; then
    echo "!!! Non-zero exit ($code) at iteration $i. If this is the hang, a full dump is under: $out"
    echo "    Look for: one thread in Dispatcher.PushFrame on the HeadlessUnitTestSession"
    echo "    worker, and an xUnit thread blocked in Task.GetResult -> SpinThenBlockingWait."
    exit "$code"
  fi
done

echo "Completed $ITERATIONS iterations with no hang. Try CORES=1 or raise REPRO_CASES/REPRO_AWAITS."
