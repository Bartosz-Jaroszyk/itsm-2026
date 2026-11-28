#!/usr/bin/env bash
# ai-generated: 90% - implemented the canary SLI gate, promotion, rollback, and change record
#
# deploy.sh - staged canary release with Prometheus SLI gates.
#
#   ./deploy.sh <candidate image reference>          # e.g. ghcr.io/swasik/svcdesk-v2-seeded:2.1.0-rc.1
#
# Exit status (R-15): 0 = promoted, 3 = rolled back; 1 = the script failed (a run without an outcome).
#
# Run by the course (itsmlab release 6, itsmlab verify 6, the grader): inside the checker image, on your stack's
# network, with stdin at end-of-file and every variable of R-13 set. Run by hand: on your machine against the stack
# you started with `docker compose -f release/compose.yml up -d --wait`, with the defaults below. By hand it needs
# bash 4 or newer, curl, jq, yq v4 (https://github.com/mikefarah/yq) and docker with Compose v2, as the checker
# image has; nothing else. It never reads stdin: nobody is there to answer (R-12).
set -euo pipefail

if [ -z "${BASH_VERSINFO:-}" ] || [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  echo "deploy.sh: needs bash 4 or newer (macOS ships 3.2: brew install bash, or run it with itsmlab release 6)" >&2
  exit 1
fi

# --- arguments ----------------------------------------------------------------------------------------------------
if [[ $# -ne 1 || -z ${1:-} || $1 == -* ]]; then
  echo "usage: ./deploy.sh <candidate image reference>" >&2
  exit 1
fi
CANDIDATE=$1                               # the reference exactly as given: it goes into CHANGE.md verbatim (R-25)

# --- environment (R-13); the defaults are for running by hand -----------------------------------------------------
# COMPOSE_FILE: the course sets your stack plus its override; use `docker compose` without -f and -p.
export COMPOSE_FILE=${COMPOSE_FILE:-release/compose.yml}
# COMPOSE_PROJECT_NAME: the course sets it. Unset, Compose takes `name:` from release/compose.yml (svcdesk-release
# in the template), which is the project `docker compose -f release/compose.yml up` started. Leave it unset by hand
# unless you started the stack with -p.
# PROMETHEUS_URL: the course sets http://prometheus:9090. By hand: the port release/compose.yml publishes.
PROMETHEUS_URL=${PROMETHEUS_URL:-http://127.0.0.1:${PROMETHEUS_PORT:-9090}}
# CADDY_ADMIN_URL: the course sets http://edge:2019. By hand it is unset, because the template does not publish the
# admin API on your machine (and should not: it can reconfigure the proxy). Unset, every admin call runs curl
# INSIDE the edge container, `docker compose exec -T edge curl http://127.0.0.1:2019/...`: the same API, reached
# from where it listens. Set it yourself only if you publish the port on loopback and point it there.
CADDY_ADMIN_URL=${CADDY_ADMIN_URL:-}
CADDY_SERVICE=${CADDY_SERVICE:-edge}       # the compose service that runs caddy:2.11.4 (exec mode only)
# RELEASE_RECORD_DIR: the course gives an empty directory per run. By hand: a new temporary directory, printed at
# the end (never under changes/: that is for the four runs `itsmlab verify 6 --save` records, R-26).
if [[ -z ${RELEASE_RECORD_DIR:-} ]]; then
  RELEASE_RECORD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/lab6-change.XXXXXX")
fi
RELEASE_STRATEGY=${RELEASE_STRATEGY:-canary}   # canary, or flag in Stretch 2's runs (R-31)
CONFIG_FILE=${CONFIG_FILE:-deploy.config.yaml}

# --- logging and time -----------------------------------------------------------------------------------------------
# Everything the script says goes to stderr, so that helpers can print values on stdout for $(...). The course keeps
# both streams as run.log (R-26): say what you read and what you decided, with the numbers.
log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
[[ $RELEASE_STRATEGY == canary || $RELEASE_STRATEGY == flag ]] || die "RELEASE_STRATEGY must be canary or flag"

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }        # ISO 8601 UTC with Z (R-23)
now_s() { date -u +%s; }
STARTED=$(now_utc)
STARTED_S=$(now_s)
elapsed_s() { echo $(( $(now_s) - STARTED_S )); }

# calc <expression>: floating-point arithmetic, which bash does not have.   calc '10 * (1 - 0.995)'  ->  0.05
calc() { awk "BEGIN { printf \"%.10g\n\", ($1) }"; }
# check <condition>: true when the awk condition holds.                     if check "$share > $threshold"; then ...
check() { awk "BEGIN { exit !($1) }"; }

# dur_seconds <Prometheus duration>: 45s -> 45, 1m30s -> 90, 500ms -> 0.5 (R-07: durations are Prometheus durations)
dur_seconds() {
  local d=$1 total=0 n u
  [[ $d =~ ^([0-9]+(ms|s|m|h|d|w|y))+$ ]] || die "not a Prometheus duration: '$d'"
  while [[ $d =~ ^([0-9]+)(ms|s|m|h|d|w|y)(.*)$ ]]; do
    n=${BASH_REMATCH[1]}; u=${BASH_REMATCH[2]}; d=${BASH_REMATCH[3]}
    case $u in
      ms) total=$(calc "$total + $n / 1000") ;;
      s) total=$(calc "$total + $n") ;;
      m) total=$(calc "$total + $n * 60") ;;
      h) total=$(calc "$total + $n * 3600") ;;
      d) total=$(calc "$total + $n * 86400") ;;
      w) total=$(calc "$total + $n * 604800") ;;
      y) total=$(calc "$total + $n * 31536000") ;;
    esac
  done
  echo "$total"
}

