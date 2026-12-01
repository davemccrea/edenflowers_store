---
id: TASK-203
title: Show the coming month's subscription deliveries
status: ready-for-agent
assignee: []
created_date: '2026-12-01 12:23'
updated_date: '2026-12-01 12:29'
labels:
  - spec
  - admin
dependencies: []
priority: medium
type: feature
ordinal: 368000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Jennie sees every subscription delivery for the next four weeks, projected from each subscription's schedule, before its Occurrence is placed.

**Why:** Occurrences are placed only 2 days ahead, so Jennie can't plan flower buying or her week around deliveries further out. Projecting them from the schedule shows a month ahead without placing orders early, so edits and pauses still reach every projected delivery.

## Decisions

- Projected from each active subscription's next delivery date, interval and delivery day, card and invoice subscriptions alike; a paused one shows nothing until it resumes; skipped dates (TASK-204) show as skipped.
- A projected delivery is not an order: it becomes one when its Occurrence is placed 2 days ahead. Once placed, the order shows instead.
- **Subscriptions page:** a "Coming up" section, next 4 weeks grouped by date: customer, product and size, delivery or pickup, skipped marked, with skip and undo there once TASK-204 lands.
- **Overview:** the projected deliveries alongside placed orders for the coming weeks, visibly distinct from placed orders.
- The projection is a calculation or read action on Subscription, not computed in the LiveViews.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The Subscriptions page lists every projected delivery of active subscriptions for the next 4 weeks, grouped by date, with customer, item and delivery or pickup
- [ ] #2 The Overview shows projected subscription deliveries for the coming weeks, distinct from placed orders
- [ ] #3 A paused subscription projects nothing until it resumes, and a delivery whose Occurrence is placed shows as the order, not twice
- [ ] #4 Changing a subscription's day, interval or item changes its projected deliveries
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Build the Subscriptions page's Coming up first; the Overview half (projected next to placed orders) is the expensive part. Check with Jennie that she still wants it once the page exists.
<!-- SECTION:NOTES:END -->
