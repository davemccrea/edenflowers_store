---
id: TASK-202.3
title: Let a business manage its invoice subscription from its account
status: ready-for-agent
assignee: []
created_date: '2026-12-01 12:23'
updated_date: '2026-12-01 12:29'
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
- [ ] #1 A business sees its invoice subscription on its account
- [ ] #2 It can pause, resume, change the day to an open weekday, edit delivery details and cancel until the change deadline
- [ ] #3 It is offered no card actions, and those actions refuse it
<!-- AC:END -->
