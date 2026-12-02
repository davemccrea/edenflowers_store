defmodule Edenflowers.Payments.Changes.ReportUnexpectedPayment do
  @moduledoc """
  A Payment Link payment has arrived, so it is recorded however it came about.
  When the order or booking was cancelled, or is now overpaid because the
  customer also paid in person, Jennie has to refund the difference. Logged as
  an error so it reaches ErrorTracker; the admin page shows the balance to refund.
  """
  use Ash.Resource.Change

  require Logger

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, record ->
      checked = Ash.load!(record, [:balance, :cancelled?], authorize?: false, reuse_values?: false)
      name = "#{record.__struct__ |> Module.split() |> List.last()} #{record.id}"

      cond do
        checked.cancelled? ->
          Logger.error("#{name} was paid online after it was cancelled. Refund it in Stripe.")

        Decimal.negative?(checked.balance) ->
          Logger.error(
            "#{name} is overpaid by #{Decimal.abs(checked.balance)} after a payment link payment. " <>
              "Refund the difference in Stripe."
          )

        true ->
          :ok
      end

      {:ok, record}
    end)
  end
end
