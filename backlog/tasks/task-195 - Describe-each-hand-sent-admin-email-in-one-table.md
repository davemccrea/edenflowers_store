---
id: TASK-195
title: Describe each hand-sent admin email in one table
status: done
assignee: []
created_date: '2026-11-12 06:22'
updated_date: '2026-12-02 09:55'
labels:
  - spec
  - developers
dependencies:
  - TASK-191
references:
  - docs/adr/0006-one-customer-email-per-job.md
  - lib/edenflowers_web/features/admin/email_drawer.ex
  - lib/edenflowers_web/features/admin/order_detail_live.ex
  - lib/edenflowers_web/features/admin/course_detail_live.ex
  - lib/edenflowers/orders/order/calculations/admin_menu_actions.ex
  - lib/edenflowers/email/preview.ex
  - lib/edenflowers_web/features/admin/order_log.ex
priority: low
type: refactor
ordinal: 360000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Adding an email Jennie can send by hand means adding one entry beside the email drawer, and a test fails if any part of it is missing.

**Why:** New hand-sent emails are frequent, and each one is a five-file edit by kind atom with nothing tying the pieces together. A missed clause only shows up as a `FunctionClauseError` when Jennie opens that drawer.

## Problem

One email kind is spelled out in these places:

- kind to action: `EmailDrawer.action/2` (ten clauses)
- kind to labels: `EmailDrawer.text/3`
- kind to flash, once per page: `sent_message/1` and `failed_message/1` (`order_detail_live.ex:929-938`, `course_detail_live.ex:482-488`)
- kind to preview: `Preview.order_email/3` and `booking_email/3`
- kind to availability: `AdminMenuActions`
- action to log title: `OrderLog.title/1` (`order_log.ex:112-156`)

`String.to_existing_atom(kind)` at the top of `EmailDrawer.open/4` feeds all of them.

## What to build

One table in the drawer module for kind to action, labels and flash wording. The preview comes from the action's own compose step (TASK-191), so `Preview` no longer needs a clause per kind. Availability stays a calculation in `AdminMenuActions` and the log title stays in `OrderLog`: both are keyed on the action and belong where they are.

It supports ADR 0006's "a new kind of news is a new email with its own builder, template and scenarios".

## Still to decide (grill before implementing)

- Whether this is still worth a task of its own once TASK-191 and TASK-193 land. It may fall out of them; if so, archive it as wontfix.
- Whether the flash wording belongs in the table or stays per page because orders and bookings word it differently.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A hand-sent email kind's action, drawer labels and sent/failed flash are defined in one place, and neither the order page nor the course page has its own per-kind clauses
- [x] #2 A test fails when an email kind lacks an action, labels, flash wording, a preview or a menu availability
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Grilled with David on 2026-12-02: still worth doing now that TASK-191 has landed. The table is keyed by record type and kind and holds the sending action, the drawer labels and the sent/failed flash, keeping each page's current wording. It covers orders, course bookings, invoices and credit notes. One test walks the table with a generated record of each type and checks the action exists, plus the labels, flash and preview. Every kind `AdminMenuActions` offers must have an entry.
<!-- SECTION:NOTES:END -->

## Comments

<!-- COMMENTS:BEGIN -->
author: @claude
created: 2026-11-12 06:38

---

Parked (2026-11-12). TASK-193 was cut down to a small preview fix and no longer builds a drawers component, so this now depends on TASK-191 only. Revisit once TASK-191 lands; it may no longer be worth a task.

---
<!-- COMMENTS:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
`EmailDrawer.emails/0` holds every hand-sent drawer email in one table, keyed by record type and kind: the sending action, heading, button, recipient, last-sent time and the sent/failed flash. `EmailDrawer.submit/2` now puts the flash itself, so the order, course and invoice pages lost their per-kind `sent_message`/`failed_message` clauses. The invoice page's success flash went from `:info` to `:success`, like the other pages. `email_drawer_test.exs` walks the table with a real record of each type. It checks for the update action, labels, recipient, flash and preview, and checks that the order menu can offer every order email. `Preview` and `OrderLog` keep their per-kind clauses, as the task intended.
<!-- SECTION:FINAL_SUMMARY:END -->
