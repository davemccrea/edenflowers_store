---
id: TASK-204
title: Skip one upcoming subscription delivery
status: ready-for-agent
assignee: []
created_date: '2026-12-01 12:23'
labels:
  - spec
  - admin
  - customers
dependencies: []
priority: medium
type: feature
ordinal: 369000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A customer or Jennie skips a single upcoming delivery of any subscription, such as "no flowers on 24 December", without pausing it.

**Why:** Pause is too blunt for one missed week, and today a single delivery can only be cancelled once its Occurrence is placed 2 days ahead. Businesses closed for a day and subscribers away for a week need to say so in advance.

## Decisions

- Works for every subscription, card and invoice.
- The subscription stores its skipped dates; the Occurrence job places nothing for a skipped date and moves to the next.
- The customer can skip or undo from their account until the change deadline (3 days before, `change_deadline_days`); Jennie can until the Occurrence is placed.
- Only scheduled dates can be skipped. Changing the day or interval drops skipped dates that are no longer scheduled.
- Skipped dates show as skipped in the coming-month view (its own spec) and on the subscription's page.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A customer skips and un-skips a scheduled delivery from their account until the change deadline, and not after
- [ ] #2 Jennie skips and un-skips a scheduled delivery from the admin until its Occurrence is placed
- [ ] #3 No Occurrence is placed or charged for a skipped date, and the next scheduled date is unaffected
- [ ] #4 Changing the day or interval drops skipped dates that are no longer scheduled
<!-- AC:END -->
