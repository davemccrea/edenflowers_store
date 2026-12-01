defmodule Edenflowers.Orders.Subscription.Validations.DeliveryChangeOpen do
  @moduledoc """
  Lets one scheduled delivery (the `date` argument) be skipped, moved or put
  back only while it has no order: on or after the next date, and on the
  schedule. A customer can until its Change deadline, 3 days before; Jennie
  can until the order is placed, and only she moves one, to any day from
  today on. A move stays within 6 days of the
  scheduled date, so it never reaches another delivery of the same
  subscription.
  """
  use Ash.Resource.Validation
  use GettextSigils, backend: EdenflowersWeb.Gettext

  alias Edenflowers.Orders.Subscription
  alias Edenflowers.ShopTime

  @max_move_days 6

  @impl true
  def validate(changeset, _opts, context) do
    subscription = changeset.data
    date = Ash.Changeset.get_argument(changeset, :date)
    to = Ash.Changeset.get_argument(changeset, :to)
    earliest = earliest(context.actor)

    cond do
      not scheduled?(subscription, date) ->
        {:error, field: :date, message: ~t"Isn't one of its coming deliveries."}

      Date.before?(date, earliest) ->
        {:error, field: :date, message: ~t"It's too late to change this delivery."}

      is_nil(to) ->
        :ok

      to == date or abs(Date.diff(to, date)) > @max_move_days ->
        {:error, field: :to, message: ~t"Choose another day within 6 days of the delivery."}

      Date.before?(to, earliest) ->
        {:error, field: :to, message: ~t"That day is too soon."}

      true ->
        :ok
    end
  end

  defp scheduled?(%{state: :cancelled}, _date), do: false

  defp scheduled?(subscription, %Date{} = date) do
    days = Date.diff(date, subscription.next_fulfillment_date)
    days >= 0 and rem(days, subscription.interval_weeks * 7) == 0
  end

  defp scheduled?(_subscription, _date), do: false

  defp earliest(%{admin: true}), do: ShopTime.today()
  defp earliest(_customer), do: Date.add(ShopTime.today(), Subscription.change_deadline_days())
end
