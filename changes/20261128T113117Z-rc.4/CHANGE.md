---
lab6_change:
  id: CHG-20261128T113117Z
  candidate: "itsmlab.local/lab6-candidate:d3ce71593299"
  stable: "ghcr.io/swasik/svcdesk-v2-seeded:2.0.0"
  strategy: canary
  change_type: standard
  risk: low
  rollback_plan: "Restore Caddy to stable-only weights (100/0); stable serves throughout the canary."
  started: 2026-11-28T11:31:17Z
  finished: 2026-11-28T11:32:04Z
  outcome: rolled-back
  reason: "canary 5xx share 0.45402738361976663 exceeded limit 0.05"
  actions:
    - {at: 2026-11-28T11:31:17Z, action: "read the initial Caddy weights: 100 0", autonomy: read-only}
    - {at: 2026-11-28T11:31:17Z, action: "set stable-only weights 100/0 before starting the candidate", autonomy: closed-loop}
    - {at: 2026-11-28T11:31:18Z, action: "start svcdesk-canary with the candidate at weight 0", autonomy: closed-loop}
    - {at: 2026-11-28T11:31:18Z, action: "route 90% to stable and 10% to canary", autonomy: closed-loop}
    - {at: 2026-11-28T11:31:34Z, action: "canary 10%: requests=45.90829082908291 5xx_share=0.5358413374085312 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:31:39Z, action: "canary 10%: requests=65.90819387959196 5xx_share=0.47650565420102226 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:31:44Z, action: "canary 10%: requests=84.8677 5xx_share=0.463581551049457 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:31:49Z, action: "canary 10%: requests=105.90811632465298 5xx_share=0.47584545533175937 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:31:54Z, action: "canary 10%: requests=124.88792586172414 5xx_share=0.4590896618289403 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:31:59Z, action: "canary 10%: requests=145.91216640950913 5xx_share=0.45459729442133506 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:32:04Z, action: "canary 10%: requests=165.90807270181753 5xx_share=0.45402738361976663 latency_bad_share=0", autonomy: read-only}
    - {at: 2026-11-28T11:32:04Z, action: "restore stable-only weights 100/0: canary 5xx share 0.45402738361976663 exceeded limit 0.05", autonomy: closed-loop}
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
