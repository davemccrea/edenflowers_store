defmodule EdenflowersWeb.Admin.AccountingCard do
  @moduledoc """
  The Overview's accounting card: the monthly accountant report and, where the bank
  can be reached, the bank connection and balance.
  """

  use EdenflowersWeb, {:html, gettext_domain: "admin"}

  import EdenflowersWeb.Admin.Components

  alias Edenflowers.Bank
  alias Edenflowers.External.EnableBankingAPI
  alias Edenflowers.Format

  # Only production can reach the bank, so elsewhere there's nothing to connect.
  def bank_connection(actor) do
    if EnableBankingAPI.configured?() do
      {:ok, connection} =
        Bank.current_bank_connection(actor: actor, load: [:expired, :renewal_due, :balance, :reserved])

      {:configured, connection}
    else
      :not_configured
    end
  end

  # A plain GET, not a LiveView event, so the browser downloads the zip itself. The
  # new tab loads while the zip builds and closes once the download starts; on an
  # error it shows Overview with the flash.
  attr :bank_connection, :any, required: true, doc: "`:not_configured` or `{:configured, connection or nil}`"
  attr :locale, :any, required: true

  def card(assigns) do
    assigns = assign(assigns, :month, previous_month())

    ~H"""
    <.widget title={~t"Accounting"}>
      <h3 class="text-base-content mb-2 text-sm font-semibold">{~t"Accountant report"}</h3>
      <form
        id="report-form"
        action={~p"/admin/reports"}
        method="get"
        target="_blank"
        class="flex flex-wrap items-end gap-3"
      >
        <label class="min-w-40 flex flex-1 flex-col gap-1 text-sm">
          {~t"Month"}
          <input type="month" name="month" value={@month} required class="input w-full" />
        </label>
        <.button type="submit" variant="secondary">
          <.icon name="hero-arrow-down-tray" class="h-4 w-4" />
          {~t"Download"}
        </.button>
      </form>
      <.bank_status
        :if={@bank_connection != :not_configured}
        connection={elem(@bank_connection, 1)}
        locale={@locale}
      />
    </.widget>
    """
  end

  attr :connection, :any, required: true
  attr :locale, :any, required: true

  # The bank marks expenses and invoices paid from its payments.
  defp bank_status(assigns) do
    ~H"""
    <div id="bank-status" role="status" class="border-base-content/12 mt-5 border-t pt-4 text-sm">
      <h3 class="text-base-content mb-2 flex flex-wrap items-center gap-2 font-semibold">
        {~t"Bank"}
        <%= cond do %>
          <% is_nil(@connection) -> %>
            <.badge tone={:neutral}>{~t"Not connected"}</.badge>
          <% @connection.expired -> %>
            <.badge tone={:error}>{~t"Disconnected"}</.badge>
          <% @connection.renewal_due -> %>
            <.badge tone={:warning}>{~t"Ending soon"}</.badge>
          <% true -> %>
            <.badge tone={:success}>{~t"Connected"}</.badge>
        <% end %>
      </h3>
      <dl :if={@connection && @connection.balance} id="bank-balance" class="[&:not(:last-child)]:mb-3">
        <dt class="text-base-content/75">
          {if @connection.available_balance, do: ~t"Available", else: ~t"Balance"}
        </dt>
        <dd class="text-base-content text-2xl font-semibold tabular-nums tracking-tight">
          {Format.currency(@connection.balance, @locale)}
        </dd>
        <dd class="text-base-content/75 text-xs">
          <span :if={@connection.reserved} id="bank-balance-booked" class="tabular-nums">
            {~t"Booked #{amount = Format.currency(@connection.booked_balance, @locale)}"} ·
          </span>
          {balance_read(@connection.balance_read_at, @locale)}
        </dd>
      </dl>
      <p
        :if={is_nil(@connection) or @connection.expired or @connection.renewal_due}
        class="text-base-content/75 [&:not(:last-child)]:mb-3"
      >
        <%= cond do %>
          <% is_nil(@connection) -> %>
            {~t"Connect it to mark expenses and invoices paid as payments leave or arrive."}
          <% @connection.expired -> %>
            {~t"The connection ended on #{date = Format.date(@connection.valid_until, @locale)}. Connect again to keep payments up to date."}
          <% true -> %>
            {~t"It ends on #{date = Format.date(@connection.valid_until, @locale)}. Connect again to keep payments up to date."}
        <% end %>
      </p>
      <.button
        :if={is_nil(@connection) or @connection.renewal_due}
        phx-click="connect_bank"
        variant="secondary"
        size="sm"
      >
        <.icon name="hero-building-library" class="h-4 w-4" />
        {if @connection, do: ~t"Reconnect", else: ~t"Connect bank"}
      </.button>
    </div>
    """
  end

  # Read four times a day, so a date instead of "today" tells Jennie the figure is old.
  defp balance_read(read_at, locale) do
    read_at = DateTime.shift_zone!(read_at, Edenflowers.ShopTime.timezone())

    if DateTime.to_date(read_at) == Edenflowers.ShopTime.today() do
      ~t"Updated today at #{time = Format.time(DateTime.to_time(read_at), locale)}"
    else
      ~t"Updated #{time = Format.datetime(read_at, locale)}"
    end
  end

  defp previous_month do
    Edenflowers.ShopTime.today()
    |> Date.beginning_of_month()
    |> Date.add(-1)
    |> Date.to_iso8601()
    |> String.slice(0, 7)
  end
end
