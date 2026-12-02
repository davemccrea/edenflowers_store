---
id: TASK-204
title: Skip or move one upcoming subscription delivery
status: done
assignee: []
created_date: '2026-12-01 12:23'
updated_date: '2026-12-01 20:34'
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
- Jennie can skip or undo until the Occurrence is placed. Customers ask her (customer skipping from the account was removed on 2026-12-01).
- Only scheduled dates can be skipped. Changing the day or interval drops skipped dates that are no longer scheduled.
- Skipped dates show as skipped in the coming-month view (its own spec) and on the subscription's page.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Customers can't skip or un-skip a delivery from their account; they ask Jennie (changed 2026-12-01, see notes)
- [x] #2 Jennie skips and un-skips a scheduled delivery from the admin until its Occurrence is placed
- [x] #3 No Occurrence is placed or charged for a skipped date, and the next scheduled date is unaffected
- [x] #4 Changing the day or interval drops skipped dates that are no longer scheduled
- [x] #5 Jennie moves a scheduled delivery to another day within 6 days of it, from the Overview or the subscription's page, until its order is placed; its order goes on the new day, placed 2 days before the earlier of the two
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Extended with moving one delivery (David, 2026-12-01), instead of placing invoice orders weeks ahead: the subscription stays the one source of truth until each order is placed.

One-off changes live in `DeliveryChange` (subscription_id, date, moved_to; nil moved_to = skipped), made only through Subscription's `:skip_delivery`, `:move_delivery` and `:undo_delivery_change` (validation `DeliveryChangeOpen`: on the schedule, from next_fulfillment_date on; customer until 3 days before and to a day no sooner; Jennie from today; a move within 6 days). The occurrence job places nothing for a skipped date and puts a moved one's order on its new day, keeping the scheduled date as subscription_date; its trigger uses `next_placing_date`, so an earlier move is placed in time. `next_delivery_date`, `charged_on` and the heads-up email follow the change; a skipped next delivery gets no heads-up. `:change` drops changes to dates no longer scheduled. `projected_deliveries` gives `%{date, on, customer_can_change?}`.

UI: the Overview's not-yet-ordered rows and the subscription page's Coming deliveries have Skip, Move and Undo (`EdenflowersWeb.Admin.DeliveryChanges`); the account drawer lists Coming deliveries with Skip and Undo. Customers can move through the action, but the account offers only skip; moving stays with Jennie.

Not logged in the subscription's history: paper trail records only attribute changes, and these change none.

Customer skipping removed (David, 2026-12-01): it's enough that a customer can get in touch with Jennie, who skips or moves deliveries from the admin. The account drawer no longer lists Coming deliveries, customers lose the `:skip_delivery`/`:undo_delivery_change` policy, `DeliveryChangeOpen` drops its customer deadline, and `projected_deliveries` drops `customer_can_change?`.
<!-- SECTION:NOTES:END -->
