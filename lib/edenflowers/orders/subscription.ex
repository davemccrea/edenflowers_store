defmodule Edenflowers.Orders.Subscription do
  @moduledoc """
  A customer's standing request for a subscribable product every few
  weeks. Not an order: it creates ordinary orders, its Occurrences, from the
  delivery details of the first one. See ADR 0003.
  """
  use Ash.Resource,
    domain: Edenflowers.Orders,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub],
    extensions: [AshStateMachine, AshOban, AshPaperTrail.Resource]

  import Edenflowers.Actors

  alias Edenflowers.Events
  alias Edenflowers.Fulfillment.KeyDates
  alias Edenflowers.Fulfillment.Weekday
  alias Edenflowers.Orders.Changes.NotifyShop
  alias Edenflowers.Orders.Subscription.Calculations.PlanChangesFrom
  alias Edenflowers.Orders.Subscription.Changes
  alias Edenflowers.Orders.Subscription.Validations
  alias Edenflowers.Orders.Validations.Holds

  @intervals [1, 2, 4]

  # Create and charge each Occurrence this many days ahead so Jennie has time to buy its flowers.
  @lead_days 2

  # The last day a customer can change or cancel is this many days before a
  # delivery. Changes close the day after, which must be no later than the
  # day the occurrence job charges the card.
  @change_deadline_days 3

  @cutoff_days @change_deadline_days - 1

  # The day before the change deadline, so the customer has two days to act.
  @heads_up_days @cutoff_days + 2

  def intervals, do: @intervals

  @doc """
  The day the occurrence job charges the card for a delivery on `date`. Checkout
  quotes it before the subscription exists; a subscription has `charged_on`.
  """
  def charged_on(date), do: Date.add(date, -@lead_days)

  @doc """
  The delivery after one on `date`: the subscription starts its schedule from
  it, and checkout and the order page quote it before the subscription exists.
  """
  def next_date(date, interval_weeks), do: Date.add(date, interval_weeks * 7)

  @doc "Whether `date` is one of the subscription's scheduled deliveries from its next date on."
  def on_schedule?(subscription, date) do
    days = Date.diff(date, subscription.next_fulfillment_date)
    days >= 0 and rem(days, subscription.interval_weeks * 7) == 0
  end

  @doc """
  The calendar a checkout `order` books against. A cart starting a subscription
  can't take a date Jennie opens outside the calendar's weekdays, such as a
  special Sunday or a key date: the subscription would repeat on a weekday the
  shop is closed.
  """
  def calendar_for(%{subscription?: true}, shop_calendar) do
    key_dates_on_closed_weekdays =
      Enum.flat_map(Weekday.all() -- shop_calendar.available_days, &KeyDates.dates_for_weekday/1)

    %{shop_calendar | enabled_dates: [], disabled_dates: shop_calendar.disabled_dates ++ key_dates_on_closed_weekdays}
  end

  def calendar_for(_order, shop_calendar), do: shop_calendar

  @doc "The earliest first delivery Jennie can set an invoice Subscription up from: a year ago."
  def earliest_first_date, do: Date.shift(Edenflowers.ShopTime.today(), year: -1)

  @doc """
  The scheduled dates from `first`, every `interval_weeks`, that fall before
  `today`: the deliveries a subscription Jennie sets up in the past already had.
  """
  def past_dates(%Date{} = first, interval_weeks, %Date{} = today) when interval_weeks > 0 do
    first
    |> Stream.iterate(&Date.add(&1, interval_weeks * 7))
    |> Enum.take_while(&Date.before?(&1, today))
  end

  @doc """
  What each Occurrence costs before any Gift voucher: the bouquet's price
  before any promotion, which applies to the first order only, plus the fee.
  `price_per_order` prices a started subscription with it; checkout and the
  order page quote it before one exists.
  """
  def price_per_order(item_price, fee), do: Decimal.add(item_price, fee || 0)

  def lead_days, do: @lead_days

  def cutoff_days, do: @cutoff_days

  def change_deadline_days, do: @change_deadline_days

  @doc """
  Previews the first delivery a plan change applies to, without saving it.
  Validates the proposed plan and uses the same rescheduling and paused-date
  calculations as the change action and its confirmation.
  """
  def preview_plan_change(subscription, params, opts \\ []) do
    changeset = Ash.Changeset.for_update(subscription, :change, params, opts)

    with {:ok, proposed} <- Ash.Changeset.apply_attributes(changeset),
         {:ok, date} <- Changes.Reschedule.next_fulfillment_date(changeset, Keyword.put(opts, :authorize?, false)) do
      {:ok, PlanChangesFrom.date(%{proposed | next_fulfillment_date: date})}
    end
  end

  @doc "Reactivates a subscription held at `:payment_failed` so it can create Occurrences again."
  def reactivate_if_held(%{state: :payment_failed} = subscription) do
    Edenflowers.Orders.reactivate_subscription(subscription, actor: system_actor())
  end

  def reactivate_if_held(subscription), do: {:ok, subscription}

  attributes do
    uuid_primary_key :id

    attribute :interval_weeks, :integer do
      description "How many weeks apart the deliveries are: 1, 2 or 4 (intervals/0)."
      allow_nil? false
    end

    attribute :delivery_day, Edenflowers.Fulfillment.Weekday do
      allow_nil? false

      description "The weekday every delivery is on, from the first order's date until the customer or Jennie " <>
                    "changes it. next_fulfillment_date always falls on it."
    end

    attribute :next_fulfillment_date, :date do
      description "The delivery the next Occurrence will be for. The occurrence job creates and charges it " <>
                    "lead_days before, then moves this on by interval_weeks."

      allow_nil? false
    end

    # Copied from the first order. Each occurrence prices its fee afresh from
    # the address, so no fee or geocode is kept here.
    attribute :customer_phone_number, :string
    attribute :recipient_name, :string
    # Only a gift's Recipient's number, as on Order.
    attribute :recipient_phone_number, :string
    attribute :delivery_address, :string
    attribute :delivery_instructions, :string
    attribute :card_message, :string
    attribute :locale, :string, allow_nil?: false

    attribute :payment_method, :atom do
      description "How its Occurrences are paid: :card, charged to the saved card, for one started at checkout; " <>
                    ":invoice, placed uncharged on invoice terms, for one Jennie sets up for a business."

      constraints one_of: [:card, :invoice]
      allow_nil? false
      default :card
    end

    # Card subscriptions only.
    attribute :stripe_customer_id, :string

    attribute :stripe_payment_method_id, :string do
      description "The saved card each Occurrence is charged to, off session. replace_card swaps it. Card " <>
                    "subscriptions only."
    end

    attribute :fulfillment_fee_override, Edenflowers.Types.Price do
      description "An invoice subscription's delivery or pickup fee as Jennie set it (may be 0), copied onto each " <>
                    "Occurrence. Nil on a card subscription, whose fee is priced from the address."

      constraints min: 0
    end

    # Shown to the customer only; Stripe holds the card.
    attribute :card_brand, :string
    attribute :card_last4, :string
    attribute :card_exp_month, :integer
    attribute :card_exp_year, :integer

    attribute :setup_emailed_at, :utc_datetime do
      description "When the customer was emailed that it is set up. Nil until then, so the email goes once."
    end

    attribute :heads_up_emailed_for, :date do
      description "The delivery the last heads-up email was about. One is due while this differs from " <>
                    "next_fulfillment_date, so each delivery gets one."
    end

    timestamps()
  end

  relationships do
    belongs_to :user, Edenflowers.Accounts.User do
      description "The customer who subscribed and manages it from their account."
      allow_nil? false
    end

    belongs_to :product_variant, Edenflowers.Catalog.ProductVariant do
      description "The size each Occurrence is made in; the customer can change it until the Change deadline."
      allow_nil? false
    end

    belongs_to :fulfillment_option, Edenflowers.Fulfillment.FulfillmentOption do
      description "Delivery or pickup for every Occurrence, copied from the first order."
      allow_nil? false
    end

    belongs_to :gift_voucher, Edenflowers.Payments.GiftVoucher do
      description "The Gift voucher the first order was paid with. Each Occurrence draws from it before the " <>
                    "card, until it runs out or expires."
    end

    has_many :orders, Edenflowers.Orders.Order do
      description "The first order that started it (origin :online) and every Occurrence it has created."
    end

    has_one :unpaid_occurrence, Edenflowers.Orders.Order do
      description "The Occurrence whose card was refused, still waiting on its Payment Link, or nil."
      from_many? true
      filter expr(payment_link_open?)
      sort fulfillment_date: :asc
    end

    has_many :delivery_changes, Edenflowers.Orders.DeliveryChange do
      description "Its one-off changes to single scheduled deliveries: each skipped or moved to another day."
      sort date: :asc
    end

    has_one :booked_occurrence, Edenflowers.Orders.Order do
      description "The next placed order still awaiting fulfillment from today on (Helsinki time). The " <>
                    "occurrence job books each delivery ahead of its date, after which next_fulfillment_date " <>
                    "has already moved on to the one after."

      from_many? true
      filter expr(fulfillable? and fulfillment_date >= helsinki_today())
      sort fulfillment_date: :asc
    end
  end

  calculations do
    calculate :state_rank,
              :integer,
              {Edenflowers.Calculations.Rank, field: :state, order: [:active, :payment_failed, :paused, :cancelled]} do
      description "Its state's place in the state machine's order, as the admin status filter lists them: " <>
                    "what the admin tables sort it by."
    end

    calculate :paid_by_invoice?, :boolean, expr(payment_method == :invoice) do
      description "Whether Jennie set it up for a business to pay by invoice, with no saved card."
    end

    calculate :cancelled?, :boolean, expr(state == :cancelled) do
      description "Whether the customer or Jennie has ended it."
    end

    calculate :match_rank,
              :integer,
              expr(fragment("least(?, ?)", match_rank(user.name, ^arg(:term)), match_rank(user.email, ^arg(:term)))) do
      description "How closely the admin search term matches what a result row shows (see `match_rank`): " <>
                    "0 exact, 1 at the start of a word, 2 elsewhere, 3 for a match in a field the row " <>
                    "doesn't show. The search sorts by it."

      argument :term, :ci_string, allow_nil?: false
    end

    calculate :matches?,
              :boolean,
              expr(contains(user.name, ^arg(:term)) or contains(user.email, ^arg(:term))) do
      description "The admin subscriptions search, case-insensitive: whether the term appears in the subscriber's name or email."
      argument :term, :ci_string, allow_nil?: false
    end

    calculate :next_skipped?,
              :boolean,
              expr(exists(delivery_changes, date == parent(next_fulfillment_date) and is_nil(moved_to))) do
      description "Whether the next scheduled delivery is skipped, so its job places no order."
    end

    calculate :next_moved_to,
              :date,
              expr(
                first(delivery_changes,
                  field: :moved_to,
                  query: [filter: expr(date == parent(next_fulfillment_date))]
                )
              ) do
      description "The day the next scheduled delivery is moved to, or nil when it isn't moved."
    end

    calculate :next_placing_date,
              :date,
              expr(
                if not is_nil(next_moved_to) and next_moved_to < next_fulfillment_date do
                  next_moved_to
                else
                  next_fulfillment_date
                end
              ) do
      description "The date the occurrence job places the next delivery's order by, counting back its lead " <>
                    "days: the scheduled date, or the day it's moved to when that is earlier."
    end

    # Bounded so the series ends; a skip can't be recorded that far ahead of a delivery that comes.
    calculate :next_unskipped_date,
              :date,
              expr(
                fragment(
                  "(SELECT min(d)::date FROM generate_series(?::timestamp, ?::timestamp + interval '2 years', make_interval(weeks => ?::int)) AS d WHERE NOT EXISTS (SELECT 1 FROM delivery_changes c WHERE c.subscription_id = ? AND c.date = d::date AND c.moved_to IS NULL))",
                  next_fulfillment_date,
                  next_fulfillment_date,
                  interval_weeks,
                  id
                )
              ) do
      description "The first scheduled delivery from next_fulfillment_date on that isn't skipped, so several " <>
                    "skips in a row are passed over."
    end

    calculate :next_unskipped_moved_to,
              :date,
              expr(
                first(delivery_changes,
                  field: :moved_to,
                  query: [filter: expr(date == parent(next_unskipped_date))]
                )
              ) do
      description "The day next_unskipped_date is moved to, or nil when it isn't moved."
    end

    calculate :next_delivery_date,
              :date,
              expr(if state == :active, do: next_unskipped_moved_to || next_unskipped_date, else: nil) do
      description "The next Occurrence's delivery or pickup date, or nil unless active: only an active " <>
                    "subscription has an Occurrence coming. Passes over skipped deliveries and follows a move."
    end

    calculate :next_pending_delivery_date,
              :date,
              expr(booked_occurrence.fulfillment_date || next_delivery_date) do
      description "The next delivery still awaiting fulfillment: an already booked order first, otherwise the " <>
                    "active schedule's next date. Completed deliveries never take precedence over the schedule."
    end

    calculate :plan_changes_from, :date, Edenflowers.Orders.Subscription.Calculations.PlanChangesFrom do
      description "The first delivery a changed plan applies to: the next unbooked date while active, or the " <>
                    "date it would resume on if paused. Orders already booked keep their original plan."
    end

    calculate :charged_on,
              :date,
              expr(
                if not is_nil(next_unskipped_moved_to) and next_unskipped_moved_to < next_unskipped_date do
                  date_add(next_unskipped_moved_to, ^(-@lead_days), :day)
                else
                  date_add(next_unskipped_date, ^(-@lead_days), :day)
                end
              ) do
      description "The Charge day for the next delivery, 2 days before it: when the occurrence job creates its " <>
                    "order and charges the saved card. Before the day it's moved to when that is earlier, and " <>
                    "passes over skipped deliveries."
    end

    calculate :change_deadline, :date, expr(date_add(next_placing_date, ^(-@change_deadline_days), :day)) do
      description "The Change deadline for the next delivery, 3 days before it, or before the day it's moved to " <>
                    "when that is earlier: the last day the customer can pause, change or cancel it."
    end

    calculate :changes_reopen_on, :date, expr(charged_on) do
      description "When a subscription closed to changes opens again: the Charge day, when the occurrence job " <>
                    "creates the next Occurrence and moves on to the following date."
    end

    calculate :resume_date,
              :date,
              {Edenflowers.Orders.Subscription.Calculations.ScheduledDate, days_from_today: @change_deadline_days} do
      description "The next delivery date a paused subscription would get if it resumed today: the first " <>
                    "scheduled date still open to changes."
    end

    calculate :delivery_days,
              {:array, Edenflowers.Fulfillment.Weekday},
              Edenflowers.Orders.Subscription.Calculations.DeliveryDays do
      description "The weekdays it can move to, Monday first: those the shop calendar opens, plus its own " <>
                    "delivery_day, so closing that weekday never forces a subscriber off it. The account " <>
                    "and admin day pickers offer these, and the change action accepts only these."
    end

    calculate :closed_delivery_dates,
              {:array, :date},
              Edenflowers.Orders.Subscription.Calculations.ClosedDeliveryDates do
      description "Its scheduled delivery dates in the next 8 weeks that the shop calendar closes. Each is " <>
                    "delivered on its date all the same unless Jennie moves its order to another day once it's booked."
    end

    calculate :projected_deliveries,
              {:array, :map},
              Edenflowers.Orders.Subscription.Calculations.ProjectedDeliveries do
      description "Its scheduled deliveries in the next 4 weeks that have no Occurrence yet, for Jennie to plan " <>
                    "ahead: each as `%{date: scheduled, on: the day it goes, or nil when skipped}`. A paused or " <>
                    "held subscription has none until it's active again."
    end

    calculate :coming_deliveries,
              {:array, :map},
              {Edenflowers.Orders.Subscription.Calculations.ProjectedDeliveries, count: 4} do
      description "Its next 4 scheduled deliveries that have no Occurrence yet, however far off, shaped like " <>
                    "projected_deliveries, for its admin page. A paused or held subscription has none."
    end

    calculate :fee_per_order,
              :decimal,
              {Edenflowers.Orders.Subscription.Calculations.PricePerOrder, fee_only?: true} do
      description "The delivery or pickup fee in each Occurrence's price_per_order, in euros, so a size " <>
                    "picker can quote each size per delivery."
    end

    calculate :price_per_order, :decimal, Edenflowers.Orders.Subscription.Calculations.PricePerOrder do
      description "What each Occurrence costs before any Gift voucher, in euros: the variant's current price " <>
                    "plus the fee priced as an Occurrence prices it, from the option's current rates. For the " <>
                    "set-up and heads-up emails."
    end

    calculate :pausable?, :boolean, expr(state == :active) do
      description "Whether its state allows pausing. Ignores the Change deadline, so it also governs Jennie, " <>
                    "who may act inside it."
    end

    calculate :resumable?, :boolean, expr(state == :paused) do
      description "Whether its state allows resuming. Ignores the Change deadline, so it also governs Jennie, " <>
                    "who may act inside it."
    end

    calculate :cancellable?, :boolean, expr(state in [:active, :paused, :payment_failed]) do
      description "Whether it isn't cancelled yet. Ignores the Change deadline, so it also governs Jennie, " <>
                    "who may act inside it."
    end

    calculate :plan_changeable?, :boolean, expr(state != :cancelled) do
      description "Whether its state allows changing the size, interval or delivery day. Ignores the Change " <>
                    "deadline, so it also governs Jennie, who may act inside it."
    end

    calculate :changeable?, :boolean, expr(state in [:active, :paused] and not changes_closed?) do
      description "Whether the customer can pause, resume or change it from their account now."
    end

    calculate :changes_closed?,
              :boolean,
              expr(state == :active and next_placing_date <= date_add(helsinki_today(), ^@cutoff_days, :day)) do
      description "Whether the next delivery is past its Change deadline (see change_deadline), from the day " <>
                    "after it in Helsinki time. " <>
                    "Only an active subscription has an Occurrence coming, so otherwise false."
    end

    calculate :first_order_discounted?, :boolean, expr(exists(orders, origin == :online and promotion_applied?)) do
      description "Whether the order that started it had a promotion, for the set-up email. Occurrences carry " <>
                    "no promotion, so only that order can have been discounted."
    end
  end

  aggregates do
    first :final_delivery_date, :orders, :fulfillment_date do
      description "The next delivery cancelling would leave in place: still awaiting fulfillment today or " <>
                    "later, and past its change deadline. Shared by the account warning and cancellation email."

      filter expr(fulfillable? and fulfillment_date >= helsinki_today() and not changes_open?)
      sort fulfillment_date: :asc
    end

    count :fulfilled_count, :orders do
      description "How many of its orders Jennie has delivered or had collected, counting the first. The " <>
                    "account page shows it as a quiet thank-you for staying."

      filter expr(state == :placed and fulfillment_status == :fulfilled)
    end

    max :last_delivery_date, :orders, :fulfillment_date do
      description "The latest delivery date of its placed, uncancelled orders, booked or done. The schedule " <>
                    "runs on from it when the interval or delivery day changes."

      filter expr(state == :placed and fulfillment_status != :cancelled)
    end

    min :first_delivery_date, :orders, :fulfillment_date do
      description "The delivery date of the order that started it, for the set-up email."
      filter expr(origin == :online)
    end

    first :first_order_distance, :orders, :distance do
      description "The first order's delivery distance in metres, or nil for pickup. The address never " <>
                    "changes, so price_per_order prices each Occurrence's fee from it."

      # The price is the same whoever reads it.
      authorize? false
      filter expr(origin == :online)
    end
  end

  # Created once the first order is paid, or by Jennie, so it starts active.
  state_machine do
    initial_states([:active])
    default_initial_state(:active)

    # A refused card holds the subscription until its Occurrence is paid
    # through the payment link.
    transitions do
      transition(:create_occurrence, from: :active, to: :payment_failed)
      transition(:reactivate, from: :payment_failed, to: :active)
      transition(:pause, from: :active, to: :paused)
      transition(:resume, from: :paused, to: :active)
      transition(:cancel, from: [:active, :paused, :payment_failed], to: :cancelled)
    end
  end

  actions do
    defaults [:read]

    read :admin_list do
      description "Every subscription for the admin list, paginated, soonest next delivery first."
      pagination offset?: true, keyset?: true, countable: true, required?: false

      prepare build(
                sort: [next_pending_delivery_date: :asc],
                load: [:next_pending_delivery_date, :user, :paid_by_invoice?, product_variant: :product]
              )
    end

    read :search do
      description "Admin search for subscriptions in any state by the subscriber's name or email, soonest next " <>
                    "delivery first."

      argument :term, :ci_string, allow_nil?: false

      filter expr(matches?(term: ^arg(:term)))

      prepare Edenflowers.Preparations.RankByMatch

      prepare build(
                sort: [next_pending_delivery_date: :asc],
                load: [:user, :next_pending_delivery_date, :paid_by_invoice?, product_variant: :product]
              )
    end

    read :delivering_on_closed_days do
      description "Active subscriptions with a delivery scheduled on a day the shop calendar closes in the next " <>
                    "8 weeks, soonest first, for Jennie to deliver anyway or move the order to another day once it's booked."

      filter expr(state == :active)
      prepare build(sort: [next_fulfillment_date: :asc], load: [:user, product_variant: :product])

      # The dates are worked out in Elixir from the calendar, so they can't filter in the database.
      prepare after_action(fn _query, subscriptions, _context ->
                with {:ok, subscriptions} <- Ash.load(subscriptions, :closed_delivery_dates, authorize?: false) do
                  {:ok, Enum.reject(subscriptions, &(&1.closed_delivery_dates == []))}
                end
              end)
    end

    read :projected do
      description "Active subscriptions with their projected delivery dates and what each delivers, for the " <>
                    "admin Overview to show beside placed orders."

      filter expr(state == :active)

      prepare build(
                load: [
                  :projected_deliveries,
                  :paid_by_invoice?,
                  :user,
                  :fulfillment_option,
                  product_variant: :product
                ]
              )
    end

    # Held until Jennie sorts out the card: no Occurrence is made meanwhile.
    read :payment_failed do
      description "Subscriptions held after a refused card, soonest next delivery first, for Jennie to follow up."
      filter expr(state == :payment_failed)
      prepare build(sort: [next_fulfillment_date: :asc], load: [:user, product_variant: :product])
    end

    read :mine_running do
      description "The actor's own subscriptions that aren't cancelled, paused and held ones included, so the " <>
                    "product page can say they already have one."

      filter expr(user_id == ^actor(:id) and not cancelled?)
    end

    read :mine do
      description "The actor's own subscriptions for their account page, leaving out cancelled ones " <>
                    "unless their final delivery is still on its way."

      # A cancelled one stays only while its final delivery is still on its way.
      filter expr(user_id == ^actor(:id) and (state != :cancelled or exists(booked_occurrence, true)))

      prepare build(
                sort: [cancelled?: :asc, inserted_at: :asc],
                load: [
                  :paid_by_invoice?,
                  :changes_closed?,
                  :changeable?,
                  :pausable?,
                  :resumable?,
                  :cancellable?,
                  :charged_on,
                  :changes_reopen_on,
                  :resume_date,
                  :plan_changes_from,
                  :next_delivery_date,
                  :next_pending_delivery_date,
                  :final_delivery_date,
                  :fulfilled_count,
                  :price_per_order,
                  :fee_per_order,
                  :delivery_days,
                  :booked_occurrence,
                  unpaid_occurrence: [:grand_total],
                  product_variant: :product
                ]
              )
    end

    create :activate do
      description "Starts an active subscription from its first order once that is paid, snapshotting the card " <>
                    "and keeping the order's Gift voucher to pay later Occurrences, and queues the set-up email " <>
                    "and a shop notice. System only."

      accept [
        :user_id,
        :product_variant_id,
        :interval_weeks,
        :delivery_day,
        :next_fulfillment_date,
        :customer_phone_number,
        :recipient_name,
        :recipient_phone_number,
        :delivery_address,
        :delivery_instructions,
        :fulfillment_option_id,
        :card_message,
        :locale,
        :stripe_customer_id,
        :stripe_payment_method_id,
        :gift_voucher_id
      ]

      validate attribute_in(:interval_weeks, @intervals)
      change Changes.SnapshotCard
      change run_oban_trigger(:send_setup_email)
      change NotifyShop
    end

    create :create_invoiced do
      description "Jennie sets up a Subscription for a business to pay by invoice: its bouquet a hidden " <>
                    "subscribable product's size, or one she makes here from a name, price and VAT rate, her own fee, and the first delivery on any date from a year ago, on any weekday. " <>
                    "A first delivery in the past records one that already ran: each past date in " <>
                    "`past_deliveries` becomes an order placed as delivered on its day, to invoice, and the schedule " <>
                    "carries on from today. " <>
                    "Emails the customer that it is set up only when `email_customer?`."

      accept [
        :product_variant_id,
        :interval_weeks,
        :next_fulfillment_date,
        :fulfillment_option_id,
        :fulfillment_fee_override,
        :customer_phone_number,
        :recipient_name,
        :recipient_phone_number,
        :delivery_address,
        :delivery_instructions,
        :locale
      ]

      argument :customer_id, :uuid, description: "The customer account Jennie picked, if she picked one."

      argument :customer_email, :ci_string,
        description: "The customer's email: a new customer's account is made or found by it."

      argument :customer_name, :string, description: "A new customer's name, with customer_email."

      argument :email_customer?, :boolean,
        default: false,
        description: "Whether to email the customer that it is set up."

      argument :subject, :string,
        description: "Jennie's own subject for the set-up email, in place of the template's, if she rewrote it."

      argument :body, :string,
        description: "Jennie's own text for the set-up email, in place of the template's, if she rewrote it."

      # CreateBouquet sets it from these when Jennie picks no existing bouquet.
      allow_nil_input [:product_variant_id]
      argument :bouquet_name, :string, description: "A new bouquet's name, when no product_variant_id is given."
      argument :bouquet_price, Edenflowers.Types.Price, constraints: [min: 0], description: "A new bouquet's price."
      argument :tax_rate_id, :uuid, description: "A new bouquet's VAT rate."

      validate present(:customer_email), where: [argument_equals(:customer_id, nil)]
      validate present(:next_fulfillment_date)
      validate present(:fulfillment_fee_override)

      validate compare(:next_fulfillment_date, greater_than_or_equal_to: &__MODULE__.earliest_first_date/0),
        message: "can't be more than a year ago"

      argument :past_deliveries, {:array, :map},
        default: [],
        constraints: [
          items: [fields: [date: [type: :date, allow_nil?: false], delivered_on: [type: :date]]]
        ],
        description:
          "The scheduled dates before today that went out, when the first delivery is in the past, each " <>
            "with the day it was delivered on when that wasn't the scheduled date."

      validate attribute_in(:interval_weeks, @intervals)
      validate attribute_in(:locale, Edenflowers.Locales.all())
      # One at a time, so each missing one is named beside its own field.
      validate present(:bouquet_name), where: [absent(:product_variant_id)]
      validate present(:bouquet_price), where: [absent(:product_variant_id)]
      validate present(:tax_rate_id), where: [absent(:product_variant_id)]
      validate Validations.DeliveryAddress
      change set_attribute(:payment_method, :invoice)
      change Changes.CreateBouquet
      change Changes.DeliveryDayFromNextDate
      change Changes.UpsertCustomer
      change Changes.RecordPastDeliveries

      change {Edenflowers.Payments.Changes.QueueEmail, trigger: :send_setup_email},
        where: [argument_equals(:email_customer?, true)]
    end

    update :send_cancelled_email do
      description "Emails the customer Subscription cancelled, as Jennie rewrote it if she did, naming an already-charged " <>
                    "delivery that still comes. Queued by :cancel when Jennie ticks to email the customer."

      accept []

      argument :subject, :string,
        description: "Jennie's own subject for the email, in place of the template's, if she rewrote it."

      argument :body, :string,
        description: "Jennie's own text for the email, in place of the template's, if she rewrote it."

      transaction? false
      require_atomic? false
      change {Changes.SendSubscriptionCancelledEmail, email: :cancelled}
    end

    update :send_cancellation_confirmed_email do
      description "Confirms to the customer by email that they cancelled their subscription in their account, " <>
                    "naming an already-charged delivery that still comes. Queued by :cancel."

      accept []
      transaction? false
      require_atomic? false
      change {Changes.SendSubscriptionCancelledEmail, email: :cancellation_confirmed}
    end

    update :send_setup_email do
      description "Emails the customer that their subscription is set up, as Jennie rewrote it if she did, and " <>
                    "stamps setup_emailed_at. Queued by :activate, and by :create_invoiced when Jennie ticks it."

      accept []

      argument :subject, :string,
        description: "Jennie's own subject for the email, in place of the template's, if she rewrote it."

      argument :body, :string,
        description: "Jennie's own text for the email, in place of the template's, if she rewrote it."

      transaction? false
      require_atomic? false
      change Changes.SendSubscriptionSetupEmail
    end

    update :send_heads_up_email do
      description "Tells a two- or four-weekly subscriber their next delivery is coming while they can still " <>
                    "change it, and stamps heads_up_emailed_for so each delivery gets one. Run daily by Oban."

      accept []
      transaction? false
      require_atomic? false
      change Changes.SendSubscriptionHeadsUpEmail
    end

    update :create_occurrence do
      description "On the Charge day, creates the next Occurrence, charges the saved card and moves the next date " <>
                    "on one interval. A refused card leaves the order unpaid with a Payment Link and holds the " <>
                    "subscription at payment_failed. Run every 5 minutes by Oban; safe to retry."

      accept []
      transaction? false
      require_atomic? false
      change Changes.CreateOccurrence
    end

    # Dates that passed while it was held are not owed. Like resuming, it picks
    # up at the first date still open to changes, so the occurrence job doesn't
    # book one at once at short notice.
    update :reactivate do
      description "Returns a subscription held at payment_failed to active once its unpaid Occurrence is paid " <>
                    "or its card replaced, from the first scheduled date still open to changes. System only."

      change transition_state(:active)
      change {Changes.StepToScheduledDate, days_from_today: @change_deadline_days}
      require_atomic? false
    end

    update :pause do
      description "Stops an active subscription creating Occurrences until it is resumed. A customer can only " <>
                    "before the Change deadline; Jennie can anytime."

      validate {Holds, calculation: :pausable?, message: "can't be paused"}
      validate Validations.SubscriptionChangesOpen
      change transition_state(:paused)
    end

    # Picks up at the first date on the schedule still open to changes, so
    # resuming never creates an Occurrence at short notice.
    update :resume do
      description "Makes a paused subscription active again from the first scheduled date still open to changes."
      validate {Holds, calculation: :resumable?, message: "can't be resumed"}
      change transition_state(:active)
      change {Changes.StepToScheduledDate, days_from_today: @change_deadline_days}

      # Resuming already shows the next delivery date, so suppress its heads-up
      # if that delivery is already inside the reminder window.
      change fn changeset, _context ->
        date = Ash.Changeset.get_attribute(changeset, :next_fulfillment_date)

        if Date.diff(date, Edenflowers.ShopTime.today()) <= @heads_up_days,
          do: Ash.Changeset.force_change_attribute(changeset, :heads_up_emailed_for, date),
          else: changeset
      end

      require_atomic? false
    end

    # The occurrence job reads the subscription when it creates each
    # Occurrence, so a change applies from the next one. A new interval or
    # delivery day also moves that next date; see Reschedule.
    update :change do
      description "Changes the size, interval or delivery day from the next Occurrence on, moving the next date " <>
                    "to fit, and an invoice subscription's address and instructions; Jennie also its fee and " <>
                    "the phone numbers and Recipient its Occurrences copy. A " <>
                    "customer can only before the Change deadline, to one of its delivery_days and an address " <>
                    "its delivery option reaches; Jennie can anytime, to any weekday and address. A card " <>
                    "subscription's fee is priced from its first order's address, so only an invoice one can move."

      accept [
        :product_variant_id,
        :interval_weeks,
        :delivery_day,
        :fulfillment_fee_override,
        :delivery_address,
        :delivery_instructions,
        :customer_phone_number,
        :recipient_name,
        :recipient_phone_number
      ]

      validate {Holds, calculation: :plan_changeable?, message: "can't be changed"}
      validate attribute_in(:interval_weeks, @intervals)
      validate Validations.SubscriptionVariant
      validate Validations.SubscriptionDeliveryDay

      validate attribute_equals(:payment_method, :invoice),
        message: "is priced from its first order's address",
        where: [changing(:delivery_address)]

      validate attribute_equals(:payment_method, :invoice),
        message: "is priced from its first order's address",
        where: [changing(:delivery_instructions)]

      validate present(:delivery_address), where: [changing(:delivery_address)]
      validate Validations.DeliverableAddress, where: [attribute_equals(:payment_method, :invoice)]
      validate Validations.SubscriptionChangesOpen
      change Changes.Reschedule
      change Changes.DropUnscheduledDeliveryChanges
      require_atomic? false
    end

    update :skip_delivery do
      description "Jennie skips one scheduled delivery until its order is placed, placing no order for it; the " <>
                    "next is unaffected. Customers ask her."

      argument :date, :date, allow_nil?: false, description: "The scheduled delivery date to skip."
      accept []
      validate Validations.DeliveryChangeOpen
      change {Changes.ChangeDelivery, kind: :skip}
      require_atomic? false
    end

    update :move_delivery do
      description "Jennie moves one scheduled delivery to another day within 6 days of it, from today on, until " <>
                    "its order is placed; the schedule is unaffected. Customers can't: no calendar check guards it."

      argument :date, :date, allow_nil?: false, description: "The scheduled delivery date to move."
      argument :to, :date, allow_nil?: false, description: "The day it goes instead."
      accept []
      validate Validations.DeliveryChangeOpen
      change {Changes.ChangeDelivery, kind: :move}
      require_atomic? false
    end

    update :undo_delivery_change do
      description "Puts a skipped or moved delivery back on its scheduled day, on the same terms as changing it."
      argument :date, :date, allow_nil?: false, description: "The scheduled delivery date to put back."
      accept []
      validate Validations.DeliveryChangeOpen
      change {Changes.ChangeDelivery, kind: :undo}
      require_atomic? false
    end

    # The new card settles nothing already owed: an unpaid Occurrence keeps its
    # payment link. A held subscription goes back to charging the new card.
    update :replace_card do
      description "Saves a new card for future charges from a succeeded SetupIntent, and reactivates a subscription " <>
                    "held at payment_failed. An unpaid Occurrence keeps its Payment Link."

      argument :stripe_payment_method_id, :string,
        allow_nil?: false,
        description: "The payment method the succeeded SetupIntent saved."

      validate attribute_does_not_equal(:state, :cancelled)
      validate attribute_equals(:payment_method, :card), message: "is paid by invoice, with no card"
      change set_attribute(:stripe_payment_method_id, arg(:stripe_payment_method_id))
      change Changes.SnapshotCard

      change after_action(fn _changeset, subscription, _context -> reactivate_if_held(subscription) end)

      require_atomic? false
    end

    update :cancel do
      description "Ends the subscription for good, also cancelling and refunding Occurrences still open to changes. " <>
                    "A customer's cancel emails them a confirmation and notifies the shop."

      validate {Holds, calculation: :cancellable?, message: "can't be cancelled"}

      argument :email_customer?, :boolean,
        default: true,
        description: "Whether Jennie's cancel emails the customer. A customer's own cancel always confirms by email."

      argument :subject, :string,
        description: "Jennie's own subject for the email, in place of the template's, if she rewrote it."

      argument :body, :string,
        description: "Jennie's own text for the email, in place of the template's, if she rewrote it."

      change transition_state(:cancelled)
      change Changes.CancelOpenOccurrences
      change Changes.QueueSubscriptionCancelledEmail
      require_atomic? false
    end
  end

  validations do
    validate present([:stripe_customer_id, :stripe_payment_method_id]),
      where: [attribute_equals(:payment_method, :card)]

    validate present(:fulfillment_fee_override), where: [attribute_equals(:payment_method, :invoice)]
    validate absent(:fulfillment_fee_override), where: [attribute_equals(:payment_method, :card)]
  end

  policies do
    bypass actor_attribute_equals(:system, true) do
      authorize_if action([
                     :activate,
                     :create_occurrence,
                     :reactivate,
                     :send_setup_email,
                     :send_heads_up_email,
                     :send_cancelled_email,
                     :send_cancellation_confirmed_email,
                     :replace_card
                   ])

      authorize_if action_type(:read)
    end

    bypass actor_attribute_equals(:admin, true) do
      authorize_if action_type(:read)

      authorize_if action([
                     :create_invoiced,
                     :pause,
                     :resume,
                     :cancel,
                     :change,
                     :skip_delivery,
                     :move_delivery,
                     :undo_delivery_change
                   ])
    end

    policy action([
             :read,
             :mine,
             :mine_running,
             :pause,
             :resume,
             :cancel,
             :change,
             :replace_card
           ]) do
      authorize_if expr(user_id == ^actor(:id))
    end

    # The fee is Jennie's to set; admins bypass this above.
    policy changing_attributes([:fulfillment_fee_override]) do
      forbid_if always()
    end

    # So are the contact details its Occurrences copy. changing_attributes with
    # several attributes needs them all changing, so each is checked alone.
    policy action(:change) do
      forbid_if changing_attributes([:customer_phone_number])
      forbid_if changing_attributes([:recipient_name])
      forbid_if changing_attributes([:recipient_phone_number])
      authorize_if always()
    end
  end

  # Refreshes the admin's subscription pages, which have no pull to refresh.
  pub_sub do
    module EdenflowersWeb.Endpoint

    publish_all :create, Events.admin_subscriptions()
    publish_all :update, Events.admin_subscriptions()
    publish_all :destroy, Events.admin_subscriptions()

    publish_all :create, Events.admin_subscription(:id)
    publish_all :update, Events.admin_subscription(:id)
    publish_all :destroy, Events.admin_subscription(:id)
  end

  paper_trail do
    change_tracking_mode :changes_only
    store_action_name? true
    ignore_attributes [:inserted_at, :updated_at]

    # Customers change their own subscriptions, so the log says whose change it
    # was. The system actor isn't a user, so automatic changes are left unnamed.
    belongs_to_actor :user, Edenflowers.Accounts.User, domain: Edenflowers.Accounts
  end

  oban do
    triggers do
      trigger :create_occurrence do
        action :create_occurrence
        queue :default
        max_attempts 20
        lock_for_update? false
        scheduler_cron "*/5 * * * *"
        worker_module_name Edenflowers.Orders.Workers.CreateOccurrence
        scheduler_module_name Edenflowers.Orders.Schedulers.CreateOccurrence
        default_actor system_actor()
        where expr(state == :active and next_placing_date <= date_add(helsinki_today(), ^@lead_days, :day))
      end

      # Only two- and four-week card subscriptions get a heads-up; weekly deliveries need no extra reminder.
      # Check daily from @heads_up_days before delivery until changes close, and send once per delivery.
      trigger :send_heads_up_email do
        action :send_heads_up_email
        queue :default
        max_attempts 3
        lock_for_update? false
        scheduler_cron "0 7 * * *"
        worker_module_name Edenflowers.Orders.Workers.SendSubscriptionHeadsUpEmail
        scheduler_module_name Edenflowers.Orders.Schedulers.SendSubscriptionHeadsUpEmail
        default_actor system_actor()

        where expr(
                state == :active and payment_method == :card and interval_weeks in [2, 4] and not next_skipped? and
                  next_placing_date > date_add(helsinki_today(), ^@cutoff_days, :day) and
                  next_placing_date <= date_add(helsinki_today(), ^@heads_up_days, :day) and
                  (is_nil(heads_up_emailed_for) or heads_up_emailed_for != next_fulfillment_date)
              )
      end

      # The emails below get 16 attempts, backing off over about 18 hours,
      # to outlast an email provider outage (ADR 0005).
      # Queued only by :activate, so subscriptions started before this email
      # existed are never sent one.
      trigger :send_setup_email do
        action :send_setup_email
        queue :default
        max_attempts 16
        lock_for_update? false
        scheduler_cron false
        worker_module_name Edenflowers.Orders.Workers.SendSubscriptionSetupEmail
        scheduler_module_name Edenflowers.Orders.Schedulers.SendSubscriptionSetupEmail
        default_actor system_actor()
        where expr(is_nil(setup_emailed_at))
      end

      # Queued by :cancel when the customer cancels in their account.
      trigger :send_cancellation_confirmed_email do
        action :send_cancellation_confirmed_email
        queue :default
        max_attempts 16
        lock_for_update? false
        scheduler_cron false
        worker_module_name Edenflowers.Orders.Workers.SendSubscriptionCancellationConfirmedEmail
        scheduler_module_name Edenflowers.Orders.Schedulers.SendSubscriptionCancellationConfirmedEmail
        default_actor system_actor()
      end

      # Queued by :cancel when Jennie cancels and ticks "email the customer".
      trigger :send_cancelled_email do
        action :send_cancelled_email
        queue :default
        max_attempts 16
        lock_for_update? false
        scheduler_cron false
        worker_module_name Edenflowers.Orders.Workers.SendSubscriptionCancelledEmail
        scheduler_module_name Edenflowers.Orders.Schedulers.SendSubscriptionCancelledEmail
        default_actor system_actor()
      end
    end
  end

  postgres do
    repo Edenflowers.Repo
    table "subscriptions"

    migration_types fulfillment_fee_override: :decimal

    references do
      reference :gift_voucher, on_delete: :restrict
    end

    # Every way the next date moves must keep it on the delivery day.
    check_constraints do
      check_constraint :next_fulfillment_date, "subscriptions_next_date_on_delivery_day",
        check: "delivery_day = lower(to_char(next_fulfillment_date, 'FMDay'))",
        message: "must fall on the delivery day"
    end
  end
end
