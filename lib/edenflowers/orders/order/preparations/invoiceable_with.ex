defmodule Edenflowers.Orders.Order.Preparations.InvoiceableWith do
  @moduledoc """
  Narrows a read to the `invoiceable?` orders. Given `order_id`, only the other
  ones that may share an invoice with that order: those of its account. An
  order without one has none.
  """
  use Ash.Resource.Preparation

  require Ash.Query

  alias Edenflowers.Orders.Order

  @impl true
  def prepare(query, _opts, _context) do
    query
    |> Ash.Query.filter(invoiceable?)
    |> with_order(Ash.Query.get_argument(query, :order_id))
    |> Ash.Query.sort(fulfillment_date: :asc, order_reference: :asc)
    |> Ash.Query.load(:balance)
  end

  defp with_order(query, nil), do: query

  defp with_order(query, id) do
    query
    |> Ash.Query.filter(id != ^id)
    |> same_buyer(Ash.get!(Order, id, authorize?: false))
  end

  defp same_buyer(query, %{user_id: nil}), do: Ash.Query.filter(query, false)

  defp same_buyer(query, %{user_id: user_id}), do: Ash.Query.filter(query, user_id == ^user_id)
end
