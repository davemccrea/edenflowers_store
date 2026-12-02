---
id: TASK-206
title: 'Order pay page: stop showing "Confirming" when the link is closed'
status: done
assignee: []
created_date: '2026-12-02 12:06'
updated_date: '2026-12-02 20:46'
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
A customer who comes back from Stripe to an order's Payment Link while the link is closed, but the order isn't paid, cancelled or refunded, sees "Your order", as a course booking already does, and not "Confirming your payment…" for good.

**Why:** `checkout/pay_live.ex:74` shows the confirming state whenever `returned_from_stripe?`, without checking `payment_link_open?`, and its fallback heading is "Pay for your order" even with nothing to pay. `courses/course_pay_live.ex:78` checks `payment_link_open?` and falls back to "Your booking". The case that reaches it: an order invoiced after its link was sent. Its balance is then 0 and `payment_status` is `:invoiced` or `:invoice_paid`, so `paid?` is false. (An overpaid order still reads as `:paid`.)

## Change

- `pay_live.ex`: the confirming branch also needs `@payable.payment_link_open?`; add a "Pay for your order" branch on `payment_link_open?` and a "Your order" fallback, as `course_pay_live.ex` has.
- `assign_page_title` in `pay_live.ex`: closed link → "Your order", like the booking page.
- New string "Your order": `mix gettext.update`, with Swedish and Finnish translations.

## Not doing

A shared state function for both pages (the architecture review's suggestion): the two `cond`s differ in wording and layout, and `payment_link_states_test.exs` already covers both pages. `fulfillment_status == :fulfilled` against `customer_status` doesn't change anything the customer sees.

Found in the architecture review of 2 December 2026.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Returning from Stripe to an order whose link is closed and which isn't paid, cancelled or refunded shows "Your order", not the confirming message
- [x] #2 The order page's title and heading for a closed, unpaid link match the booking page's behaviour
- [x] #3 payment_link_states_test.exs covers that case
- [x] #4 "Your order" is translated into Swedish and Finnish
<!-- AC:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
The order pay page shows "Your order" (heading and title) when its link is closed but the order isn't paid, cancelled or refunded, instead of "Confirming your payment…" after a Stripe return or "Pay for your order" with no form. The case that reaches it is an order invoiced after its link was sent (payment_status :invoiced or :invoice_paid). It's tested in payment_link_states_test.exs. "Your order" is translated as "Din beställning" and "Tilauksesi", following "Din bokning" and "Varauksesi"; no human review yet.
<!-- SECTION:FINAL_SUMMARY:END -->
