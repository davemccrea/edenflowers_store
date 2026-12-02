defmodule Edenflowers.Orders.Subscription.Changes.CreateOccurrence do
  @moduledoc """
  Turns the Subscription's next date into an Occurrence for that date: an
  ordinary Online Order, charged to the saved card and placed by
  `Payments.complete/1`, as a checkout payment is. An invoice subscription's
  Occurrence is instead placed uncharged on invoice terms at Jennie's fee, for
  her to bill on an Invoice. The shop calendar doesn't
  move it; Jennie delivers it anyway or moves the order to another day
  (`:delivering_on_closed_days`). The Subscription's Gift voucher pays first,
  so the card is charged only for the rest, and not at all when the voucher
  covers it. Then moves the Subscription on by one interval. A date already
  past, say after the job was down, makes no order, is reported for Jennie to
  follow up, and just moves it on. A refused card
  places the order unpaid with a payment link and holds the Subscription at
  `:payment_failed` until it is paid.

  Every step can be run again. The order is looked up by its subscription
  date before one is made, the charge's idempotency key is the subscription
  and date, and a charge an earlier attempt took is completed from Stripe
  rather than made again. So when HERE or Stripe fails, the action fails, the
  job retries, and the date stays where it is.

  A one-off change to the date is followed: a skipped delivery places no order
  (unless an earlier attempt already made one) and just moves on; a moved one's order goes on the day it was moved to,
  keeping the scheduled date as its subscription date.

  Money that moved but couldn't be recorded is logged as an error (ADR 0002);
  the retry, the webhook or `reconcile_payment` records it later.
  """
  use Ash.Resource.Change

  require Logger

  import Ash.Expr, only: [expr: 1]
  import Edenflowers.Actors

  alias Edenflowers.External.StripeAPI
  alias Edenflowers.Orders
  alias Edenflowers.Orders.Order
  alias Edenflowers.Payments

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, &occur/1)
  end

  # Only while still active: a cancel or pause made while the card was being
  # charged wins, rather than being overwritten with `:payment_failed` or a
  # new date. AshOban reads the stale update as the trigger no longer
  # applying. The Occurrence stays, as one past the change cutoff does.
  defp occur(changeset) do
    subscription = Ash.load!(changeset.data, [:next_skipped?, :next_moved_to], actor: system_actor())
    date = subscription.next_fulfillment_date
    changeset = Ash.Changeset.filter(changeset, expr(state == :active))

    case deliver(subscription, date) do
      :ok ->
        move_on(changeset, date)

      :payment_failed ->
        changeset
        |> move_on(date)
        |> AshStateMachine.transition_state(:payment_failed)

      {:error, error} ->
        Ash.Changeset.add_error(changeset, error)
    end
  end

  # Atomic, so a change Jennie makes while the card is being charged isn't
  # overwritten with what the subscription held when the job started.
  defp move_on(changeset, date) do
    Ash.Changeset.atomic_update(
      changeset,
      :next_fulfillment_date,
      expr(fragment("?::date + (? * 7)::integer", ^date, interval_weeks))
    )
  end

  # An order an earlier attempt made, maybe already charged, is finished even
  # if the delivery was skipped since: the skip only stops a new one.
  defp deliver(subscription, date) do
    case find_occurrence(subscription, date) do
      # An invoice Occurrence is placed unpaid on purpose.
      {:ok, %Order{state: :placed, payment_terms: :invoice}} -> :ok
      {:ok, %Order{state: :placed, unpaid?: true}} -> :payment_failed
      {:ok, %Order{state: :placed}} -> :ok
      {:ok, %Order{} = order} -> pay(order, subscription)
      {:ok, nil} when subscription.next_skipped? -> :ok
      {:ok, nil} -> occur_unless_missed(subscription, date)
      {:error, error} -> {:error, error}
    end
  end

  defp occur_unless_missed(subscription, date) do
    if Date.before?(subscription.next_moved_to || date, Edenflowers.ShopTime.today()) do
      Logger.error(
        "Subscription #{subscription.id} missed its delivery on #{date}: the date had passed when its " <>
          "occurrence job ran. No order was made or charged."
      )

      :ok
    else
      with {:ok, subscription} <- Ash.load(subscription, :user, actor: system_actor()),
           {:ok, order} <- create_order(subscription, date, subscription.next_moved_to || date),
           do: pay(order, subscription)
    end
  end

  defp find_occurrence(subscription, date) do
    Orders.get_occurrence(subscription.id, date,
      load: [:stripe_amount, :unpaid?],
      not_found_error?: false,
      actor: system_actor()
    )
  end

  @doc """
  Creates the Occurrence for `subscription` on its scheduled `date`, delivered
  on `fulfillment_date`, waiting at payment. Expects its `:user` loaded.
  """
  def create_order(subscription, date, fulfillment_date) do
    Orders.create_occurrence(
      %{
        subscription_id: subscription.id,
        subscription_date: date,
        product_variant_id: subscription.product_variant_id,
        user_id: subscription.user_id,
        customer_name: subscription.user.name,
        customer_email: to_string(subscription.user.email),
        locale: subscription.locale,
        customer_phone_number: subscription.customer_phone_number,
        recipient_name: subscription.recipient_name,
        recipient_phone_number: subscription.recipient_phone_number,
        delivery_address: subscription.delivery_address,
        delivery_instructions: subscription.delivery_instructions,
        fulfillment_option_id: subscription.fulfillment_option_id,
        fulfillment_date: fulfillment_date,
        gift_voucher_id: subscription.gift_voucher_id,
        fulfillment_fee_override: subscription.fulfillment_fee_override,
        payment_terms: if(subscription.payment_method == :invoice, do: :invoice)
      },
      load: [:stripe_amount],
      actor: system_actor()
    )
  end

  defp pay(order, %{payment_method: :invoice}) do
    with {:ok, _order} <- Orders.place_invoiced_occurrence(order, actor: system_actor()), do: :ok
  end

  defp pay(%Order{payment_intent_id: nil} = order, subscription) do
    if Decimal.positive?(order.stripe_amount),
      do: charge_card(order, subscription),
      else: place_paid_by_voucher(order)
  end

  # An earlier attempt charged the card but stopped before placing the order.
  defp pay(order, subscription) do
    with {:ok, payment_intent} <- StripeAPI.impl().retrieve_payment_intent(order) do
      place(order, payment_intent, subscription)
    end
  end

  defp place_paid_by_voucher(order) do
    with {:ok, _order} <- Orders.place_paid_by_voucher(order, actor: system_actor()), do: :ok
  end

  defp charge_card(order, subscription) do
    case charge(order, subscription) do
      {:ok, payment_intent} ->
        with {:ok, order} <- keep_payment_intent(order, payment_intent) do
          place(order, payment_intent, subscription)
        end

      # Declined, or the bank wants the customer to authenticate. Stripe
      # replays this answer for the same key, so a retry lands here again.
      {:error, %Stripe.Error{code: :card_error} = error} ->
        place_unpaid(order, subscription, error.message)

      {:error, error} ->
        {:error, error}
    end
  end

  defp charge(order, subscription) do
    params = %{
      customer: subscription.stripe_customer_id,
      payment_method: subscription.stripe_payment_method_id,
      metadata: %{"order_id" => order.id}
    }

    key = "sub-#{subscription.id}-#{order.subscription_date}"

    StripeAPI.impl().charge_off_session(StripeAPI.to_stripe_amount(order.stripe_amount), params, key)
  end

  defp place_unpaid(order, subscription, message) do
    Logger.warning(
      "The card for subscription #{subscription.id} was refused for order #{order.id}: #{message}. " <>
        "The order is placed unpaid and the customer emailed a payment link."
    )

    with {:ok, _order} <- Orders.place_unpaid_occurrence(order, actor: system_actor()) do
      :payment_failed
    end
  end

  defp keep_payment_intent(order, payment_intent) do
    case Orders.add_payment_intent_id(order, payment_intent.id, actor: system_actor()) do
      {:ok, order} ->
        {:ok, order}

      {:error, error} ->
        report_unplaced(order, payment_intent, error)
    end
  end

  defp place(order, %{status: "requires_action"} = payment_intent, subscription) do
    place_unpaid(order, subscription, "PaymentIntent #{payment_intent.id} requires customer authentication")
  end

  defp place(order, payment_intent, _subscription), do: place(order, payment_intent)

  defp place(order, %{status: "succeeded"} = payment_intent) do
    case Payments.complete(payment_intent) do
      {:ok, _completed_or_already_completed} -> :ok
      {:error, error} -> report_unplaced(order, payment_intent, error)
    end
  end

  defp place(order, payment_intent) do
    {:error, "PaymentIntent #{payment_intent.id} for order #{order.id} is #{payment_intent.status}, not succeeded"}
  end

  defp report_unplaced(order, payment_intent, error) do
    Logger.error(
      "Order #{order.id} was charged by PaymentIntent #{payment_intent.id} for its subscription " <>
        "but could not be placed: #{inspect(error)}"
    )

    {:error, error}
  end
end
