---
lab6_change:
  id: CHG-20261128T112935Z
  candidate: "itsmlab.local/lab6-candidate:f67a2971baeb"
  stable: "ghcr.io/swasik/svcdesk-v2-seeded:2.0.0"
  strategy: canary
  change_type: standard
  risk: low
  rollback_plan: "Restore Caddy to stable-only weights (100/0); stable serves throughout the canary."
  started: 2026-11-28T11:29:35Z
  finished: 2026-11-28T11:30:22Z
  outcome: rolled-back
  reason: "canary latency-bad share 0.5236473777822145 exceeded limit 0.1"
  actions:
    - {at: 2026-11-28T11:29:35Z, action: "read the initial Caddy weights: 100 0", autonomy: read-only}
    - {at: 2026-11-28T11:29:35Z, action: "set stable-only weights 100/0 before starting the candidate", autonomy: closed-loop}
    - {at: 2026-11-28T11:29:36Z, action: "start svcdesk-canary with the candidate at weight 0", autonomy: closed-loop}
    - {at: 2026-11-28T11:29:36Z, action: "route 90% to stable and 10% to canary", autonomy: closed-loop}
    - {at: 2026-11-28T11:29:51Z, action: "canary 10%: requests=41.41484890934561 5xx_share=0 latency_bad_share=0.537927035515825", autonomy: read-only}
    - {at: 2026-11-28T11:29:56Z, action: "canary 10%: requests=61.40628125625125 5xx_share=0 latency_bad_share=0.5837150210118254", autonomy: read-only}
    - {at: 2026-11-28T11:30:02Z, action: "canary 10%: requests=80.22011068880443 5xx_share=0 latency_bad_share=0.5667634475724839", autonomy: read-only}
    - {at: 2026-11-28T11:30:07Z, action: "canary 10%: requests=104.21768265239785 5xx_share=0 latency_bad_share=0.5057218164134007", autonomy: read-only}
    - {at: 2026-11-28T11:30:12Z, action: "canary 10%: requests=124.25118009440754 5xx_share=0 latency_bad_share=0.5139320888941545", autonomy: read-only}
    - {at: 2026-11-28T11:30:17Z, action: "canary 10%: requests=144.27665177678512 5xx_share=0 latency_bad_share=0.5195522839475224", autonomy: read-only}
    - {at: 2026-11-28T11:30:22Z, action: "canary 10%: requests=164.30807258179738 5xx_share=0 latency_bad_share=0.5236473777822145", autonomy: read-only}
    - {at: 2026-11-28T11:30:22Z, action: "restore stable-only weights 100/0: canary latency-bad share 0.5236473777822145 exceeded limit 0.1", autonomy: closed-loop}
---
# Change record

## Why this change type

This is a standard change because the same bounded canary procedure is repeatable and pre-authorised: it starts
with stable-only traffic, increases exposure only through configured steps, and promotes only after both measured
SLIs pass. A change to the routing design, SLO, or release procedure would need normal change review instead.

## Risk and what bounds it

The candidate can return 5xx responses or exceed the latency threshold while it receives 10%, then 50% of routed
requests. At each step the gate compares the canary's completed /kb/search requests with its 5xx share and its
share above the latency threshold; it needs at least the configured 150 requests and the minimum duration before
passing. A breach, persistent missing data, or the deployment deadline restores stable-only routing. Thus only
requests routed during a failing canary step are exposed; stable remains available as the rollback destination.
