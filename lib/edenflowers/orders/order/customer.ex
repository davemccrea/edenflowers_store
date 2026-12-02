defmodule Edenflowers.Orders.Order.Customer do
  @moduledoc """
  What a Customer does with their own placed orders from their account.
  """

  use Spark.Dsl.Fragment, of: Ash.Resource

  import Ash.Expr, only: [expr: 1]

  alias Edenflowers.Orders.Changes.NotifyShop
  alias Edenflowers.Orders.Order.Changes
  alias Edenflowers.Orders.Order.Validations
  alias Edenflowers.Payments.Changes, as: PaymentChanges

  actions do
    # Scoped to the actor by filter, not by policy: the admin bypass in policies grants
    # admins an unrestricted read, so an action named for the customer's own
    # order history has to narrow itself or it hands Jennie everyone's orders.
    read :mine do
      description "The actor's own placed orders, newest first, with what their order history shows. " <>
                    "Filtered to the actor even for an admin."

      filter expr(state == :placed and user_id == ^actor(:id))

      prepare build(
                sort: [ordered_at: :desc, inserted_at: :desc],
                load: [
                  :payment_status,
                  :unpaid?,
                  :payment_instruction,
                  :grand_total,
                  :payment_link_open?,
                  :amount_paid,
                  :cancellable_by_customer?,
                  :cancellable_until,
                  :customer_status,
                  :upcoming?,
                  :receipt_available?
                ]
              )
    end

    read :viewable do
      description "The order with this id, if the viewer may see its order page, receipt and pickup event: a " <>
                    "guest by the browser that placed it, a Customer by their account, or an admin. Anyone else " <>
                    "gets not found, even for an order still in checkout. Its policy is the access check."

      argument :id, :uuid, allow_nil?: false

      argument :visitor_id, :uuid do
        description "The visitor_id from the browser's signed session."
      end

      argument :guest_order_id, :uuid do
        description "The guest_order_id from the browser's signed session, set when Stripe sent it back from paying."
      end

      get? true

      filter expr(id == ^arg(:id))
    end

    update :cancel_by_customer do
      description "A customer cancelling their own Online Order from their account, before the Change deadline and " <>
                    "only when paid by card: refunds it all through Stripe, puts stock back and notifies the shop."

      validate Validations.CancellableByCustomer
      change set_attribute(:fulfillment_status, :cancelled)
      change {PaymentChanges.Cancel, cancelled_by: :customer}
      change {Changes.AdjustStock, direction: :return}
      change {NotifyShop, notice: :cancelled}
      require_atomic? false
    end
  end

  calculations do
    calculate :payment_instruction,
              :atom,
              # Use loaded values in Elixir rather than repeating the balance
              # calculation's dependent expressions in SQL (ADR 0007).
              fn records, _context ->
                Enum.map(records, fn record ->
                  due_at_fulfillment? =
                    record.payment_terms == :on_fulfillment and record.fulfillment_status in [:pending, :ready]

                  cond do
                    not record.unpaid? -> nil
                    record.payment_link_open? -> :pay_now
                    record.payment_terms == :invoice -> :invoice
                    due_at_fulfillment? and record.fulfillment_method == :delivery -> :on_delivery
                    due_at_fulfillment? -> :at_collection
                    true -> nil
                  end
                end)
              end do
      load [:unpaid?, :payment_link_open?]
      constraints one_of: [:pay_now, :invoice, :on_delivery, :at_collection]

      description "How the customer should pay an unpaid order, following its payment link or agreed terms. " <>
                    "Once handed over, an order no longer asks for payment in person. Nil when nothing is due " <>
                    "or no payment method was agreed."
    end
  end
end
