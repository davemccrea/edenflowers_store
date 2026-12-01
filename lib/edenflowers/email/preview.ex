defmodule Edenflowers.Email.Preview do
  @moduledoc """
  What one of Jennie's actions would email the customer, built by the real
  builder in `Edenflowers.Email` from the real order or booking, so she can
  read it before it goes. Building never sends or queues anything.

  Attachments are named, not made: the receipt PDF and the doorstep photo
  are empty stand-ins.
  """

  import Edenflowers.Actors

  alias Edenflowers.Accounts.Calculations.NamePart
  alias Edenflowers.Courses.CourseRegistration
  alias Edenflowers.Courses.CourseRegistration.Changes.PriceBooking
  alias Edenflowers.Courses.CourseRegistration.Changes.SendConfirmationEmail
  alias Edenflowers.Courses.CourseRegistration.Changes.SendPaymentLinkEmail
  alias Edenflowers.Email
  alias Edenflowers.Email.Edits
  alias Edenflowers.Fulfillment
  alias Edenflowers.Orders.Order
  alias Edenflowers.Orders.Order.Changes.SendFulfillmentEmail
  alias Edenflowers.Orders.Order.Changes.SendOrderDetailsEmail
  alias Edenflowers.Orders.Order.Changes.SendReceiptEmail
  alias Edenflowers.Orders.Subscription
  alias Edenflowers.Orders.Subscription.Changes.SendSubscriptionCancelledEmail
  alias Edenflowers.Payments.Changes.Cancel
  alias Edenflowers.Payments.Changes.SendInvoice
  alias Edenflowers.Payments.Changes.SendPaymentReceivedEmail
  alias Edenflowers.Payments.CreditNote
  alias Edenflowers.Payments.Invoice
  alias Edenflowers.Payments.InvoicePdf
  alias Edenflowers.Translations

  @doc """
  The email `kind` would send for `record`, in the customer's language.
  `inputs` holds what Jennie has entered so far, for some
  kinds: the `refund` amount, the cancellation `charge`, the
  `payment_method` or whether the `photo?` goes with it (else what
  `:mark_fulfilled` stored). A payment link that sending opens shows
  `Edits.placeholder_token/0` as its token.
  """
  def build(:invoice, %Invoice{} = invoice, _inputs), do: build_invoice(invoice)

  def build(:credit_note, %CreditNote{} = credit_note, _inputs),
    do: credit_note |> Ash.load!(:invoice, authorize?: false) |> build_credit_note()

  def build(kind, %Order{} = order, inputs) do
    order = Ash.load!(order, order_load(kind), authorize?: false, reuse_values?: false)
    order_email(kind, order, inputs)
  end

  def build(:subscription_cancelled, %Subscription{} = subscription, _inputs) do
    subscription = SendSubscriptionCancelledEmail.load_for_send(subscription)
    Email.subscription_cancelled(subscription, SendSubscriptionCancelledEmail.charged_on(subscription))
  end

  def build(kind, %CourseRegistration{} = registration, inputs) do
    registration
    |> Ash.load!(booking_load(kind), actor: system_actor(), reuse_values?: false)
    |> translated()
    |> then(&booking_email(kind, &1, inputs))
  end

  @doc """
  The Order details or Order updated email for an order Jennie is entering
  or editing, from the form's `changeset` and its `price` from
  `Edenflowers.Orders.quote_entered_order/3`, before anything is saved. `order` is the
  order being edited, or nil.
  """
  def build_entered(kind, changeset, price, order) do
    {:ok, entered} = Ash.Changeset.apply_attributes(changeset, force?: true)

    entered = %{
      entered
      | customer_first_name: NamePart.first(entered.customer_name),
        line_items: Enum.map(price.lines, &Map.put(&1, :subtotal, &1.total)),
        fulfillment_fee: price.fulfillment_fee,
        grand_total: price.total,
        amount_paid: price.paid,
        balance: price.balance
    }

    url = if entered_link?(entered, order), do: link_url(entered)

    SendOrderDetailsEmail.email(entered, kind, url)
  end

  @doc """
   The confirmation email for a booking Jennie is entering for `course`, from
  the form's `changeset`, before anything is saved.
  """
  def build_entered_booking(changeset, course) do
    {:ok, entered} = Ash.Changeset.apply_attributes(changeset, force?: true)
    seats = entered.seats || 1
    amount_paid = Ash.Changeset.get_argument(changeset, :amount) || Decimal.new(0)

    entered =
      %{
        entered
        | course: course,
          first_name: NamePart.first(entered.name),
          seats: seats,
          amount_paid: amount_paid,
          balance: Decimal.sub(PriceBooking.amount(course, seats), amount_paid),
          payment_link_token: if(entered.payment_terms == :payment_link, do: Edits.placeholder_token())
      }
      |> translated()

    booking_email(:confirmation, entered, %{})
  end

  @doc """
  The set-up email for an invoice subscription Jennie is entering, from the
  form's `changeset`, before anything is saved. Nil until it names a
  customer, bouquet, method and first date.
  """
  def build_entered_subscription(changeset) do
    {:ok, entered} = Ash.Changeset.apply_attributes(changeset, force?: true)

    with true <- is_binary(entered.locale),
         %{} = user <- entered_customer(changeset),
         {:ok, option} <-
           entered.fulfillment_option_id &&
             Fulfillment.get_option_by_id(entered.fulfillment_option_id, authorize?: false),
         {variant, %Decimal{} = price} <- entered_bouquet(changeset, entered),
         %Date{} <- entered.next_fulfillment_date do
      %{
        entered
        | user: user,
          fulfillment_option: option,
          product_variant: variant,
          price_per_order: Subscription.price_per_order(price, entered.fulfillment_fee_override),
          first_order_discounted?: false,
          first_delivery_date: nil
      }
      |> Email.subscription_set_up()
    else
      _incomplete -> nil
    end
  end

  defp entered_customer(changeset) do
    case Ash.Changeset.get_argument(changeset, :customer_id) do
      nil ->
        email = Ash.Changeset.get_argument(changeset, :customer_email)
        name = Ash.Changeset.get_argument(changeset, :customer_name)
        email && %{email: email, first_name: NamePart.first(name)}

      id ->
        Ash.get!(Edenflowers.Accounts.User, id, load: [:first_name], authorize?: false)
    end
  end

  # A picked bouquet reads in the customer's language; a new one only has the name typed.
  defp entered_bouquet(changeset, %{product_variant_id: nil}) do
    name = Ash.Changeset.get_argument(changeset, :bouquet_name)
    {%{size: :medium, product: %{name: name}}, name && Ash.Changeset.get_argument(changeset, :bouquet_price)}
  end

  defp entered_bouquet(_changeset, entered) do
    variant =
      Ash.get!(Edenflowers.Catalog.ProductVariant, entered.product_variant_id, load: [:product], authorize?: false)

    variant = Map.update!(variant, :product, &Translations.translate(&1, String.to_existing_atom(entered.locale)))
    {variant, variant.price}
  end

  @doc "The Credit note email for `credit_note` (with its `invoice` loaded)."
  def build_credit_note(%CreditNote{} = credit_note) do
    credit_note
    |> Email.credit_note()
    |> Swoosh.Email.attachment(InvoicePdf.attachment("", credit_note))
  end

  @doc "The Invoice email `:send` would send for `invoice` now."
  def build_invoice(%Invoice{} = invoice) do
    invoice
    |> SendInvoice.load_for_email()
    |> Email.invoice()
    |> Swoosh.Email.attachment(InvoicePdf.attachment("", invoice))
  end

  # Placing opens a link for payment-link terms; an edited order keeps the one it has.
  defp entered_link?(entered, nil), do: entered.payment_terms == :payment_link
  defp entered_link?(_entered, order), do: order.payment_link_open?

  defp order_load(:fulfillment), do: SendFulfillmentEmail.load()
  defp order_load(:gift_voucher), do: SendReceiptEmail.load()
  defp order_load(:cancelled), do: [:customer_first_name, :payments | Cancel.load()]
  defp order_load(:refunded), do: [:customer_first_name, :payments, :paid_through_stripe]
  defp order_load(:receipt), do: SendReceiptEmail.load() ++ SendPaymentReceivedEmail.load(Order)
  defp order_load(_kind), do: SendOrderDetailsEmail.load()

  defp order_email(kind, order, _inputs) when kind in [:order_details, :payment_reminder] do
    url = SendOrderDetailsEmail.payment_link_url(order, kind, link_token(order))
    SendOrderDetailsEmail.email(order, kind, url)
  end

  # A Gift voucher sale's payment is answered with the voucher itself.
  defp order_email(:receipt, %{gift_voucher_sale?: true} = order, inputs), do: order_email(:gift_voucher, order, inputs)

  defp order_email(:receipt, order, inputs), do: payment_receipt(order, inputs)

  defp order_email(:gift_voucher, order, _inputs), do: SendReceiptEmail.email(order, "", "")

  defp order_email(:fulfillment, order, inputs) do
    {_name, email} = SendFulfillmentEmail.email(order, Map.get(inputs, :photo?, order.email_delivery_photo), "")
    email
  end

  defp order_email(:cancelled, order, inputs) do
    Email.cancelled(order, Cancel.money(order, charge(order, inputs)))
  end

  defp order_email(:refunded, order, inputs), do: Email.refunded(order, refund_details(inputs))

  defp booking_load(:cancelled), do: [:course, :first_name, :payments | Cancel.load()]
  defp booking_load(:refunded), do: [:course, :first_name, :payments, :paid_through_stripe]
  defp booking_load(:confirmation), do: SendConfirmationEmail.load()
  defp booking_load(:receipt), do: SendPaymentReceivedEmail.load(CourseRegistration)
  defp booking_load(_kind), do: SendPaymentLinkEmail.load()

  defp booking_email(:confirmation, registration, _inputs), do: SendConfirmationEmail.email(registration, "")

  defp booking_email(kind, registration, _inputs) when kind in [:payment_link, :payment_reminder] do
    url = SendPaymentLinkEmail.payment_link_url(registration, link_token(registration))
    SendPaymentLinkEmail.email(registration, url)
  end

  defp booking_email(:receipt, registration, inputs), do: payment_receipt(registration, inputs)

  defp booking_email(:cancelled, registration, inputs) do
    money = Cancel.money(registration, charge(registration, inputs))
    Email.cancelled(registration, money)
  end

  defp booking_email(:refunded, registration, inputs), do: Email.refunded(registration, refund_details(inputs))

  defp payment_receipt(record, inputs) do
    amount = decimal(inputs[:amount]) || SendPaymentReceivedEmail.latest_payment(record)
    # With no amount entered, Jennie is sending an order's receipt again, not recording a payment.
    kind = if match?(%Order{}, record) and is_nil(inputs[:amount]), do: :receipt
    SendPaymentReceivedEmail.email(record, amount, kind, "")
  end

  defp link_url(payable), do: EdenflowersWeb.PaymentLink.url_for(%{payable | payment_link_token: link_token(payable)})

  # A link not yet opened has no token until sending opens it.
  defp link_token(payable), do: payable.payment_link_token || Edits.placeholder_token()

  defp refund_details(inputs),
    do: %{amount: refund(inputs), payment_method: inputs[:payment_method] || :stripe}

  # An empty charge cancels with the default, so it reads as that.
  defp charge(record, inputs), do: decimal(inputs[:charge]) || record.default_cancellation_charge

  defp refund(inputs), do: decimal(inputs[:refund]) || Decimal.new(0)

  # What Jennie has typed so far, which may not be a number yet.
  defp decimal(text) do
    case Ash.Type.cast_input(Edenflowers.Types.Price, text) do
      {:ok, %Decimal{} = amount} -> Decimal.max(amount, 0)
      _ -> nil
    end
  end

  defp translated(%CourseRegistration{} = registration), do: Translations.in_own_locale(registration)

  defp translated(order), do: order
end
