defmodule EdenflowersWeb.Account.InvoiceSubscriptionLiveTest do
  use EdenflowersWeb.ConnCase, async: true

  import Generator
  import Mox
  import Phoenix.LiveViewTest

  alias Edenflowers.External.HereAPI
  alias Edenflowers.Orders
  alias Edenflowers.ShopTime

  setup %{conn: conn} do
    user = generate(admin_user(admin: false)) |> with_token()
    product = generate(product(subscribable: true, draft: true, name: "Office bouquet"))
    variant = generate(product_variant(product_id: product.id, price: "80.00"))

    subscription =
      generate(
        subscription(
          user_id: user.id,
          product_variant_id: variant.id,
          payment_method: :invoice,
          fulfillment_fee_override: Decimal.new("5.00"),
          stripe_customer_id: nil,
          stripe_payment_method_id: nil,
          delivery_address: "Hovrättsesplanaden 1, Vasa",
          next_fulfillment_date: Date.add(ShopTime.today(), 14)
        )
      )

    %{conn: log_in(conn, user), user: user, subscription: subscription}
  end

  test "the business sees it at its fee, with no card or size to change", %{conn: conn, subscription: subscription} do
    {:ok, view, _html} = live(conn, ~p"/account")

    assert has_element?(view, "#subscription-#{subscription.id}-name", "Office bouquet")
    assert has_element?(view, "##{"subscription-" <> subscription.id}", "85")
    refute has_element?(view, "[data-testid=subscription-card]")
    assert has_element?(view, "[data-testid=subscription-payment-method]", "By invoice")
    refute has_element?(view, "[data-testid=subscription-update-card]")
    refute has_element?(view, "#subscription-#{subscription.id}-size")
  end

  test "it can pause and resume", %{conn: conn, subscription: subscription} do
    {:ok, view, _html} = live(conn, ~p"/account")

    view |> element("#subscription-#{subscription.id}-pause") |> render_click()
    assert Ash.reload!(subscription, authorize?: false).state == :paused

    view |> element("#subscription-#{subscription.id}-pause") |> render_click()
    assert Ash.reload!(subscription, authorize?: false).state == :active
  end

  test "it edits its delivery details", %{conn: conn, subscription: subscription} do
    stub(HereAPI.Mock, :geocode, fn _query ->
      {:ok, {%{fi: "Storalånggatan 2, Vasa", sv: "Storalånggatan 2, Vasa"}, "63.09,21.61", "here:2"}}
    end)

    stub(HereAPI.Mock, :route_distance, fn _position -> {:ok, 3000} end)
    {:ok, view, _html} = live(conn, ~p"/account")

    view
    |> form("#change-delivery-#{subscription.id}", %{
      "delivery_address" => "Storalånggatan 2, Vasa",
      "delivery_instructions" => "Reception"
    })
    |> render_submit()

    changed = Ash.reload!(subscription, authorize?: false)
    assert changed.delivery_address == "Storalånggatan 2, Vasa"
    assert changed.delivery_instructions == "Reception"
    assert has_element?(view, "[data-testid=subscription-notice]", "Delivery details saved.")
  end

  test "it can't move to an address the shop can't find, and is told why", %{conn: conn, subscription: subscription} do
    stub(HereAPI.Mock, :geocode, fn _query -> {:error, :not_found} end)
    {:ok, view, _html} = live(conn, ~p"/account")

    view
    |> form("#change-delivery-#{subscription.id}", %{"delivery_address" => "Nowhere 99"})
    |> render_submit()

    assert Ash.reload!(subscription, authorize?: false).delivery_address == "Hovrättsesplanaden 1, Vasa"
    assert has_element?(view, "[data-testid=subscription-notice]")
    refute has_element?(view, "[data-testid=subscription-notice]", "Your subscription couldn't be changed.")
  end

  test "the card page and card replacement refuse it", %{conn: conn, user: user, subscription: subscription} do
    assert {:error, {:live_redirect, %{to: "/account"}}} =
             live(conn, ~p"/account/subscriptions/#{subscription.id}/card")

    assert {:error, _} = Orders.replace_subscription_card(subscription, "pm_new", actor: user)
  end

  test "a card subscription's delivery details can't be moved", %{user: user} do
    card = generate(subscription(user_id: user.id))

    assert {:error, _} =
             Orders.change_subscription(card, %{delivery_address: "Elsewhere 1"}, actor: user)
  end

  test "it skips one coming delivery and puts it back", %{conn: conn, subscription: subscription} do
    date = subscription.next_fulfillment_date
    row = "#subscription-#{subscription.id}-coming-#{date}"
    {:ok, view, _html} = live(conn, ~p"/account")

    view |> element("#{row} button", "Skip") |> render_click()

    assert [%{date: ^date, moved_to: nil}] =
             Ash.load!(subscription, :delivery_changes, authorize?: false).delivery_changes

    assert has_element?(view, "#{row} button", "Undo")

    view |> element("#{row} button", "Undo") |> render_click()
    assert Ash.load!(subscription, :delivery_changes, authorize?: false).delivery_changes == []
  end
end
