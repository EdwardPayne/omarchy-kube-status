#!/usr/bin/env bash
#
# Emit one line of JSON describing the current kubectl context and cluster
# health. Called by Service.qml on a timer.
#
# Contract, relied on by the QML side:
#   - exactly one line of JSON on stdout, always, including on every failure
#   - exit 0 for any *cluster* problem; a non-zero exit means this script broke
#   - bounded runtime: kubectl's --request-timeout does not cover TCP connect,
#     so every call is wrapped in timeout(1). Without that, a poll against an
#     unreachable API server hangs forever and the shell accumulates one stuck
#     kubectl per interval.
#
# Usage: kube-status.sh [timeout-seconds] [cert-warn-days] [max-bad-pods]
#
# Every argument is optional and independently clamped, so the script stays
# runnable by hand for debugging:
#
#   ./kube-status.sh          # defaults: 8s timeout, warn 30d out, list 5 pods
#   ./kube-status.sh 20       # a slow link
#   ./kube-status.sh 8 90 15  # 90-day cert warning, list up to 15 bad pods

set -uo pipefail

# clamp <value> <default> <min> <max> — non-numeric input falls back rather
# than erroring, because these arrive from a user-edited JSON file.
clamp() {
  local v="$1" d="$2" lo="$3" hi="$4"
  case "$v" in '' | *[!0-9]*) v="$d" ;; esac
  [ "$v" -lt "$lo" ] && v="$lo"
  [ "$v" -gt "$hi" ] && v="$hi"
  echo "$v"
}

T="$(clamp "${1:-}" 8 1 60)"

# How far ahead of client-certificate expiry to start warning. Long-lived
# certs want more than 30 days of notice.
CERT_WARN_DAYS="$(clamp "${2:-}" 30 1 365)"

# Trimmed to what the panel actually renders. The panel is not a pod list, but
# a large cluster may want to see more than five at a glance.
MAX_BAD_PODS="$(clamp "${3:-}" 5 1 50)"

CTX=""
SRV=""
NS=""
CERT_DAYS="null"

# ---------------------------------------------------------------- emitters

# No jq means no safe string escaping, so emit a constant that needs none.
fail_static() {
  printf '{"ok":false,"context":"","server":"","reason":"%s"}\n' "$1"
  exit 0
}

fail() {
  jq -nc --arg ctx "$CTX" --arg srv "$SRV" --arg reason "$1" \
    --argjson certDays "$CERT_DAYS" \
    '{ok: false, context: $ctx, server: $srv, reason: $reason, certExpiresInDays: $certDays}'
  exit 0
}

# ---------------------------------------------------------------- preflight
#
# Before mktemp — with a broken PATH even mktemp is missing, and the caller
# still needs a parseable line rather than a shell error.

command -v kubectl >/dev/null 2>&1 || fail_static "no-kubectl"
command -v jq >/dev/null 2>&1 || fail_static "no-jq"

ERRFILE="$(mktemp)" || fail_static "no-mktemp"
trap 'rm -f "$ERRFILE"' EXIT

# ------------------------------------------------------------ cert lifetime
#
# Client certs are the common k3s auth mode, and an expired one does not
# produce "Unauthorized" — the API server just drops the TLS connection, so
# kubectl reports a bare `error: EOF` that is indistinguishable from a dropped
# VPN. The distinction matters (renew a cert vs. connect to the network), and
# it is decidable locally, so decide it locally.
#
# --raw is required to get the actual cert bytes rather than REDACTED. The
# value stays in this process and is never emitted; only the day count is.
cert_days_remaining() {
  local pem days
  pem="$(timeout "$T" kubectl config view --minify --raw -o json 2>/dev/null \
    | jq -r '.users[0].user["client-certificate-data"] // ""' \
    | base64 -d 2>/dev/null)"
  [ -n "$pem" ] || return 1
  command -v openssl >/dev/null 2>&1 || return 1

  local end
  end="$(openssl x509 -noout -enddate 2>/dev/null <<<"$pem" | cut -d= -f2)"
  [ -n "$end" ] || return 1

  local end_epoch now_epoch
  end_epoch="$(date -d "$end" +%s 2>/dev/null)" || return 1
  now_epoch="$(date +%s)"
  days=$(((end_epoch - now_epoch) / 86400))
  echo "$days"
}

