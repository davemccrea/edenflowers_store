defmodule EdenflowersWeb.Store.ProductLiveTest do
  use EdenflowersWeb.ConnCase, async: true

  import Generator
  import Phoenix.LiveViewTest

  alias Edenflowers.Orders
  alias Edenflowers.Orders.LineItem

  setup %{conn: conn} do
    order = generate(order())
    %{conn: with_cart(conn, order), order: order}
  end

  test "removing the last size sends an open product page back to the store", %{conn: conn} do
    product = generate(product(draft: false))
    variant = generate(product_variant(product_id: product.id, size: nil))
    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    Ash.destroy!(variant, authorize?: false)

    assert_redirect(view, ~p"/en/store")
    assert {:error, {:live_redirect, %{to: "/en/store"}}} = live(conn, ~p"/en/product/#{product.slug}")
  end

  test "a hidden product with no photo, such as a business's own bouquet, sends an admin back to the store", %{
    conn: conn
  } do
    product = generate(product(draft: true, photo_slugs: []))
    generate(product_variant(product_id: product.id))

    assert {:error, {:live_redirect, %{to: "/en/store"}}} =
             live(log_in_admin(%{conn: conn}).conn, ~p"/en/product/#{product.slug}")
  end

  test "a hidden product opens only for an admin, so a business's bouquet can't be bought at its price", %{
    conn: conn
  } do
    product = generate(product(draft: true, subscribable: true))
    generate(product_variant(product_id: product.id))

    assert_raise Ash.Error.Query.NotFound, fn -> live(conn, ~p"/en/product/#{product.slug}") end
    assert {:ok, _view, _html} = live(log_in_admin(%{conn: conn}).conn, ~p"/en/product/#{product.slug}")
  end

  test "removing the selected size keeps another size available to buy", %{conn: conn, order: order} do
    product = generate(product(draft: false))
    small = generate(product_variant(product_id: product.id, size: :small, price: "30.00"))
    large = generate(product_variant(product_id: product.id, size: :large, price: "60.00"))
    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}?size=small")

    Ash.destroy!(small, authorize?: false)

    assert has_element?(view, "[data-testid=variant-option-large][checked]")
    view |> form("[data-testid=product-form]") |> render_submit()
    assert [%LineItem{product_variant_id: variant_id}] = line_items(order)
    assert variant_id == large.id
  end

  test "a one-size product has no size to choose, and still adds to the cart", %{conn: conn, order: order} do
    product = generate(product(draft: false))
    generate(product_variant(product_id: product.id, size: nil, price: "6.00"))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    refute has_element?(view, "legend", "Size")
    assert has_element?(view, "[data-testid=product-price]", "6")

    view |> form("[data-testid=product-form]") |> render_submit()

    assert [%LineItem{variant_size: nil}] = line_items(order)
  end

  test "the first add to cart opens the browser's cart" do
    product = generate(product(draft: false))
    generate(product_variant(product_id: product.id, size: nil, price: "6.00"))
    conn = Plug.Test.init_test_session(Phoenix.ConnTest.build_conn(), %{})

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")
    assert has_element?(view, ~s|button[aria-label="Cart, empty"]|)

    view |> form("[data-testid=product-form]") |> render_submit()

    assert has_element?(view, ~s|button[aria-label="Cart, 1 item"]|)
  end

  test "a sold-out size can't be picked, and isn't picked to start with", %{conn: conn} do
    product = generate(product(draft: false))
    generate(product_variant(product_id: product.id, size: :small, price: "40.00"))
    generate(product_variant(product_id: product.id, size: :medium, price: "50.00", stock_quantity: 0))
    generate(product_variant(product_id: product.id, size: :large, price: "60.00"))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    assert has_element?(view, "[data-testid=variant-option-medium][disabled]")
    assert has_element?(view, "label", "Sold out")
    refute has_element?(view, "[data-testid=variant-option-medium][checked]")
    assert has_element?(view, "[data-testid=add-to-cart-button]:not([disabled])", "Add to cart")
  end

  test "a product waiting for flowers can still be added, and says when it's available", %{conn: conn, order: order} do
    product = generate(product(draft: false, available_from: Date.add(Edenflowers.ShopTime.today(), 2)))
    generate(product_variant(product_id: product.id, size: :medium))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    assert has_element?(view, "[data-testid=available-from]", "Available from")
    view |> form("[data-testid=product-form]") |> render_submit()

    assert [%LineItem{}] = line_items(order)
  end

  test "a product's Lead time alone shows no Available from", %{conn: conn} do
    product = generate(product(draft: false, lead_days: 2))
    generate(product_variant(product_id: product.id, size: :medium))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    refute has_element?(view, "[data-testid=available-from]")
  end

  test "shows the chosen size's height and stems, leaving out what's not filled in", %{conn: conn} do
    flowers = generate(product_category(product_type: :flowers))
    product = generate(product(draft: false, product_category_id: flowers.id))
    small = generate(product_variant(product_id: product.id, size: :small, height_cm: "30–40", stem_count: "10–12"))
    large = generate(product_variant(product_id: product.id, size: :large, height_cm: "50–60", stem_count: nil))
    plain = generate(product_variant(product_id: product.id, size: :medium, height_cm: nil, stem_count: nil))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    view |> form("[data-testid=product-form]", %{product_variant_id: small.id}) |> render_change()
    assert has_element?(view, "[data-testid=variant-dimensions]", "30–40 cm · 10–12 stems")

    view |> form("[data-testid=product-form]", %{product_variant_id: large.id}) |> render_change()
    assert render(element(view, "[data-testid=variant-dimensions]")) =~ ~r/>\s*50–60 cm\s*</

    view |> form("[data-testid=product-form]", %{product_variant_id: plain.id}) |> render_change()
    refute has_element?(view, "[data-testid=variant-dimensions]")
  end

  test "shows only the details its category's product type has", %{conn: conn} do
    category = generate(product_category(product_type: :plant))
    product = generate(product(draft: false, product_category_id: category.id))
    generate(product_variant(product_id: product.id, size: nil, height_cm: "40", stem_count: "12", pot_cm: "14"))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    assert render(element(view, "[data-testid=variant-dimensions]")) =~ ~r/>\s*40 cm · Pot 14 cm\s*</
  end

  test "a product with every size sold out can't be added", %{conn: conn} do
    product = generate(product(draft: false))
    generate(product_variant(product_id: product.id, size: nil, stock_quantity: 0))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    assert has_element?(view, "[data-testid=add-to-cart-button][disabled]", "Sold out")
  end

  test "a size bought out by someone else shows as sold out without a reload", %{conn: conn} do
    product = generate(product(draft: false, tax_rate_id: generate(tax_rate()).id))
    variant = generate(product_variant(product_id: product.id, size: nil, stock_quantity: 1))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")
    refute has_element?(view, "[data-testid=add-to-cart-button][disabled]")

    other_order = generate(order(state: :payment, payment_intent_id: "pi_test"))
    generate(line_item(order_id: other_order.id, product_variant_id: variant.id, quantity: 1))
    other_order = Ash.load!(other_order, :grand_total, authorize?: false)

    Orders.finalize_checkout!(other_order.id, "pi_test", %{amount_paid: other_order.grand_total}, authorize?: false)

    assert has_element?(view, "[data-testid=add-to-cart-button][disabled]", "Sold out")
  end

  test "the cart says when there are no more to add", %{conn: conn, order: order} do
    product = generate(product(draft: false))
    variant = generate(product_variant(product_id: product.id, size: nil, stock_quantity: 1))
    line_item = Orders.add_line_item!(order.id, variant.id, 1, authorize?: false)

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    view |> element("#cart-line-items-increment-#{line_item.id}") |> render_click()

    assert has_element?(view, "#cart-line-items [role=alert]", "Only 1 left")
  end

  test "a subscribable product starts on Medium and keeps the size when subscribing", %{conn: conn} do
    product = generate(product(subscribable: true, free_delivery: true, draft: false))
    for size <- [:small, :medium, :large], do: generate(product_variant(product_id: product.id, size: size))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")
    assert has_element?(view, "[data-testid=variant-option-medium][checked]")

    view |> form("[data-testid=product-form]", %{subscribe: "true"}) |> render_change()
    assert has_element?(view, "[data-testid=variant-option-medium][checked]")
  end

  describe "a link with a choice" do
    setup do
      product = generate(product(subscribable: true, free_delivery: true, draft: false))

      variants =
        for {size, price} <- [small: "40.00", medium: "50.00", large: "60.00"],
            into: %{},
            do: {size, generate(product_variant(product_id: product.id, size: size, price: price))}

      %{product: product, variants: variants}
    end

    test "?subscribe=1 starts on Small every four weeks, over a one-time Medium in the cart", %{
      conn: conn,
      product: product,
      variants: variants,
      order: order
    } do
      Orders.add_line_item!(order.id, variants.medium.id, 1, authorize?: false)
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}?subscribe=1")

      assert has_element?(view, "[data-testid=subscribe-option][checked]")
      assert has_element?(view, "[data-testid=variant-option-small][checked]")
      assert has_element?(view, "[data-testid=interval-option-4][checked]")
    end

    test "?every=2 starts as a subscription every two weeks, keeping the cart's size out of it", %{
      conn: conn,
      product: product,
      variants: variants,
      order: order
    } do
      Orders.add_line_item!(order.id, variants.large.id, 1, authorize?: false)
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}?every=2")

      assert has_element?(view, "[data-testid=subscribe-option][checked]")
      assert has_element?(view, "[data-testid=variant-option-small][checked]")
      assert has_element?(view, "[data-testid=interval-option-2][checked]")
    end

    test "?size= starts on that size, or the default when it's sold out", %{
      conn: conn,
      product: product,
      variants: variants
    } do
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}?size=large")
      assert has_element?(view, "[data-testid=variant-option-large][checked]")
      refute has_element?(view, "[data-testid=subscribe-option][checked]")

      # With Large sold out, only two sizes remain. The default is the first available size, Small.
      Ash.Seed.update!(variants.large, %{stock_quantity: 0})
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}?size=large")
      assert has_element?(view, "[data-testid=variant-option-small][checked]")
    end
  end

  describe "a subscribable product" do
    setup do
      product = generate(product(subscribable: true, free_delivery: true, draft: false))
      %{product: product, variant: generate(product_variant(product_id: product.id))}
    end

    test "starts as a subscription when linked with ?subscribe=1", %{conn: conn, product: product} do
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}?subscribe=1")

      assert has_element?(view, "[data-testid=subscribe-option][checked]")
      assert has_element?(view, "[data-testid=interval-options]")
    end

    test "?subscribe=1 starts as a subscription even with the bouquet already in the cart", %{
      conn: conn,
      product: product,
      variant: variant,
      order: order
    } do
      Orders.add_line_item!(order.id, variant.id, 1, authorize?: false)
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}?subscribe=1")

      assert has_element?(view, "[data-testid=subscribe-option][checked]")
      assert has_element?(view, "[data-testid=add-to-cart-button]", "Update cart")
    end

    test "starts as a one-time purchase", %{conn: conn, product: product, order: order} do
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

      refute has_element?(view, "[data-testid=subscribe-option][checked]")
      refute has_element?(view, "[data-testid=subscription-faq]")
      refute has_element?(view, "[data-testid=interval-options]")
      refute has_element?(view, "[data-testid=per-delivery]")

      view |> form("[data-testid=product-form]") |> render_submit()

      assert [%LineItem{interval_weeks: nil}] = line_items(order)
    end

    test "subscription FAQs follow the purchase selection", %{conn: conn, product: product} do
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")
      refute has_element?(view, "[data-testid=subscription-faq]")

      view |> form("[data-testid=product-form]", %{subscribe: "true"}) |> render_change()
      assert has_element?(view, "[data-testid=subscription-faq] summary", "When do I pay?")

      {:ok, faq, _html} = live(conn, ~p"/en/faq")
      assert has_element?(faq, "#subscriptions-question-1", "When do I pay?")

      assert view |> element("#subscription-question-1 > div > p") |> render() ==
               faq |> element("#subscriptions-question-1 > div > p") |> render()

      view |> form("[data-testid=product-form]", %{subscribe: "false"}) |> render_change()
      refute has_element?(view, "[data-testid=subscription-faq]")
    end

    test "can be subscribed to every few weeks", %{conn: conn, product: product, variant: variant, order: order} do
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")
      view |> form("[data-testid=product-form]", %{subscribe: "true"}) |> render_change()

      assert has_element?(view, "[data-testid=interval-option-4][checked]")
      assert has_element?(view, "[data-testid=per-delivery]", "per delivery")

      view
      |> form("[data-testid=product-form]", %{product_variant_id: variant.id, subscribe: "true", interval_weeks: "2"})
      |> render_change()

      assert render_submit(form(view, "[data-testid=product-form]"))
      assert_push_event(view, "js-exec", %{to: "#cart-drawer"})
      assert [%LineItem{interval_weeks: 2, quantity: 1}] = line_items(order)
    end

    test "starts from what's in the cart, and offers to update it", %{
      conn: conn,
      product: product,
      variant: variant,
      order: order
    } do
      Orders.add_line_item!(order.id, variant.id, 1, %{interval_weeks: 2}, authorize?: false)
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

      assert has_element?(view, "[data-testid=interval-option-2][checked]")
      assert has_element?(view, "[data-testid=add-to-cart-button]", "Show cart")

      view
      |> form("[data-testid=product-form]", %{product_variant_id: variant.id, subscribe: "false"})
      |> render_change()

      refute has_element?(view, "[data-testid=replaces-cart-note]")
      assert has_element?(view, "[data-testid=add-to-cart-button]", "Update cart")

      view |> form("[data-testid=product-form]") |> render_submit()

      assert [%LineItem{interval_weeks: nil}] = line_items(order)
    end

    test "counts the bouquets subscribing replaces", %{conn: conn, product: product, variant: variant, order: order} do
      Orders.add_line_item!(order.id, variant.id, 3, authorize?: false)
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

      view
      |> form("[data-testid=product-form]", %{product_variant_id: variant.id, subscribe: "true"})
      |> render_change()

      assert has_element?(view, "[data-testid=replaces-cart-note]", "Replaces the 3 bouquets")
    end

    test "tells a subscriber they already have one", %{conn: conn, product: product, variant: variant} do
      user = generate(admin_user(admin: false)) |> with_token()

      generate(subscription(user_id: user.id, product_variant_id: variant.id))

      conn = log_in(conn, user)
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")
      view |> form("[data-testid=product-form]", %{subscribe: "true"}) |> render_change()

      assert has_element?(view, ~s|[data-testid=already-subscribed] a[href="/account"]|)
    end

    test "doesn't count a cancelled subscription", %{conn: conn, product: product, variant: variant} do
      user = generate(admin_user(admin: false)) |> with_token()

      generate(subscription(user_id: user.id, product_variant_id: variant.id))
      |> Orders.cancel_subscription!(actor: user)

      conn = log_in(conn, user)
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")
      view |> form("[data-testid=product-form]", %{subscribe: "true"}) |> render_change()

      refute has_element?(view, "[data-testid=already-subscribed]")
    end

    test "says before the click that a subscription can't join other products", %{
      conn: conn,
      product: product,
      order: order
    } do
      other = generate(product(draft: false))
      other_variant = generate(product_variant(product_id: other.id))
      Orders.add_line_item!(order.id, other_variant.id, 1, authorize?: false)
      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")
      view |> form("[data-testid=product-form]", %{subscribe: "true"}) |> render_change()

      assert has_element?(view, "[data-testid=blocked-note]", "checked out on its own")
      refute has_element?(view, "[data-testid=add-to-cart-button][type=submit]")
    end
  end

  describe "photos" do
    test "a product with one photo shows no thumbnails", %{conn: conn} do
      product = generate(product(draft: false))
      generate(product_variant(product_id: product.id))

      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

      refute has_element?(view, "[data-testid=product-photos]")
    end

    test "a thumbnail swaps the photo without changing the size", %{conn: conn} do
      product = generate(product(draft: false, photo_slugs: ["a.jpg", "b.jpg"]))
      generate(product_variant(product_id: product.id, size: :small, price: "40.00", own_photo_slug: nil))
      generate(product_variant(product_id: product.id, size: :large, price: "60.00", own_photo_slug: nil))

      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")
      assert has_element?(view, ~s|[data-testid=product-photos] button[aria-pressed=true]|, "Photo 1")

      view |> element("[data-testid=product-photos] button", "Photo 2") |> render_click()

      assert has_element?(view, ~s|[data-testid=product-image][src*="b.jpg"]|)
      assert has_element?(view, ~s|[data-testid=product-photos] button[aria-pressed=true]|, "Photo 2")
      assert has_element?(view, "[data-testid=variant-option-small][checked]")
      assert has_element?(view, "[data-testid=product-price]", "40")
    end

    test "choosing a size shows its photo, or the main photo without one", %{conn: conn} do
      product = generate(product(draft: false, photo_slugs: ["a.jpg", "b.jpg"]))
      small = generate(product_variant(product_id: product.id, size: :small, price: "40.00", own_photo_slug: "b.jpg"))
      large = generate(product_variant(product_id: product.id, size: :large, price: "60.00", own_photo_slug: nil))

      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

      view |> form("[data-testid=product-form]", %{product_variant_id: small.id}) |> render_change()
      assert has_element?(view, ~s|[data-testid=product-image][src*="b.jpg"]|)

      view |> form("[data-testid=product-form]", %{product_variant_id: large.id}) |> render_change()
      assert has_element?(view, ~s|[data-testid=product-image][src*="a.jpg"]|)
    end

    test "says which size the photo pictures when it isn't the chosen one", %{conn: conn} do
      # Not "Rose": an async test in product_test.exs claims the slug "rose", and racing it deadlocks.
      product = generate(product(name: "Pictured Rose", draft: false, photo_slugs: ["a.jpg", "b.jpg"]))
      small = generate(product_variant(product_id: product.id, size: :small, price: "40.00", own_photo_slug: nil))
      medium = generate(product_variant(product_id: product.id, size: :medium, price: "50.00", own_photo_slug: nil))
      generate(product_variant(product_id: product.id, size: :large, price: "60.00", own_photo_slug: "b.jpg"))

      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

      view |> form("[data-testid=product-form]", %{product_variant_id: small.id}) |> render_change()
      assert has_element?(view, "[data-testid=pictured-size]", "Pictured: Medium")
      assert has_element?(view, ~s|[data-testid=product-image][alt="Pictured Rose Medium"]|)

      view |> form("[data-testid=product-form]", %{product_variant_id: medium.id}) |> render_change()
      refute has_element?(view, "[data-testid=pictured-size]")

      view |> element("[data-testid=product-photos] button", "Photo 2") |> render_click()
      assert has_element?(view, "[data-testid=pictured-size]", "Pictured: Large")
    end

    test "a hidden photo has no thumbnail but still shows for its size", %{conn: conn} do
      product = generate(product(draft: false, photo_slugs: ["a.jpg", "b.jpg", "c.jpg"], hidden_photo_slugs: ["b.jpg"]))
      small = generate(product_variant(product_id: product.id, size: :small, price: "40.00", own_photo_slug: "b.jpg"))
      generate(product_variant(product_id: product.id, size: :large, price: "60.00"))

      {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

      assert has_element?(view, "[data-testid=product-photos] button", "Photo 2")
      refute has_element?(view, "[data-testid=product-photos] button", "Photo 3")
      refute has_element?(view, ~s|[data-testid=product-photos] img[src*="b.jpg"]|)

      view |> form("[data-testid=product-form]", %{product_variant_id: small.id}) |> render_change()
      assert has_element?(view, ~s|[data-testid=product-image][src*="b.jpg"]|)
    end
  end

  test "a link with the product's id or a former slug moves permanently to its slug, keeping tracking tags",
       %{conn: conn} do
    product = generate(product(name: "Red roses", draft: false))
    generate(product_variant(product_id: product.id))

    assert conn |> get("/fi/tuote/#{product.id}?utm_source=instagram") |> redirected_to(301) ==
             "/fi/tuote/red-roses?utm_source=instagram"

    product |> Ash.Changeset.for_update(:update, %{slug: "roses"}) |> Ash.update!(authorize?: false)
    assert conn |> get(~p"/en/product/red-roses") |> redirected_to(301) == "/en/product/roses"
    assert conn |> get("/en/product/red-roses/") |> redirected_to(301) == "/en/product/roses"
  end

  test "an unknown product is a 404", %{conn: conn} do
    assert_error_sent 404, fn -> get(conn, ~p"/en/product/#{Ash.UUID.generate()}") end
    assert_error_sent 404, fn -> get(conn, ~p"/en/product/not-a-uuid") end
  end

  test "an ordinary product offers no subscription", %{conn: conn} do
    product = generate(product(draft: false))
    generate(product_variant(product_id: product.id))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    refute has_element?(view, "[data-testid=product-subscribable]")
    refute has_element?(view, "[data-testid=subscribe-option]")
    refute has_element?(view, "[data-testid=subscription-faq]")
  end

  test "says why an add to the cart was refused", %{conn: conn, order: order} do
    product = generate(product(draft: false))
    variant = generate(product_variant(product_id: product.id))
    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    render_change(view, "change", %{product_variant_id: variant.id, subscribe: "true", interval_weeks: "2"})
    render_submit(view, "submit", %{})

    assert render(view) =~ "This product can&#39;t be subscribed to"
    assert line_items(order) == []
  end

  defp line_items(order) do
    Ash.read!(LineItem, authorize?: false) |> Enum.filter(&(&1.order_id == order.id))
  end

  test "asks for the bow colour a product offers and adds the chosen one", %{conn: conn, order: order} do
    product = generate(product(draft: false, bow_colours: [:red_satin, :jute]))
    generate(product_variant(product_id: product.id, size: nil, price: "45.00"))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    assert has_element?(view, "[data-testid=bow-colour-option-red_satin][checked]")
    assert has_element?(view, "[data-testid=bow-colour-option-jute]")

    view
    |> form("[data-testid=product-form]", %{bow_colour: "jute"})
    |> render_change()

    assert has_element?(view, "[data-testid=bow-colour-option-jute][checked]")

    view |> form("[data-testid=product-form]") |> render_submit()

    assert [%LineItem{bow_colour: :jute}] = line_items(order)
  end

  test "another bow of one already in the cart can be added as its own line", %{conn: conn, order: order} do
    product = generate(product(draft: false, bow_colours: [:red_satin, :jute]))
    variant = generate(product_variant(product_id: product.id, size: nil))
    Orders.add_line_item!(order.id, variant.id, 1, %{bow_colour: :red_satin}, authorize?: false)

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    # The initially selected bow colour is already in the cart, so offer Show cart instead of adding it again.
    assert has_element?(view, "[data-testid=add-to-cart-button]", "Show cart")

    view
    |> form("[data-testid=product-form]", %{bow_colour: "jute"})
    |> render_change()

    assert has_element?(view, "[data-testid=add-to-cart-button]", "Add to cart")

    view |> form("[data-testid=product-form]") |> render_submit()

    assert Enum.sort(Enum.map(line_items(order), & &1.bow_colour)) == [:jute, :red_satin]
  end

  test "a product with no bow colour asks for none", %{conn: conn, order: order} do
    product = generate(product(draft: false))
    generate(product_variant(product_id: product.id, size: nil))

    {:ok, view, _html} = live(conn, ~p"/en/product/#{product.slug}")

    refute has_element?(view, "[data-testid=bow-colour-options]")

    view |> form("[data-testid=product-form]") |> render_submit()

    assert [%LineItem{bow_colour: nil}] = line_items(order)
  end

  test "states each size's price and stock to search engines", %{conn: conn} do
    product = generate(product(draft: false))
    generate(product_variant(product_id: product.id, size: :small, price: "40.00", stock_quantity: 0))
    generate(product_variant(product_id: product.id, size: :large, price: "60.00"))

    json_ld = conn |> get(~p"/en/product/#{product.slug}") |> html_response(200) |> json_ld()

    assert %{"@type" => "Product", "name" => name, "offers" => offers} = json_ld
    assert name == product.name

    assert Enum.map(offers, &{&1["price"], &1["availability"]}) == [
             {"40.00", "https://schema.org/OutOfStock"},
             {"60.00", "https://schema.org/InStock"}
           ]
  end

  defp json_ld(html) do
    case Regex.run(~r|<script type="application/ld\+json">(.*?)</script>|s, html) do
      [_, json] -> Jason.decode!(json)
      nil -> nil
    end
  end
end
