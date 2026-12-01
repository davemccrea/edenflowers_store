---
id: TASK-202.4
title: Retire Repeating orders
status: done
assignee: []
created_date: '2026-12-01 12:23'
updated_date: '2026-12-01 12:44'
labels: []
dependencies: []
parent_task_id: TASK-202
type: chore
ordinal: 373000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
**Why:** Two ways to sell recurring flowers is the confusion TASK-202 removes. No Repeating order has been created in production, so it can go now, before anyone starts one that would need converting.

1. Remove `OrderRepeat`, its Oban job and table, `StartRepeat`, the Repeat field on the Custom Order form, the Repeat fact and Stop repeating on the order page, Also stop repeating when cancelling, the `repeat_failed` shop notice, the orders-list Repeats badge and Show filter, and task-201's grouping by Repeating order. Drop `order_repeat_id` from orders.
2. Remove Repeating order from CONTEXT.md, and its mention in the Invoice entry.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 OrderRepeat and everything only it used are removed, with a migration dropping its table and orders.order_repeat_id
- [x] #2 Several orders can still be invoiced together when they share a customer account
- [x] #3 CONTEXT.md no longer describes Repeating orders
<!-- AC:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
Removed Repeating orders before any was created in production: OrderRepeat, its daily job, StartRepeat and StopRepeat, the Repeat field on the Custom Order form, the Repeat fact and Stop repeating on the order page, Also stop repeating when cancelling, the repeat_failed shop notice, the orders-list Repeats badge and Show filter, and task-201's grouping of account-less orders by Repeating order (orders now share an invoice only within one customer account). Migration 20261201124002 drops orders.order_repeat_id, then order_repeats, and its down recreates both. Seeds place Kukka's two lobby-flower orders directly and Café Ruusu as a single order; CONTEXT.md loses the Repeating order entry. Full Elixir suite passes.
<!-- SECTION:FINAL_SUMMARY:END -->
