---
id: TASK-201
title: Invoice several orders on one invoice
status: done
assignee: []
created_date: '2026-11-26 08:05'
updated_date: '2026-12-02 11:27'
labels:
  - spec
  - admin
dependencies: []
references:
  - CONTEXT.md
  - lib/edenflowers/payments/invoice.ex
  - lib/edenflowers/payments/changes/issue_invoice.ex
priority: medium
type: feature
ordinal: 366000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
## Why

A business customer wants a bouquet delivered every week (a Repeating order) and wants to pay by one invoice a month. Today an Invoice bills at most one order (`Invoice.order_id`). The workaround is a standalone invoice with the lines typed in by hand, but its orders stay unpaid, aren't locked and aren't tied to it.

## Decided (grilled 2026-12-01)

1. **Which orders.** "Create invoice" on an order offers the other `invoiceable?` orders of the same account (`user_id`); for an order with no account, the other orders of its Repeating order. Orders in the same calendar month as the clicked order are ticked by default. With no other candidates the flow is as today. Undelivered (future) orders may be picked. Jennie picks; no monthly job drafts it.
2. **Link table instead of `invoice.order_id`.** An order can be invoiced again after a Credit note, so the link isn't a column on Order. The link records the amount billed for that order at issue. `Order.invoiced?`, `amount_invoiced`, `invoiceable?` and locking go through it, and a Credit note unlocks every covered order. Data migration: existing invoices with an `order_id` get a link row (run `just backup` before touching production). Standalone invoices with hand-typed order lines are not linked retroactively.
3. **Lines.** One line per order per VAT rate, ordered by date, e.g. "12 Nov, order #1234", at the order's total including its Delivery or Pickup fee. A cancelled order bills its cancellation charge the same way.
4. **Date of supply.** A new supply period start: a combined invoice prints its first to last fulfillment date (e.g. 3.11.–24.11.2026) and leaves `supply_description` empty, since the lines carry the order numbers. Single-order invoices are unchanged.
5. **Buyer and language** prefill from the clicked order, plus the existing previous-invoice lookup for company details.
6. **Draft.** The set of orders is fixed at creation; to change it Jennie deletes the draft and picks again. Issuing locks every linked order and refuses if any is no longer `invoiceable?` or the total isn't the sum of their Balances.
7. **No payment split.** Money paid on an invoice is the invoice's, never the order's. Issuing marks each covered order Invoiced and takes it off its Balance, as now for one order.
8. **Display.** An order's page shows the invoice as today, noting "with N other orders" and the amount billed for this order. The invoice register shows "N orders" where it shows the order today.

Code that depends on the single order today: `lib/edenflowers/payments/invoice.ex`, `lib/edenflowers/payments/changes/issue_invoice.ex`, `lib/edenflowers/payments/changes/prefill_from_order.ex`, `lib/edenflowers/payments/validations/invoice_payment.ex`, plus PubSub `Events.admin_order(:order_id)`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Jennie can create one draft invoice from several invoiceable orders of the same account (or same Repeating order when there is no account), choosing which ones, defaulting to the clicked order's month
- [x] #2 The draft has one line per order per VAT rate with its date and number, and prints the first to last fulfillment date as the date of supply
- [x] #3 Issuing it marks every chosen order Invoiced and locks them, and refuses if any order changed or is no longer invoiceable
- [x] #4 A Credit note for it unlocks every order it covered
- [x] #5 Bank transfers recorded on it settle the invoice and never change the orders' Balances
- [x] #6 An order's page notes when its invoice covers other orders and shows the amount billed for it
- [x] #7 Existing single-order invoices behave exactly as before after the migration
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Invoice.order_id is replaced by an InvoiceOrder link (amount set at issue); the migration copies existing links and rolls back. Links are created only through the draft action. Issuing checks totals and amounts per VAT rate against the orders, so a draft left stale by a VAT shift is refused too. The invoices register has no order column, so it is unchanged. New admin strings follow the untranslated Swedish of the surrounding invoice screens.
<!-- SECTION:NOTES:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Jennie can bill several Custom Orders on one invoice. Create invoice on an order offers the same account's (or, without one, the same Repeating order's) other invoiceable orders, ticking those of the same month. The draft has a line per order and VAT rate and a period of supply; issuing locks every order and a credit note unlocks them all. Seeds cover a combined overdue invoice, a weekly Repeating order and a café without an account.
<!-- SECTION:FINAL_SUMMARY:END -->
