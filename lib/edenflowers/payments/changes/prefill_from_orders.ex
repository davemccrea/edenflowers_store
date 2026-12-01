defmodule Edenflowers.Payments.Changes.PrefillFromOrders do
  @moduledoc """
  Fills a new draft from the `invoiceable?` orders it bills, in the first
  order's language and for its buyer. When that email has been invoiced
  before, the latest such invoice gives the addresses and company details, so
  a regular business customer's are not typed again; the order keeps its own
  name, email and language.

  One order gives one line per order line at its own price and VAT rate, plus
  the fulfillment fee. Several orders, such as a month of a Repeating order,
  give one line per order and VAT rate, dated and numbered, and their first
  to last date as the period of supply. They must share the first order's
  account or, when it has none, its Repeating order. A cancelled order bills
  its cancellation charge, split per VAT rate in proportion to the order's
  VAT breakdown.

  Issuing checks the orders again (`IssueInvoice`), so this only refuses what
  could never be issued.
  """
  use Ash.Resource.Change
  use GettextSigils, backend: EdenflowersWeb.Gettext, sigils: [domain: "admin"]

  require Ash.Query

  alias Edenflowers.Format
  alias Edenflowers.Orders
  alias Edenflowers.Orders.Calculations.Vat
  alias Edenflowers.Orders.Order
  alias Edenflowers.Payments.Invoice

  @previous_fields [:business_customer, :company_name, :business_id, :billing_address]

  @impl true
  def change(changeset, _opts, _context) do
    [first_id | other_ids] = ids = changeset |> Ash.Changeset.get_argument(:order_ids) |> Enum.uniq()
    orders = load(ids)

    cond do
      length(orders) != length(ids) or not Enum.all?(orders, & &1.invoiceable?) ->
        Ash.Changeset.add_error(changeset, field: :order_ids, message: not_invoiceable())

      not invoiceable_together?(first_id, other_ids) ->
        Ash.Changeset.add_error(changeset, field: :order_ids, message: not_same_buyer())

      true ->
        [first | _] = orders
        Ash.Changeset.change_attributes(changeset, Map.merge(previous_customer(first.customer_email), prefill(orders)))
    end
  end

  # The first id is the order Jennie started from; the rest bill in date order.
  defp load([first_id | _] = ids) do
    load = [:invoiceable?, :balance, :cancelled?, :fulfillment_fee, :line_items]

    orders =
      Order
      |> Ash.Query.filter(id in ^ids)
      |> Ash.Query.sort(fulfillment_date: :asc, order_reference: :asc)
      |> Ash.Query.load(load)
      |> Ash.read!(authorize?: false)

    {first, rest} = Enum.split_with(orders, &(&1.id == first_id))
    first ++ rest
  end

  # The same rule that offers Jennie the other orders: same account or, without one, same Repeating order.
  defp invoiceable_together?(_first_id, []), do: true

  defp invoiceable_together?(first_id, other_ids) do
    offered = first_id |> Orders.list_orders_invoiceable_with!(authorize?: false) |> MapSet.new(& &1.id)
    Enum.all?(other_ids, &MapSet.member?(offered, &1))
  end

  defp previous_customer(nil), do: %{}

  defp previous_customer(email) do
    key = email |> to_string() |> String.downcase()

    latest =
      Invoice
      |> Ash.Query.for_read(:previous_customers, %{}, authorize?: false)
      |> Ash.Query.filter(buyer_email_key == ^key)
      |> Ash.Query.limit(1)
      |> Ash.read_one!()

    if latest, do: Map.take(latest, @previous_fields), else: %{}
  end

  defp not_invoiceable,
    do: ~t"Only an order on invoice terms with nothing paid and a balance to collect can be invoiced."

  defp not_same_buyer,
    do: ~t"Only orders of the same customer, or of the same Repeating order, can be invoiced together."

  defp prefill([order]) do
    EdenflowersWeb.Gettext.with_app_locale(order.locale, fn ->
      %{
        buyer_name: order.customer_name,
        buyer_email: order.customer_email,
        locale: order.locale,
        supply_date: order.fulfillment_date,
        supply_description: dgettext("receipts", "Order #%{number}", number: order.order_reference),
        lines: lines(order)
      }
    end)
  end

  defp prefill([first | _] = orders) do
    dates = Enum.map(orders, & &1.fulfillment_date)

    EdenflowersWeb.Gettext.with_app_locale(first.locale, fn ->
      %{
        buyer_name: first.customer_name,
        buyer_email: first.customer_email,
        locale: first.locale,
        supply_period_start: Enum.min(dates, Date),
        supply_date: Enum.max(dates, Date),
        lines: orders |> Enum.sort_by(& &1.fulfillment_date, Date) |> Enum.flat_map(&order_lines(&1, first.locale))
      }
    end)
  end

  defp order_lines(order, locale) do
    description = Format.date(order.fulfillment_date, locale) <> ", " <> order_description(order)

    order
    |> Vat.breakdown()
    |> split(order.balance)
    |> Enum.map(fn {rate, amount} -> line(description, 1, amount, rate) end)
  end

  defp order_description(%{cancelled?: true} = order),
    do: dgettext("receipts", "Cancellation charge, order #%{number}", number: order.order_reference)

  defp order_description(order), do: dgettext("receipts", "Order #%{number}", number: order.order_reference)

  defp lines(%{cancelled?: true} = order) do
    description = dgettext("receipts", "Cancellation charge, order #%{number}", number: order.order_reference)

    order
    |> Vat.breakdown()
    |> split(order.balance)
    |> Enum.map(fn {rate, amount} -> line(description, 1, amount, rate) end)
  end

  defp lines(order) do
    items =
      Enum.map(order.line_items, &line(Edenflowers.Format.line_item_name(&1), &1.quantity, &1.unit_price, &1.tax_rate))

    items ++ fee_line(order)
  end

  defp fee_line(%{fulfillment_fee: fee} = order) when fee != nil do
    if Decimal.positive?(fee) do
      description =
        if order.fulfillment_method == :delivery,
          do: dgettext("receipts", "Delivery fee"),
          else: dgettext("receipts", "Pickup fee")

      [line(description, 1, fee, order.fulfillment_tax_rate)]
    else
      []
    end
  end

  defp fee_line(_order), do: []

  @doc """
  `amount` split over the VAT `rows` in proportion to each row's gross,
  rounded to cents, the rounding left on the largest row so the parts add up.
  """
  def split(rows, amount) do
    total = Enum.reduce(rows, Decimal.new(0), &Decimal.add(&1.gross, &2))
    largest = Enum.max_by(rows, & &1.gross, Decimal)

    shares = Enum.map(rows, &{&1, amount |> Decimal.mult(&1.gross) |> Decimal.div(total) |> Decimal.round(2)})
    residual = Enum.reduce(shares, amount, fn {_row, share}, left -> Decimal.sub(left, share) end)

    for {row, share} <- shares,
        share = if(row == largest, do: Decimal.add(share, residual), else: share),
        not Decimal.eq?(share, 0),
        do: {row.rate, share}
  end

  defp line(description, quantity, unit_price, tax_rate) do
    %{
      description: description,
      quantity: Decimal.new(quantity),
      unit_price: unit_price,
      vat_rate: tax_rate |> Decimal.mult(100) |> Decimal.normalize()
    }
  end
end
