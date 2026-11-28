---
lab6_change:
  id: CHG-20261128T112548Z
  candidate: "itsmlab.local/lab6-candidate:057a7cb5498f"
  stable: "ghcr.io/swasik/svcdesk-v2-seeded:2.0.0"
  strategy: canary
  change_type: standard
  risk: low
  rollback_plan: "Restore Caddy to stable-only weights (100/0); stable serves throughout the canary."
  started: 2026-11-28T11:25:48Z
  finished: 2026-11-28T11:26:25Z
  outcome: rolled-back
  reason: "canary completed-request count stopped increasing for three looks"
  actions:
    - {at: 2026-11-28T11:25:49Z, action: "read the initial Caddy weights: 100 0", autonomy: read-only}
    - {at: 2026-11-28T11:25:49Z, action: "set stable-only weights 100/0 before starting the candidate", autonomy: closed-loop}
    - {at: 2026-11-28T11:25:50Z, action: "start svcdesk-canary with the candidate at weight 0", autonomy: closed-loop}
    - {at: 2026-11-28T11:25:50Z, action: "route 90% to stable and 10% to canary", autonomy: closed-loop}
    - {at: 2026-11-28T11:26:05Z, action: "canary 10%: requests=47.728 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:26:10Z, action: "canary 10%: requests=53.29599999999999 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:26:15Z, action: "canary 10%: requests=46 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:26:20Z, action: "canary 10%: requests=42 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:26:25Z, action: "canary 10%: requests=39.60475257030844 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:26:25Z, action: "restore stable-only weights 100/0: canary completed-request count stopped increasing for three looks", autonomy: closed-loop}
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
