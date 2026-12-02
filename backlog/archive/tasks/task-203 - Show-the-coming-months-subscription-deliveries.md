---
id: TASK-203
title: Show the coming month's subscription deliveries
status: done
assignee: []
created_date: '2026-12-01 12:23'
updated_date: '2026-12-01 16:15'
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
- [x] #1 The Overview's day strip shows each day's projected subscription deliveries beside its orders, visibly distinct (dashed count, a 'Subscriptions, not yet ordered' list)
- [x] #2 A paused subscription projects nothing until it resumes, and a delivery whose Occurrence is placed shows as the order, not twice
- [x] #3 Changing a subscription's day, interval or item changes its projected deliveries
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
David chose the Overview over a separate Coming up card on the Subscriptions page (tried first, removed). `Subscription.projected_delivery_dates` (calculation, next 4 weeks, active only) and `read :projected` (`Orders.list_projected_subscriptions`) feed the Overview's days card: a dashed count in each day cell and a 'Subscriptions, not yet ordered' list under the day's orders, each linked to its subscription. Placed occurrences already show as orders, and placing one moves next_fulfillment_date on, so nothing shows twice. The strip still covers 9 days; lengthening it to see further ahead is open. Editing a single projected delivery (move or skip one date) belongs to TASK-204.
<!-- SECTION:NOTES:END -->
