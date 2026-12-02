---
id: TASK-206
title: Work out the Payment Link page state once for orders and course bookings
status: needs-triage
assignee: []
created_date: '2026-12-02 12:06'
labels:
  - spec
  - customers
dependencies: []
priority: medium
type: bug
ordinal: 367000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A customer opening a Payment Link sees the same state (cancelled, refunded, paid, confirming, owed) for an order as for a course booking, decided in one place.

**Why:** the order and course booking pay pages each decide the state in their own `cond`, and the copies have drifted, so one of them is probably showing customers the wrong thing.

## Problem

- `checkout/pay_live.ex:74`: `<% @returned_from_stripe? -> %>`
- `courses/course_pay_live.ex:78`: `<% @returned_from_stripe? and @payable.payment_link_open? -> %>`
- Page titles: the booking page (`course_pay_live.ex:175`) treats `not payment_link_open?` as "Your booking"; the order page (`pay_live.ex:211`) has no such case.
- `pay_live.ex:71,97` checks `fulfillment_status == :fulfilled` although `customer_status` already has `:delivered`/`:collected`.

## Direction

One state (`:cancelled | :refunded | :paid | :confirming | :owed`) from `cancelled?`, `refunded?`, `paid?`, `payment_link_open?` and `returned_from_stripe?`, in the shared `EdenflowersWeb.PaymentLink` (or a Payable calculation for the money part; ADR 0007 allows an Elixir calculation). Each LiveView maps state to its own wording.

## Open

- Which of the drifted behaviours is right? Decide before unifying.

`payment_link_states_test.exs` checks a 15-case matrix through rendered HTML only; a state function could be tested as a table.

Found in the architecture review of 2 December 2026.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Order and course booking pay pages derive their state from one function
- [ ] #2 Returning from Stripe with a closed link shows the same state on both pages
- [ ] #3 The state matrix is tested once, without rendering
<!-- AC:END -->