# --- tools ------------------------------------------------------------------------------------------------------------
for tool in curl jq yq docker awk; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is missing (R-12 lists what the checker image has; by hand, install it or use itsmlab release 6)"
done
yq --version 2>&1 | grep -q 'mikefarah' || die "yq is not mikefarah's yq v4 (https://github.com/mikefarah/yq): $(yq --version 2>&1 | head -n 1)"
docker compose version >/dev/null 2>&1 || die "docker compose (Compose v2) is missing"

# --- deploy.config.yaml (R-07, R-11) ----------------------------------------------------------------------------------
[[ -f $CONFIG_FILE ]] || die "$CONFIG_FILE not found: copy deploy.config.example.yaml to deploy.config.yaml and fill it in"

# cfg <path below lab6_deploy>: one value of the file, or an error when it is missing or null.
cfg() {
  local v
  v=$(yq -e ".lab6_deploy.$1" "$CONFIG_FILE" 2>/dev/null) || die "$CONFIG_FILE: lab6_deploy.$1 is missing or null (R-07)"
  printf '%s\n' "$v"
}

SLO_WINDOW=$(cfg slo.window)
AVAILABILITY_OBJECTIVE=$(cfg slo.availability.objective)
LATENCY_OBJECTIVE=$(cfg slo.latency.objective)
LATENCY_THRESHOLD_S=$(cfg slo.latency.threshold_seconds)
AVAILABILITY_MAX_BURN=$(cfg gate.availability.max_burn_rate)
LATENCY_MAX_BURN=$(cfg gate.latency.max_burn_rate)
MIN_REQUESTS=$(cfg gate.min_requests)
interval=$(cfg gate.interval)
INTERVAL_S=$(dur_seconds "$interval")
timeout=$(cfg timeout)
TIMEOUT_S=$(dur_seconds "$timeout")
STEP_LEVELS=()
step_durations=()
if [[ $RELEASE_STRATEGY == flag ]]; then
  FLAG_NAME=$(cfg flag.name)
  mapfile -t STEP_LEVELS < <(yq '.lab6_deploy.flag.steps[].percent' "$CONFIG_FILE")
  mapfile -t step_durations < <(yq '.lab6_deploy.flag.steps[].min_duration' "$CONFIG_FILE")
else
  SHADOW_TOOL=$(yq -r '.lab6_deploy.shadow.tool // ""' "$CONFIG_FILE")
  SHADOW_MIN_REQUESTS=$(yq -r '.lab6_deploy.shadow.min_requests // 0' "$CONFIG_FILE")
  mapfile -t STEP_LEVELS < <(yq '.lab6_deploy.steps[].weight' "$CONFIG_FILE")
  mapfile -t step_durations < <(yq '.lab6_deploy.steps[].min_duration' "$CONFIG_FILE")
