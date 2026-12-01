defmodule Edenflowers.Orders.SubscriptionDeliveryChangeTest do
  use Edenflowers.DataCase, async: false

  require Ash.Query

  import Generator

  alias Ecto.Adapters.SQL
  alias Edenflowers.Orders
  alias Edenflowers.Orders.Order
  alias Edenflowers.Orders.Subscription
  alias Edenflowers.Orders.Workers.CreateOccurrence
  alias Edenflowers.ShopTime

  setup do
    customer = generate(admin_user(admin: false))
    %{customer: customer, admin: generate(admin_user())}
  end

  defp weekly(customer, days_out) do
    generate(
      subscription(
        user_id: customer.id,
        interval_weeks: 1,
        next_fulfillment_date: Date.add(ShopTime.today(), days_out),
        payment_method: :invoice,
        fulfillment_fee_override: "0",
        stripe_customer_id: nil,
        stripe_payment_method_id: nil
      )
    )
  end

  defp occur(subscription) do
    perform_job(CreateOccurrence, %{"primary_key" => %{"id" => subscription.id}})

    {Ash.get!(Subscription, subscription.id, authorize?: false),
     Order |> Ash.Query.filter(subscription_id == ^subscription.id) |> Ash.read!(authorize?: false)}
  end

  test "a customer skips and puts back a delivery until its change deadline, and not after", ctx do
    subscription = weekly(ctx.customer, 3)
    next = subscription.next_fulfillment_date
    later = Date.add(next, 7)

    assert {:ok, _} = Orders.skip_subscription_delivery(subscription, later, actor: ctx.customer)
    assert {:ok, _} = Orders.skip_subscription_delivery(subscription, next, actor: ctx.customer)
    assert {:ok, _} = Orders.undo_subscription_delivery_change(subscription, next, actor: ctx.customer)

    closed = weekly(ctx.customer, 2)

    assert {:error, error} =
             Orders.skip_subscription_delivery(closed, closed.next_fulfillment_date, actor: ctx.customer)

    assert Exception.message(error) =~ "too late"
  end

  test "Jennie skips a delivery until its order is placed, and only a scheduled one", ctx do
    subscription = weekly(ctx.customer, 1)
    next = subscription.next_fulfillment_date

    assert {:ok, _} = Orders.skip_subscription_delivery(subscription, next, actor: ctx.admin)
    assert {:error, _} = Orders.skip_subscription_delivery(subscription, Date.add(next, 3), actor: ctx.admin)
    assert {:error, _} = Orders.skip_subscription_delivery(subscription, Date.add(next, -7), actor: ctx.admin)
  end

  test "a skipped delivery places no order and moves on to the next", ctx do
    subscription = weekly(ctx.customer, 1)
    next = subscription.next_fulfillment_date
    {:ok, _} = Orders.skip_subscription_delivery(subscription, next, actor: ctx.admin)

    {subscription, orders} = occur(subscription)
    assert orders == []
    assert subscription.next_fulfillment_date == Date.add(next, 7)
    assert Ash.load!(subscription, :delivery_changes, authorize?: false).delivery_changes != []
  end

  test "a moved delivery's order goes on its new day, and an earlier day places it sooner", ctx do
    subscription = weekly(ctx.customer, 5)
    next = subscription.next_fulfillment_date
    earlier = Date.add(next, -3)

    assert Ash.load!(subscription, :next_placing_date, authorize?: false).next_placing_date == next
    {:ok, _} = Orders.move_subscription_delivery(subscription, next, earlier, actor: ctx.admin)
    assert Ash.load!(subscription, :next_placing_date, authorize?: false).next_placing_date == earlier

    {subscription, [order]} = occur(subscription)
    assert order.fulfillment_date == earlier
    assert order.subscription_date == next
    assert subscription.next_fulfillment_date == Date.add(next, 7)
  end

  test "a move stays within 6 days and from today on, and only Jennie moves one", ctx do
    subscription = weekly(ctx.customer, 5)
    next = subscription.next_fulfillment_date

    assert {:error, _} = Orders.move_subscription_delivery(subscription, next, Date.add(next, 7), actor: ctx.admin)

    assert {:error, error} =
             Orders.move_subscription_delivery(subscription, next, Date.add(ShopTime.today(), -1), actor: ctx.admin)

    assert Exception.message(error) =~ "Choose another day" or Exception.message(error) =~ "too soon"

    assert {:error, %Ash.Error.Forbidden{}} =
             Orders.move_subscription_delivery(subscription, next, Date.add(next, 1), actor: ctx.customer)

    assert {:ok, _} = Orders.move_subscription_delivery(subscription, next, Date.add(next, 1), actor: ctx.admin)
  end

  test "the next delivery and charge day pass over several skips in a row", ctx do
    subscription = weekly(ctx.customer, 5)
    next = subscription.next_fulfillment_date
    {:ok, _} = Orders.skip_subscription_delivery(subscription, next, actor: ctx.admin)
    {:ok, _} = Orders.skip_subscription_delivery(subscription, Date.add(next, 7), actor: ctx.admin)
    {:ok, _} = Orders.move_subscription_delivery(subscription, Date.add(next, 14), Date.add(next, 13), actor: ctx.admin)

    subscription = Ash.load!(subscription, [:next_delivery_date, :charged_on], authorize?: false)
    assert subscription.next_delivery_date == Date.add(next, 13)
    assert subscription.charged_on == Date.add(next, 11)
  end

  test "a skip made while a retried job still has its order finishes that order", ctx do
    subscription = weekly(ctx.customer, 1)
    next = subscription.next_fulfillment_date
    {_subscription, [order]} = occur(subscription)

    # As if the first attempt made the order and failed before placing it.
    SQL.query!(Edenflowers.Repo, "UPDATE subscriptions SET next_fulfillment_date = $1 WHERE id = $2", [
      next,
      Ecto.UUID.dump!(subscription.id)
    ])

    SQL.query!(Edenflowers.Repo, "UPDATE orders SET state = 'payment' WHERE id = $1", [
      Ecto.UUID.dump!(order.id)
    ])

    {:ok, _} = Orders.skip_subscription_delivery(subscription, next, actor: ctx.admin)

    {subscription, [order]} = occur(subscription)
    assert order.state == :placed
    assert subscription.next_fulfillment_date == Date.add(next, 7)
  end

  test "the projection marks a skipped and a moved delivery", ctx do
    subscription = weekly(ctx.customer, 5)
    next = subscription.next_fulfillment_date
    {:ok, _} = Orders.skip_subscription_delivery(subscription, next, actor: ctx.admin)
    {:ok, _} = Orders.move_subscription_delivery(subscription, Date.add(next, 7), Date.add(next, 8), actor: ctx.admin)

    assert [%{projected_deliveries: [first, second | _]}] = Orders.list_projected_subscriptions!(authorize?: false)
    assert %{date: ^next, on: nil} = first
    assert second.date == Date.add(next, 7)
    assert second.on == Date.add(next, 8)
  end

  test "changing only the address keeps the next date and its skips and moves", ctx do
    subscription = weekly(ctx.customer, 7)
    next = subscription.next_fulfillment_date
    {:ok, _} = Orders.skip_subscription_delivery(subscription, next, actor: ctx.admin)
    {:ok, _} = Orders.move_subscription_delivery(subscription, Date.add(next, 7), Date.add(next, 8), actor: ctx.admin)

    {:ok, changed} =
      Orders.change_subscription(subscription, %{delivery_address: "Storalånggatan 2, Vasa"}, actor: ctx.admin)

    changed = Ash.load!(changed, :delivery_changes, authorize?: false)

    assert changed.delivery_address == "Storalånggatan 2, Vasa"
    assert changed.next_fulfillment_date == next
    assert length(changed.delivery_changes) == 2
  end

  test "a new interval drops changes to dates no longer scheduled", ctx do
    subscription = weekly(ctx.customer, 7)
    next = subscription.next_fulfillment_date
    {:ok, _} = Orders.skip_subscription_delivery(subscription, Date.add(next, 7), actor: ctx.admin)
    {:ok, _} = Orders.skip_subscription_delivery(subscription, Date.add(next, 14), actor: ctx.admin)

    {:ok, changed} = Orders.change_subscription(subscription, %{interval_weeks: 2}, actor: ctx.admin)
    changed = Ash.load!(changed, :delivery_changes, authorize?: false)
    period = 14

    assert Enum.all?(changed.delivery_changes, &(rem(Date.diff(&1.date, changed.next_fulfillment_date), period) == 0))
    assert length(changed.delivery_changes) < 2
  end
end