# kubectl exit codes do not distinguish "cannot reach" from "not allowed", and
# the panel needs to. An expired cert is checked first because it explains the
# network-shaped error it would otherwise be filed under.
classify() {
  local rc="$1" err="$2"

  if [ "$CERT_DAYS" != "null" ] && [ "$CERT_DAYS" -lt 0 ] 2>/dev/null; then
    echo cert-expired
    return
  fi

  [ "$rc" -eq 124 ] && { echo unreachable; return; }

  case "$err" in
    *Unauthorized* | *nauthorized* | *Forbidden* | *forbidden* | \
      *"certificate has expired"* | *"certificate signed by unknown"* | \
      *"x509"* | *"must be logged in"*)
      echo unauthorized
      ;;
    *"connection refused"* | *"no such host"* | *"i/o timeout"* | \
      *"dial tcp"* | *"network is unreachable"* | *"context deadline exceeded"* | \
      *"couldn't get current server API group list"* | *"TLS handshake timeout"* | \
      *"error: EOF"* | *"unexpected EOF"*)
      echo unreachable
      ;;
    *) echo error ;;
  esac
}

# ------------------------------------------------------------------ context
#
# Purely local — reads the kubeconfig, never touches the network. This is why
# the bar keeps showing the right context off-VPN, which is the whole point of
# the widget. Everything below it is best-effort.

CFG="$(timeout "$T" kubectl config view --minify -o json 2>/dev/null)"
[ -n "$CFG" ] || fail_static "no-context"

CTX="$(jq -r '.contexts[0].name // ""' <<<"$CFG" 2>/dev/null)"
SRV="$(jq -r '.clusters[0].cluster.server // ""' <<<"$CFG" 2>/dev/null)"
NS="$(jq -r '.contexts[0].context.namespace // ""' <<<"$CFG" 2>/dev/null)"

[ -n "$CTX" ] || fail_static "no-context"

if days="$(cert_days_remaining)"; then CERT_DAYS="$days"; fi

# -------------------------------------------------------------------- nodes

NODES="$(timeout "$T" kubectl get nodes --no-headers 2>"$ERRFILE")"
RC=$?
if [ $RC -ne 0 ]; then
  fail "$(classify "$RC" "$(cat "$ERRFILE")")"
fi

# STATUS is "Ready", "NotReady", or "Ready,SchedulingDisabled" — a cordoned
# node is still Ready, so anchor the match rather than comparing whole-field.
NODES_READY=$(awk '$2 ~ /^Ready/ {n++} END {print n+0}' <<<"$NODES")
NODES_TOTAL=$(grep -c . <<<"$NODES")

# --------------------------------------------------------------------- pods
#
# One call, table output. `--field-selector status.phase!=Running` looks like
# the obvious filter but misses CrashLoopBackOff, whose phase is still Running
# — so read the READY column (a/b) and treat a<b as unhealthy alongside any
# non-terminal status.

PODS="$(timeout "$T" kubectl get pods -A --no-headers 2>"$ERRFILE")"
RC=$?
if [ $RC -ne 0 ]; then
  fail "$(classify "$RC" "$(cat "$ERRFILE")")"
fi

PODS_TOTAL=$(grep -c . <<<"$PODS")

# NF > 0 is load-bearing: a here-string built from an empty $PODS still feeds
# awk one empty record, whose empty status matches none of the healthy ones and
# would report a phantom unhealthy pod named "/". A cluster with no pods
# visible to this user prints "No resources found" on stderr and nothing on
# stdout, so this is reachable on any empty or heavily RBAC-scoped cluster.
BAD_LIST="$(awk '
  NF > 0 {
    ready = $3; status = $4
    split(ready, r, "/")
    unhealthy = 0
    if (status != "Running" && status != "Completed" && status != "Succeeded") unhealthy = 1
    if (status == "Running" && r[2] != "" && r[1] + 0 < r[2] + 0) unhealthy = 1
    if (unhealthy) print $1 "/" $2 "\t" status
  }
' <<<"$PODS")"

PODS_BAD=$(grep -c . <<<"$BAD_LIST")

BAD_JSON="$(head -n "$MAX_BAD_PODS" <<<"$BAD_LIST" \
  | jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t") | {name: .[0], status: .[1]})')"

# ------------------------------------------------------------------- output

jq -nc \
  --arg ctx "$CTX" \
  --arg srv "$SRV" \
  --arg ns "$NS" \
  --argjson nr "${NODES_READY:-0}" \
  --argjson nt "${NODES_TOTAL:-0}" \
  --argjson pb "${PODS_BAD:-0}" \
  --argjson pt "${PODS_TOTAL:-0}" \
  --argjson bad "${BAD_JSON:-[]}" \
  --argjson certDays "$CERT_DAYS" \
  --argjson warnDays "$CERT_WARN_DAYS" \
  '{ok: true, context: $ctx, server: $srv, namespace: $ns,
    nodesReady: $nr, nodesTotal: $nt,
    podsBad: $pb, podsTotal: $pt, badPods: $bad,
    certExpiresInDays: $certDays,
    certExpiringSoon: ($certDays != null and $certDays < $warnDays)}'
