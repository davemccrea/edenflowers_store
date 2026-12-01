defmodule Edenflowers.Payments.Changes.IssueInvoice do
  @moduledoc """
  Validates and freezes a standalone draft under its row lock before taking
  the shared document number. It is dated the day it is issued, in Helsinki,
  and due its payment term later, so its date never falls before an earlier
  number's and a draft left open still gives the customer the whole term.

  An invoice for orders is issued only while every one is `invoiceable?` and
  for exactly the sum of their Balances, checked under the orders' row locks
  so two drafts for one order can't both be issued. Requiring the exact
  amount, split per VAT rate as the orders split it, refuses a draft left
  stale by an edit to an order, and never leaves part of a Balance that a
  second invoice could not collect. Each link then
  records the Balance it billed, which the order's `amount_invoiced` reads.
  """
  use Ash.Resource.Change
  use GettextSigils, backend: EdenflowersWeb.Gettext, sigils: [domain: "admin"]

  require Ash.Query

  alias Edenflowers.Format
  alias Edenflowers.Orders.Calculations.Vat
  alias Edenflowers.Orders.Order
  alias Edenflowers.Payments.Changes.PrefillFromOrders
  alias Edenflowers.Payments.Invoice
  alias Edenflowers.Payments.InvoiceFinancials
  alias Edenflowers.Payments.InvoiceOrder
  alias Edenflowers.Payments.NumberSeries
  alias Edenflowers.Payments.ReferenceNumber
  alias Edenflowers.Payments.Validations.Issuable
  alias Edenflowers.ShopTime

  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, &issue/1)
  end

  defp issue(changeset) do
    invoice = Invoice.get_locked(changeset.data.id, [])

    cond do
      is_nil(invoice) -> Ash.Changeset.add_error(changeset, ~t"This invoice no longer exists.")
      invoice.issued_at -> Ash.Changeset.add_error(changeset, ~t"This invoice has already been issued.")
      true -> freeze(%{changeset | data: invoice}, invoice)
    end
  end

  defp freeze(changeset, invoice) do
    with [] <- Issuable.errors(invoice),
         {:ok, snapshot} <- InvoiceFinancials.build(invoice.lines),
         {:ok, orders} <- validate_orders(invoice.id, snapshot) do
      number = NumberSeries.take()
      today = ShopTime.today()
      seller = Invoice.seller() |> Map.new(fn {key, value} -> {to_string(key), value} end)

      changeset
      |> Ash.Changeset.force_change_attributes(%{
        issued_at: DateTime.utc_now(),
        invoice_date: today,
        due_date: due_date_if_issued(invoice, today),
        number: number,
        reference_number: ReferenceNumber.from_invoice_number(number),
        amount: Decimal.new(snapshot["gross"]),
        financial_snapshot: snapshot,
        lines: Enum.map(snapshot["lines"], &Map.take(&1, ["description", "quantity", "unit_price", "vat_rate"])),
        seller_snapshot: Map.put(seller, "late_interest_rate", Decimal.to_string(Invoice.late_interest_rate(), :normal))
      })
      |> Ash.Changeset.after_action(fn _changeset, issued -> bill(issued, orders) end)
    else
      [_ | _] = field_errors -> Ash.Changeset.add_error(changeset, field_errors)
      {:error, message} -> Ash.Changeset.add_error(changeset, message)
    end
  end

  defp due_date_if_issued(invoice, today),
    do: Ash.load!(invoice, [due_date_if_issued: %{issued_on: today}], authorize?: false).due_date_if_issued

  defp validate_orders(invoice_id, snapshot) do
    amount = Decimal.new(snapshot["gross"])

    # Locked in id order, so two invoices sharing orders can't deadlock.
    orders =
      Order
      |> Ash.Query.filter(exists(invoice_orders, invoice_id == ^invoice_id))
      |> Ash.Query.sort(id: :asc)
      |> Ash.Query.lock(:for_update)
      |> Ash.read!(authorize?: false)
      |> Ash.load!([:invoiceable?, :balance], authorize?: false)

    balance = Enum.reduce(orders, Decimal.new(0), &Decimal.add(&1.balance, &2))

    cond do
      orders == [] ->
        {:ok, []}

      order = Enum.find(orders, &(not &1.invoiceable?)) ->
        {:error,
         ~t"Order #{number = order.order_reference} can't be invoiced now: it has a payment or an invoice, or isn't on invoice terms."}

      not Decimal.eq?(amount, balance) and length(orders) == 1 ->
        {:error,
         ~t"The invoice comes to #{invoiced = Format.currency(amount, Format.locale())}, but the order has #{balance = Format.currency(balance, Format.locale())} to collect. Make them match."}

      not Decimal.eq?(amount, balance) ->
        {:error,
         ~t"The invoice comes to #{invoiced = Format.currency(amount, Format.locale())}, but its orders have #{balance = Format.currency(balance, Format.locale())} to collect. Make them match."}

      per_rate(snapshot) != per_rate(orders) ->
        {:error,
         ~t"The invoice's amounts per VAT rate differ from its orders'. Make them match, or delete the draft and create it again."}

      true ->
        {:ok, orders}
    end
  end

  # Gross per VAT rate, in percent, as the invoice states it and as its orders' Balances split it.
  defp per_rate(%{"vat_breakdown" => rows}), do: Map.new(rows, &{&1["rate"], Decimal.new(&1["gross"])}) |> drop_zero()

  defp per_rate(orders) do
    orders
    |> Enum.flat_map(&PrefillFromOrders.split(Vat.breakdown(&1), &1.balance))
    |> Enum.group_by(
      fn {rate, _} -> rate |> Decimal.mult(100) |> Decimal.normalize() |> Decimal.to_string(:normal) end,
      &elem(&1, 1)
    )
    |> Map.new(fn {rate, amounts} -> {rate, Enum.reduce(amounts, &Decimal.add/2)} end)
    |> drop_zero()
  end

  defp drop_zero(rates),
    do: for({rate, gross} <- rates, not Decimal.eq?(gross, 0), into: %{}, do: {rate, Decimal.normalize(gross)})

  defp bill(invoice, orders) do
    balances = Map.new(orders, &{&1.id, &1.balance})

    InvoiceOrder
    |> Ash.Query.filter(invoice_id == ^invoice.id)
    |> Ash.read!(authorize?: false)
    |> Enum.each(&Ash.update!(&1, %{amount: Map.fetch!(balances, &1.order_id)}, action: :bill, authorize?: false))

    {:ok, invoice}
  end
end
