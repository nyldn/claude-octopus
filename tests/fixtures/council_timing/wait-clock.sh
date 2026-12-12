#!/usr/bin/env bash
# Loaded only by waiter invocations using a logical polling clock. Each sleep
# still advances by the exact delay selected by the production wait loop.
# Bash stops updating SECONDS from wall time after it is unset.
unset SECONDS
SECONDS=0

sleep() {
    COUNCIL_WAIT_POLL_COUNT=$((${COUNCIL_WAIT_POLL_COUNT:-0} + 1))
    (( COUNCIL_WAIT_POLL_COUNT <= 100 )) || exit 94
    if [[ -n "${COUNCIL_WAIT_POLL_ACTION:-}" ]]; then
        "$COUNCIL_WAIT_POLL_ACTION" "$COUNCIL_WAIT_POLL_COUNT" || exit 94
    fi
    SECONDS=$((SECONDS + $1))
}
