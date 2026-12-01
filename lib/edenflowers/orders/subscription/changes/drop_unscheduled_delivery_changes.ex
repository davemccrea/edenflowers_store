defmodule Edenflowers.Orders.Subscription.Changes.DropUnscheduledDeliveryChanges do
  @moduledoc """
  After a new interval or delivery day, drops the one-off changes to dates no
  longer on the schedule, so a skip or move can't linger on a date that will
  never come.
  """
  use Ash.Resource.Change

  require Ash.Query

  alias Edenflowers.Orders.DeliveryChange

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, subscription ->
      period = subscription.interval_weeks * 7
      next = subscription.next_fulfillment_date

      DeliveryChange
      |> Ash.Query.filter(subscription_id == ^subscription.id)
      |> Ash.read!(authorize?: false)
      |> Enum.reject(&(Date.diff(&1.date, next) >= 0 and rem(Date.diff(&1.date, next), period) == 0))
      |> Ash.bulk_destroy!(:destroy, %{}, authorize?: false)

      {:ok, subscription}
    end)
  end
end
