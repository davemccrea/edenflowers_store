defmodule EdenflowersWeb.Admin.AttentionCard do
  @moduledoc """
  The Overview's Needs attention card, and the link rows its other lists share.
  """

  use EdenflowersWeb, {:html, gettext_domain: "admin"}

  import EdenflowersWeb.Admin.Components

  alias Edenflowers.Bank
  alias Edenflowers.Courses
  alias Edenflowers.Expenses
  alias Edenflowers.Format
  alias Edenflowers.Orders
  alias Edenflowers.Translations

  @doc """
  The card's groups, `{key, icon, title, rows}`, leaving out the empty ones.
  `overdue` are the overdue orders from `Orders.list_orders_due_soon`, and
  `balances` are `balance_rows/1`.
  """
  def groups(actor, overdue, balances, locale) do
    {owed, to_refund} = Enum.split_with(balances, &Decimal.positive?(&1.amount))

    Enum.reject(
      [
        {"overdue-orders", "hero-clock", ~t"Overdue orders", Enum.map(overdue, &overdue_order_row/1)},
        {"failed-subscriptions", "hero-credit-card", ~t"Subscription payment failed",
         Enum.map(Orders.list_failed_subscriptions!(actor: actor), &subscription_row/1)},
        {"closed-day-subscriptions", "hero-calendar-days", ~t"Subscriptions on closed days",
         Enum.map(Orders.list_subscriptions_on_closed_days!(actor: actor), &closed_day_subscription_row(&1, locale))},
        {"refund", "hero-arrow-uturn-left", ~t"To refund", to_refund},
        {"payment-overdue", "hero-banknotes", ~t"Payment overdue", Enum.filter(owed, & &1.overdue?)},
        {"unpaid-expenses", "hero-receipt-percent", ~t"Unpaid expenses",
         Enum.map(Expenses.list_unpaid_expenses!(actor: actor), &unpaid_expense_row(&1, locale))},
        {"missing-receipts", "hero-document-magnifying-glass", ~t"Bank payments without a receipt",
         Enum.map(Bank.bank_payments_missing_receipt!(actor: actor), &missing_receipt_row(&1, locale))}
      ],
      fn {_key, _icon, _title, rows} -> rows == [] end
    )
  end

  # Largest first, either way.
  def balance_rows(actor) do
    order_rows =
      for order <- Orders.list_unsettled_orders!(actor: actor) do
        %{
          id: "order-#{order.id}",
          who: order.customer_name || order.order_reference,
          what: if(order.customer_name, do: order.order_reference),
          kind: :order,
          amount: order.balance,
          overdue?: order.payment_overdue?,
          href: ~p"/admin/orders/#{order.id}"
        }
      end

    booking_rows =
      for registration <- Translations.translate_assoc(Courses.list_unsettled_registrations!(actor: actor), :course) do
        %{
          id: "booking-#{registration.id}",
          who: registration.name,
          what: registration.course.name,
          kind: :booking,
          amount: registration.balance,
          overdue?: registration.payment_overdue?,
          href:
            ~p"/admin/courses/#{registration.course_id}?#{[booking: registration.id]}" <>
              "#registration-#{registration.id}"
        }
      end

    Enum.sort_by(order_rows ++ booking_rows, &Decimal.abs(&1.amount), {:desc, Decimal})
  end

  defp missing_receipt_row(payment, locale) do
    %{
      id: payment.id,
      who: payment.counterparty || ~t"Unknown payee",
      what: Format.date(payment.booked_on, locale),
      amount: payment.amount,
      href: ~p"/admin/expenses?#{[payment: payment.id]}" <> "#bank-payment-#{payment.id}"
    }
  end

  # A note rather than an amount: expenses can be in other currencies, so the group shows no euro total.
  defp unpaid_expense_row(expense, locale) do
    %{
      id: expense.id,
      who: expense.vendor_name || ~t"Unknown vendor",
      what: if(expense.due_on, do: ~t"Due #{date = Format.date(expense.due_on, locale)}"),
      note: Format.currency_in(expense.total_amount, expense.currency, locale),
      href: ~p"/admin/expenses/#{expense.id}"
    }
  end

  defp order_row_link(order) do
    %{
      id: "order-#{order.id}",
      who: order.customer_name || ~t"Unnamed customer",
      what: Format.weekday_day_month(order.fulfillment_date, Format.locale()),
      href: ~p"/admin/orders/#{order.id}"
    }
  end

  defp overdue_order_row(order) do
    row = order_row_link(order)
    %{row | what: "#{row.what} · #{fulfillment_method_label(order.fulfillment_method)}"}
  end

  defp subscription_row(subscription) do
    %{
      id: "subscription-#{subscription.id}",
      who: subscription.user.name || ~t"Unnamed customer",
      what: Translations.translate(subscription.product_variant.product).name,
      href: ~p"/admin/subscriptions/#{subscription.id}"
    }
  end

  # The calendar doesn't move these: Jennie delivers anyway or moves the order once it's booked.
  defp closed_day_subscription_row(subscription, locale) do
    row = subscription_row(subscription)
    dates = Enum.map_join(subscription.closed_delivery_dates, ", ", &Format.weekday_day_month(&1, locale))
    %{row | what: "#{row.what} · #{dates}"}
  end

  attr :groups, :list, required: true, doc: "`{key, icon, title, rows}`, each with at least one row"
  attr :locale, :any, required: true

  # Collapsed to a line per kind of problem, so it stays short on a phone.
  def card(assigns) do
    ~H"""
    <section
      id="attention"
      aria-labelledby="attention-title"
      class="admin-card shadow-[inset_4px_0_0_var(--color-warning)] min-w-0 p-4 sm:p-5 xl:col-start-2"
    >
      <h2 id="attention-title" class="text-base-content mb-2 text-base font-semibold">
        {~t"Needs attention"}
      </h2>
      <ul class="divide-base-content/12 divide-y text-sm">
        <li :for={{key, icon, title, rows} <- @groups}>
          <details id={"attention-#{key}"} phx-mounted={JS.ignore_attributes(["open"])} class="group">
            <summary class="touch-target flex cursor-pointer list-none items-center gap-3 py-2">
              <.icon name={icon} class="text-base-content/60 h-4 w-4 shrink-0" />
              <%!-- Inline, so a title that wraps keeps its count beside the last word. --%>
              <span class="text-base-content min-w-0 flex-1">
                {title}
                <span class="ml-1.5 inline-block align-middle">
                  <.count_badge count={length(rows)} active={true} tone={:warning} />
                </span>
              </span>
              <span :if={Map.has_key?(hd(rows), :amount)} class="text-base-content shrink-0 tabular-nums">
                {Format.currency(sum_amounts(rows), @locale)}
              </span>
              <.icon
                name="hero-chevron-down"
                class="text-base-content/60 h-4 w-4 shrink-0 transition-transform group-open:rotate-180"
              />
            </summary>
            <ul class="border-base-content/12 divide-base-content/12 mb-2 ml-2 divide-y border-l pl-5">
              <.link_row :for={row <- rows} id={"attention-#{key}-#{row.id}"} row={row} locale={@locale} />
            </ul>
          </details>
        </li>
      </ul>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true, doc: "`who`, `what` (or nil), `href`, and an optional `amount` or `note`"
  attr :locale, :any, required: true

  def link_row(assigns) do
    ~H"""
    <li id={@id}>
      <.link
        navigate={@row.href}
        class="-mx-2 flex items-baseline justify-between gap-4 px-2 py-2 transition-colors hover:bg-base-200/60 focus-visible:bg-base-200/60"
      >
        <span class="min-w-0">
          <span class="text-base-content block truncate font-semibold">{@row.who}</span>
          <span :if={@row.what} class="text-base-content/75 block truncate text-sm">{@row.what}</span>
        </span>
        <span :if={@row[:amount]} class="text-base-content shrink-0 tabular-nums">
          {Format.currency(Decimal.abs(@row.amount), @locale)}
        </span>
        <span :if={@row[:note]} class="text-base-content/75 shrink-0 tabular-nums">{@row.note}</span>
      </.link>
    </li>
    """
  end

  defp sum_amounts(rows), do: rows |> Enum.map(&Decimal.abs(&1.amount)) |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
end
