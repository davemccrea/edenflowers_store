---
id: TASK-209
title: Make the amount owed back a Payable calculation
status: needs-triage
assignee: []
created_date: '2026-12-02 12:06'
labels:
  - spec
  - developers
dependencies: []
priority: low
type: refactor
ordinal: 370000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
What an order or course booking owes back to the customer is a Payable calculation next to `to_refund?`, not arithmetic in the refund drawer.

**Why:** `admin/payment_actions.ex` `refund_form` works it out as `Decimal.max(Decimal.negate(record.balance), 0)`, so the rule can only be tested by building AshPhoenix forms.

## Open

The review also flagged other drawer defaults as candidates: receipt email ticked for bank transfer (`payment_method == "zervant"`) or a Gift voucher sale, cash refund unticks the email, default method `zettle`, and `email_by_default` / `customer_home` in `admin/order_detail_live.ex:964-1001`. These read as UI defaults rather than domain rules; decide whether any belong in the domain before moving them. Recommended: only `amount_owed_back`.

Found in the architecture review of 2 December 2026.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Payable exposes amount_owed_back and the refund drawer reads it
- [ ] #2 amount_owed_back is tested through Ash for an order and a booking
<!-- AC:END -->
