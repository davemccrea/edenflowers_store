defmodule Edenflowers.Orders.Order do
  @moduledoc """
  A cart in progress or a placed order, including the details needed to fulfill
  it and the commercial snapshots needed to keep its history accurate.

  Online orders begin in checkout; Jennie enters Custom Orders in the admin;
  subscriptions create ordinary placed orders as Occurrences. Payment records
  and line items live in their own resources.

  This file holds what every order shares: its fields, lifecycle, log,
  policies and calculations. The actions live in fragments under `order/`,
  one for each side of the shop that uses them. Policies stay here, so who
  may do what reads in one place.
  """

  use Ash.Resource,
    domain: Edenflowers.Orders,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub],
    extensions: [AshStateMachine, AshOban, AshPaperTrail.Resource],
    fragments: [
      Edenflowers.Payments.Payable,
      Edenflowers.Orders.Order.Checkout,
      Edenflowers.Orders.Order.Occurrences,
      Edenflowers.Orders.Order.Customer,
      Edenflowers.Orders.Order.PaymentLink,
      Edenflowers.Orders.Order.Admin,
      Edenflowers.Orders.Order.Emails
    ]

  use GettextSigils, backend: EdenflowersWeb.Gettext

  import Ash.Expr, only: [expr: 1]

  alias Edenflowers.Accounts.Calculations, as: AccountCalculations
  alias Edenflowers.Events
  alias Edenflowers.Fulfillment.FulfillmentOption
  alias Edenflowers.Orders.Calculations.Vat
  alias Edenflowers.Orders.Order.Calculations
  alias Edenflowers.Orders.Subscription
  alias Edenflowers.Payments.Payment
  alias Edenflowers.ShopTime

  @checkout_states [:contact_details, :gift_options, :delivery, :payment]

  attributes do
    uuid_primary_key :id

    attribute :order_reference, :string do
      description "The order number the customer and Jennie quote, from the sequence course registrations share."
    end

    attribute :ordered_at, :utc_datetime do
      description "When the order was placed: paid at checkout, entered by Jennie, or created as an Occurrence. " <>
                    "Nil on a cart."
    end

    attribute :fulfillment_status, __MODULE__.Types.FulfillmentStatus do
      description "Where Jennie is with a placed order: :pending is to make, :ready is prepared, then " <>
                    ":fulfilled or :cancelled. Apart from state, which is the checkout's."

      allow_nil? false
      default :pending
    end

    attribute :ready_at, :utc_datetime do
      description "When Jennie marked it prepared. Cleared if she undoes that."
    end

    attribute :cancelled_at, :utc_datetime

    attribute :cancellation_reason, :string do
      description "Why Jennie cancelled, for her own record in the log."
    end

    attribute :cancellation_emailed_to, :string do
      description "The address the cancellation email went to, which the log names, as the customer's email " <>
                    "can change later."
    end

    attribute :origin, __MODULE__.Types.Origin do
      description "How it came about: :online through checkout, :custom entered by Jennie, :subscription an " <>
                    "Occurrence a Subscription created."

      allow_nil? false
      default :online
    end

    attribute :payment_terms, __MODULE__.Types.PaymentTerms do
      description "How a custom order's customer will pay, as Jennie chose when placing it, or :invoice on an " <>
                    "invoice subscription's Occurrence. Nil on other orders."
    end

    # Step 1 - Your Details
    attribute :customer_name, :string
    attribute :customer_email, Edenflowers.Types.Email

    attribute :customer_phone_number, :string do
      description "The Customer's own number, on every origin. Checkout asks for it on the delivery step " <>
                    "unless the order is a gift delivery."
    end

    attribute :customer_instagram, :string do
      description "The Customer's Instagram handle, stored as Jennie typed it, with or without the @."
    end

    # Step 2 - Gift Options
    attribute :gift, :boolean, allow_nil?: false, default: false
    attribute :card_message, :string

    # Step 3 - Delivery Information
    attribute :recipient_name, :string

    attribute :recipient_phone_number, :string do
      description "Only a gift's Recipient's number, never the Customer's own."
    end

    attribute :delivery_address, :string
    attribute :delivery_instructions, :string
    attribute :fulfillment_date, :date

    attribute :fulfillment_time_start, :time do
      description "The time of day it is wanted, with fulfillment_time_end. Only Custom Orders have these for " <>
                    "now; checkout doesn't ask for a time."
    end

    attribute :fulfillment_time_end, :time

    attribute :subscription_date, :date do
      description "The Subscription's date an Occurrence was made for. Its fulfillment_date is later when that " <>
                    "day was closed."
    end

    attribute :quoted_fulfillment_fee, :decimal do
      description "The fee quoted for the address and option, in euros. See the fulfillment_fee calculation " <>
                    "for whether this, the free-delivery one or Jennie's override is charged."

      constraints min: 0, scale: 2
    end

    attribute :quoted_free_delivery_fee, :decimal do
      description "The lower fee a cart holding a free-delivery product pays for the same address and option."
      constraints min: 0, scale: 2
    end

    attribute :fulfillment_fee_override, Edenflowers.Types.Price do
      description "Set by Jennie on a custom order to charge her own fee, such as free delivery for a regular. " <>
                    "Nil means the fee is calculated, as at checkout."

      constraints min: 0, scale: 2
    end

    attribute :fulfillment_method, FulfillmentOption.FulfillmentMethod do
      description "Snapshotted from the FulfillmentOption and its TaxRate by SnapshotFulfillmentMethod, with " <>
                    "fulfillment_tax_rate and fulfillment_option_name. Frozen once the order is placed."
    end

    attribute :fulfillment_tax_rate, :decimal
    attribute :fulfillment_option_name, :string

    attribute :geocoded_address, :string do
      description "The delivery address as HERE resolved it, which the fee was quoted for, in Finnish."
    end

    attribute :geocoded_address_sv, :string do
      description "`geocoded_address` in Swedish, the language Jennie delivers in."
    end

    attribute :here_id, :string

    attribute :distance, :integer do
      description "The drive from the shop to the address in metres, one way."
    end

    attribute :position, :string do
      description "The address's coordinates as HERE gave them: \"latitude,longitude\"."
    end

    attribute :route_position, :integer do
      description "The delivery's stop number in its day's Delivery run, from 1, or nil when it isn't on one. " <>
                    "Lists of orders to fulfil follow it within a day."
    end

    attribute :route_planned_at, :utc_datetime do
      description "When the Delivery run's plan has Jennie starting this stop, after any wait for its agreed " <>
                    "time. Only meaningful while `route_position` is set."
    end

    attribute :route_planned_back_at, :utc_datetime do
      description "When the Delivery run's plan has her back where it ends, the same on every stop of the run. " <>
                    "Only meaningful while `route_position` is set."
    end

    # Step 4 - Payment
    attribute :payment_intent_id, :string

    attribute :stripe_customer_id, :string do
      description "With stripe_payment_method_id, the card a subscription cart saved, which its Subscription " <>
                    "is started with."
    end

    attribute :stripe_payment_method_id, :string

    attribute :payment_link_token, :string do
      description "The secret in a custom order's payment link URL. Nil when the customer pays in person."
      sensitive? true
    end

    attribute :discount_rate, :decimal do
      description "The promotion's discount as a fraction: 0.1 is 10% off. Snapshotted from the Promotion by " <>
                    "ApplyPromotion with promotion_name, promotion_code and promotion_minimum_cart_total, and " <>
                    "frozen once the order is placed."
    end

    attribute :promotion_name, :string
    attribute :promotion_code, :string
    attribute :promotion_minimum_cart_total, :decimal

    attribute :locale, :string, allow_nil?: false, default: "sv-FI"

    attribute :visitor_id, :uuid do
      description "The browser whose cart this is, from the visitor_id in its signed session. Cleared when " <>
                    "Stripe hands the customer back, so their next add opens a new cart."
    end

    attribute :voucher_visitor_id, :uuid do
      description "The browser that started this Gift voucher sale, so it can resume it after a reload or " <>
                    "reconnect. Kept apart from visitor_id, as a voucher sale is no cart."
    end

    attribute :receipt_emailed_at, :utc_datetime

    attribute :shop_reminded_at, :utc_datetime do
      description "When :remind_shop reminded Jennie of the unfinished order. Nil until then, so she is " <>
                    "reminded once."
    end

    attribute :receipt_email_failed_at, :utc_datetime do
      description "When the last queued receipt ran out of attempts. Cleared by a successful send."
    end

    attribute :vat_breakdown, {:array, Edenflowers.Orders.VatRow} do
      description "The order's VAT per rate, stored with stored_grand_total whenever a placed order's lines or " <>
                    "fees are set."
    end

    attribute :stored_grand_total, :decimal do
      description "The grand total in euros, stored alongside vat_breakdown whenever a placed order's lines or " <>
                    "fees are set, so total_due needn't work it out again (ADR 0007). Nil on a cart."

      constraints min: 0, scale: 2
    end

    attribute :fulfillment_emailed_at, :utc_datetime

    attribute :fulfillment_emailed_to, :string do
      description "The address the fulfillment email went to, which the log names, as the customer's email " <>
                    "can change later."
    end

    attribute :delivery_photo_slug, :string do
      description "The photo of where Jennie left a delivery nobody answered the door for."
    end

    attribute :email_delivery_photo, :boolean do
      description "Sends the delivery photo in place of the fulfillment email."
      allow_nil? false
      default false
    end

    attribute :fulfillment_email_failed_at, :utc_datetime do
      description "When the last queued fulfillment email ran out of attempts. Cleared by a successful send."
    end

    attribute :order_details_emailed_at, :utc_datetime do
      description "When a custom order's customer was sent its order details, which go out when it is placed."
    end

    attribute :order_details_email_failed_at, :utc_datetime

    attribute :collect_voucher_card, :boolean do
      description "A Gift voucher buyer asked to collect a gift card at the shop, so Jennie writes the recipient " <>
                    "and code on one of her ready-printed cards, and the order stays open until it's collected."

      allow_nil? false
      default false
    end

    attribute :voucher_locale, :string do
      description "The language a Gift voucher sale's PDF is in, chosen by the buyer for whoever receives it. " <>
                    "Nil on any other order."
    end

    attribute :voucher_style, Edenflowers.Payments.GiftVoucherStyle do
      description "How a Gift voucher sale's PDF looks, chosen with it. Nil on any other order, and on sales " <>
                    "made before there was a choice, which print in cream."
    end

    attribute :voucher_snow_seed, :integer do
      constraints min: 0

      description "Scatters the snowflakes on a Christmas Gift voucher's PDF, so the PDF shows the snow the " <>
                    "buyer last saw in the preview. Nil on sales made without one, which all get the same snow."
    end

    attribute :florist_note, :string do
      description "Jennie's own working note. Never shown to the customer."
    end

    timestamps()
  end

  def checkout_states, do: @checkout_states

  relationships do
    belongs_to :user, Edenflowers.Accounts.User do
      description "The Customer's account: found or created from customer_email, or attached with `customer_id` " <>
                    "when Jennie places a Custom Order. Signed in or not. Nil for a cart before its first step, " <>
                    "or a Custom Order with no email and no Customer picked."
    end

    belongs_to :fulfillment_option, Edenflowers.Fulfillment.FulfillmentOption do
      description "The delivery or pickup option chosen. Its method, tax rate and name are snapshotted onto the " <>
                    "order, so read those rather than the live option for a placed order."
    end

    belongs_to :promotion, Edenflowers.Pricing.Promotion do
      description "The promotion whose code the customer entered. Its rate, name and minimum are snapshotted onto " <>
                    "the order; see promotion_applied? for whether it discounts the cart."
    end

    has_one :pass_it_on_card, Edenflowers.Pricing.Promotion do
      description "The pass-it-on card Jennie linked to this gift delivery, if any."
      destination_attribute :gift_order_id
    end

    belongs_to :subscription, Edenflowers.Orders.Subscription do
      description "The Subscription this order started, or created it as an Occurrence. Nil for a one-off order."
    end

    has_many :line_items, Edenflowers.Orders.LineItem do
      description "What the order is for: catalogue items, Jennie's own priced items on a Custom Order, and any card."
    end

    has_one :gift_voucher_line, Edenflowers.Orders.LineItem do
      description "On a Gift voucher sale, its one line: the voucher's amount, and once placed the voucher it " <>
                    "issued. Nil on any other order."

      filter expr(is_gift_voucher == true)
    end

    has_many :payments, Edenflowers.Payments.Payment do
      description "Every Payment and refund on the order, by any method, oldest first. Refunds are negative."
      sort paid_at: :asc
    end

    has_many :invoice_orders, Edenflowers.Payments.InvoiceOrder do
      description "Its links to the invoices that bill it, each with the Balance it billed once issued."
      sort inserted_at: :desc
    end

    many_to_many :invoices, Edenflowers.Payments.Invoice do
      description "The invoices Jennie made for this order, alone or with other orders, drafts and credited " <>
                    "ones included. Money paid on them is the invoice's, never the order's."

      through Edenflowers.Payments.InvoiceOrder
      join_relationship :invoice_orders
      source_attribute_on_join_resource :order_id
      destination_attribute_on_join_resource :invoice_id
    end
  end

  calculations do
    calculate :fulfillment_status_rank,
              :integer,
              {Edenflowers.Calculations.Rank,
               field: :fulfillment_status, order: __MODULE__.Types.FulfillmentStatus.values()} do
      description "Its fulfillment status's place from pending to cancelled: what the admin tables sort it by."
    end

    calculate :payment_status_rank,
              :integer,
              {Edenflowers.Calculations.Rank, field: :payment_status, order: __MODULE__.Types.PaymentStatus.values()} do
      description "Its payment status's place from pending to refunded: what the admin tables sort it by."
    end

    calculate :fulfillment_method_rank,
              :integer,
              {Edenflowers.Calculations.Rank,
               field: :fulfillment_method, order: FulfillmentOption.FulfillmentMethod.values()} do
      description "Delivery 1, pickup 2: what the admin tables sort the method by."
    end

    # Calculations written as `fn` use their explicitly loaded values in Elixir.
    # This avoids repeating the balance and payment-status calculations' dependent
    # expressions in SQL (ADR 0007).
    calculate :payment_overdue?,
              :boolean,
              fn records, _context ->
                overdue_before = Date.add(ShopTime.today(), -Payment.overdue_after_days())

                Enum.map(records, fn record ->
                  record.fulfillment_status == :fulfilled and Decimal.positive?(record.balance) and
                    not is_nil(record.fulfillment_date) and
                    Date.compare(record.fulfillment_date, overdue_before) == :lt
                end)
              end do
      load [:fulfillment_status, :fulfillment_date, :balance]
      description "Whether a fulfilled order still has a balance more than 14 days after fulfillment."
    end

    calculate :customer_first_name, :string, {AccountCalculations.NamePart, source: :customer_name, part: :first} do
      description "A best guess at the first name in customer_name, for greeting the Customer in emails."
    end

    calculate :fulfillment_starts_at,
              :utc_datetime,
              expr(
                fragment(
                  "((? + ?) AT TIME ZONE ?)",
                  fulfillment_date,
                  fulfillment_time_start,
                  ^Edenflowers.ShopTime.timezone()
                )
              ) do
      description "When the order's time or window starts, read as Helsinki shop time. Nil when any time that " <>
                    "day will do. The remind_shop job uses it."
    end

    calculate :recipient_first_name, :string, {AccountCalculations.NamePart, source: :recipient_name, part: :first} do
      description "A best guess at the first name in recipient_name, for checkout and emails that name the Recipient."
    end

    calculate :distance_km, :string, Calculations.DistanceKm do
      description "The snapshotted delivery distance, stored in metres, as a kilometre string rounded to a tenth " <>
                    ~s(and with no trailing zero: 12345 is "12.3", 5000 is "5". Nil for a pickup or when no ) <>
                    "distance was measured."
    end

    calculate :delivery_area,
              :string,
              fn records, _context ->
                Enum.map(records, fn record ->
                  address = record.geocoded_address_sv || record.geocoded_address || record.delivery_address

                  if record.fulfillment_method == :delivery and is_binary(address) do
                    address |> String.split(",") |> List.last() |> String.trim()
                  end
                end)
              end do
      load [:fulfillment_method, :geocoded_address_sv, :geocoded_address, :delivery_address]

      description "Where a delivery goes, for planning the run: the address's last part, usually postcode and " <>
                    ~s(town as in "65230 Vasa", in Swedish when HERE gave one. Nil for a pickup.)
    end

    calculate :contact_phone_number,
              :string,
              expr(
                if gift and fulfillment_method == :delivery do
                  recipient_phone_number
                else
                  customer_phone_number
                end
              ) do
      description "The number to call or text about this order: the Recipient's for a gift delivery, otherwise " <>
                    "the Customer's own, who receives it or collects it. Checkout's phone field edits this number."
    end

    calculate :missing_delivery_phone?,
              :boolean,
              expr(fulfillment_method == :delivery and is_nil(contact_phone_number)) do
      description "A delivery with no number to call at the door. A Custom Order may be saved before Jennie has one."
    end

    calculate :promotion_applied?, :boolean, Calculations.PromotionApplied do
      description "Whether the promotion actually discounts the cart. A code stays on the order when the cart " <>
                    "drops below its minimum, but only discounts while the cart meets it."
    end

    # Derived from the cart rather than stored, so adding or removing a
    # free-delivery product changes it with nothing to reprice.
    calculate :fulfillment_fee, :decimal, expr(fee_for_cart(free_delivery?: free_delivery?)) do
      description "The delivery or pickup fee charged, in euros. A cart holding a free-delivery product pays " <>
                    "the quoted free-delivery fee, which leaves out the first free_dist_km: nothing up to there, " <>
                    "base price plus per-km price beyond it past there. Any other cart pays the quoted fee. " <>
                    "Jennie's override is charged as she set it, whatever the cart. Loaded on every read."
    end

    calculate :fee_for_cart,
              :decimal,
              expr(
                if(
                  ^arg(:free_delivery?) and is_nil(fulfillment_fee_override) and not is_nil(quoted_free_delivery_fee),
                  do: quoted_free_delivery_fee,
                  else: quoted_fulfillment_fee
                )
              ) do
      description "The fulfillment_fee rule with the cart's free_delivery? passed in, so a Custom Order quote " <>
                    "that isn't saved yet is charged the same way."

      argument :free_delivery?, :boolean, allow_nil?: false, allow_expr?: true
    end

    calculate :grand_total, :decimal, expr(items_total + (fulfillment_fee || 0)) do
      description "The order's total in euros, VAT included: discounted lines plus the fulfillment fee. Stays as " <>
                    "ordered after a cancellation, for the receipt."
    end

    calculate :total_due,
              :decimal,
              expr(if fulfillment_status == :cancelled, do: kept_amount, else: stored_grand_total) do
      description "The Total due in euros, which the Balance is worked out from: the stored grand total, or " <>
                    "once cancelled the cancellation charge Jennie kept, paid or not. Nil on a cart."
    end

    calculate :checkout_total, :decimal, expr(grand_total) do
      description "What checkout charges for, in euros: the live grand total, since a cart has none stored."
    end

    calculate :invoiced?, :boolean, expr(exists(invoices, covers_order?)) do
      description "Whether an issued invoice that no Credit note cancels covers it. Until Jennie credits that " <>
                    "invoice, edits must keep its amount per VAT rate, date and terms, and the order can't be cancelled."
    end

    calculate :invoiceable?,
              :boolean,
              expr(
                state == :placed and origin in [:custom, :subscription] and payment_terms == :invoice and
                  amount_held == 0 and balance > 0 and not invoiced?
              ) do
      description "Whether Jennie can invoice it: a Custom Order or invoice subscription's Occurrence on invoice " <>
                    "terms with nothing paid, a Balance " <>
                    "to collect and no invoice already covering it. A cancelled one is invoiced for its " <>
                    "cancellation charge. The admin offers Create invoice from it and issuing a linked invoice " <>
                    "checks it again."
    end

    calculate :committed?, :boolean, expr(state == :placed) do
      description "Placed, so money can be owed on it. A cart in checkout owes nothing."
    end

    calculate :cancelled?, :boolean, expr(fulfillment_status == :cancelled) do
      description "Cancelled by Jennie or by the Customer."
    end

    calculate :cancellable?,
              :boolean,
              expr(
                state == :placed and
                  (fulfillment_status in [:pending, :ready] or
                     (gift_voucher_sale? and fulfillment_status == :fulfilled)) and
                  not gift_voucher_spent?
              ) do
      description "Whether Jennie can cancel it now: placed and not yet fulfilled or cancelled. A Gift voucher " <>
                    "sale, which is fulfilled once its voucher is sent, can be cancelled for as long as none of " <>
                    "the voucher is spent."
    end

    calculate :default_cancellation_charge, :decimal, expr(0) do
      description "The cancellation charge in euros cancelling keeps unless Jennie enters one: nothing, so " <>
                    "everything paid is refunded."
    end

    calculate :editable?,
              :boolean,
              expr(state == :placed and fulfillment_status == :pending and not gift_voucher_sale?) do
      description "Whether Jennie can still edit it in the admin: placed and still to make. Never a Gift " <>
                    "voucher sale, whose voucher is already out at its amount."
    end

    calculate :voucher_card_to_hand_over?,
              :boolean,
              expr(collect_voucher_card and fulfillment_status in [:pending, :ready] and state == :placed) do
      description "A Gift voucher sale whose buyer collects a gift card at the shop and hasn't yet: Jennie " <>
                    "writes the recipient and code on a ready-printed card, and marks the order fulfilled when " <>
                    "it's collected. The admin shows a badge."
    end

    calculate :first_open_day, :date, {Edenflowers.Fulfillment.Calculations.FirstOpenDay, from: :available_from} do
      description "The first day on or after its Available from that the shop calendar is open, else nil. " <>
                    "Checkout names this day as when the order's products are available, since the calendar " <>
                    "can't be booked on a closed day anyway."
    end

    calculate :voucher_card_ready_on, :date, Calculations.VoucherCardReadyOn do
      description "The day a Gift voucher sale's gift card is ready to collect at the shop: the first day it " <>
                    "opens after the order. Nil unless the buyer chose to collect a card. The confirmation " <>
                    "page and the voucher email both name it."
    end

    calculate :can_mark_ready?, :boolean, expr(state == :placed and fulfillment_status == :pending) do
      description "Whether Jennie can mark the whole order prepared, including its card and add-ons."
    end

    calculate :can_undo_ready?, :boolean, expr(state == :placed and fulfillment_status == :ready) do
      description "Whether Jennie can return a prepared order to To make, before editing or correcting a mistake."
    end

    calculate :can_mark_fulfilled?, :boolean, expr(state == :placed and fulfillment_status == :ready) do
      description "Whether Jennie can mark a prepared order delivered or collected."
    end

    calculate :pickup_message_sendable?,
              :boolean,
              expr(
                state == :placed and fulfillment_status == :ready and fulfillment_method == :pickup and
                  not is_nil(customer_phone_number)
              ) do
      description "Whether Jennie can offer a ready-for-pickup message: prepared, not collected, with a phone number."
    end

    calculate :pickup_message_pending?,
              :boolean,
              expr(
                state == :placed and fulfillment_status == :pending and fulfillment_method == :pickup and
                  not is_nil(customer_phone_number)
              ) do
      description "Whether an unprepared pickup has a phone number for Jennie's ready message."
    end

    calculate :fulfillable?, :boolean, expr(state == :placed and fulfillment_status in [:pending, :ready]) do
      description "Whether the order is still waiting to be prepared or handed over."
    end

    calculate :pass_it_on_shown?,
              :boolean,
              expr(
                (gift and not gift_voucher_sale?) or exists(promotion, kind == :pass_it_on) or exists(pass_it_on_card)
              ) do
      description "Whether the order page shows the Pass it on panel: a gift of flowers, whose card goes out with " <>
                    "them, an order placed with a card's code (even if its source gift wasn't linked), or an " <>
                    "order that already has a card linked."
    end

    calculate :pass_it_on_card_changeable?, :boolean, expr(gift and not gift_voucher_sale? and fulfillable?) do
      description "Whether Jennie can still link or remove the gift's pass-it-on card: the card goes out with " <>
                    "the flowers, so only a gift still to deliver, not one fulfilled or cancelled."
    end

    calculate :pass_it_on_card_removable?,
              :boolean,
              fn records, _context ->
                Enum.map(records, fn record ->
                  record.pass_it_on_card_changeable? and
                    match?(%{gift_order_linkable?: true}, record.pass_it_on_card)
                end)
              end do
      load [:pass_it_on_card_changeable?, pass_it_on_card: [:gift_order_linkable?]]

      description "Whether Jennie can remove the gift's pass-it-on card, if she typed the wrong code: the gift is " <>
                    "still to deliver and its recipient hasn't opened the card."
    end

    calculate :accepts_gift_voucher?, :boolean, expr(not gift_voucher_sale?) do
      description "Whether a Gift voucher can pay for the cart: not a Gift voucher sale, as one voucher can't " <>
                    "buy another."
    end

    calculate :payment_emailable?,
              :boolean,
              fn records, _context ->
                Enum.map(records, fn record ->
                  not record.gift_voucher_sale? or (record.receipt_available? and not record.cancelled?)
                end)
              end do
      load [:receipt_available?, :cancelled?, :gift_voucher_sale?]

      description "Whether a payment on it can be emailed. A Gift voucher sale's only once it's paid in full, " <>
                    "since the email carries the voucher, so a part payment in cash beside one by card waits " <>
                    "for the rest."
    end

    calculate :refunded_only_by_cancelling?, :boolean, expr(gift_voucher_sale? and not cancelled?) do
      description "Whether it must be cancelled before money can be handed back: an active Gift voucher sale, " <>
                    "so refunding it always stops the voucher. Once cancelled, any money still owed back is " <>
                    "refunded like any other order."
    end

    calculate :saves_card?, :boolean, expr(subscription?) do
      description "Whether paying for the cart saves the card for the Subscription it starts, so a Gift " <>
                    "voucher leaves at least Stripe's 0.50 € minimum for the card."
    end

    calculate :open?,
              :boolean,
              expr(
                fulfillment_status in [:pending, :ready] or
                  (fulfillment_status == :fulfilled and payment_status == :pending)
              ) do
      description "Not yet handed over, or handed over but still to be paid for. The admin orders table's Open filter."
    end

    calculate :overdue?,
              :boolean,
              expr(fulfillment_status in [:pending, :ready] and fulfillment_date < helsinki_today()) do
      description "Not yet delivered or collected, though its fulfillment date has passed in Helsinki time."
    end

    calculate :upcoming?,
              :boolean,
              expr(
                fulfillment_status in [:pending, :ready] and customer_status != :refunded and
                  (is_nil(fulfillment_date) or fulfillment_date >= helsinki_today())
              ) do
      description "Whether the Customer's account lists it under upcoming rather than past: not yet handed over, " <>
                    "dated today or later in Helsinki time, or undated."
    end

    calculate :customer_status,
              __MODULE__.Types.CustomerStatus,
              expr(
                cond do
                  payment_status == :refunded -> :refunded
                  fulfillment_status == :cancelled -> :cancelled
                  fulfillment_status == :ready and fulfillment_method == :pickup -> :ready_for_pickup
                  fulfillment_status == :fulfilled and fulfillment_method == :pickup -> :collected
                  fulfillment_status == :fulfilled -> :delivered
                  is_nil(fulfillment_date) -> :confirmed
                  fulfillment_date == helsinki_today() and fulfillment_method == :pickup -> :pickup_today
                  fulfillment_date == helsinki_today() -> :arriving_today
                  fulfillment_date > helsinki_today() and fulfillment_method == :pickup -> :for_pickup
                  fulfillment_date > helsinki_today() -> :arriving
                  fulfillment_method == :pickup -> :pickup_scheduled
                  true -> :delivery_scheduled
                end
              ) do
      description "Where the order stands as its Customer reads it in their account, e.g. arriving today or " <>
                    "collected. A past date Jennie hasn't marked fulfilled stays scheduled."
    end

    calculate :sold_voucher_with_code?,
              :boolean,
              expr(
                exists(
                  line_items.gift_voucher,
                  code ==
                    fragment(
                      "translate(upper(regexp_replace(?, '[^0-9A-Za-z]', '', 'g')), 'OIL', '011')",
                      ^arg(:term)
                    )
                )
              ) do
      description "Whether the term is the whole code of a Gift voucher the order sold, typed with or without its spaces."
      argument :term, :ci_string, allow_nil?: false
    end

    calculate :match_rank,
              :integer,
              expr(
                if sold_voucher_with_code?(term: ^arg(:term)) do
                  0
                else
                  fragment(
                    "least(?, ?, ?)",
                    match_rank(customer_name, ^arg(:term)),
                    match_rank(order_reference, ^arg(:term)),
                    match_rank(recipient_name, ^arg(:term))
                  )
                end
              ) do
      description "How closely the admin search term matches what a result row shows (see `match_rank`): " <>
                    "0 exact, 1 at the start of a word, 2 elsewhere, 3 for a match in a field the row " <>
                    "doesn't show. The whole code of a Gift voucher it sold counts as exact. The search sorts by it."

      argument :term, :ci_string, allow_nil?: false
    end

    calculate :matches?,
              :boolean,
              expr(
                contains(customer_name, ^arg(:term)) or contains(order_reference, ^arg(:term)) or
                  contains(customer_phone_number, ^arg(:term)) or contains(customer_email, ^arg(:term)) or
                  contains(customer_instagram, ^arg(:term)) or
                  contains(recipient_name, ^arg(:term)) or contains(delivery_address, ^arg(:term)) or
                  sold_voucher_with_code?(term: ^arg(:term))
              ) do
      description "The admin orders search, case-insensitive: whether the term appears in the Customer's name, " <>
                    "email, phone or Instagram, the reference, the Recipient's name or the delivery address, or " <>
                    "is the whole code of a Gift voucher it sold, typed with or without its spaces."

      argument :term, :ci_string, allow_nil?: false
    end

    calculate :payment_reminder_sendable?,
              :boolean,
              fn records, _context ->
                Enum.map(records, fn record ->
                  record.payment_link_offerable? and not is_nil(record.customer_email) and record.to_collect?
                end)
              end do
      load [:payment_link_offerable?, :customer_email, :to_collect?]

      description "Whether Jennie can send a Payment reminder: a Balance to collect, an email to send it to, " <>
                    "on an order she can offer a payment link for."
    end

    calculate :payment_link_offerable?,
              :boolean,
              fn records, _context ->
                Enum.map(records, fn record ->
                  record.fulfillment_status != :cancelled and record.payment_terms != :invoice and
                    not record.gift_voucher_sale?
                end)
              end do
      load [:fulfillment_status, :payment_terms, :gift_voucher_sale?]

      description "Whether Jennie can offer the customer a payment link. Never on a cancelled order, one paid " <>
                    "by invoice (it gets invoiced instead), or a Gift voucher sale, paid at the counter when " <>
                    "Jennie sells it or at checkout online."
    end

    calculate :payment_status,
              __MODULE__.Types.PaymentStatus,
              expr(
                # A €0 order that never took money owes nothing, so it reads as paid.
                # A cancelled order that took nothing is called off, not unpaid.
                # Ordered so balance is referenced once: each reference inlines the whole chain.
                cond do
                  # A cart has no Balance until it's placed (ADR 0007).
                  state != :placed ->
                    :pending

                  refunded? ->
                    :refunded

                  balance > 0 ->
                    if(fulfillment_status == :cancelled and amount_paid == 0, do: nil, else: :pending)

                  amount_invoiced > 0 ->
                    if(unpaid_invoice_count > 0, do: :invoiced, else: :invoice_paid)

                  fulfillment_status == :cancelled and amount_paid == 0 ->
                    nil

                  true ->
                    :paid
                end
              ) do
      description "Paid, pending or refunded, from the Balance and Payments, or invoiced when its invoices " <>
                    "leave nothing to collect on the order itself: it has no receipt, as the money is the " <>
                    "invoice's. Invoice paid once every issued, uncredited invoice covering it is paid. Nil " <>
                    "for a cancelled order that never took any money."
    end

    calculate :paid?,
              :boolean,
              fn records, _context ->
                Enum.map(records, &(&1.committed? and &1.payment_status == :paid and not &1.cancelled?))
              end do
      load [:committed?, :payment_status, :cancelled?]
      description "A placed, uncancelled order with nothing left to pay. The payment link page shows it as paid."
    end

    calculate :details_emailable?,
              :boolean,
              expr(committed? and not cancelled? and not is_nil(customer_email) and not gift_voucher_sale?) do
      description "Whether Jennie can email the order details: placed, not cancelled, and with an email address. " <>
                    "Never a Gift voucher sale, which has no date or delivery to tell: its buyer gets the voucher " <>
                    "email, or a Payment reminder while it's unpaid."
    end

    calculate :fulfillment_confirmation_applicable?,
              :boolean,
              expr(
                committed? and not cancelled? and not is_nil(fulfillment_method) and
                  fulfillment_method == :delivery
              ) do
      description "Whether a Delivered or Left at the door email makes sense for this order at all: a placed, " <>
                    "uncancelled delivery. Pickups and Gift voucher cards, collected in person, get none."
    end

    calculate :fulfillment_confirmation_sendable?,
              :boolean,
              expr(
                fulfillment_confirmation_applicable? and fulfillment_status == :fulfilled and not is_nil(customer_email)
              ) do
      description "Whether Jennie can send the fulfillment email again now: a delivery already marked fulfilled " <>
                    "with an email address."
    end

    calculate :receipt_available?,
              :boolean,
              fn records, _context -> Enum.map(records, &(&1.state == :placed and &1.payment_status == :paid)) end do
      load [:state, :payment_status]
      description "Placed and paid. A Custom Order is placed before it is paid, and has no receipt until it is."
    end

    # Keep this equivalent to `state == :placed and payable?`. If Payable's
    # payable? rule changes, update this expression too.
    calculate :unpaid?,
              :boolean,
              fn records, _context ->
                Enum.map(records, fn record ->
                  record.state == :placed and Decimal.positive?(record.balance) and not record.refunded?
                end)
              end do
      load [:state, :balance, :refunded?]

      description "Money still owed on a placed order. A fulfilled order can still be unpaid when the customer " <>
                    "pays afterwards, and an Occurrence whose card was refused is placed unpaid."
    end

    calculate :cancellable_by_customer?,
              :boolean,
              expr(
                fulfillable? and origin == :online and
                  fulfillment_date > date_add(helsinki_today(), ^Subscription.cutoff_days(), :day) and
                  not exists(payments, method != :stripe)
              ) do
      description "Whether the Customer can cancel this Online Order from their account: not yet handed over, on or " <>
                    "before its Change deadline, and paid only through Stripe so the refund can go back by card. " <>
                    "Jennie has bought flowers for anything closer."
    end

    # The deadline counts from the date the subscription made it for, which is
    # earlier than its fulfillment date when that day was closed.
    calculate :changes_open?,
              :boolean,
              expr(
                fulfillment_date > helsinki_today() and
                  (subscription_date || fulfillment_date) >
                    date_add(helsinki_today(), ^Subscription.cutoff_days(), :day)
              ) do
      description "An Occurrence still to come that its customer can change or call off from their account, " <>
                    "as its Change deadline hasn't passed."
    end

    calculate :cancellable_until,
              :date,
              expr(date_add(fulfillment_date, ^(-Subscription.change_deadline_days()), :day)) do
      description "The Change deadline: the last day the Customer can cancel the order themselves, 3 days before " <>
                    "its fulfillment date. Shown in the order confirmation and their account."
    end

    calculate :vat, :decimal, Vat do
      description "The VAT included in the grand total, in euros. A placed order reads its snapshotted " <>
                    "vat_breakdown, so later price or tax rate changes don't rewrite it."
    end

    # An aggregate `default` doesn't cover a nil `user_id`, hence the `if`.
    calculate :newsletter_offer_hidden?, :boolean, expr(if(customer_newsletter_offer_hidden?, true, false)) do
      description "Whether checkout stops offering the newsletter discount, as the Customer already subscribed " <>
                    "or used it. False until checkout's first step assigns the customer."
    end

    calculate :checkout_ready?,
              :boolean,
              expr(
                state == :payment and not is_nil(customer_name) and not is_nil(customer_email) and
                  not is_nil(fulfillment_option_id) and fulfillment_method in [:pickup, :delivery] and
                  not is_nil(fulfillment_date) and not is_nil(quoted_fulfillment_fee) and
                  not is_nil(contact_phone_number) and
                  (not gift or not is_nil(recipient_name)) and
                  (fulfillment_method != :delivery or not is_nil(delivery_address))
              ) do
      description "Whether checkout reached payment with its required details still present. Another tab may " <>
                    "have stepped back or cleared them since the payment form was shown. Calendar availability " <>
                    "and Stock are checked separately when preparing payment."
    end

    calculate :cart_effectively_empty?, :boolean, expr(non_card_line_item_count == 0) do
      description "The cart has nothing but a card, or nothing at all. The cart hides a lone card, so checkout " <>
                    "treats it as empty too."
    end

    calculate :one_item_left?, :boolean, expr(non_card_line_item_count == 1) do
      description "The cart holds one item besides any card, so removing it restarts checkout, blanking what the " <>
                    "customer has entered there."
    end

    calculate :checkout_details_saved?,
              :boolean,
              expr(
                state != :contact_details or not is_nil(customer_name) or not is_nil(customer_email) or
                  not is_nil(customer_phone_number) or not is_nil(promotion_id)
              ) do
      description "The customer has saved something a checkout restart would blank: a step past contact details, " <>
                    "their contact details, or a promotion code. Typing on a step isn't saved until the step is " <>
                    "submitted, so the checkout page tracks that itself."
    end

    calculate :add_ons_only?, :boolean, expr(non_card_line_item_count > 0 and non_add_on_line_item_count == 0) do
      description "The cart holds only Add-ons, which can't be checked out on their own. A lone card already " <>
                    "reads as an empty cart, so this is for the other add-ons."
    end
  end

  aggregates do
    sum :amount_invoiced, :invoice_orders, :amount do
      description "What its issued, uncredited invoices bill for it in euros, which its Balance leaves to them " <>
                    "to collect."

      filter expr(invoice.covers_order?)
      default Decimal.new("0")
    end

    count :unpaid_invoice_count, :invoice_orders do
      description "How many issued, uncredited invoices covering it are still to be paid in full."
      filter expr(invoice.covers_order? and invoice.status != :paid)
    end

    max :waiting_until, [:line_items, :product], :waiting_until do
      description "The latest Available from among its products, leaving out Lead times: the day the flowers " <>
                    "Jennie ran out of let her make every line. Checkout explains the closed days only when this " <>
                    "sets the order's Available from. Nil when nothing waits for flowers."
    end

    max :available_from, :line_items, :available_from do
      description "The latest Available from among its lines: the first day Jennie can make every line, once " <>
                    "the flowers she ran out of arrive and each product's Lead time has passed. Checkout refuses " <>
                    "an earlier fulfillment date; Custom Orders and Occurrences aren't held to it. Nil when " <>
                    "nothing waits."
    end

    sum :total_items_in_cart, :line_items, :quantity do
      description "How many items the cart holds, counting quantities, as shown beside the cart."
      default 0
    end

    sum :items_subtotal, :line_items, :subtotal do
      description "The lines' prices times quantities in euros, VAT included, before any promotion discount."
      default Decimal.new("0")
    end

    sum :items_total, :line_items, :total do
      description "The lines' totals in euros, VAT included, after any promotion discount. Excludes the " <>
                    "fulfillment fee."

      default Decimal.new("0")
    end

    sum :discount, :line_items, :discount do
      description "What the promotion takes off the lines, in euros."
      default Decimal.new("0")
    end

    count :non_card_line_item_count, :line_items do
      description "How many lines are something other than the greeting card."
      filter expr(is_card == false)
    end

    count :non_add_on_line_item_count, :line_items do
      description "How many lines are not Add-ons."
      filter expr(product.product_category.add_on == false)
    end

    exists :free_delivery?, :line_items do
      description "Whether any line's product gets free delivery, so the cart pays the quoted free-delivery fee."
      filter expr(free_delivery == true)
    end

    exists :gift_voucher_sale?, :line_items do
      description "Whether the order sells a Gift voucher. It then holds nothing else and has no fulfillment."
      filter expr(is_gift_voucher == true)
    end

    exists :gift_voucher_spent?, [:line_items, :gift_voucher] do
      description "Whether any of a Gift voucher it sold has been spent, net of what was handed back onto it. " <>
                    "A voucher with money spent can no longer be refunded."

      filter expr(remaining < amount)
      # Gift vouchers are readable only by the shop; whoever reads the order may know this.
      authorize? false
    end

    exists :subscription?, :line_items do
      description "Whether the cart has a subscription line, so paying for it starts a Subscription."
      filter expr(not is_nil(interval_weeks))
    end

    # Unauthorized because the checkout actor, often a guest, can't read the
    # order's user under the User read policy.
    first :customer_newsletter_offer_hidden?, :user, :newsletter_offer_hidden? do
      description "The user's own newsletter_offer_hidden?. Nil without a user; read newsletter_offer_hidden? " <>
                    "instead."

      authorize? false
    end
  end

  identities do
    identity :unique_order_reference, [:order_reference]
    identity :unique_payment_link_token, [:payment_link_token]
    # One Occurrence per subscription date, however often its job runs.
    identity :unique_occurrence, [:subscription_id, :subscription_date]
    # A browser has one cart, so two tabs adding to it at once share it.
    identity :unique_cart_per_visitor, [:visitor_id], where: expr(state != :placed)
  end

  state_machine do
    # A custom order skips checkout: Jennie creates it already placed. An
    # Occurrence starts waiting for its charge, and checkout's own
    # finalize_checkout places it once the card is charged.
    initial_states([:contact_details, :payment, :placed])
    default_initial_state(:contact_details)

    transitions do
      transition(:submit_contact_details, from: :contact_details, to: :gift_options)
      transition(:submit_gift_options, from: :gift_options, to: :delivery)
      transition(:submit_delivery, from: :delivery, to: :payment)
      # The customer has paid, so any step they have since stepped back to still places the order.
      transition(:finalize_checkout, from: @checkout_states, to: :placed)
      transition(:place_paid_by_voucher, from: :payment, to: :placed)
      transition(:place_unpaid_occurrence, from: :payment, to: :placed)
      transition(:place_invoiced_occurrence, from: :payment, to: :placed)
      transition(:place_past_occurrence, from: :payment, to: :placed)

      transition(:return_to_contact_details, from: [:gift_options, :delivery, :payment], to: :contact_details)
      transition(:return_to_gift_options, from: [:delivery, :payment], to: :gift_options)
      transition(:return_to_delivery, from: :payment, to: :delivery)

      transition(:restart_checkout, from: @checkout_states, to: :contact_details)
    end
  end

  defp placed?(%{data: %{state: :placed}}), do: true
  defp placed?(_notification), do: false

  actions do
    defaults [:read]
  end

  # Every read and write returns the charged fee, so code that shows or totals
  # an order reads `fulfillment_fee` as it did when the fee was stored.
  preparations do
    prepare build(load: [:fulfillment_fee])
  end

  changes do
    change load(:fulfillment_fee), on: [:create, :update]
    change __MODULE__.Changes.RefreshWhenRepriced, on: [:update]
  end

  policies do
    # System bypass is scoped: anything outside this list (including updates
    # to a :placed order) falls through to the main policies.
    bypass actor_attribute_equals(:system, true) do
      authorize_if action([
                     :finalize_checkout,
                     :place_paid_by_voucher,
                     :create_occurrence,
                     :place_unpaid_occurrence,
                     :place_invoiced_occurrence,
                     :place_past_occurrence,
                     :start_subscription,
                     :mark_payment_cancelled,
                     :send_receipt_email,
                     :send_fulfillment_email,
                     :remind_shop,
                     :record_fulfillment_email_failure,
                     :record_receipt_email_failure,
                     :record_payment_received_email_failure,
                     :record_order_details_email_failure,
                     :record_order_updated_email_failure,
                     :record_payment_failed_email_failure,
                     :send_order_details_email,
                     :send_order_updated_email,
                     :send_payment_failed_email,
                     :send_payment_received_email,
                     :record_link_payment,
                     :record_stripe_refund,
                     :reconcile_payment,
                     :purge_abandoned_cart
                   ])

      # The payment link page creates its PaymentIntent on a placed order.
      authorize_if action(:add_payment_intent_id)
      authorize_if action(:add_customer_email)

      authorize_if action_type(:read)
    end

    bypass actor_attribute_equals(:admin, true) do
      authorize_if action([
                     :start_delivery_run,
                     :set_route_position,
                     :mark_fulfilled,
                     :mark_ready,
                     :undo_ready,
                     :email_fulfillment_confirmation,
                     :sales_summary,
                     :place_custom,
                     :sell_gift_voucher,
                     :edit,
                     :quote_entered,
                     :update_florist_note,
                     :link_pass_it_on_card,
                     :remove_pass_it_on_card,
                     :cancel,
                     :record_payment,
                     :link_stripe_payment,
                     :pay_with_gift_voucher,
                     :undo_payment,
                     :refund,
                     :open_payment_link,
                     :send_order_details_email,
                     :send_payment_reminder,
                     :email_receipt,
                     :email_gift_voucher
                   ])

      authorize_if action_type(:read)
    end

    # Guest checkout: creating an order does not require authentication.
    policy action([:create_for_checkout, :open_cart_with_code, :start_gift_voucher_sale]) do
      authorize_if always()
    end

    # Each reads the order with the access it needs itself: the cart by the
    # actor's read policy, the link by its token.
    policy action([:prepare_checkout_payment, :prepare_link_payment]) do
      authorize_if always()
    end

    bypass action(:cancel_by_customer) do
      authorize_if expr(user_id == ^actor(:id))
    end

    # A guest by the browser that placed the order, a Customer by their account.
    # Admins pass by their bypass above.
    policy action(:viewable) do
      authorize_if expr(not is_nil(^arg(:guest_order_id)) and id == ^arg(:guest_order_id))
      authorize_if expr(not is_nil(^arg(:visitor_id)) and visitor_id == ^arg(:visitor_id))
      authorize_if expr(user_id == ^actor(:id))
    end

    policy action_type(:read) do
      # :viewable answers to its own policy above, which grants a guest's placed order.
      authorize_if action(:viewable)
      authorize_if expr(state in ^@checkout_states)
      authorize_if expr(state == :placed and user_id == ^actor(:id))
    end

    # Placed orders are sealed for every actor; the bypasses above name the
    # few actions that may still change one.
    policy action_type(:update) do
      forbid_if expr(state == :placed)
      authorize_if expr(state in ^@checkout_states)
    end
  end

  pub_sub do
    module EdenflowersWeb.Endpoint

    publish :restart_checkout, Events.order_checkout_restarted(:id)
    publish :finalize_checkout, Events.order_placed(:id)
    publish :place_paid_by_voucher, Events.order_placed(:id)
    publish :record_link_payment, Events.order_paid(:id)

    # The admin is an installed app without pull to refresh, so every change
    # to a placed order, by anyone, refreshes the pages showing it. Carts and
    # occurrences still waiting for payment are left out.
    publish_all :create, Events.admin_orders(), filter: &placed?/1
    publish_all :update, Events.admin_orders(), filter: &placed?/1
    publish_all :destroy, Events.admin_orders(), filter: &placed?/1

    # The order page follows one order, including invoices tied to it.
    publish_all :create, Events.admin_order(:id), filter: &placed?/1
    publish_all :update, Events.admin_order(:id), filter: &placed?/1
    publish_all :destroy, Events.admin_order(:id), filter: &placed?/1

    # The customer's own order page.
    publish_all :update, Events.order_changed(:id), filter: &placed?/1

    publish :add_promotion_with_code, Events.line_items_changed(:id)
    publish :add_promotion_from_link, Events.line_items_changed(:id)
    publish :clear_promotion, Events.line_items_changed(:id)
    publish :add_gift_voucher_with_code, Events.line_items_changed(:id)
    publish :clear_gift_voucher, Events.line_items_changed(:id)
  end

  # The order log on the admin order page. Only what happens to an order once
  # it is placed: checkout's cart steps would bury it, and crawlers' carts with it.
  paper_trail do
    # full_diff would show "from → to", but it can't track atomic updates,
    # and checkout's payment guards depend on being atomic.
    change_tracking_mode :changes_only
    # Abandoned carts have no log, and a deleted Custom Order takes its log with it.
    create_version_on_destroy? false
    # An edit that changes only the lines changes nothing on the order row, but
    # still belongs in the log. RecordEnteredLineItems asks to skip an edit that
    # changed nothing at all.
    only_when_changed? false
    store_action_name? true
    ignore_attributes [:inserted_at, :updated_at]
    sensitive_attributes :redact

    # Set by RecordEnteredLineItems when the lines change: what they now are,
    # since changes_only can't see into another resource.
    metadata :items, :string
    # Jennie's note in the email an action sent, from before she could rewrite the whole of it.
    metadata :email_message, :string
    # The subject and text she sent in place of the template's, if she rewrote
    # the email, set by its Send* change or Cancel.
    metadata :email_subject, :string
    # Where Jennie sent an email, when she chose an address other than the customer's.
    metadata :email_to, :string
    # Which delivery email SendFulfillmentEmail sent: "delivered" or "left_at_door".
    metadata :fulfillment_email, :string
    metadata :email_body, :string
    # The pass-it-on card linked or removed, set by LinkPassItOnCard: the link lives on the card.
    metadata :pass_it_on_card, :string

    # on_actions only filters updates; every create is versioned unless ignored.
    ignore_actions [:create_for_checkout, :start_gift_voucher_sale]

    on_actions [
      :finalize_checkout,
      :place_paid_by_voucher,
      :place_unpaid_occurrence,
      :place_invoiced_occurrence,
      :place_past_occurrence,
      :place_custom,
      :edit,
      :update_florist_note,
      :link_pass_it_on_card,
      :remove_pass_it_on_card,
      :cancel,
      :cancel_by_customer,
      :mark_fulfilled,
      :mark_ready,
      :undo_ready,
      :open_payment_link,
      :send_order_details_email,
      :send_order_updated_email,
      :send_payment_failed_email,
      :send_payment_received_email,
      :send_payment_reminder,
      :send_receipt_email,
      :send_fulfillment_email,
      :record_fulfillment_email_failure,
      :record_receipt_email_failure,
      :record_payment_received_email_failure,
      :record_order_details_email_failure,
      :record_order_updated_email_failure,
      :record_payment_failed_email_failure,
      :email_receipt,
      :email_gift_voucher
    ]
  end

  postgres do
    repo Edenflowers.Repo
    table "orders"

    migration_types quoted_fulfillment_fee: :decimal,
                    quoted_free_delivery_fee: :decimal,
                    fulfillment_fee_override: :decimal,
                    kept_amount: :decimal,
                    stored_grand_total: :decimal

    identity_wheres_to_sql unique_cart_per_visitor: "state != 'placed'"

    custom_indexes do
      index [:user_id], concurrently: true
    end

    check_constraints do
      check_constraint :quoted_fulfillment_fee, "orders_valid_quoted_fulfillment_fee",
        check: "quoted_fulfillment_fee >= 0 AND quoted_fulfillment_fee = round(quoted_fulfillment_fee, 2)",
        message: "must be a non-negative amount in whole cents"

      check_constraint :quoted_free_delivery_fee, "orders_valid_quoted_free_delivery_fee",
        check:
          "quoted_free_delivery_fee IS NULL OR (quoted_free_delivery_fee >= 0 AND quoted_free_delivery_fee = round(quoted_free_delivery_fee, 2))",
        message: "must be a non-negative amount in whole cents"

      check_constraint :fulfillment_fee_override, "orders_valid_fulfillment_fee_override",
        check:
          "fulfillment_fee_override IS NULL OR (fulfillment_fee_override >= 0 AND fulfillment_fee_override = round(fulfillment_fee_override, 2))",
        message: "must be a non-negative amount in whole cents"

      # A placing path that skips Changes.SnapshotVatBreakdown fails here instead of leaving a wrong Balance.
      check_constraint :stored_grand_total, "orders_placed_have_stored_grand_total",
        check: "state <> 'placed' OR stored_grand_total IS NOT NULL",
        message: "must be stored once the order is placed"
    end

    # Shared with course registrations so an order and a booking never have
    # the same number.
    custom_statements do
      statement :reference_seq do
        up "CREATE SEQUENCE reference_seq START 1400"
        down "DROP SEQUENCE reference_seq"
      end
    end
  end
end
