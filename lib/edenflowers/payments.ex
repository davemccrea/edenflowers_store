defmodule Edenflowers.Payments do
  @moduledoc """
  Takes Stripe payments for orders and course bookings.

  `complete/1` is shared by the Stripe webhook and the reconciliation job, so
  either may run first or both may run. Unique Stripe IDs prevent recording
  money twice, and the applicable email is queued in the same transaction.

  A PaymentIntent names what it pays for in its metadata, as `order_id` or
  `course_registration_id`. Pending checkout commits a purchase; later money on
  placed/confirmed/cancelled purchases only updates the ledger and Balance.
  Checkout still checks the attached intent. See `Edenflowers.Payments.Errors`.
  """
  use Ash.Domain,
    otp_app: :edenflowers,
    extensions: [AshAdmin.Domain]

  admin do
    show?(true)
  end

  resources do
    resource Edenflowers.Payments.Payment

    resource Edenflowers.Payments.GiftVoucher do
      define :create_gift_voucher, action: :create
      define :get_gift_voucher_by_code, action: :by_code, args: [:code]
      define :change_gift_voucher_last_day, action: :change_last_day, args: [:expires_on]
    end

    resource Edenflowers.Payments.Invoice do
      define :search_invoices, action: :search, args: [:term]
      define :search_invoice_customers, action: :previous_customers, args: [{:optional, :term}]
      define :find_invoice_customers, action: :find_customers, args: [{:optional, :term}]
      define :create_invoice, action: :create
      define :create_invoice_for_orders, action: :create_for_orders, args: [:order_ids]
      define :update_invoice_draft, action: :update_draft
      define :destroy_invoice_draft, action: :destroy_draft
      define :issue_invoice, action: :issue
      define :record_invoice_payment, action: :record_payment, args: [:amount]
      define :undo_invoice_payment, action: :undo_payment, args: [:payment_id]
      define :send_invoice, action: :send
      define :get_invoice, action: :read, get_by: [:id]
      define :list_open_invoices, action: :open_at, args: [:date]

      define :invoices_awaiting_bank_payment, action: :awaiting_bank_payment, args: [:reference_number, :booked_on]

      define :settle_invoice_from_bank,
        action: :settle_from_bank,
        args: [:reference_number, :amount, :booked_on, :bank_transaction_id]
    end

    resource Edenflowers.Payments.Invoice.Version

    resource Edenflowers.Payments.InvoiceOrder

    resource Edenflowers.Payments.CreditNote.Version

    resource Edenflowers.Payments.CreditNote do
      define :cancel_invoice, action: :create
      define :send_credit_note, action: :send
      define :get_credit_note, action: :read, get_by: [:id]
      define :list_credit_notes_dated_between, action: :dated_between, args: [:first, :last]
    end
  end

  require Logger
  require Ash.Query
  import Edenflowers.Actors

  alias Edenflowers.Accounts
  alias Edenflowers.Accounts.User
  alias Edenflowers.Courses
  alias Edenflowers.Courses.CourseRegistration
  alias Edenflowers.External.StripeAPI
  alias Edenflowers.Orders
  alias Edenflowers.Orders.Order
  alias Edenflowers.Payments.Errors.AlreadyPaid
  alias Edenflowers.Payments.Errors.PaymentIntentMismatch
  alias Edenflowers.Payments.Payment
  alias Edenflowers.Translations

  @metadata_keys ["order_id", "course_registration_id"]
  # How far back Jennie can link a payment she took in the Stripe app.
  @stripe_app_days 60

  @doc """
  Returns the PaymentIntent client secret for an order or course booking,
  creating the PaymentIntent on first call. It needs `balance` loaded, or
  `stripe_amount` at checkout, before anything has been paid.
  """
  def setup(%{payment_intent_id: nil} = payable, actor) do
    case create_payment_intent(payable, actor) do
      {:ok, payment_intent} ->
        persist_payment_intent(payable, payment_intent)

      {:error, reason} ->
        Logger.error("Failed to create payment intent for #{describe(payable)}: #{inspect(reason)}")
        {:error, :payment_intent_create_failed}
    end
  end

  def setup(%Order{} = order, actor) do
    with {:ok, payment_intent} <- retrieve_payment_intent(order),
         {:ok, loaded_order} <- Ash.load(order, :subscription?, actor: system_actor()),
         {:ok, customer_id} <- saved_card_customer(loaded_order, actor) do
      if payment_intent_fits?(payment_intent, loaded_order, customer_id) do
        {:ok, order, payment_intent.client_secret}
      else
        replace_payment_intent(loaded_order, payment_intent, actor)
      end
    end
  end

  def setup(payable, _actor) do
    with {:ok, payment_intent} <- retrieve_payment_intent(payable) do
      {:ok, payable, payment_intent.client_secret}
    end
  end

  defp retrieve_payment_intent(payable) do
    case StripeAPI.impl().retrieve_payment_intent(payable) do
      {:ok, payment_intent} ->
        {:ok, payment_intent}

      {:error, reason} ->
        Logger.error("Failed to retrieve payment intent for #{describe(payable)}: #{inspect(reason)}")
        {:error, :payment_intent_retrieve_failed}
    end
  end

  defp replace_payment_intent(order, payment_intent, actor) do
    with {:ok, %{status: "canceled"}} <- StripeAPI.impl().cancel_payment_intent(payment_intent),
         {:ok, _order} <-
           Orders.mark_payment_cancelled(order, payment_intent.id, actor: system_actor()),
         {:ok, order} <- Orders.get_order_for_checkout(order.id, actor: actor) do
      setup(order, actor)
    else
      result ->
        Logger.error("Failed to replace payment intent for #{describe(order)}: #{inspect(result)}")
        {:error, :payment_intent_replace_failed}
    end
  end

  # A subscription cart saves its card to a Stripe Customer, so later
  # deliveries can be charged without the customer present.
  defp create_payment_intent(%Order{} = order, actor) do
    amount_cents = StripeAPI.to_stripe_amount(expected_amount(order))
    metadata = %{"order_id" => order.id}

    with {:ok, order} <- Ash.load(order, :subscription?, actor: system_actor()) do
      create_order_payment_intent(order, amount_cents, metadata, actor)
    end
  end

  defp create_payment_intent(payable, _actor) do
    StripeAPI.impl().create_payment_intent(
      StripeAPI.to_stripe_amount(expected_amount(payable)),
      %{metadata_key(payable) => payable.id},
      nil
    )
  end

  defp create_order_payment_intent(%{subscription?: true} = order, amount_cents, metadata, _actor) do
    with {:ok, customer} <-
           StripeAPI.impl().create_customer(%{email: order.customer_email, name: order.customer_name}) do
      StripeAPI.impl().create_payment_intent_saving_card(amount_cents, metadata, customer.id)
    end
  end

  defp create_order_payment_intent(order, amount_cents, metadata, actor) do
    with {:ok, customer_id} <- saved_card_customer(order, actor) do
      create_one_off_payment_intent(amount_cents, metadata, customer_id, actor)
    end
  end

  # A Customer deleted in Stripe would block every checkout for the user, so
  # forget it and let them pay without saved cards. The next checkout gives
  # them a new Customer and replaces this PaymentIntent.
  defp create_one_off_payment_intent(amount_cents, metadata, customer_id, actor) do
    case StripeAPI.impl().create_payment_intent(amount_cents, metadata, customer_id) do
      {:error, error} = result ->
        if StripeAPI.missing_customer?(error) do
          forget_stripe_customer(actor, customer_id)
          StripeAPI.impl().create_payment_intent(amount_cents, metadata, nil)
        else
          result
        end

      result ->
        result
    end
  end

  defp forget_stripe_customer(user, customer_id) do
    Logger.warning("Stripe Customer #{customer_id} of user #{user.id} no longer exists; forgetting it")

    case Accounts.forget_stripe_customer(user, actor: user) do
      {:ok, _user} -> :ok
      {:error, reason} -> Logger.error("Failed to forget Stripe Customer of user #{user.id}: #{inspect(reason)}")
    end
  end

  # The one-off PaymentIntent must carry exactly the signed-in user's Customer:
  # one opened before they signed in can't show their saved cards, and one
  # left over after they signed out would pay onto their Customer.
  # Subscriptions keep a Customer of their own.
  defp payment_intent_fits?(payment_intent, order, customer_id) do
    saves_for_subscription? = Map.get(payment_intent, :setup_future_usage) == "off_session"

    order.subscription? == saves_for_subscription? and
      (order.subscription? or Map.get(payment_intent, :customer) == customer_id)
  end

  # The Customer always comes from the signed-in actor, never from params, so
  # nobody can see or charge someone else's cards. Subscriptions keep a
  # Customer of their own, so removing a saved card can't break one.
  defp saved_card_customer(%Order{subscription?: false}, %User{} = user) do
    case Accounts.ensure_stripe_customer(user, actor: user) do
      {:ok, user} ->
        {:ok, user.stripe_customer_id}

      {:error, reason} ->
        Logger.error("Failed to get a Stripe Customer for user #{user.id}: #{inspect(reason)}")
        {:error, :stripe_customer_failed}
    end
  end

  defp saved_card_customer(_order, _actor), do: {:ok, nil}

  @doc """
  Returns the client secret of a CustomerSession that lets the Payment Element
  show, save and remove the signed-in customer's cards, giving the user a
  Stripe Customer if they have none.

  Returns nil for a guest or a subscription, and when Stripe can't make one:
  saved cards are a convenience, and the customer can still type a card.
  """
  def customer_session(%Order{} = order, %User{} = user) do
    with {:ok, %{subscription?: false}} <- Ash.load(order, :subscription?, actor: system_actor()),
         {:ok, %{stripe_customer_id: customer_id}} when is_binary(customer_id) <-
           Accounts.ensure_stripe_customer(user, actor: user) do
      create_customer_session(order, user, customer_id)
    else
      {:ok, _subscription_or_no_customer} ->
        nil

      {:error, reason} ->
        Logger.error("Failed to look up the Stripe Customer for #{describe(order)}: #{inspect(reason)}")
        nil
    end
  end

  def customer_session(_order, _guest), do: nil

  defp create_customer_session(order, user, customer_id) do
    case StripeAPI.impl().create_customer_session(customer_id) do
      {:ok, session} ->
        session.client_secret

      {:error, reason} ->
        if StripeAPI.missing_customer?(reason), do: forget_stripe_customer(user, customer_id)
        Logger.error("Failed to create CustomerSession for #{describe(order)}: #{inspect(reason)}")
        nil
    end
  end

  @doc """
  Brings the PaymentIntent of an order or booking up to what it owes now, or
  makes one, and returns its client secret as `setup/2` does. Only the
  preparing actions call it, once they've reloaded the record and checked it
  may pay.
  """
  def prepare(payable, actor) do
    with :ok <- update_amount(payable), do: setup(payable, actor)
  end

  # With no existing PaymentIntent, setup/2 will create one for the current amount.
  defp update_amount(%{payment_intent_id: nil}), do: :ok

  defp update_amount(payable) do
    case StripeAPI.impl().update_payment_intent(
           payable.payment_intent_id,
           StripeAPI.to_stripe_amount(expected_amount(payable))
         ) do
      {:ok, _payment_intent} -> :ok
      error -> error
    end
  end

  @doc """
  Completes whatever a succeeded PaymentIntent paid for. The amount paid is
  kept even when it differs from what is owed, and the difference is left as
  a balance for Jennie to collect or refund.

  Returns `{:ok, :completed}` when this call completed it, or
  `{:ok, :already_completed}`.
  """
  def complete(payment_intent) do
    with {:ok, {_key, id} = ref} <- find_payable(payment_intent) do
      amount_paid = StripeAPI.from_stripe_amount(payment_intent.amount_received)

      case complete_payable(ref, payment_intent, amount_paid, paid_with(payment_intent)) do
        :already_recorded ->
          {:ok, :already_completed}

        {:ok, _record} ->
          Logger.info(
            "Completed #{describe(ref)} for PaymentIntent #{payment_intent.id} " <>
              "(#{payment_intent.amount_received} cents)"
          )

          {:ok, :completed}

        {:error, error} ->
          completion_failed(error, payment_intent, id)
      end
    end
  end

  defp completion_failed(error, payment_intent, id) do
    cond do
      find_error(error, AlreadyPaid) ->
        {:ok, :already_completed}

      # Another completion may have recorded this payment while our action failed.
      # Checkout can fail because the winner cleared the attached PaymentIntent;
      # payment-link processing can hit the unique payment_intent_id constraint.
      recorded?(payment_intent.id) ->
        {:ok, :already_completed}

      mismatch = find_error(error, PaymentIntentMismatch) ->
        {:error, {:payment_intent_mismatch, id, mismatch.expected, mismatch.actual}}

      true ->
        {:error, {:payment_update_failed, id, error}}
    end
  end

  @doc "Clears a canceled PaymentIntent so its order or booking can open a fresh one."
  def cancel(payment_intent) do
    with {:ok, {_key, id} = ref} <- find_payable(payment_intent) do
      case cancel_payable(ref, payment_intent.id) do
        {:ok, record} ->
          Logger.info("Cleared canceled payment for #{describe(ref)} (PaymentIntent #{payment_intent.id})")
          {:ok, record}

        {:error, error} ->
          cancel_failed(error, id)
      end
    end
  end

  # A PaymentIntent the order has moved on from, such as the one a payment
  # link drops when Jennie records a payment.
  defp cancel_failed(error, id) do
    if find_error(error, PaymentIntentMismatch),
      do: {:ok, :unchanged},
      else: {:error, {:payment_update_failed, id, error}}
  end

  @doc """
  Records a refund made in the Stripe dashboard against the order or course
  booking it paid for. Refunds not yet succeeded are left alone; Stripe sends
  `refund.updated` once a pending refund goes through. A succeeded refund for
  one of our PaymentIntents whose payment hasn't been recorded yet returns an
  error, so Stripe retries instead of losing an out-of-order refund event.

  A cancel's refund says in its metadata that it was owed, so it's recorded
  as that even before the cancellation it pays for commits. One Jennie
  entered carries her note; it and one made in the dashboard are split, and
  the part beyond what was owed back is goodwill.
  """
  def record_stripe_refund(%{status: "succeeded", payment_intent: payment_intent_id} = refund)
      when is_binary(payment_intent_id) do
    with {:ok, payment} <- find_payment(payment_intent_id),
         false <- refund_recorded?(refund.id),
         amount = Decimal.negate(StripeAPI.from_stripe_amount(refund.amount)),
         {:ok, record} <- record_refund_against(payment, refund, amount) do
      Logger.info("Recorded Stripe refund #{refund.id} of #{refund.amount} cents for #{describe(record)}")
      {:ok, :recorded}
    else
      :not_found -> refund_before_payment(payment_intent_id)
      true -> {:ok, :already_recorded}
      {:error, error} -> recorded_meanwhile_or_error(refund.id, error)
    end
  end

  def record_stripe_refund(_refund), do: {:ok, :ignored}

  # Stripe doesn't guarantee event order. Only acknowledge an unknown payment
  # after checking that it isn't one of ours still waiting for its success event.
  defp refund_before_payment(payment_intent_id) do
    with {:ok, payment_intent} <- StripeAPI.impl().retrieve_payment_intent(%{payment_intent_id: payment_intent_id}) do
      case find_payable(payment_intent) do
        {:ok, _ref} -> {:error, {:payment_not_recorded, payment_intent_id}}
        {:error, :unknown_payable} -> {:ok, :ignored}
      end
    end
  end

  defp record_refund_against(payment, refund, amount) do
    metadata = Map.get(refund, :metadata) || %{}

    input = %{
      stripe_refund_id: refund.id,
      amount: amount,
      goodwill: goodwill_reason?(metadata["reason"]),
      note: metadata["note"]
    }

    with {:ok, payment} <- Ash.load(payment, [:order, :course_registration], actor: system_actor()) do
      (payment.order || payment.course_registration)
      |> Ash.Changeset.for_update(:record_stripe_refund, input, actor: system_actor())
      |> Ash.update()
    end
  end

  defp goodwill_reason?("owed"), do: false
  defp goodwill_reason?(_entered_or_made_in_dashboard), do: nil

  # The webhook and the order page can record the same refund at once; the
  # unique stripe_refund_id turns the loser's insert into an error.
  defp recorded_meanwhile_or_error(refund_id, error) do
    if refund_recorded?(refund_id),
      do: {:ok, :already_recorded},
      else: {:error, {:refund_record_failed, refund_id, error}}
  end

  defp stripe_refunds(payable) do
    payable
    |> payments_query()
    |> Ash.Query.filter(not is_nil(payment_intent_id) and amount > 0 and is_nil(unlinked_at))
    |> Ash.read!(authorize?: false)
    |> Enum.reduce_while({:ok, []}, fn payment, {:ok, acc} ->
      case StripeAPI.impl().list_refunds(payment.payment_intent_id) do
        {:ok, refunds} -> {:cont, {:ok, [{payment, refunds} | acc]}}
        error -> {:halt, error}
      end
    end)
  end

  defp record_refunds(refunds_by_payment) do
    refunds_by_payment
    |> all_refunds()
    |> Enum.reduce_while({:ok, 0}, fn refund, {:ok, recorded} ->
      case record_stripe_refund(refund) do
        {:ok, :recorded} -> {:cont, {:ok, recorded + 1}}
        {:ok, _ignored_or_already_recorded} -> {:cont, {:ok, recorded}}
        error -> {:halt, error}
      end
    end)
  end

  @doc """
  Refunds `amount` through Stripe, newest Stripe payment first, as far as
  its Stripe payments cover it, with `note` in the refund's metadata.
  Refunds that succeed at once are recorded here, by `record_stripe_refund/1`,
  which counts what was owed back as an ordinary refund and the rest as
  goodwill; pending ones arrive through the refund webhook.

  Succeeded refunds missing from our records are recorded first, and the
  idempotency key covers two clicks racing each other.
  """
  def refund_amount(payable, amount, note) do
    refund(payable, fn _payable -> amount end, {:refund, note})
  end

  @doc """
  Refunds through Stripe, as `refund_amount/3` does, everything still held
  apart from `kept`, for an order or booking that will not go ahead. Money
  paid in person is left for Jennie to hand back.

  Worked out from what's still held, and pending refunds are taken off it,
  so a retry after the first attempt's refunds went through never refunds
  twice.
  """
  def refund_all_but_kept(payable, kept) do
    refund(payable, fn payable -> Decimal.sub(payable.amount_held, kept) end)
  end

  defp refund(%resource{id: id} = payable, owed, kind \\ :balance) do
    with {:ok, refunds_by_payment} <- stripe_refunds(payable),
         {:ok, _recorded} <- record_refunds(refunds_by_payment),
         {:ok, payable} <- Ash.get(resource, id, load: [:balance, :amount_held], authorize?: false) do
      owed_cents = StripeAPI.to_stripe_amount(Decimal.max(owed.(payable), 0))
      payment_count = payable |> payments_query() |> Ash.count!(authorize?: false)

      {owed_cents, key, metadata} = refund_terms(kind, owed_cents, refunds_by_payment, "#{id}-#{payment_count}")

      refunds_by_payment
      |> Enum.sort_by(fn {payment, _refunds} -> payment.paid_at end, {:desc, DateTime})
      |> refund_from(owed_cents, key, metadata, [])
    end
  end

  defp refund_terms(:balance, cents, refunds_by_payment, key),
    do: {cents - pending_cents(refunds_by_payment), key, %{"reason" => "owed"}}

  # A refund Jennie enters is new money on top of any pending refund, so those
  # aren't taken off it, and its amount is in the key so two different ones
  # don't collide.
  defp refund_terms({:refund, note}, cents, _refunds_by_payment, key) do
    metadata = if note, do: %{"reason" => "refund", "note" => note}, else: %{"reason" => "refund"}
    {cents, "#{key}-#{cents}", metadata}
  end

  defp pending_cents(refunds_by_payment) do
    refunds_by_payment
    |> all_refunds()
    |> Enum.reject(&(&1.status in ["succeeded", "failed", "canceled"]))
    |> Enum.map(& &1.amount)
    |> Enum.sum()
  end

  defp all_refunds(refunds_by_payment), do: Enum.flat_map(refunds_by_payment, fn {_payment, refunds} -> refunds end)

  defp refund_from(_refunds_by_payment, left_cents, _key, _metadata, refunds) when left_cents <= 0,
    do: {:ok, Enum.reverse(refunds)}

  defp refund_from([], _left_cents, _key, _metadata, refunds), do: {:ok, Enum.reverse(refunds)}

  defp refund_from([{payment, existing_refunds} | rest], left_cents, key, metadata, refunds) do
    case Kernel.min(left_cents, refundable_cents(payment, existing_refunds)) do
      0 ->
        refund_from(rest, left_cents, key, metadata, refunds)

      cents ->
        with {:ok, refund} <-
               StripeAPI.impl().create_refund(
                 payment.payment_intent_id,
                 cents,
                 "refund-#{key}-#{payment.payment_intent_id}",
                 metadata
               ),
             {:ok, _outcome} <- record_stripe_refund(Map.put(refund, :metadata, metadata)) do
          refund_from(rest, left_cents - cents, key, metadata, [refund | refunds])
        end
    end
  end

  defp refundable_cents(payment, refunds) do
    refunded =
      refunds
      |> Enum.reject(&(&1.status in ["failed", "canceled"]))
      |> Enum.map(& &1.amount)
      |> Enum.sum()

    Kernel.max(StripeAPI.to_stripe_amount(payment.amount) - refunded, 0)
  end

  defp payments_query(payable), do: Ash.Query.do_filter(Payment, %{parent_key(payable) => payable.id})

  @doc "The `Payment` attribute that points at an order or course registration."
  def parent_key(%Order{}), do: :order_id
  def parent_key(%CourseRegistration{}), do: :course_registration_id

  @doc "Loads the order or booking named by a job's `order_id` or `course_registration_id`, ready for customer emails."
  def get_for_customer_email!(%{"order_id" => id}),
    do: Ash.get!(Order, id, action: :for_customer_email, actor: system_actor())

  # A booking's course is in the booking's own language.
  def get_for_customer_email!(%{"course_registration_id" => id}) do
    CourseRegistration
    |> Ash.get!(id, action: :for_customer_email, actor: system_actor())
    |> Translations.in_own_locale()
  end

  defp find_payment(payment_intent_id) do
    payment =
      Payment
      |> Ash.Query.filter(payment_intent_id == ^payment_intent_id and is_nil(unlinked_at))
      |> Ash.read_one(authorize?: false)

    case payment do
      {:ok, nil} -> :not_found
      result -> result
    end
  end

  defp refund_recorded?(refund_id) do
    Payment
    |> Ash.Query.filter(stripe_refund_id == ^refund_id)
    |> Ash.exists?(authorize?: false)
  end

  @doc """
  Asks Stripe about an order or course booking whose webhook may have been
  missed, and completes it if its PaymentIntent succeeded.

  The ten-minute schedulers include cancelled parents with attached intents,
  using updated_at older than five minutes and newer than seven days. They
  cannot discover an intent whose reference is missing or aged out. After
  verifying the parent/Stripe metadata, a developer can explicitly call
  `reconcile/1` for an attached intent or `complete/1` with a retrieved succeeded
  intent outside that window. Follow the backup-first production procedure.
  """
  def reconcile(payable) do
    case StripeAPI.impl().retrieve_payment_intent(payable) do
      {:ok, %{status: "succeeded"} = payment_intent} -> complete(payment_intent)
      {:ok, _not_succeeded} -> {:ok, :not_succeeded}
      {:error, reason} -> {:error, {:payment_intent_retrieve_failed, payable.id, reason}}
    end
  end

  defp persist_payment_intent(payable, payment_intent) do
    # Customers never update a placed order or a booking, and the record was
    # already read with their actor, so the system actor stores the id.
    case Ash.update(payable, %{payment_intent_id: payment_intent.id},
           action: :add_payment_intent_id,
           actor: system_actor()
         ) do
      {:ok, payable} ->
        Logger.info(
          "Created PaymentIntent #{payment_intent.id} for #{describe(payable)} (#{payment_intent.amount} cents)"
        )

        {:ok, payable, payment_intent.client_secret}

      {:error, reason} ->
        StripeAPI.impl().cancel_payment_intent(payment_intent)
        Logger.error("Failed to persist payment_intent_id for #{describe(payable)}: #{inspect(reason)}")
        {:error, :payment_intent_persist_failed}
    end
  end

  defp metadata_key(%Order{}), do: "order_id"
  defp metadata_key(%CourseRegistration{}), do: "course_registration_id"

  # A payment link loads the balance, so it charges what is still owed.
  # Checkout loads what Stripe is to charge: the price less what a Gift
  # voucher will pay once it's placed.
  defp expected_amount(%{balance: %Decimal{} = balance}), do: balance
  defp expected_amount(%{stripe_amount: %Decimal{} = stripe_amount}), do: stripe_amount

  # A recorded PaymentIntent is a redelivery. Otherwise a checkout payment
  # places the order or confirms the booking, and a payment link payment only
  # records the money.
  defp complete_payable(ref, payment_intent, amount_paid, paid_with) do
    with {:ok, payable} <- get_payable(ref) do
      cond do
        recorded?(payment_intent.id) ->
          :already_recorded

        link_payment?(payable) ->
          Ash.update(
            payable,
            %{payment_intent_id: payment_intent.id, amount_paid: amount_paid, paid_with: paid_with},
            action: :record_link_payment,
            actor: system_actor()
          )

        true ->
          complete_checkout(payable, payment_intent, amount_paid, paid_with)
      end
    end
  end

  defp get_payable({"order_id", id}), do: Orders.get_order_by_id(id, actor: system_actor())
  defp get_payable({"course_registration_id", id}), do: Courses.get_registration_by_id(id, actor: system_actor())

  # Once committed or cancelled, money changes only the ledger, not the commitment.
  defp link_payment?(%Order{state: state}), do: state == :placed
  defp link_payment?(%CourseRegistration{status: status}), do: status in [:confirmed, :cancelled]

  defp complete_checkout(%Order{} = order, payment_intent, amount_paid, paid_with) do
    Orders.finalize_checkout(
      order,
      payment_intent.id,
      %{
        amount_paid: amount_paid,
        paid_with: paid_with,
        stripe_customer_id: Map.get(payment_intent, :customer),
        stripe_payment_method_id: Map.get(payment_intent, :payment_method)
      },
      actor: system_actor()
    )
  end

  defp complete_checkout(%CourseRegistration{} = registration, payment_intent, amount_paid, paid_with) do
    Courses.confirm_registration_payment(
      registration,
      payment_intent.id,
      %{amount_paid: amount_paid, paid_with: paid_with},
      actor: system_actor()
    )
  end

  @doc """
  What paid a PaymentIntent, as `payment_method_type`, `card_brand` and
  `card_last4`, for the receipt. Only shown, so a failed lookup gives an
  empty map rather than holding up the payment.
  """
  def paid_with(%{payment_method: payment_method_id}) when is_binary(payment_method_id) do
    case StripeAPI.impl().retrieve_payment_method(payment_method_id) do
      {:ok, payment_method} ->
        card_details(payment_method)

      {:error, reason} ->
        Logger.warning("Couldn't look up payment method #{payment_method_id}: #{inspect(reason)}")
        %{}
    end
  end

  def paid_with(_payment_intent), do: %{}

  # A card tapped on Jennie's phone in the Stripe app is `card_present`; the
  # customer paid by card all the same.
  defp card_details(%{type: "card", card: %{brand: brand, last4: last4}}),
    do: %{payment_method_type: "card", card_brand: brand, card_last4: last4}

  defp card_details(%{type: "card_present", card_present: %{brand: brand, last4: last4}}),
    do: %{payment_method_type: "card", card_brand: brand, card_last4: last4}

  defp card_details(%{type: type}) when is_binary(type), do: %{payment_method_type: type}
  defp card_details(_unknown), do: %{}

  @doc """
  The payments Jennie took in the Stripe app over the last #{@stripe_app_days} days that no
  order or booking has yet, newest first, for her to link to one: each with its
  `id`, `amount`, `paid_at` and card. A PaymentIntent the shop made names its
  purchase in its metadata, so only one without is offered.
  """
  def stripe_app_payments do
    from = DateTime.utc_now() |> DateTime.add(-@stripe_app_days, :day) |> DateTime.to_unix()

    with {:ok, payment_intents} <- StripeAPI.list_payment_intents(from) do
      candidates = Enum.filter(payment_intents, &stripe_app_payment?/1)
      linked = linked_payment_intent_ids(Enum.map(candidates, & &1.id))

      {:ok,
       candidates
       |> Enum.reject(&MapSet.member?(linked, &1.id))
       |> Enum.map(&stripe_app_payment/1)}
    end
  end

  @doc "Whether `payment_intent` succeeded in euros and names nothing in the shop, as a Stripe app payment does."
  def stripe_app_payment?(payment_intent) do
    payment_intent.status == "succeeded" and payment_intent.currency == "eur" and
      match?({:error, :unknown_payable}, find_payable(payment_intent))
  end

  defp stripe_app_payment(payment_intent) do
    Map.merge(
      %{
        id: payment_intent.id,
        amount: StripeAPI.from_stripe_amount(payment_intent.amount_received),
        paid_at: DateTime.from_unix!(payment_intent.created)
      },
      card_details(payment_intent.payment_method || %{})
    )
  end

  defp linked_payment_intent_ids(payment_intent_ids) do
    Payment
    |> Ash.Query.filter(payment_intent_id in ^payment_intent_ids and is_nil(unlinked_at))
    |> Ash.Query.select([:payment_intent_id])
    |> Ash.read!(authorize?: false)
    |> MapSet.new(& &1.payment_intent_id)
  end

  @doc """
  Writes the order or booking a linked Stripe app payment pays for into its
  PaymentIntent's metadata, or with nil takes it out again, so a refund made in
  Stripe finds it. Only logged on failure: the shop's own record of the link is
  the payment itself.
  """
  def write_stripe_app_link(payment_intent_id, key, value) do
    case StripeAPI.impl().update_payment_intent_metadata(payment_intent_id, %{key => value || ""}) do
      {:ok, _payment_intent} ->
        :ok

      {:error, reason} ->
        Logger.error("Couldn't update the metadata of PaymentIntent #{payment_intent_id}: #{inspect(reason)}")
        :error
    end
  end

  @doc """
  Returns the client secret of a new SetupIntent that saves a replacement card
  to the subscription's Stripe Customer.
  """
  def setup_card_replacement(subscription) do
    with {:ok, setup_intent} <-
           StripeAPI.impl().create_setup_intent(subscription.stripe_customer_id, %{"subscription_id" => subscription.id}) do
      {:ok, setup_intent.client_secret}
    end
  end

  @doc """
  Puts the card a succeeded SetupIntent saved on the subscription named in its
  metadata, given the SetupIntent or its id. Shared by the card page's return
  URL and the `setup_intent.succeeded` webhook, so either may run first or
  both may: saving the same card again changes nothing. The actor must be
  allowed to update that subscription, so a customer can't save a card to
  someone else's from an id in a URL.
  """
  def save_subscription_card(setup_intent_id, actor) when is_binary(setup_intent_id) do
    with {:ok, setup_intent} <- StripeAPI.impl().retrieve_setup_intent(setup_intent_id) do
      save_subscription_card(setup_intent, actor)
    end
  end

  def save_subscription_card(%{status: "succeeded", metadata: %{"subscription_id" => id}} = setup_intent, actor) do
    with {:ok, subscription} <- Orders.get_subscription(id, actor: actor) do
      Orders.replace_subscription_card(subscription, setup_intent.payment_method, actor: actor)
    end
  end

  def save_subscription_card(_setup_intent, _actor), do: {:error, :not_a_saved_subscription_card}

  @doc "Whether `payment_intent_id` is already recorded as a payment that hasn't been unlinked."
  def recorded?(payment_intent_id) do
    Payment
    |> Ash.Query.filter(payment_intent_id == ^payment_intent_id and is_nil(unlinked_at))
    |> Ash.exists?(authorize?: false)
  end

  defp cancel_payable(ref, payment_intent_id) do
    with {:ok, payable} <- get_payable(ref) do
      Ash.update(payable, %{payment_intent_id: payment_intent_id},
        action: :mark_payment_cancelled,
        actor: system_actor()
      )
    end
  end

  defp find_payable(%{metadata: metadata}) when is_map(metadata) do
    Enum.find_value(@metadata_keys, {:error, :unknown_payable}, fn key ->
      case Map.get(metadata, key) do
        id when is_binary(id) and id != "" -> {:ok, {key, id}}
        _ -> nil
      end
    end)
  end

  defp find_payable(_payment_intent), do: {:error, :unknown_payable}

  defp find_error(%{errors: errors}, module), do: Enum.find(errors, &is_struct(&1, module))
  defp find_error(_error, _module), do: nil

  defp describe({key, id}), do: "#{key} #{id}"
  defp describe(payable), do: describe({metadata_key(payable), payable.id})
end
