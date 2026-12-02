---
id: TASK-208
title: >-
  Report a booking's unexpected link payment as cancelled or overpaid, as for
  orders
status: done
assignee: []
created_date: '2026-12-02 12:06'
updated_date: '2026-12-02 20:46'
labels:
  - spec
  - admin
  - quick
dependencies: []
priority: low
type: bug
ordinal: 369000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
When a Payment Link payment arrives for a cancelled or overpaid course booking, ErrorTracker tells Jennie it was cancelled or is overpaid and should be refunded, as it already does for orders.

**Why:** the booking's `record_link_payment` (`course_registration/payment.ex:122`) uses `ReportAmountMismatch`, which logs "it likely changed while payment was in flight". For a link payment that sends Jennie looking for the wrong cause. Orders use `Order.Changes.ReportUnexpectedPayment` (`order/payment_link.ex:80`), which reports a cancelled order or an overpaid one.

## Change

- Move `Order.Changes.ReportUnexpectedPayment` to `Payments.Changes.ReportUnexpectedPayment`. Have it read the Payable `cancelled?` calculation (both resources have it) instead of `fulfillment_status`, and name the record by its module ("Order <id>", "CourseRegistration <id>").
- Use it in `Order`'s `record_link_payment` and in `CourseRegistration`'s `record_link_payment`.
- Checkout (`order/checkout.ex:402`) and booking placement (`course_registration/payment.ex:86`) keep `ReportAmountMismatch`: there "changed while payment was in flight" is the right explanation.

## Not doing

Sharing the duplicated `reconcile_payment` trigger, and a Spark verifier for the Payable contract (the architecture review's suggestions). Neither changes what Jennie sees.

Found in the architecture review of 2 December 2026.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A link payment on a cancelled booking logs that it was cancelled and should be refunded
- [x] #2 A link payment that overpays a booking logs the amount overpaid
- [x] #3 Orders log the same messages as before
- [x] #4 A test covers the booking cases
<!-- AC:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
ReportUnexpectedPayment moved to Payments.Changes, reads cancelled? and names the record by its module ("Order <id>", "CourseRegistration <id>"). Both resources' record_link_payment use it. Checkout and booking placement keep ReportAmountMismatch. The test moved to test/edenflowers/payments/report_unexpected_payment_test.exs and covers bookings.
<!-- SECTION:FINAL_SUMMARY:END -->
