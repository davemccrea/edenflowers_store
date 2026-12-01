---
id: TASK-202
title: 'Let Jennie create Subscriptions paid by invoice, replacing Repeating orders'
status: ready-for-agent
assignee: []
created_date: '2026-12-01 12:05'
updated_date: '2026-12-01 12:35'
labels:
  - spec
  - admin
  - customers
dependencies: []
references:
  - lib/edenflowers/orders/order_repeat.ex
  - lib/edenflowers/orders/order_repeat/changes/place_next.ex
  - lib/edenflowers_web/features/admin/order_detail_live.ex
  - CONTEXT.md
priority: medium
type: feature
ordinal: 367000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Jennie creates a Subscription for a business in the admin, paid by invoice instead of a saved card, which the business sees and manages on its account like any subscriber; Repeating orders are retired.

**Why:** Businesses on weekly flowers would be set up as Repeating orders, which they can't see or manage when they log in, and which Jennie can only change through whichever order is latest. Subscriptions already have the detail page, schedule changes and customer self-service, so extending them beats rebuilding all of that for Repeating orders.

## Today

- Subscription: one subscribable product variant at its current price, saved card required (`stripe_customer_id`, `stripe_payment_method_id` not nil), belongs to a customer account, started at checkout; Occurrences are Online Orders created and charged 2 days ahead (`lead_days`), changes apply from the next unbooked one (ADR 0003).
- Repeating order (`OrderRepeat`, since v1.35.0, none created in production): copies the latest Custom Order 14 days ahead, any lines and terms, no card, managed only from its orders' pages.
- task-201 invoices several orders of one customer (or, without an account, of one Repeating order) together.

## Decisions

- **Two shapes, never mixed.** Created at checkout: card + published subscribable variant, as today. Created by Jennie: paid by invoice, its bouquet a draft (unpublished) subscribable product she makes per business with one size at the agreed price and VAT rate, plus a delivery fee she sets (may be 0) and invoice terms copied onto each Occurrence. Drafts never show in the store, so Subscription keeps its single variant and pricing; Jennie changes the price by editing that product. (Chosen over item, price and VAT fields on Subscription in the plan review: same result, far less new schema.)
- **Account required.** Jennie picks or creates the customer account (with email) when creating it, so the business can sign in and manage it.
- **Creating:** a New button on the Subscriptions page opens the form: customer, bouquet (pick or make its draft product), delivery or pickup and details, fee, terms, how often, first date. A tickbox decides whether the set-up email goes. Jennie may pick any weekday, as she delivers outside the usual days for businesses.
- **Occurrences** are placed 2 days ahead like card ones, on the subscription's invoice terms, with no charge, no Payment Link email, no heads-up email and no receipt.
- **The business on its account** can pause and resume, change the delivery day (only weekdays the shop calendar opens), edit delivery details and cancel. No card actions; its one-size product leaves no size to change. Its own cancellation sends the usual confirmation; when Jennie cancels, she ticks whether to email the customer. Bouquet, price, fee and terms are Jennie's to change, from the next unbooked Occurrence.
- **Invoicing** stays manual through task-201: Jennie bills several Occurrences of a customer on one invoice when she chooses. No automatic monthly invoice.
- **Retiring Repeating orders:** none exist in production, so TASK-202.4 removes them outright, with no conversion, and can land before the rest: `OrderRepeat`, its job, the Repeat field on the Custom Order form, the orders-list badge and Show filter, and task-201's grouping by Repeating order.
- **Docs:** amend ADR 0003 (Occurrences may be on invoice terms, uncharged) and CONTEXT.md (Subscription, Occurrence; Repeating order removed).

## Related specs

- TASK-203 shows the coming month's subscription deliveries.
- TASK-204 skips one upcoming subscription delivery.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Jennie creates an invoice subscription from the Subscriptions page for a customer account, with a draft product as its bouquet, a delivery fee and invoice terms, choosing whether the set-up email goes
- [ ] #2 Its Occurrences are placed 2 days ahead on its invoice terms, uncharged, at its product's price and its fee, and can be billed together on one Invoice
- [ ] #3 The business sees it on its account and can pause, resume, change the day to an open weekday, edit delivery details and cancel, but has no card actions
- [ ] #4 OrderRepeat and everything only it used are removed
- [ ] #5 ADR 0003 and CONTEXT.md describe invoice subscriptions and no longer describe Repeating orders
<!-- AC:END -->

## Comments

<!-- COMMENTS:BEGIN -->
author: @claude
created: 2026-12-01 12:23

---

Grilled 2026-12-01. Started as 'manage a Repeating order as one thing' (own page, carry edits forward from the latest order, change interval and weekday). Reframed after establishing that a typical business repeat is one bouquet at an agreed price and that businesses should manage it themselves on their account: Subscription already has the page, schedule changes and self-service, so it absorbs Repeating orders instead. Month view and skip were split into their own specs because each is useful to card subscriptions on its own.

---
<!-- COMMENTS:END -->
