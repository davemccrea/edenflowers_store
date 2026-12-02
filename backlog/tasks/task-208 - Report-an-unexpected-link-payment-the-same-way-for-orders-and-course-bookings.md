---
id: TASK-208
title: Report an unexpected link payment the same way for orders and course bookings
status: needs-triage
assignee: []
created_date: '2026-12-02 12:06'
labels:
  - spec
  - admin
dependencies: []
priority: low
type: bug
ordinal: 369000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
When a Payment Link payment arrives for a cancelled or overpaid order or course booking, Jennie gets the same accurate report so she can refund it.

**Why:** the two paths have drifted. A cancelled or overpaid booking is reported as "likely changed while payment was in flight", which sends Jennie looking for the wrong cause.

## Problem

- Orders: `Order.Changes.ReportUnexpectedPayment` (`order/payment_link.ex:80`) reports cancelled or overpaid.
- Bookings: `Payments.Changes.ReportAmountMismatch` (`course_registration/payment.ex:122`).
- The `reconcile_payment` trigger is duplicated in `order/payment_link.ex:17-33` and `course_registration/payment.ex:19-35`; only worker names differ.
- The Payable moduledoc lists ~14 things each resource must supply, and nothing enforces them.

## Direction

Reporting money that already arrived is shared Payable behaviour (ADR 0002 keeps only how money is *taken* per resource): one rule over `balance` and `cancelled?`, plus the shared trigger. A Spark verifier for the supplier contract is optional.

Found in the architecture review of 2 December 2026.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A link payment for a cancelled booking is reported as cancelled, as for an order
- [ ] #2 payable_test covers unexpected-payment reporting for both orders and bookings
<!-- AC:END -->
