defmodule Edenflowers.Orders.Subscription.Calculations.ProjectedDeliveries do
  @moduledoc """
  The deliveries its schedule gives in the next 4 weeks that have no
  Occurrence yet, worked out from the next delivery date and interval, each
  with its one-off change: `%{date: scheduled date, on: the day it goes, or
  nil when skipped, customer_can_change?: before its Change deadline}`. Placing an Occurrence moves the next date on, so a placed
  delivery is never projected as well. Only an active subscription delivers,
  so any other has none.
  """
  use Ash.Resource.Calculation

  alias Edenflowers.Orders.Subscription

  @weeks_ahead 4

  @impl true
  def load(_query, _opts, _context),
    do: [:state, :next_fulfillment_date, :interval_weeks, delivery_changes: [:date, :moved_to]]

  @impl true
  def calculate(subscriptions, _opts, _context) do
    today = Edenflowers.ShopTime.today()
    until = Date.add(today, @weeks_ahead * 7)
    deadline = Date.add(today, Subscription.change_deadline_days())

    Enum.map(subscriptions, fn
      %{state: :active} = subscription ->
        changes = Map.new(subscription.delivery_changes, &{&1.date, &1})

        subscription.next_fulfillment_date
        |> Stream.iterate(&Subscription.next_date(&1, subscription.interval_weeks))
        |> Enum.take_while(&(Date.compare(&1, until) == :lt))
        |> Enum.map(&delivery(&1, changes, deadline))

      _subscription ->
        []
    end)
  end

  defp delivery(date, changes, deadline) do
    on = if change = changes[date], do: change.moved_to, else: date
    %{date: date, on: on, customer_can_change?: not Date.before?(date, deadline)}
  end
end
