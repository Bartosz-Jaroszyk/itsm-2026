---
lab6_blast_radius:
  postmortem_action: {bug: "ITSM-43", commit: "a0197f6830c5d4cdbc2a0ab848fa3167a533c292"}
---
<!-- ai-generated: 90% - written from the Lab 4 postmortem, saved Lab 6 run evidence, and deploy implementation -->

# Blast radius

## Gate

The declared Lab 3 baseline is the checkpoint because there is no accepted student Lab 3 submission. Its 28-day
objectives are 99.5% availability and 99% latency at 0.3 seconds. With burn rate 10, the maximum bad shares are
10 x (1 - 0.995) = 5% 5xx and 10 x (1 - 0.99) = 10% slower than 0.3 seconds. In the saved warm-up traffic the
stable floor was 0.25% 5xx and 0.00% above 0.3 seconds, below both limits; the injected bad candidates reach 30%.
The gate uses canary-only `increase()` queries for `/kb/search`: total request count, 5xx count divided by total,
and `1 -` the `le="0.3"` bucket count divided by total. At about 40 searches per second, the 10%/45-second step
gets roughly 180 searches and the 50%/20-second step roughly 400; each must reach 150 before it can pass. The
5-second polling interval adds about 20 canary searches per look at 10% or 100 at 50%; another look improves the
sample but extends exposure by five seconds. Empty/NaN data never passes: after three consecutive empty looks,
or three looks without completed-request progress, the script restores stable-only routing. This catches a hang
without promoting a candidate merely because its metrics disappeared.

## Blast radius

The saved `run.json` values below are the measured extra failures: headerless requests plus candidate 5xx, less
the stable error floor. The model is `failures ≈ c + R x w x q x D`, with `R = 40 searches/s` from 200 searches
per 5-second traffic interval. Here `c = 0` because the measured blast radius already subtracts the stable floor;
`w` is the time-weighted canary share, `q` the candidate's net failure fraction, and `D` the measured deploy
duration. Rounded model predictions differ slightly from observations because routing and traffic are sampled in
5-second buckets.

| run | behaviour | outcome | measured blast radius | c | w | q | D (s) | predicted |
|---|---|---|---:|---:|---:|---:|---:|---:|
| rc.1 | hang | rolled-back | 100 | 0 | 0.10 | 0.675 | 37.1 | 100 |
| rc.2 | honest | promoted | 2 | 0 | 0.42 | 0.0015 | 77.7 | 2 |
| rc.3 | slow | rolled-back | 93 | 0 | 0.10 | 0.491 | 47.4 | 93 |
| rc.4 | errors | rolled-back | 78 | 0 | 0.10 | 0.413 | 47.2 | 78 |

For rc.1 and rc.3, the high failure fraction dominates even at 10% exposure; the hang and timeouts stop once the
gate sees no progress or the slow-share limit is breached. Rc.4 is dominated by its 41% net error fraction and is
rolled back before a larger canary step. Rc.2 spends longer at higher weights, but its net bad fraction is about
0.15%, so its measured extra failures stay at 2. Any increase in traffic rate, canary weight, candidate failure
fraction, or time before rollback raises the estimate linearly; exceeding 150 would require a materially larger
first step, longer exposure, or slower detection. The honest run's radius of 2, including three stable-floor
failures in its five candidate 5xx responses, shows the gate tolerated the observed floor rather than treating it
as a candidate regression.

## Change classification

The records classify this as a low-risk standard change: the same pre-authorised procedure starts at stable-only,
limits candidate exposure to configured steps, applies measurable SLO limits, and verifies the final Caddy
weights. Starting or routing the candidate, promoting, and rolling back are closed-loop actions because the
script makes and verifies those changes automatically. Prometheus reads are read-only observations. If this were
outside the lab, a person should approve an exception to the SLO, a change to the routing or rollback policy, or
promotion when telemetry is incomplete; the automated path must not silently turn any of those into a pass.

## Postmortem action

Lab 4 action item ITSM-43 asks responders to record the injected fault's exact flag key and rollback sequence in
the incident runbook, then verify the fault is inactive before declaring recovery. Commit
`a0197f6830c5d4cdbc2a0ab848fa3167a533c292` implements the Lab 6 release-side part: `deploy.sh` records its
rollback plan, restores Caddy to stable-only weights after a failed gate, and checks the active routing before
recording a rolled-back outcome. The saved practice runs demonstrate that path: rc.1 (hang), rc.3 (slow), and
rc.4 (errors) all exited rolled-back, while rc.2 (honest) was promoted. This reduces exposure during a service
release, but it does not switch off or inspect the Lab 4 injected `productCatalogFailure` flag and does not prove
`seeded_fault_active` is zero. It therefore stops short of completing the incident-runbook action: a responder
must still document the actual flag key and recovery command and verify the fault state before declaring that
incident resolved.
