defmodule Edenflowers.Payments.Changes.RecordPayment do
  @moduledoc """
  Records the money an order or course registration action took or handed
  back as a `Payment`.

  Options:

    * `:amount` - the argument holding the amount.
    * `:method` - the payment method; read from the `:payment_method`
      argument when not given.
    * `:goodwill` - whether it's a goodwill refund; read from the `:goodwill`
      argument when not given, as an undo of one is goodwill too.
    * `:stripe_app` - whether it's a Stripe app payment Jennie linked herself.

  A refund carries the `:note` argument, Jennie's reason. A `:paid_at`
  argument dates the payment, such as when a Stripe app payment was charged.

  Stripe ids come from the `:payment_intent_id` and `:stripe_refund_id`
  arguments, and the payment an undo takes back from `:reverses_payment_id`,
  where the action has them, and a Stripe payment's method from
  the `:paid_with` argument (see `Edenflowers.Payments.paid_with/1`).
  """
  use Ash.Resource.Change

  alias Edenflowers.Orders.Order
  alias Edenflowers.Payments.Payment

  # Whatever the caller loaded about the money is stale now.
  @payable_fields [
    :amount_paid,
    :amount_held,
    :paid_outside_stripe,
    :paid_by_voucher,
    :balance,
    :refunded?,
    :settled?,
    :to_collect?,
    :to_refund?
  ]

  @impl true
  def change(changeset, opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, record ->
      method = opts[:method] || Ash.Changeset.get_argument(changeset, :payment_method)
      goodwill = Keyword.get_lazy(opts, :goodwill, fn -> Map.get(changeset.arguments, :goodwill) || false end)

      payment =
        Payment
        |> Ash.Changeset.for_create(
          :record,
          changeset
          |> paid_with(method)
          |> Map.merge(paid_at(changeset))
          |> Map.merge(%{
            Edenflowers.Payments.parent_key(record) => record.id,
            amount: Ash.Changeset.get_argument(changeset, opts[:amount]),
            method: method,
            payment_intent_id: Map.get(changeset.arguments, :payment_intent_id),
            stripe_refund_id: Map.get(changeset.arguments, :stripe_refund_id),
            reverses_payment_id: Map.get(changeset.arguments, :reverses_payment_id),
            gift_voucher_id: Map.get(changeset.arguments, :gift_voucher_id),
            goodwill: goodwill,
            stripe_app: Keyword.get(opts, :stripe_app, false),
            note: Map.get(changeset.arguments, :note)
          })
        )
        |> Ash.create(authorize?: false)

      case payment do
        {:ok, _payment} -> reload(record)
        error -> error
      end
    end)
  end

  @doc "Reloads what a new payment changed on an order or booking, so the caller doesn't read stale money."
  def reload(%Order{} = order),
    do: Ash.load(order, [:payment_status | @payable_fields], authorize?: false, reuse_values?: false)

  def reload(registration), do: Ash.load(registration, @payable_fields, authorize?: false, reuse_values?: false)

  # Without it, the payment is dated now.
  defp paid_at(changeset) do
    case Map.get(changeset.arguments, :paid_at) do
      nil -> %{}
      paid_at -> %{paid_at: paid_at}
    end
  end

  # A refund isn't something the customer paid with.
  defp paid_with(changeset, :stripe) do
    if Map.has_key?(changeset.arguments, :stripe_refund_id),
      do: %{},
      else: Map.get(changeset.arguments, :paid_with, %{})
  end

  defp paid_with(_changeset, method), do: %{payment_method_type: to_string(method)}
end
