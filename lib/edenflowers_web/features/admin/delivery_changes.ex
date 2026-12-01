defmodule EdenflowersWeb.Admin.DeliveryChanges do
  @moduledoc """
  Skip, move and undo for one scheduled subscription delivery that has no
  order yet, shared by the Overview and a subscription's page. `controls/1`
  draws the buttons; a LiveView passes their events to `handle_event/3`.
  """
  use EdenflowersWeb, {:html, gettext_domain: "admin"}

  import EdenflowersWeb.Admin.Components, only: [badge: 1]

  alias Edenflowers.Format
  alias Edenflowers.Orders

  @events ~w(skip_delivery move_delivery undo_delivery_change)

  attr :id, :string, required: true
  attr :subscription_id, :string, required: true
  attr :delivery, :map, required: true, doc: "`%{date: scheduled, on: the day it goes, or nil when skipped}`"
  attr :locale, :any, required: true

  def controls(assigns) do
    ~H"""
    <div id={@id} class="flex flex-wrap items-center gap-2">
      <.badge :if={is_nil(@delivery.on)} tone={:warning}>{~t"Skipped"}</.badge>
      <.badge :if={@delivery.on && @delivery.on != @delivery.date} tone={:tag}>
        {~t"Moved from #{date = Format.weekday_day_month(@delivery.date, @locale)}"}
      </.badge>

      <.button
        :if={@delivery.on != @delivery.date}
        type="button"
        variant="ghost"
        size="sm"
        phx-click="undo_delivery_change"
        phx-value-subscription={@subscription_id}
        phx-value-date={Date.to_iso8601(@delivery.date)}
      >
        {~t"Undo"}
      </.button>

      <.button
        :if={@delivery.on == @delivery.date}
        type="button"
        variant="ghost"
        size="sm"
        phx-click="skip_delivery"
        phx-value-subscription={@subscription_id}
        phx-value-date={Date.to_iso8601(@delivery.date)}
      >
        {~t"Skip"}
      </.button>

      <.form
        :if={@delivery.on == @delivery.date}
        for={%{}}
        id={"#{@id}-move"}
        phx-submit="move_delivery"
        class="flex items-center gap-1"
      >
        <input type="hidden" name="subscription" value={@subscription_id} />
        <input type="hidden" name="date" value={Date.to_iso8601(@delivery.date)} />
        <%!-- Labelled for screen readers only, so the row stays one line. --%>
        <.input
          id={"#{@id}-to"}
          type="date"
          name="to"
          value={nil}
          aria-label={~t"Move to"}
          min={Date.to_iso8601(Enum.max([Date.add(@delivery.date, -6), Edenflowers.ShopTime.today()], Date))}
          max={Date.to_iso8601(Date.add(@delivery.date, 6))}
          class="input input-sm w-36"
        />
        <.button type="submit" variant="ghost" size="sm">{~t"Move"}</.button>
      </.form>
    </div>
    """
  end

  @doc "Runs a control's event as `actor`: `{:ok, message}` to flash, or `{:error, message}`."
  def handle_event(event, %{"subscription" => id, "date" => date} = params, actor) when event in @events do
    with {:ok, subscription} <- Orders.get_subscription(id, actor: actor),
         {:ok, date} <- Date.from_iso8601(date),
         {:ok, _subscription} <- run(event, subscription, date, params["to"], actor) do
      {:ok, done(event)}
    else
      {:error, %Ash.Error.Invalid{} = error} -> {:error, invalid_message(error)}
      {:error, _error} -> {:error, ~t"The delivery couldn't be changed. Try again."}
    end
  end

  defp run("skip_delivery", subscription, date, _to, actor),
    do: Orders.skip_subscription_delivery(subscription, date, actor: actor)

  defp run("undo_delivery_change", subscription, date, _to, actor),
    do: Orders.undo_subscription_delivery_change(subscription, date, actor: actor)

  defp run("move_delivery", subscription, date, to, actor) do
    with {:ok, to} <- Date.from_iso8601(to || ""),
         do: Orders.move_subscription_delivery(subscription, date, to, actor: actor)
  end

  defp done("skip_delivery"), do: ~t"Delivery skipped."
  defp done("move_delivery"), do: ~t"Delivery moved."
  defp done("undo_delivery_change"), do: ~t"Delivery back on its day."

  defp invalid_message(%{errors: [%{message: message} | _]}) when is_binary(message), do: message
  defp invalid_message(_error), do: ~t"The delivery couldn't be changed. Try again."
end
