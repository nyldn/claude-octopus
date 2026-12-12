# shellcheck shell=bash
# Queue independent cases, each with a snapshot of the current fixture home.
# The Python launcher owns the entire job group and scratch directory.
parity_limit=$(nproc 2>/dev/null || sysctl -n hw.logicalcpu 2>/dev/null || printf '2\n')
case "$parity_limit" in
    ''|*[!0-9]*|0*) parity_limit=2 ;;
    *) [[ ${#parity_limit} -le 2 ]] || parity_limit=6 ;;
esac
(( parity_limit <= 6 )) || parity_limit=6
parity_started=0
parity_replayed=0
parity_names=()
parity_pids=()
parity_results="$TEST_TMP_DIR/results"
mkdir -p "$parity_results"

# Under run.py supervision, the watchdog owns removing the scratch directory
# only after stop_run confirms all session workers have exited.
if [[ -n "${_PARITY_SUPERVISED_ROOT:-}" ]]; then
    # shellcheck disable=SC2329
    cleanup_test_environment() { :; }
fi

# If fixture setup fails after dispatch, keep the group leader alive until
# the outstanding jobs finish. The launcher handles interrupted runs.
trap 'wait; cleanup_test_environment' EXIT

parity_replay() {
    local index="$parity_replayed" message
    test_case "${parity_names[index]}"
    if wait "${parity_pids[index]}"; then
        test_pass
    else
        message=$(<"$parity_results/$index/message")
        test_fail "${message:-case command failed without a diagnostic}"
    fi
    parity_replayed=$((parity_replayed + 1))
}

parity_run_case() {
    local name="$2"
    # Dynamically scoped for the case's fleet and probe helpers.
    # shellcheck disable=SC2034
    local FAKE_HOME="$1"
    shift 2
    printf '[%s] ▶ %s\n' "$PARITY_GROUP" "$name" >&2
    "$@"
}

parity_case() {
    local name="$1" index="$parity_started" directory
    shift
    directory="$parity_results/$index"
    mkdir -p "$directory/home"
    cp -R "$FIXTURE_HOME/." "$directory/home"
    # jobs -pr only counts live workers. A slow case can finish after later
    # cases without holding up dispatch or changing the stdout order.
    while (( $(jobs -pr | wc -l) >= parity_limit )); do
        sleep 0.1
    done
    parity_run_case "$directory/home" "$name" "$@" > "$directory/message" &
    parity_pids[index]=$!
    parity_names[index]="$name"
    parity_started=$((parity_started + 1))
}

parity_finish() {
    while (( parity_replayed < parity_started )); do
        parity_replay
    done
}
