---
id: TASK-205
title: Share one rule block between place_custom and edit
status: done
assignee: []
created_date: '2026-12-02 12:06'
updated_date: '2026-12-02 14:08'
labels:
  - wontfix
dependencies: []
priority: medium
type: refactor
ordinal: 366000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A Custom Order is checked by the same rules whether Jennie places it or edits it, because both actions use one shared rule module.

**Why:** the two actions repeat the same ~15-line block of rules, kept in step only by "Change both" comments. A rule added to one and forgotten in the other lets an edit save something placing would refuse, and `QuoteEntered` assumes the two match.

## Problem

`lib/edenflowers/orders/order/admin.ex:397` ("From here to PriceFulfillment, the same rules as :edit. Change both.") and `:537` (the reverse). Both blocks hold: locale, `customer_name`, the contact `at_least: 1` validation, `SnapshotFulfillmentMethod`, `FulfillmentDateNotPast`, `SetFulfillmentTime`, `DeliveryAddress`, `CardMessageLength`, two `NormalizePhoneNumber`, `ClearGiftFields`, `PriceFulfillment`. The `line_items`, `fulfillment_time`, `card_variant_id`, `subject` and `body` arguments are repeated too.

## Open

- One change module that applies the sequence, or resource-level `changes`/`validations` with `where: action_is([:place_custom, :edit])`?
- Check the order these run in relative to `UpsertUserAndAssignToOrder` and `EnterCardLine` before moving them.

Found in the architecture review of 2 December 2026.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 The rules shared by place_custom and edit are declared once
- [ ] #2 No "Change both" comment remains in order/admin.ex
- [ ] #3 custom_order_test.exs passes unchanged
<!-- AC:END -->

## Comments

<!-- COMMENTS:BEGIN -->
author: @claude
created: 2026-12-02 14:08

---

Won't fix. Ash runs global changes/validations after all action-level changes, so a where: action_is block would move these rules after the line items, stock, KeepInvoicedAmounts and emails. Sharing them through a Spark DSL macro would keep the order, but then neither action reads top to bottom any more, which goes against CLAUDE.md's 'readability over DRY'. The two blocks are identical today, sit in one file and carry 'Change both' comments, so the risk of drift is small.

---
<!-- COMMENTS:END -->
