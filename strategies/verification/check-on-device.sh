#!/bin/sh
# shellcheck shell=busybox
set -eu
config=${1:-/etc/nfqws2/nfqws2.conf}
mode=${2:---dry-run}
if [ "$mode" != --dry-run ] && [ "$mode" != --intercept=0 ]; then
    echo "Use --dry-run or --intercept=0" >&2
    exit 2
fi
# shellcheck source=/dev/null
. "$config"
set -f
# Each profile variable holds a whitespace-separated argument list. Globbing is off.
# shellcheck disable=SC2086
run_check() {
    set -- "$mode" --qnum="$NFQUEUE_NUM" --user="$USER" $NFQWS_BASE_ARGS
    if [ -n "${NFQWS_ARGS_CUSTOM:-}" ]; then
        set -- "$@" $NFQWS_ARGS_CUSTOM --new
    fi
    set -- "$@" \
        $NFQWS_ARGS_UDP --new \
        $NFQWS_ARGS_QUIC ${NFQWS_EXTRA_ARGS:-} --new \
        $NFQWS_ARGS ${NFQWS_EXTRA_ARGS:-}
    if [ -n "${NFQWS_ARGS_IPSET:-}" ]; then
        set -- "$@" \
            --new $NFQWS_ARGS_QUIC $NFQWS_ARGS_IPSET \
            --new $NFQWS_ARGS $NFQWS_ARGS_IPSET
    fi
    exec "${NFQWS2_BIN:-nfqws2}" "$@"
}
run_check
