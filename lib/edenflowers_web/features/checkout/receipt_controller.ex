defmodule EdenflowersWeb.Checkout.ReceiptController do
  @moduledoc """
  Downloads the receipt PDF for an order the current browser can access.
  """

  use EdenflowersWeb, :controller

  alias Edenflowers.Orders
  alias Edenflowers.Orders.Receipt

  def show(conn, %{"id" => id}) do
    with {:ok, %{receipt_available?: true} = order} <-
           Orders.get_viewable_order(id, get_session(conn, :visitor_id), get_session(conn, :guest_order_id),
             actor: conn.assigns[:current_user],
             load: [:receipt_available?]
           ),
         {:ok, order} <- Receipt.load_for_receipt(order),
         {:ok, pdf} <- Receipt.generate(order) do
      send_download(conn, {:binary, pdf},
        filename: "eden-flowers-#{order.order_reference}.pdf",
        content_type: "application/pdf",
        disposition: :inline
      )
    else
      _ -> send_resp(conn, :not_found, "Not found")
    end
  end
end