fi
(( ${#STEP_LEVELS[@]} > 0 )) || die "$CONFIG_FILE: deployment steps are empty"
STEP_MIN_S=()                              # STEP_LEVELS[i] per cent for at least STEP_MIN_S[i] seconds
for d in "${step_durations[@]}"; do
  STEP_MIN_S+=("$(dur_seconds "$d")")
done

# time_left_s: seconds until your own deadline (lab6_deploy.timeout). The course kills the script at 180 s, and a
# killed run has no outcome (R-15): leave yourself the time to roll back and write the record.
time_left_s() { calc "$TIMEOUT_S - $(elapsed_s)"; }

# --- the stack ----------------------------------------------------------------------------------------------------------
# stack_curl <curl arguments...>: curl as seen from inside the stack's network. Run by the course the script is on
# that network already; by hand (CADDY_ADMIN_URL unset) it runs inside the edge container, which has curl.
stack_curl() {
  if [[ -n $CADDY_ADMIN_URL ]]; then
    curl "$@"
  else
    docker compose exec -T "$CADDY_SERVICE" curl "$@"
  fi
}

# caddy_admin <METHOD> <path> [<content type> <body>]: one call of Caddy's admin API; prints the answer.
caddy_admin() {
  local method=$1 path=$2 base=${CADDY_ADMIN_URL:-http://127.0.0.1:2019}
  local args=(-sS --fail-with-body --max-time 10 -X "$method")
  if [[ $# -ge 4 ]]; then
    args+=(-H "Content-Type: $3" --data-binary "$4")
  fi
  stack_curl "${args[@]}" "${base%/}$path"
}

# The stack as Compose resolves it (with the course's override, when the course runs the script).
STACK_JSON=$(docker compose config --format json) || die "docker compose config failed for COMPOSE_FILE=$COMPOSE_FILE"

# The Caddyfile is the one in release/compose.yml (the config named $CADDYFILE_CONFIG, as `docker compose config`
# resolves it); set_weights changes the numbers after weighted_round_robin and nothing else, so the stack's file
# and what the script loads never drift apart. Keep `admin 0.0.0.0:2019` in it: POST /load replaces the WHOLE
# configuration, the admin listener included, and without that line the admin API moves to the container's own
# localhost, where the course's runner no longer reaches it.
CADDYFILE_CONFIG=${CADDYFILE_CONFIG:-caddyfile}
CADDYFILE_TEMPLATE=$(jq -er --arg c "$CADDYFILE_CONFIG" '.configs[$c].content' <<<"$STACK_JSON") \
  || die "no config '$CADDYFILE_CONFIG' with inline content in the stack (R-01: configuration goes in through configs: content:)"
n=$(grep -cE 'weighted_round_robin([[:space:]]+[0-9]+)+' <<<"$CADDYFILE_TEMPLATE" || true)
[[ $n == 1 ]] || die "the Caddyfile must have exactly one 'lb_policy weighted_round_robin <weights>' line (it has $n)"

# caddyfile_with_weights <w1> <w2> ...: the stack's Caddyfile with these weights.
caddyfile_with_weights() {
  sed -E "s/weighted_round_robin([[:space:]]+[0-9]+)+/weighted_round_robin $*/" <<<"$CADDYFILE_TEMPLATE"
}

# get_weights: the weights Caddy runs now, space-separated in upstream order, e.g. "90 10".
# weights_by_upstream: the same as lines "<upstream> <weight>", e.g. "svcdesk-canary:8080 10".
WRR='[.. | objects | select(.handler? == "reverse_proxy" and .load_balancing.selection_policy.policy? == "weighted_round_robin")] | first // empty'
get_weights() {
  caddy_admin GET /config/ | jq -r "$WRR"' | .load_balancing.selection_policy.weights | map(tostring) | join(" ")'
}
weights_by_upstream() {
  caddy_admin GET /config/ \
    | jq -r "$WRR"' | [.upstreams, .load_balancing.selection_policy.weights] | transpose[] | "\(.[0].dial) \(.[1])"'
}

# set_weights <stable> <canary>: load the Caddyfile with these weights (whole numbers, in upstream order; a stack
# with a third upstream, such as Stretch 1's recipe, passes three). Refuses all-zero weights (R-06: Caddy 2.11.4
# then answers no request at all), then reads the weights back and fails unless Caddy runs exactly these.
set_weights() {
  local w sum=0 got body
  (( $# >= 2 )) || die "set_weights needs one weight per upstream, e.g. set_weights 90 10"
  for w in "$@"; do
    [[ $w =~ ^[0-9]+$ ]] || die "set_weights: '$w' is not a whole number"
    sum=$(( sum + w ))
  done
  (( sum > 0 )) || die "set_weights $*: refused - with every weight at 0 Caddy 2.11.4 answers no request at all (R-06)"
  body=$(caddyfile_with_weights "$@")
  [[ -n $body ]] || die "set_weights: empty Caddyfile"
  caddy_admin POST /load text/caddyfile "$body" >/dev/null \
    || { log "set_weights $*: Caddy refused the configuration"; return 1; }
  got=$(get_weights) || { log "set_weights $*: could not read the weights back"; return 1; }
  [[ $got == "$*" ]] || { log "set_weights $*: Caddy runs '$got'"; return 1; }
  log "weights now $*"
}

# start_canary <image>: put an image into svcdesk-canary, the one command R-14 allows for it. Only svcdesk-canary is
# recreated; it keeps whatever weight Caddy gives it (put it at 0 first). Waits until the new container answers
# /health. Your own requests to svcdesk-canary are not the users' (R-14), but a search you send counts towards the
# hang's onset like any other (RELEASE-SPEC.md R-30).
start_canary() {
  local image=$1 i
  CANARY_IMAGE=$image docker compose up -d --no-deps --wait svcdesk-canary >&2 \
    || { log "start_canary: compose could not start svcdesk-canary with $image"; return 1; }
  for i in $(seq 1 30); do
    if stack_curl -fsS --max-time 2 http://svcdesk-canary:8080/health >/dev/null 2>&1; then
      log "svcdesk-canary runs $image"
      return 0
    fi
    sleep 1
  done
  log "start_canary: svcdesk-canary did not answer /health within 30 s"
  return 1
}

# --- Prometheus -----------------------------------------------------------------------------------------------------
# prom_query <PromQL> [<time>]: one instant query against your Prometheus, evaluated now or at <time> (Unix seconds).
# The query must return exactly one number (use sum(...) around a vector). Prints it and returns:
#   0  a number (possibly +Inf);
#   1  Prometheus did not answer, refused the query, or returned more than one series;
#   2  NO DATA: an empty result, or NaN (0 divided by 0: nothing to count yet).
# 2 is not a pass and not a failure: what it means for your gate is your decision (the empty-data case, R-28).
# Under set -e, call it inside `if` or with `||`, never bare:
#   if share=$(prom_query "$q"); then ...; else rc=$?; ...; fi
# Two numbers that belong together - a count and its 5xx or its le bucket - must come from the same scrape: read them
# in one query, or give every query of one look the same <time>, a second or two in the past (trap 4):
#   at=$(( $(now_s) - 2 )); n=$(prom_query "$q_all" "$at") && bad=$(prom_query "$q_5xx" "$at") || ...
prom_query() {
  local body n value
  local -a at=()
  [[ -n ${2:-} ]] && at=(--data-urlencode "time=$2")
  body=$(curl -sS --fail-with-body --max-time 5 "${PROMETHEUS_URL%/}/api/v1/query" --data-urlencode "query=$1" \
    ${at[@]+"${at[@]}"} 2>&1) \
    || { log "prom_query: no answer from $PROMETHEUS_URL, or an error: ${body:0:300}"; return 1; }
  [[ $(jq -r '.status' <<<"$body" 2>/dev/null) == success ]] \
    || { log "prom_query: ${body:0:300}"; return 1; }
  case $(jq -r '.data.resultType' <<<"$body") in
    scalar) value=$(jq -r '.data.result[1]' <<<"$body") ;;
    vector)
      n=$(jq '.data.result | length' <<<"$body")
      (( n == 0 )) && return 2
      (( n == 1 )) || { log "prom_query: $n series, expected one (aggregate with sum): $1"; return 1; }
      value=$(jq -r '.data.result[0].value[1]' <<<"$body") ;;
    *) log "prom_query: a range or string result, expected one number: $1"; return 1 ;;
  esac
  [[ $value == NaN ]] && return 2
  printf '%s\n' "$value"
}

# --- the change record (R-23, R-24, R-27) ---------------------------------------------------------------------------
# Your decisions about this change, the same for every run. The record check accepts only the values listed.
CHANGE_TYPE=standard
RISK=low
ROLLBACK_PLAN="Disable the feature flag and route all user traffic to stable-only Caddy weights."

STABLE_IMAGE=$(jq -r '.services["svcdesk-stable"].image // empty' <<<"$STACK_JSON")
[[ -n $STABLE_IMAGE ]] || die "the stack has no service svcdesk-stable (R-01)"

ACTIONS=()
RECORD_WRITTEN=0

# yaml_str <text>: a quoted YAML string (a JSON string is one).
yaml_str() { jq -Rn --arg s "$1" '$s'; }

# record_action <autonomy> <what the script did> [<approval>]: one entry of `actions`, stamped now. The autonomy
# ladder of Lecture 6: read-only, suggest, approve-then-act, closed-loop. approve-then-act needs the approval that
# existed before the run (a change ticket, a CAB decision): nobody can approve during it (R-24).
record_action() {
  local autonomy=$1 text=$2 approval=${3:-} entry
  case $autonomy in
    read-only|suggest|approve-then-act|closed-loop) ;;
    *) die "record_action: autonomy '$autonomy' is not one of read-only, suggest, approve-then-act, closed-loop" ;;
  esac
  entry="{at: $(now_utc), action: $(yaml_str "$text"), autonomy: $autonomy"
  if [[ $autonomy == approve-then-act ]]; then
    [[ ${#approval} -ge 5 ]] || die "record_action: approve-then-act needs the approval it acts on (R-24)"
    entry+=", approval: $(yaml_str "$approval")"
  fi
  ACTIONS+=("$entry}")
  log "action [$autonomy] $text"
}

# record_body: the prose below the front matter, read by the lecturer (R-27).
record_body() {
  cat <<'EOF'
# Change record

## Why this change type

This is a standard change because the same bounded canary procedure is repeatable and pre-authorised: it starts
with stable-only traffic, increases exposure only through configured steps, and promotes only after both measured
SLIs pass. A change to the routing design, SLO, or release procedure would need normal change review instead.

## Risk and what bounds it

In canary runs, the candidate first receives mirrored searches while nginx returns only stable answers; the script
requires candidate telemetry and a passing SLI gate before routing any user request to it. In flag runs, all traffic
is routed to the candidate with the flag off, then the configured percentage is enabled. Each ramp step compares
at least the configured 150 completed candidate searches with its 5xx share and its share above the latency
threshold. A breach, persistent missing data, or the deployment deadline restores stable-only routing and turns
the feature flag off. Thus only requests routed during a failing canary or flag step are exposed; stable remains
available as the rollback destination.
EOF
}

# write_record <promoted|rolled-back> <reason>: $RELEASE_RECORD_DIR/CHANGE.md with R-23's front matter.
write_record() {
  local outcome=$1 reason=$2 finished a
  finished=$(now_utc)
  case $CHANGE_TYPE in standard|normal|emergency) ;; *) log "WARNING: change_type '$CHANGE_TYPE' is not standard, normal or emergency" ;; esac
  case $RISK in low|medium|high) ;; *) log "WARNING: risk '$RISK' is not low, medium or high" ;; esac
  (( ${#ROLLBACK_PLAN} >= 20 )) || log "WARNING: rollback_plan is shorter than 20 characters"
  (( ${#reason} >= 10 )) || log "WARNING: reason is shorter than 10 characters"
  (( ${#ACTIONS[@]} >= 3 )) || log "WARNING: ${#ACTIONS[@]} actions recorded; R-24 wants at least three"
  mkdir -p "$RELEASE_RECORD_DIR"
  {
    echo "---"
    echo "lab6_change:"
    echo "  id: CHG-${STARTED//[-:]/}"
    echo "  candidate: $(yaml_str "$CANDIDATE")"
    echo "  stable: $(yaml_str "$STABLE_IMAGE")"
    echo "  strategy: $RELEASE_STRATEGY"
    echo "  change_type: $CHANGE_TYPE"
    echo "  risk: $RISK"
    echo "  rollback_plan: $(yaml_str "$ROLLBACK_PLAN")"
    echo "  started: $STARTED"
    echo "  finished: $finished"
    echo "  outcome: $outcome"
    echo "  reason: $(yaml_str "$reason")"
    echo "  actions:"
    for a in "${ACTIONS[@]}"; do
      echo "    - $a"
    done
    echo "---"
    record_body
  } >"$RELEASE_RECORD_DIR/CHANGE.md"
  RECORD_WRITTEN=1
  log "record: $RELEASE_RECORD_DIR/CHANGE.md"
}

# finish <promoted|rolled-back> <reason>: write the record and exit 0 or 3 (R-15). Call it only once the routing it
# reports is in place. In a canary run it checks Caddy first - promoted: every upstream but svcdesk-canary at 0;
# rolled back: svcdesk-canary at 0 - and exits 1, a run without an outcome, when the weights disagree.
finish() {
  local outcome=$1 reason=$2 weights canary others
  case $outcome in promoted|rolled-back) ;; *) die "finish: the outcome is promoted or rolled-back, not '$outcome'" ;; esac
  if [[ $RELEASE_STRATEGY == canary ]]; then
    weights=$(weights_by_upstream) || die "finish: could not read Caddy's weights"
    canary=$(awk '$1 == "svcdesk-canary:8080" { print $2 }' <<<"$weights")
    others=$(awk '$1 != "svcdesk-canary:8080" { s += $2 } END { print s + 0 }' <<<"$weights")
    if [[ $outcome == promoted ]] && ! (( ${canary:-0} > 0 && others == 0 )); then
      die "finish promoted, but Caddy's weights are: $(tr '\n' ' ' <<<"$weights")- the stable build still takes requests"
    fi
    if [[ $outcome == rolled-back ]] && (( ${canary:-0} != 0 )); then
      die "finish rolled-back, but Caddy's weights are: $(tr '\n' ' ' <<<"$weights")- the candidate still takes requests"
    fi
  fi
  write_record "$outcome" "$reason"
  log "outcome: $outcome - $reason ($(elapsed_s) s)"
  if [[ $outcome == promoted ]]; then exit 0; else exit 3; fi
}

stable_weights() {
  set_weights 100 0 0
}

candidate_weights() {
  set_weights 0 100 0
}

canary_weights() {
  local weight=$1
  set_weights "$((100 - weight))" "$weight" 0
}

set_flag_percent() {
  local p=$1 f
  [[ $p =~ ^[0-9]+$ ]] && (( p <= 100 )) || die "set_flag_percent: '$p' is not a whole number from 0 to 100"
  f=$(mktemp)
  jq -n --arg name "$FLAG_NAME" --argjson p "$p" \
    '{flags: {($name): {state: "ENABLED", variants: {on: true, off: false},
      defaultVariant: "off", targeting: {fractional: [["on", $p], ["off", (100 - $p)]]}}}}' >"$f" \
    || { rm -f "$f"; log "set_flag_percent $p: could not generate the flag configuration"; return 1; }
  chmod 644 "$f" || { rm -f "$f"; log "set_flag_percent $p: could not make the flag file readable"; return 1; }
  if ! docker compose cp "$f" flagd:/etc/flagd/flags.json >/dev/null 2>&1; then
    rm -f "$f"
    log "set_flag_percent $p: docker compose cp into flagd failed"
    return 1
  fi
  rm -f "$f"
  log "flag $FLAG_NAME on for $p % of searches"
}

on_exit() {
  local rc=$?
  if (( RECORD_WRITTEN == 0 )); then
    log "exited with status $rc before finish: no record, no outcome (R-15, R-23)"
  fi
}
trap on_exit EXIT

log "candidate $CANDIDATE, stable $STABLE_IMAGE, strategy $RELEASE_STRATEGY"
log "config: SLO window $SLO_WINDOW; availability $AVAILABILITY_OBJECTIVE (max burn $AVAILABILITY_MAX_BURN);" \
    "latency $LATENCY_OBJECTIVE under ${LATENCY_THRESHOLD_S}s (max burn $LATENCY_MAX_BURN);" \
    "min_requests $MIN_REQUESTS; interval ${INTERVAL_S}s; timeout ${TIMEOUT_S}s;" \
    "$RELEASE_STRATEGY steps ${STEP_LEVELS[*]} % for ${STEP_MIN_S[*]} s"
log "Prometheus $PROMETHEUS_URL; Caddy admin ${CADDY_ADMIN_URL:-via docker compose exec $CADDY_SERVICE}"

# The gate uses the Lab 3 SLI definitions with track="canary". Query windows start at each
# weight change, so stable traffic and prior canary steps do not affect a decision.
AVAILABILITY_LIMIT=$(calc "$AVAILABILITY_MAX_BURN * (1 - $AVAILABILITY_OBJECTIVE)")
LATENCY_LIMIT=$(calc "$LATENCY_MAX_BURN * (1 - $LATENCY_OBJECTIVE)")

initial_weights=$(get_weights) || die "could not read the initial Caddy weights"
record_action read-only "read the initial Caddy weights: $initial_weights"
if [[ $RELEASE_STRATEGY == flag ]]; then
  set_flag_percent 0 || die "could not set the feature flag off before starting the candidate"
  record_action closed-loop "set $FLAG_NAME off before starting the candidate"
fi
stable_weights || die "could not establish stable-only routing"
record_action closed-loop "set stable-only routing before starting the candidate"

rollback_finish() {
  local reason=$1
  if [[ $RELEASE_STRATEGY == flag ]]; then
    set_flag_percent 0 || die "could not turn the feature flag off for rollback"
    record_action closed-loop "turn $FLAG_NAME off for rollback: $reason"
  fi
  stable_weights || die "could not restore stable-only routing for rollback"
  record_action closed-loop "restore stable-only routing: $reason"
  finish rolled-back "$reason"
}

if ! start_canary "$CANDIDATE"; then
  rollback_finish "candidate did not become healthy; stable-only routing was retained"
fi
record_action closed-loop "start svcdesk-canary with the candidate at weight 0"

if [[ $RELEASE_STRATEGY == canary ]]; then
  if [[ -n $SHADOW_TOOL ]]; then
    [[ $SHADOW_TOOL == nginx ]] || die "unsupported shadow tool '$SHADOW_TOOL'"
    [[ $SHADOW_MIN_REQUESTS =~ ^[0-9]+$ ]] && (( SHADOW_MIN_REQUESTS >= 20 )) \
      || die "$CONFIG_FILE: shadow.min_requests must be an integer of at least 20"
    set_weights 0 0 100 || rollback_finish "Caddy could not enable shadow routing"
    record_action closed-loop "route user requests through $SHADOW_TOOL while mirroring to the candidate"
    shadow_started=$(now_s)
    while (( $(now_s) - shadow_started < 20 )); do
      if check "$(elapsed_s) + 25 >= $TIMEOUT_S"; then
        rollback_finish "deployment deadline approached during shadow observation"
      fi
      sleep "$INTERVAL_S"
    done
    at=$(( $(now_s) - 2 ))
    shadow_window=$(( at - shadow_started ))
    (( shadow_window >= 10 )) || rollback_finish "shadow observation was too short for Prometheus"
    range="${shadow_window}s"
    shadow_requests_q="sum(increase(http_server_request_duration_seconds_count{job=\"svcdesk\",http_route=\"/kb/search\",track=\"canary\"}[${range}]))"
    shadow_availability_q="(sum(increase(http_server_request_duration_seconds_count{job=\"svcdesk\",http_route=\"/kb/search\",track=\"canary\",http_response_status_code=~\"5..\"}[${range}])) or vector(0)) / sum(increase(http_server_request_duration_seconds_count{job=\"svcdesk\",http_route=\"/kb/search\",track=\"canary\"}[${range}]))"
    shadow_latency_q="1 - sum(increase(http_server_request_duration_seconds_bucket{job=\"svcdesk\",http_route=\"/kb/search\",track=\"canary\",le=\"$LATENCY_THRESHOLD_S\"}[${range}])) / sum(increase(http_server_request_duration_seconds_count{job=\"svcdesk\",http_route=\"/kb/search\",track=\"canary\"}[${range}]))"
    shadow_requests=$(prom_query "$shadow_requests_q" "$at") \
      || rollback_finish "Prometheus returned no shadow request count"
    if ! check "$shadow_requests >= 20"; then
      rollback_finish "shadow observed only $shadow_requests candidate searches; at least 20 are required"
    fi
    if ! check "$shadow_requests >= $SHADOW_MIN_REQUESTS"; then
      rollback_finish "shadow candidate stopped at $shadow_requests observed searches before its $SHADOW_MIN_REQUESTS-request threshold"
    fi
    shadow_availability=$(prom_query "$shadow_availability_q" "$at") \
      || rollback_finish "Prometheus returned no shadow availability data"
    shadow_latency=$(prom_query "$shadow_latency_q" "$at") \
      || rollback_finish "Prometheus returned no shadow latency data"
    record_action read-only "shadowed $shadow_requests candidate searches: 5xx_share=$shadow_availability latency_bad_share=$shadow_latency"
    if check "$shadow_availability > $AVAILABILITY_LIMIT"; then
      rollback_finish "shadow 5xx share $shadow_availability exceeded limit $AVAILABILITY_LIMIT"
    fi
    if check "$shadow_latency > $LATENCY_LIMIT"; then
      rollback_finish "shadow latency-bad share $shadow_latency exceeded limit $LATENCY_LIMIT"
    fi
    record_action read-only "candidate passed the shadow gate before receiving user traffic"
    stable_weights || rollback_finish "Caddy could not leave shadow routing for the canary"
    record_action closed-loop "disable shadow routing before the user-facing canary"
  fi
elif [[ $RELEASE_STRATEGY == flag ]]; then
  candidate_weights || rollback_finish "Caddy could not route traffic to the dark candidate"
  record_action closed-loop "route requests to the candidate while its feature flag is off"
fi

for i in "${!STEP_LEVELS[@]}"; do
  weight=${STEP_LEVELS[$i]}
  if [[ $RELEASE_STRATEGY == flag ]]; then
    set_flag_percent "$weight" || rollback_finish "could not apply feature-flag step ${weight}%"
    record_action closed-loop "enable $FLAG_NAME for ${weight}% of searches"
    sleep 1
  else
    if ! canary_weights "$weight"; then
      rollback_finish "Caddy could not apply canary step ${weight}%"
    fi
    record_action closed-loop "route $((100 - weight))% to stable and ${weight}% to canary"
  fi
  step_started=$(now_s)
  last_requests=-1
  stalled_looks=0

  while true; do
    if check "$(elapsed_s) + 25 >= $TIMEOUT_S"; then
      rollback_finish "deployment deadline approached before all canary steps passed"
    fi

    at=$(( $(now_s) - 2 ))
    window=$(( at - step_started ))
    if (( window < 10 )); then
      sleep "$INTERVAL_S"
      continue
    fi

    range="${window}s"
    search_labels="job=\"svcdesk\",http_route=\"/kb/search\",track=\"canary\""
    if [[ $RELEASE_STRATEGY == flag ]]; then
      search_labels+=",feature_flag_variant=\"on\""
    fi
    requests_q="sum(increase(http_server_request_duration_seconds_count{${search_labels}}[${range}]))"
    availability_q="(sum(increase(http_server_request_duration_seconds_count{${search_labels},http_response_status_code=~\"5..\"}[${range}])) or vector(0)) / sum(increase(http_server_request_duration_seconds_count{${search_labels}}[${range}]))"
    latency_q="1 - sum(increase(http_server_request_duration_seconds_bucket{${search_labels},le=\"$LATENCY_THRESHOLD_S\"}[${range}])) / sum(increase(http_server_request_duration_seconds_count{${search_labels}}[${range}]))"

    data_rc=0
    if requests=$(prom_query "$requests_q" "$at"); then
      if availability_share=$(prom_query "$availability_q" "$at"); then
        if latency_share=$(prom_query "$latency_q" "$at"); then
          data_rc=0
        else
          data_rc=$?
        fi
      else
        data_rc=$?
      fi
    else
      data_rc=$?
    fi

    if (( data_rc == 1 )); then
      rollback_finish "Prometheus query failed during the ${weight}% canary step"
    elif (( data_rc == 2 )); then
      ((stalled_looks += 1))
      log "no complete canary SLI data at ${weight}% (look $stalled_looks/3)"
      record_action read-only "Prometheus returned no complete canary SLI data at ${weight}%"
      if (( stalled_looks >= 3 )); then
        rollback_finish "canary SLI data remained empty or NaN for three looks"
      fi
      sleep "$INTERVAL_S"
      continue
    fi

    if check "$requests > $last_requests"; then
      stalled_looks=0
    else
      ((stalled_looks += 1))
    fi
    last_requests=$requests
    record_action read-only "$RELEASE_STRATEGY ${weight}%: requests=$requests 5xx_share=$availability_share latency_bad_share=$latency_share"

    if (( stalled_looks >= 3 )); then
      rollback_finish "canary completed-request count stopped increasing for three looks"
    fi

    if check "$requests >= $MIN_REQUESTS"; then
      if check "$availability_share > $AVAILABILITY_LIMIT"; then
        rollback_finish "canary 5xx share $availability_share exceeded limit $AVAILABILITY_LIMIT"
      fi
      if check "$latency_share > $LATENCY_LIMIT"; then
        rollback_finish "canary latency-bad share $latency_share exceeded limit $LATENCY_LIMIT"
      fi

      step_elapsed=$(( at - step_started ))
      if check "$step_elapsed >= ${STEP_MIN_S[$i]}"; then
        log "$RELEASE_STRATEGY step ${weight}% passed: requests=$requests 5xx_share=$availability_share latency_bad_share=$latency_share"
        break
      fi
    fi

    log "$RELEASE_STRATEGY step ${weight}% waiting: requests=$requests/$MIN_REQUESTS 5xx_share=$availability_share/$AVAILABILITY_LIMIT latency_bad_share=$latency_share/$LATENCY_LIMIT"
    sleep "$INTERVAL_S"
  done
done

if check "$(elapsed_s) + 25 >= $TIMEOUT_S"; then
  rollback_finish "deployment deadline approached before promotion"
fi
if [[ $RELEASE_STRATEGY == flag ]]; then
  set_flag_percent 100 || rollback_finish "could not promote $FLAG_NAME to 100%"
  record_action closed-loop "promote $FLAG_NAME to 100% of searches"
else
  if ! candidate_weights; then
    rollback_finish "Caddy could not promote the passing canary"
  fi
  record_action closed-loop "promote the candidate with stable-only Caddy routing"
fi
finish promoted "all configured release steps met duration, request-count, availability, and latency gates"
