defmodule Edenflowers.Orders.Order.Preparations.InvoiceableWith do
  @moduledoc """
  Narrows a read to the other `invoiceable?` orders that may share an invoice
  with the order `order_id` names: those of its account or, when it has none,
  of its Repeating order. An order with neither has none.
  """
  use Ash.Resource.Preparation

  require Ash.Query

  alias Edenflowers.Orders.Order

  @impl true
  def prepare(query, _opts, _context) do
    id = Ash.Query.get_argument(query, :order_id)

    query
    |> Ash.Query.filter(id != ^id and state == :placed and origin == :custom and payment_terms == :invoice)
    |> same_buyer(Ash.get!(Order, id, authorize?: false))
    |> Ash.Query.sort(fulfillment_date: :asc, order_reference: :asc)
    |> Ash.Query.load(:balance)
    |> Ash.Query.after_action(&only_invoiceable/2)
  end

  # invoiceable? is worked out in Elixir, so it can't be filtered on in the query,
  # and the query's own loads only arrive after this hook.
  defp only_invoiceable(_query, orders) do
    with {:ok, orders} <- Ash.load(orders, :invoiceable?, authorize?: false),
         do: {:ok, Enum.filter(orders, & &1.invoiceable?)}
  end

  defp same_buyer(query, %{user_id: nil, order_repeat_id: nil}), do: Ash.Query.filter(query, false)

  defp same_buyer(query, %{user_id: nil, order_repeat_id: repeat_id}),
    do: Ash.Query.filter(query, order_repeat_id == ^repeat_id)

  defp same_buyer(query, %{user_id: user_id}), do: Ash.Query.filter(query, user_id == ^user_id)
end
