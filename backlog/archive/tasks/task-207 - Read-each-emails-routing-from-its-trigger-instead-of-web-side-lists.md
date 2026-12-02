---
id: TASK-207
title: Read each email's routing from its trigger instead of web-side lists
status: done
assignee: []
created_date: '2026-12-02 12:06'
updated_date: '2026-12-02 20:09'
labels:
  - wontfix
dependencies: []
priority: low
type: refactor
ordinal: 368000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Adding or renaming an email means declaring it once on its resource; the order log, order page, email drawer and previews read it from there.

**Why:** each email kind is named in about 10 places, several of them hand-copied lists in the web layer. Only `timeline_test.exs:81` keeps them honest, and a missed list shows Jennie a wrong log entry or no warning on a failed send.

## Problem

For "order details failed": `order/emails.ex:43,308`, `order.ex:1139-1144` (system bypass), `order.ex:1320-1325` (paper trail), `admin/order_log.ex:90-99` (`warning?:` list), `admin/order_detail_live.ex:34-35` (`@email_sent_events`) and `:948-962`. Also `admin/email_drawer.ex:104` `emails/0`, `email/preview.ex:188-225` and `admin/drawer_preview.ex`. Domain code also calls into the web layer: `Send*Email` changes and `Email.Preview` call `EdenflowersWeb.PaymentLink.url_for`.

## Direction

A per-resource email catalogue in core, derived from `AshOban.Info.oban_triggers/1` where possible: kind, send action, failure action, sent/failed stamp fields, load, builder. Visible wording stays in the web layer, keyed by kind. Keeps ADR 0005 and 0006: only routing metadata moves.

## Open

- Worth it? It pays off only if more emails are coming. Policies and paper-trail lists stay in `order.ex` by design (its moduledoc), so the catalogue can't absorb those.

Found in the architecture review of 2 December 2026.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 OrderLog, the order page, EmailDrawer and Email.Preview read email kinds from one catalogue
- [ ] #2 A test fails when a trigger has no catalogue entry
<!-- AC:END -->

## Comments

<!-- COMMENTS:BEGIN -->
author: @claude
created: 2026-12-02 20:09

---

Won't fix. A catalogue derived from the triggers is a large refactor that only pays off if more emails are coming, and the policy and paper-trail lists stay in order.ex anyway. timeline_test.exs already catches the drift that matters most.

---
<!-- COMMENTS:END -->
