defmodule Edenflowers.Orders.ProjectedSubscriptionsTest do
  use Edenflowers.DataCase, async: true

  import Generator

  alias Edenflowers.Orders
  alias Edenflowers.ShopTime

  defp projected do
    for subscription <- Orders.list_projected_subscriptions!(authorize?: false),
        do: Enum.map(subscription.projected_deliveries, & &1.on)
  end

  test "an active subscription projects its scheduled dates for the next 4 weeks" do
    start = Date.add(ShopTime.today(), 3)
    generate(subscription(next_fulfillment_date: start, interval_weeks: 1))

    assert [dates] = projected()
    assert dates == [start, Date.add(start, 7), Date.add(start, 14), Date.add(start, 21)]
  end

  test "changing the interval changes the projected dates" do
    start = Date.add(ShopTime.today(), 7)
    subscription = generate(subscription(next_fulfillment_date: start, interval_weeks: 2))

    assert [[^start, second]] = projected()
    assert second == Date.add(start, 14)

    {:ok, changed} = Orders.change_subscription(subscription, %{interval_weeks: 4}, actor: generate(admin_user()))

    assert [[date]] = projected()
    assert date == changed.next_fulfillment_date
  end

  test "its coming deliveries are the next 4, however far off" do
    start = Date.add(ShopTime.today(), 3)
    subscription = generate(subscription(next_fulfillment_date: start, interval_weeks: 2))

    coming = Ash.load!(subscription, :coming_deliveries, authorize?: false).coming_deliveries

    assert Enum.map(coming, & &1.on) == for(weeks <- [0, 2, 4, 6], do: Date.add(start, weeks * 7))
  end

  test "a paused subscription projects nothing" do
    generate(subscription(state: :paused, next_fulfillment_date: Date.add(ShopTime.today(), 9)))
    assert projected() == []
  end
end
