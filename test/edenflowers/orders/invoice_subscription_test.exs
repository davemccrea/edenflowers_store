defmodule Edenflowers.Orders.InvoiceSubscriptionTest do
  use Edenflowers.DataCase, async: false

  require Ash.Query

  import Generator
  import Mox
  import Swoosh.TestAssertions

  alias Edenflowers.Catalog
  alias Edenflowers.External.HereAPI
  alias Edenflowers.Orders
  alias Edenflowers.Orders.Order
  alias Edenflowers.Orders.Subscription
  alias Edenflowers.Orders.Workers.CreateOccurrence
  alias Edenflowers.Orders.Workers.SendReceiptEmail
  alias Edenflowers.Orders.Workers.SendSubscriptionSetupEmail
  alias Edenflowers.Payments
  alias Edenflowers.ShopTime

  # No StripeAPI expectations: an invoice subscription must never call Stripe.
  setup :verify_on_exit!

  setup do
    tax_rate = generate(tax_rate())

    # A draft: the business's own bouquet at its agreed price, never in the store.
    product = generate(product(tax_rate_id: tax_rate.id, subscribable: true, draft: true))
    variant = generate(product_variant(product_id: product.id, price: "80.00"))

    delivery =
      generate(fulfillment_option(tax_rate_id: tax_rate.id, fulfillment_method: :delivery, rate_type: :dynamic))

    stub(HereAPI.Mock, :geocode, fn _query ->
      {:ok, {%{fi: "Hovrättsesplanaden 1, Vasa", sv: "Hovrättsesplanaden 1, Vasa"}, "63.09,21.61", "here:1"}}
    end)

    stub(HereAPI.Mock, :route_distance, fn _position -> {:ok, 3000} end)

    %{admin: generate(admin_user()), product: product, variant: variant, delivery: delivery}
  end

  defp create(ctx, attrs \\ %{}) do
    %{
      customer_email: "office@example.com",
      customer_name: "Vasa Office Oy",
      product_variant_id: ctx.variant.id,
      interval_weeks: 1,
      next_fulfillment_date: Date.add(ShopTime.today(), 2),
      fulfillment_option_id: ctx.delivery.id,
      fulfillment_fee_override: "5.00",
      delivery_address: "Hovrättsesplanaden 1, Vasa",
      locale: "sv-FI"
    }
    |> Map.merge(attrs)
    |> Orders.create_invoiced_subscription(actor: ctx.admin)
  end

  defp occur(subscription) do
    perform_job(CreateOccurrence, %{"primary_key" => %{"id" => subscription.id}})

    Order
    |> Ash.Query.filter(subscription_id == ^subscription.id)
    |> Ash.read_one!(authorize?: false, load: [:grand_total, :invoiceable?])
  end

  test "Jennie sets one up without a card, for a customer account made from the email", ctx do
    assert {:ok, subscription} = create(ctx)

    assert subscription.payment_method == :invoice
    assert subscription.stripe_payment_method_id == nil
    assert Ash.load!(subscription, :user, authorize?: false).user.email |> to_string() == "office@example.com"
  end

  test "it needs Jennie's fee, and a card subscription still needs its card", ctx do
    assert {:error, error} = create(ctx, %{fulfillment_fee_override: nil})
    assert Exception.message(error) =~ "fulfillment_fee_override"

    assert {:error, error} =
             Subscription
             |> Ash.Changeset.for_create(:activate, %{
               user_id: generate(admin_user(admin: false)).id,
               product_variant_id: ctx.variant.id,
               interval_weeks: 1,
               delivery_day: :monday,
               next_fulfillment_date: Date.add(ShopTime.today(), 14 - Date.day_of_week(ShopTime.today()) + 1),
               fulfillment_option_id: ctx.delivery.id,
               locale: "en"
             })
             |> Ash.create(authorize?: false)

    assert Exception.message(error) =~ "stripe_payment_method_id"
  end

  test "Jennie links it to the customer she picked", ctx do
    customer = generate(admin_user(admin: false, email: "regular@example.com"))

    {:ok, subscription} = create(ctx, %{customer_id: customer.id, customer_email: "regular@example.com"})

    assert subscription.user_id == customer.id
  end

  test "a delivery needs an address", ctx do
    assert {:error, error} = create(ctx, %{delivery_address: nil})
    assert Exception.message(error) =~ "delivery_address"
  end

  test "its bouquet can be any product, published and not subscribable", ctx do
    plain = generate(product_variant(product_id: generate(product(draft: false)).id))
    assert {:ok, subscription} = create(ctx, %{product_variant_id: plain.id})
    assert subscription.product_variant_id == plain.id
  end

  test "its draft bouquet never shows in the store", ctx do
    refute ctx.product.id in Enum.map(Catalog.list_subscribable_products!(authorize?: false), & &1.id)
  end

  test "Jennie makes its bouquet from a name, price and VAT rate, as a hidden product with no photo", ctx do
    generate(product_category(slug: "bouquets"))
    tax_rate = generate(tax_rate())

    {:ok, subscription} =
      create(ctx, %{
        product_variant_id: nil,
        bouquet_name: "Vasa Office",
        bouquet_price: "65,00",
        tax_rate_id: tax_rate.id
      })

    variant = Ash.get!(Catalog.ProductVariant, subscription.product_variant_id, load: :product, authorize?: false)
    assert Decimal.equal?(variant.price, "65.00")

    assert %{name: "Vasa Office", draft: true, subscribable: true, photo_slugs: [], tax_rate_id: tax_rate_id} =
             variant.product

    assert tax_rate_id == tax_rate.id
  end

  test "without an existing bouquet it needs the new one's name, price and VAT rate", ctx do
    assert {:error, error} = create(ctx, %{product_variant_id: nil, bouquet_name: "Vasa Office"})
    assert Exception.message(error) =~ "bouquet_price"
  end

  test "the set-up email goes as Jennie rewrote it", ctx do
    {:ok, subscription} = create(ctx, %{email_customer?: true, subject: "Your weekly flowers"})

    assert [%{args: %{"primary_key" => %{"id" => id}} = args}] = all_enqueued(worker: SendSubscriptionSetupEmail)
    assert id == subscription.id
    perform_job(SendSubscriptionSetupEmail, args)

    assert_email_sent(subject: "Your weekly flowers")
  end

  test "the set-up email goes only when Jennie ticks it", ctx do
    {:ok, _} = create(ctx)
    refute_enqueued(worker: SendSubscriptionSetupEmail)

    {:ok, subscription} = create(ctx, %{customer_email: "shop@example.com", email_customer?: true})
    assert_enqueued(worker: SendSubscriptionSetupEmail, args: %{"primary_key" => %{"id" => subscription.id}})
  end

  test "its Occurrence is placed uncharged on invoice terms at the product's price and Jennie's fee", ctx do
    {:ok, subscription} = create(ctx)
    date = subscription.next_fulfillment_date

    order = occur(subscription)

    assert order.state == :placed
    assert order.payment_terms == :invoice
    assert order.fulfillment_date == date
    assert Decimal.equal?(order.grand_total, "85.00")
    assert order.invoiceable?
    refute_enqueued(worker: SendReceiptEmail)
    assert_no_email_sent()

    subscription = Ash.get!(Subscription, subscription.id, authorize?: false)
    assert subscription.state == :active
    assert subscription.next_fulfillment_date == Date.add(date, 7)
  end

  test "set up in the past, it records the deliveries Jennie ticks as delivered and carries on from today", ctx do
    today = ShopTime.today()
    first = Date.add(today, -21)
    skipped = Date.add(today, -14)
    ticked = [first, Date.add(today, -7)]
    # The last one went out a day late.
    delivered = [first, Date.add(today, -6)]

    past_deliveries = [%{date: first}, %{"date" => Date.add(today, -7), "delivered_on" => Date.add(today, -6)}]
    {:ok, subscription} = create(ctx, %{next_fulfillment_date: first, past_deliveries: past_deliveries})

    assert subscription.next_fulfillment_date == today

    orders =
      Order
      |> Ash.Query.filter(subscription_id == ^subscription.id)
      |> Ash.Query.sort(:subscription_date)
      |> Ash.read!(authorize?: false, load: [:grand_total, :invoiceable?])

    assert Enum.map(orders, & &1.subscription_date) == ticked
    assert Enum.map(orders, & &1.fulfillment_date) == delivered
    refute skipped in Enum.map(orders, & &1.subscription_date)
    assert Enum.map(orders, &ShopTime.today(&1.ordered_at)) == delivered

    for order <- orders do
      assert order.state == :placed
      assert order.fulfillment_status == :fulfilled
      assert order.invoiceable?
      assert Decimal.equal?(order.grand_total, "85.00")
    end

    assert_no_email_sent()
  end

  test "a past delivery must be one of its scheduled dates before today", ctx do
    first = Date.add(ShopTime.today(), -14)

    assert {:error, error} =
             create(ctx, %{next_fulfillment_date: first, past_deliveries: [%{date: Date.add(first, 1)}]})

    assert Exception.message(error) =~ "scheduled dates before today"
  end

  test "a past delivery can't have gone out after today", ctx do
    first = Date.add(ShopTime.today(), -7)
    past_deliveries = [%{date: first, delivered_on: Date.add(ShopTime.today(), 1)}]

    assert {:error, error} = create(ctx, %{next_fulfillment_date: first, past_deliveries: past_deliveries})
    assert Exception.message(error) =~ "can't be delivered after today"
  end

  test "the first delivery can't be more than a year ago", ctx do
    first = Date.add(Subscription.earliest_first_date(), -1)

    assert {:error, error} = create(ctx, %{next_fulfillment_date: first})
    assert Exception.message(error) =~ "can't be more than a year ago"
  end

  test "a retried job leaves a placed Occurrence alone and keeps the subscription active", ctx do
    {:ok, subscription} = create(ctx)
    order = occur(subscription)

    Ecto.Adapters.SQL.query!(Edenflowers.Repo, "UPDATE subscriptions SET next_fulfillment_date = $1 WHERE id = $2", [
      order.fulfillment_date,
      Ecto.UUID.dump!(subscription.id)
    ])

    assert occur(subscription).id == order.id
    assert Ash.get!(Subscription, subscription.id, authorize?: false).state == :active
  end

  test "several of its Occurrences are billed on one Invoice", ctx do
    {:ok, first} = create(ctx)
    {:ok, second} = create(ctx, %{next_fulfillment_date: Date.add(ShopTime.today(), 1)})
    orders = [occur(first), occur(second)]

    assert {:ok, draft} = Payments.create_invoice_for_orders(Enum.map(orders, & &1.id), actor: ctx.admin)
    assert {:ok, invoice} = Payments.issue_invoice(draft, actor: ctx.admin)
    assert Decimal.equal?(invoice.amount, "170.00")
  end
end
