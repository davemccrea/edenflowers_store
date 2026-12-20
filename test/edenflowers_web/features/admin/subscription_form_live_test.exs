defmodule EdenflowersWeb.Admin.SubscriptionFormLiveTest do
  use EdenflowersWeb.ConnCase, async: false
  use Oban.Testing, repo: Edenflowers.Repo

  import Generator
  import Mox
  import Phoenix.LiveViewTest

  alias Edenflowers.Orders.Subscription
  alias Edenflowers.Orders.Workers.SendSubscriptionSetupEmail

  setup :log_in_admin

  setup do
    product = generate(product(subscribable: true, draft: true, name: "Office bouquet"))
    variant = generate(product_variant(product_id: product.id, price: "80.00"))
    pickup = generate(fulfillment_option(fulfillment_method: :pickup, name: "Pickup"))
    %{variant: variant, pickup: pickup}
  end

  defp fill(view, ctx, attrs) do
    view
    |> form("#subscription-form",
      form:
        Map.merge(
          %{
            customer_name: "Vasa Office Oy",
            customer_email: "office@example.com",
            product_variant_id: ctx.variant.id,
            fulfillment_option_id: ctx.pickup.id,
            fulfillment_fee_override: "0",
            interval_weeks: "2",
            # A Sunday: Jennie may pick any weekday.
            next_fulfillment_date: Date.to_iso8601(next_sunday())
          },
          attrs
        )
    )
    |> render_submit()
  end

  defp next_sunday, do: Date.add(Edenflowers.ShopTime.today(), 7 - Date.day_of_week(Edenflowers.ShopTime.today()) + 7)

  test "Jennie creates an invoice subscription for a new customer on any weekday", %{conn: conn} = ctx do
    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions")
    view |> element("a", "New subscription") |> render_click()
    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions/new")

    assert has_element?(view, "option[value='#{ctx.variant.id}']", "Office bouquet")

    fill(view, ctx, %{})

    assert [subscription] = Ash.read!(Subscription, authorize?: false, load: :user)
    assert_redirect(view, ~p"/admin/subscriptions/#{subscription.id}")
    assert subscription.payment_method == :invoice
    assert subscription.delivery_day == :sunday
    assert to_string(subscription.user.email) == "office@example.com"
    refute_enqueued(worker: SendSubscriptionSetupEmail)
  end

  test "set up in the past, it lists the past dates ticked and records the ones Jennie keeps", %{conn: conn} = ctx do
    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions/new")
    today = Edenflowers.ShopTime.today()
    [first, kept] = [Date.add(today, -28), Date.add(today, -1)]
    first_date = %{next_fulfillment_date: Date.to_iso8601(first), interval_weeks: "1"}

    view |> form("#subscription-form", form: first_date) |> render_change()

    for days <- [-28, -21, -14, -7] do
      assert has_element?(view, "#past-deliveries input[type=checkbox][value='#{Date.add(today, days)}'][checked]")
    end

    refute has_element?(view, "#past-deliveries input[type=checkbox][value='#{kept}']")

    late = Date.add(today, -20)

    past_deliveries = %{
      "0" => %{date: Date.to_iso8601(first)},
      "1" => %{date: Date.to_iso8601(Date.add(today, -21)), delivered_on: Date.to_iso8601(late)},
      "2" => %{date: ""},
      "3" => %{date: Date.to_iso8601(Date.add(today, -7))}
    }

    fill(view, ctx, Map.put(first_date, :past_deliveries, past_deliveries))

    assert [subscription] = Ash.read!(Subscription, authorize?: false, load: :orders)
    assert subscription.next_fulfillment_date == today

    assert subscription.orders
           |> Enum.map(&{&1.subscription_date, &1.fulfillment_date})
           |> Enum.sort_by(&elem(&1, 0), Date) == [
             {first, first},
             {Date.add(today, -21), late},
             {Date.add(today, -7), Date.add(today, -7)}
           ]
  end

  test "the set-up email is ticked, previewed and sent as Jennie rewrote it", %{conn: conn} = ctx do
    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions/new")

    view
    |> form("#subscription-form",
      form: %{
        email_customer?: "true",
        customer_email: "office@example.com",
        product_variant_id: ctx.variant.id,
        fulfillment_option_id: ctx.pickup.id,
        next_fulfillment_date: Date.to_iso8601(next_sunday())
      }
    )
    |> render_change()

    assert has_element?(view, "#subscription-email-preview", "Office bouquet")

    view |> form("#subscription-form", form: %{email_customer?: "true", edit_email: "true"}) |> render_change()
    fill(view, ctx, %{email_customer?: "true", edit_email: "true", subject: "Weekly flowers for the office"})

    assert [subscription] = Ash.read!(Subscription, authorize?: false)

    assert_enqueued(
      worker: SendSubscriptionSetupEmail,
      args: %{
        "primary_key" => %{"id" => subscription.id},
        "action_arguments" => %{subject: "Weekly flowers for the office"}
      }
    )
  end

  test "Jennie makes a new bouquet in the form", %{conn: conn} = ctx do
    generate(product_category(slug: "bouquets"))
    tax_rate = generate(tax_rate())
    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions/new")

    fill(view, ctx, %{
      product_variant_id: "",
      bouquet_name: "Vasa Office",
      bouquet_price: "65",
      tax_rate_id: tax_rate.id,
      email_customer?: "false"
    })

    assert [subscription] = Ash.read!(Subscription, authorize?: false, load: [product_variant: :product])
    assert subscription.product_variant.product.name == "Vasa Office"
  end

  test "marks what this customer and bouquet need, and shows each missing one beside its field", %{conn: conn} = ctx do
    delivery = generate(fulfillment_option(fulfillment_method: :delivery, name: "Delivery"))
    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions/new")

    assert has_element?(view, "#form_customer_email[aria-required=true]")
    assert has_element?(view, "#form_bouquet_name[aria-required=true]")
    refute has_element?(view, "#form_delivery_address")

    view |> form("#subscription-form", form: %{fulfillment_option_id: delivery.id}) |> render_change()
    assert has_element?(view, "#form_delivery_address[aria-required=true]")

    fill(view, ctx, %{product_variant_id: "", fulfillment_option_id: delivery.id})

    assert has_element?(view, "#form_bouquet_name[aria-invalid=true]")
    assert has_element?(view, "#form_bouquet_price[aria-invalid=true]")
    refute render(view) =~ "must be present"
    assert has_element?(view, "#form_delivery_address[aria-invalid=true]")
  end

  test "looks up the delivery address as the custom order form does", %{conn: conn} do
    delivery = generate(fulfillment_option(fulfillment_method: :delivery, name: "Delivery", rate_type: :dynamic))

    stub(Edenflowers.External.HereAPI.Mock, :geocode, fn _query ->
      {:ok, {%{fi: "Kyrkvägen 5, Vasa", sv: "Kyrkvägen 5, Vasa"}, "63.09,21.61", "here:1"}}
    end)

    stub(Edenflowers.External.HereAPI.Mock, :route_distance, fn _position -> {:ok, 8_000} end)

    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions/new")
    view |> form("#subscription-form", form: %{fulfillment_option_id: delivery.id}) |> render_change()
    view |> form("#subscription-form", form: %{delivery_address: "Kyrkvägen 5"}) |> render_change()
    view |> element("#form_delivery_address") |> render_blur(%{"value" => "Kyrkvägen 5"})

    assert render_async(view, 500) =~ "8.0 km"
    assert has_element?(view, "#delivery-quote", "Delivering to Kyrkvägen 5, Vasa")
  end

  test "quotes a free-delivery bouquet's fee and fills it in on request", %{conn: conn} do
    product = generate(product(free_delivery: true, name: "Free bouquet"))
    variant = generate(product_variant(product_id: product.id, price: "60.00"))
    delivery = generate(fulfillment_option(fulfillment_method: :delivery, name: "Delivery", rate_type: :dynamic))

    stub(Edenflowers.External.HereAPI.Mock, :geocode, fn _query ->
      {:ok, {%{fi: "Kyrkvägen 5, Vasa", sv: "Kyrkvägen 5, Vasa"}, "63.09,21.61", "here:1"}}
    end)

    # Within the option's free distance.
    stub(Edenflowers.External.HereAPI.Mock, :route_distance, fn _position -> {:ok, 4_000} end)

    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions/new")

    view
    |> form("#subscription-form",
      form: %{product_variant_id: variant.id, fulfillment_option_id: delivery.id, fulfillment_fee_override: "15"}
    )
    |> render_change()

    view |> form("#subscription-form", form: %{delivery_address: "Kyrkvägen 5"}) |> render_change()
    view |> element("#form_delivery_address") |> render_blur(%{"value" => "Kyrkvägen 5"})
    render_async(view, 500)

    view |> element("#delivery-quote button", "Use this fee") |> render_click()

    assert view |> element("#form_fulfillment_fee_override") |> render() =~ ~s(value="0)
  end

  test "saves a recipient for someone else", %{conn: conn} = ctx do
    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions/new")
    fill(view, ctx, %{recipient_name: "Reception", recipient_phone_number: "+358401234567"})

    assert [%{recipient_name: "Reception", recipient_phone_number: "+358401234567"}] =
             Ash.read!(Subscription, authorize?: false)
  end

  test "a missing fee is shown on the form", %{conn: conn} = ctx do
    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions/new")
    fill(view, ctx, %{fulfillment_fee_override: ""})

    assert has_element?(view, "#subscription-form [aria-invalid=true]")
    assert Ash.read!(Subscription, authorize?: false) == []
  end
end
