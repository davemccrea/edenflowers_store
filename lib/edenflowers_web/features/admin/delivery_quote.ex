defmodule EdenflowersWeb.Admin.DeliveryQuote do
  @moduledoc """
  Prices a delivery address on a form Jennie enters a sale in, as soon as she
  leaves the address, so she can tell a caller what delivery costs and see
  where HERE places it. Saving prices it again: the quote is only for her to
  read. The form keeps the quote in `:delivery_quote` and shows it with
  `delivery_quote/1`.
  """
  use EdenflowersWeb, {:html, gettext_domain: "admin"}

  require Logger
  require Phoenix.LiveView

  alias Edenflowers.Format
  alias Edenflowers.Fulfillment
  alias Edenflowers.Fulfillment.DeliveryError

  @doc """
  Starts looking up `address` for the option `option_id`, unless it is the
  one already quoted, passing each new quote to `put` (nil when there is
  nothing to price). The LiveView hands the lookup's result to `result/2`
  from `handle_async(:delivery_quote, ...)`.
  """
  def request(socket, address, option_id, put) do
    address = String.trim(address || "")

    cond do
      address == "" or is_nil(option_id) ->
        put.(socket, nil)

      quoted?(socket.assigns.delivery_quote, address, option_id) ->
        socket

      true ->
        # Reusing the task name ignores earlier results, so only the latest lookup updates the quote.
        socket
        |> put.(%{status: :loading, address: address, option_id: option_id})
        |> Phoenix.LiveView.start_async(:delivery_quote, fn ->
          {address, option_id, Fulfillment.calculate_delivery(address, option_id, authorize?: false)}
        end)
    end
  end

  @doc "The quote a finished lookup gives, or `:cancelled` when a newer lookup replaced it."
  def result({:ok, {address, option_id, {:ok, %{error: nil} = result}}}, _pending) do
    %{
      status: :ok,
      address: address,
      option_id: option_id,
      geocoded_address: result.geocoded_address,
      geocoded_address_sv: result.geocoded_address_sv,
      fee: result.fulfillment_fee,
      free_delivery_fee: result.free_delivery_fee,
      distance: result.distance
    }
  end

  def result({:ok, {address, option_id, {:ok, %{error: reason}}}}, _pending),
    do: %{status: :error, address: address, option_id: option_id, message: DeliveryError.message(reason)}

  def result({:exit, {:shutdown, :cancel}}, _pending), do: :cancelled

  def result(result, pending) do
    Logger.error("Delivery quote failed: #{inspect(result)}")
    %{status: :error, address: pending.address, option_id: pending.option_id, message: DeliveryError.message(:unknown)}
  end

  @doc "`quote` if it is for this address and option, else nil, as the form may have changed since."
  def current(quote, address, option_id) do
    if quoted?(quote, String.trim(address || ""), option_id), do: quote
  end

  defp quoted?(%{address: address, option_id: option_id}, address, option_id), do: true
  defp quoted?(_quote, _address, _option_id), do: false

  attr :quote, :map, default: nil
  attr :override, :any, default: nil, doc: "Jennie's own fee, which replaces the quoted one"
  attr :use_event, :string, default: nil, doc: "Offers a button sending the quoted fee as `fee` to this event"

  @doc "Where the address was found and what delivering there costs, or why it couldn't be priced."
  def delivery_quote(assigns) do
    ~H"""
    <div aria-live="polite">
      <div :if={match?(%{status: :ok}, @quote)} id="delivery-quote" class="text-base-content/75 mt-1.5 text-sm">
        <p :if={@quote.geocoded_address}>
          {~t"Delivering to #{address = @quote.geocoded_address_sv || @quote.geocoded_address}"}
        </p>
        <p>
          {Format.currency(@quote.fee, Format.locale())} ({Format.distance(@quote.distance, Format.locale())})
          <span :if={@override not in [nil, ""] and is_nil(@use_event)}>· {~t"your own fee replaces this"}</span>
          <button
            :if={@use_event}
            type="button"
            phx-click={@use_event}
            phx-value-fee={@quote.fee}
            class="text-primary touch-target ml-1 hover:underline"
          >
            {~t"Use this fee"}
          </button>
        </p>
      </div>
      <p :if={match?(%{status: :error}, @quote)} id="delivery-quote" class="text-warning-content mt-1.5 text-sm">
        {@quote.message}. {~t"You can still set your own fee."}
      </p>
    </div>
    """
  end
end
