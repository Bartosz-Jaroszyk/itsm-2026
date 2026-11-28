---
lab6_change:
  id: CHG-20261128T112721Z
  candidate: "itsmlab.local/lab6-candidate:cd1d824ac811"
  stable: "ghcr.io/swasik/svcdesk-v2-seeded:2.0.0"
  strategy: canary
  change_type: standard
  risk: low
  rollback_plan: "Restore Caddy to stable-only weights (100/0); stable serves throughout the canary."
  started: 2026-11-28T11:27:21Z
  finished: 2026-11-28T11:28:39Z
  outcome: promoted
  reason: "all configured canary steps met duration, request-count, availability, and latency gates"
  actions:
    - {at: 2026-11-28T11:27:22Z, action: "read the initial Caddy weights: 100 0", autonomy: read-only}
    - {at: 2026-11-28T11:27:22Z, action: "set stable-only weights 100/0 before starting the candidate", autonomy: closed-loop}
    - {at: 2026-11-28T11:27:23Z, action: "start svcdesk-canary with the candidate at weight 0", autonomy: closed-loop}
    - {at: 2026-11-28T11:27:23Z, action: "route 90% to stable and 10% to canary", autonomy: closed-loop}
    - {at: 2026-11-28T11:27:38Z, action: "canary 10%: requests=44.996 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:27:43Z, action: "canary 10%: requests=64.996 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:27:48Z, action: "canary 10%: requests=84.996 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:27:53Z, action: "canary 10%: requests=105.00550055005502 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:27:58Z, action: "canary 10%: requests=125.00980117614114 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:28:03Z, action: "canary 10%: requests=145.009500950095 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:28:09Z, action: "canary 10%: requests=169.00508600491457 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:28:14Z, action: "canary 10%: requests=189.00495024751237 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:28:14Z, action: "route 50% to stable and 50% to canary", autonomy: closed-loop}
    - {at: 2026-11-28T11:28:29Z, action: "canary 50%: requests=257.45149029805964 5xx_share=0 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:28:34Z, action: "canary 50%: requests=358.85060987802444 5xx_share=0.0068290531228506835 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:28:39Z, action: "canary 50%: requests=458.6586857980869 5xx_share=0.0037617350726746467 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:28:39Z, action: "promote the candidate with weights 0/100", autonomy: closed-loop}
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
