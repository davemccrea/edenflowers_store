defmodule EdenflowersWeb.Admin.SubscriptionFormLiveTest do
  use EdenflowersWeb.ConnCase, async: false
  use Oban.Testing, repo: Edenflowers.Repo

  import Generator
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

  test "the set-up email goes when Jennie ticks it", %{conn: conn} = ctx do
    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions/new")
    fill(view, ctx, %{email_customer?: "true"})

    assert [subscription] = Ash.read!(Subscription, authorize?: false)
    assert_enqueued(worker: SendSubscriptionSetupEmail, args: %{"primary_key" => %{"id" => subscription.id}})
  end

  test "a missing fee is shown on the form", %{conn: conn} = ctx do
    {:ok, view, _html} = live(conn, ~p"/admin/subscriptions/new")
    fill(view, ctx, %{fulfillment_fee_override: ""})

    assert has_element?(view, "#subscription-form [aria-invalid=true]")
    assert Ash.read!(Subscription, authorize?: false) == []
  end
end
