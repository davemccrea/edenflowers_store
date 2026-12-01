---
id: TASK-202.3
title: Let a business manage its invoice subscription from its account
status: done
assignee: []
created_date: '2026-12-01 12:23'
updated_date: '2026-12-01 13:08'
labels: []
dependencies:
  - TASK-202.1
parent_task_id: TASK-202
type: feature
ordinal: 372000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
**Why:** The point of moving business repeats onto Subscriptions is that the business sees and manages its own.

- The account page shows an invoice subscription like a card one; its draft product has one size, so there is no size to change.
- It offers pause and resume, change of delivery day (only weekdays the shop calendar opens, through `SubscriptionDeliveryDay` unchanged), delivery details and cancel, with the usual change deadline. No card actions (task-194's allowed-actions calculation is the place to gate this).
- Its own cancellation sends the usual confirmation email.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A business sees its invoice subscription on its account
- [x] #2 It can pause, resume, change the day to an open weekday, edit delivery details and cancel until the change deadline
- [x] #3 It is offered no card actions, and those actions refuse it
<!-- AC:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The account's SubscriptionManager shows an invoice subscription without size picker, card row, Update card links or "charged on" lines. New `Subscription :change_delivery_details` (address and instructions, invoice subscriptions only, Change deadline applies) with a Change form in the Delivers to row. Pause, resume, day change (open weekdays only) and cancel (with the usual confirmation email) work unchanged. The card page redirects an invoice subscription away and `replace_card` refuses it.
<!-- SECTION:FINAL_SUMMARY:END -->
