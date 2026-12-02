defmodule Edenflowers.Orders.Subscription.Changes.RecordPastDeliveries do
  @moduledoc """
  Sets up an invoice Subscription that already ran outside the shop. A first
  date before today moves on to its first scheduled date from today, which the
  occurrence job books as usual, and each past date Jennie ticked in
  `past_deliveries` becomes an Occurrence placed as already delivered, on the
  day it went out, for her to invoice. Past dates are never left to the job, which skips a date that has
  passed.
  """
  use Ash.Resource.Change

  import Edenflowers.Actors

  alias Edenflowers.Orders
  alias Edenflowers.Orders.Subscription
  alias Edenflowers.Orders.Subscription.Changes.CreateOccurrence

  @impl true
  def change(changeset, _opts, _context) do
    first = Ash.Changeset.get_attribute(changeset, :next_fulfillment_date)
    interval_weeks = Ash.Changeset.get_attribute(changeset, :interval_weeks)
    ticked = Ash.Changeset.get_argument(changeset, :past_deliveries) || []

    past_dates =
      if match?(%Date{}, first) and is_integer(interval_weeks),
        do: Subscription.past_dates(first, interval_weeks, Edenflowers.ShopTime.today()),
        else: []

    cond do
      not Enum.all?(ticked, &(&1.date in past_dates)) ->
        Ash.Changeset.add_error(changeset,
          field: :past_deliveries,
          message: "must be scheduled dates before today"
        )

      Enum.any?(ticked, &(&1[:delivered_on] && Date.after?(&1.delivered_on, Edenflowers.ShopTime.today()))) ->
        Ash.Changeset.add_error(changeset, field: :past_deliveries, message: "can't be delivered after today")

      past_dates == [] ->
        changeset

      true ->
        changeset
        |> Ash.Changeset.force_change_attribute(
          :next_fulfillment_date,
          Date.add(first, length(past_dates) * interval_weeks * 7)
        )
        |> Ash.Changeset.after_action(fn _changeset, subscription ->
          record(subscription, Enum.sort_by(ticked, & &1.date, Date))
        end)
    end
  end

  defp record(subscription, deliveries) do
    subscription = Ash.load!(subscription, :user, actor: system_actor())

    Enum.reduce_while(deliveries, {:ok, subscription}, fn delivery, ok ->
      delivered_on = delivery[:delivered_on] || delivery.date

      with {:ok, order} <- CreateOccurrence.create_order(subscription, delivery.date, delivered_on),
           {:ok, _order} <- Orders.place_past_occurrence(order, actor: system_actor()) do
        {:cont, ok}
      else
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end
end
