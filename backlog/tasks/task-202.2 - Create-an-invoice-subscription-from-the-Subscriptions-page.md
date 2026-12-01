---
id: TASK-202.2
title: Create an invoice subscription from the Subscriptions page
status: ready-for-agent
assignee: []
created_date: '2026-12-01 12:23'
updated_date: '2026-12-01 12:29'
labels: []
dependencies:
  - TASK-202.1
parent_task_id: TASK-202
type: feature
ordinal: 371000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
**Why:** Jennie needs to set up a business subscription herself, since the business never goes through checkout.

- A New button on the Subscriptions page opens a form: customer account (search or create, with email), the bouquet (pick a draft subscribable product, or make one there from a description, price and VAT rate), delivery or pickup and its details, delivery fee, invoice terms, how often, first date (any weekday), and a tickbox to send the set-up email.
- Jennie may set any weekday, on creating and when changing it. `SubscriptionDeliveryDay` today allows only the subscription's `delivery_days`; Jennie's actions bypass it, the business's never do (TASK-202.3).
- On the subscription's admin page, Jennie can change the fee and terms, applying from the next unbooked Occurrence, and choose whether to email the customer when she cancels. Price and VAT change by editing its product.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Jennie creates an invoice subscription for a new or existing customer account from the Subscriptions page, picking or making its draft product, on any weekday
- [ ] #2 The set-up email goes only when Jennie ticks it
- [ ] #3 Jennie changes fee and terms from the next unbooked Occurrence, and can move it to any weekday
- [ ] #4 Jennie cancelling emails the customer only when she ticks it
<!-- AC:END -->
