---
id: TASK-202.1
title: Let a Subscription be paid by invoice
status: ready-for-agent
assignee: []
created_date: '2026-12-01 12:23'
updated_date: '2026-12-01 12:29'
labels: []
dependencies: []
parent_task_id: TASK-202
type: feature
ordinal: 370000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
**Why:** Everything else in TASK-202 needs a Subscription that holds no card and places uncharged Occurrences on invoice terms.

- The bouquet is a draft (unpublished) subscribable product Jennie makes per business, with one size at the agreed price and VAT rate. Drafts are already left out of store reads (`product.ex`), so the Subscription keeps its single `product_variant` and `CreateOccurrence` keeps pricing by the variant's current price: Jennie changes the price by editing that product, from the next Occurrence. No item, price or VAT fields on Subscription.
- Subscription gains a payment method (card or invoice). Card fields are required only for card subscriptions; an invoice subscription holds a delivery fee Jennie sets (may be 0) and invoice terms, copied onto each Occurrence.
- `CreateOccurrence` places an invoice subscription's Occurrence 2 days ahead on its invoice terms at the variant's price and the set fee, without charging, a Payment Link email, a heads-up email or a receipt. Check it doesn't refuse a draft product's variant.
- Those Occurrences must be invoiceable through task-201: today invoiceability requires `origin == :custom` (`order.ex:534`), so it must also accept invoice-terms Subscription Occurrences.
- Amend ADR 0003 and CONTEXT.md (Subscription, Occurrence).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 An invoice subscription is valid without card fields and invalid without its fee and terms; a card subscription is unchanged
- [ ] #2 Its Occurrence is placed 2 days ahead on its invoice terms at its draft product's price and its set fee, uncharged, with no heads-up email or receipt
- [ ] #3 A draft subscribable product never shows in the store, but its variant can be an invoice subscription's bouquet
- [ ] #4 Several of its Occurrences can be billed on one Invoice
- [ ] #5 ADR 0003 and CONTEXT.md describe invoice subscriptions
<!-- AC:END -->
