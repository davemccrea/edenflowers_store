defmodule Edenflowers.Orders.OrderTest do
  use Edenflowers.DataCase, async: true

  import Ecto.Query
  import ExUnit.CaptureLog
  import Generator
  alias Edenflowers.Accounts
  alias Edenflowers.Orders

  describe "Store Resource" do
    test "counts number of items in cart" do
      tax_rate = generate(tax_rate())
      product_1 = generate(product(tax_rate_id: tax_rate.id))
      product_1_product_variant_1 = generate(product_variant(product_id: product_1.id))
      product_2 = generate(product(tax_rate_id: tax_rate.id))
      product_2_product_variant_1 = generate(product_variant(product_id: product_2.id))
      order = generate(order())

      _line_item_1 =
        generate(
          line_item(
            order_id: order.id,
            product_variant_id: product_1_product_variant_1.id,
            quantity: 2
          )
        )

      _line_item_2 =
        generate(
          line_item(
            order_id: order.id,
            product_variant_id: product_2_product_variant_1.id,
            quantity: 1
          )
        )

      order = Ash.load!(order, [:total_items_in_cart], authorize?: false)

      assert order.total_items_in_cart == 3
    end

    test "sums item amounts and tax correctly when no promotion is applied" do
      tax_rate_1 = generate(tax_rate(percentage: "0.255"))
      product_1 = generate(product(tax_rate_id: tax_rate_1.id))
      product_1_product_variant_1 = generate(product_variant(product_id: product_1.id, price: "40.00"))

      tax_rate_2 = generate(tax_rate(percentage: "0.10"))
      product_2 = generate(product(tax_rate_id: tax_rate_2.id))
      product_2_product_variant_1 = generate(product_variant(product_id: product_2.id, price: "6.00"))

      order = Orders.create_for_checkout!(authorize?: false)

      generate(
        line_item(
          order_id: order.id,
          product_variant_id: product_1_product_variant_1.id,
          quantity: 2
        )
      )

      generate(
        line_item(
          order_id: order.id,
          product_variant_id: product_2_product_variant_1.id,
          quantity: 1
        )
      )

      order = Ash.load!(order, [:items_subtotal, :items_total, :vat], authorize?: false)

      assert Decimal.equal?(order.items_subtotal, "86.00")
      assert Decimal.equal?(order.items_total, "86.00")

      # Prices are tax-inclusive, so the VAT is contained in the gross:
      # 80.00 × 25.5/125.5 + 6.00 × 10/110 = 16.25 + 0.55.
      assert Decimal.equal?(order.vat, "16.80")
    end

    test "sums item amounts and tax correctly when promotion is applied" do
      tax_rate = generate(tax_rate(percentage: "0.255"))
      product = generate(product(tax_rate_id: tax_rate.id))
      product_variant_1 = generate(product_variant(product_id: product.id, price: "49.99"))
      product_variant_2 = generate(product_variant(product_id: product.id, price: "29.99"))
      promotion = generate(promotion(discount_rate: "0.20", minimum_cart_total: "0"))

      order = Orders.create_for_checkout!(authorize?: false)

      generate(
        line_item(
          order_id: order.id,
          product_variant_id: product_variant_1.id,
          quantity: 1
        )
      )

      generate(
        line_item(
          order_id: order.id,
          product_variant_id: product_variant_2.id,
          quantity: 2
        )
      )

      order =
        Orders.add_promotion_with_code!(order, to_string(promotion.code),
          load: [:promotion_applied?],
          authorize?: false
        )

      order = Ash.load!(order, [:items_subtotal, :items_total, :vat], authorize?: false)

      assert Decimal.equal?(order.items_subtotal, "109.97")

      assert order.items_total
             |> Decimal.round(2)
             |> Decimal.equal?("87.97")

      # Discounts are rounded per line: 49.99 − 10.00 + 59.98 − 12.00 = 87.97.
      assert Decimal.equal?(order.vat, "17.87")
    end
  end

  test "calculates total and tax correctly" do
    tax_rate_2 = generate(tax_rate(percentage: "0.255"))
    tax_rate_1 = generate(tax_rate(percentage: "0.15"))
    product = generate(product(tax_rate_id: tax_rate_2.id))
    product_variant = generate(product_variant(product_id: product.id, price: "29.99"))

    fulfillment_option =
      generate(
        fulfillment_option(
          name: "Pickup",
          fulfillment_method: :pickup,
          rate_type: :fixed,
          base_price: "4.99",
          tax_rate_id: tax_rate_1.id
        )
      )

    %{fulfillment_fee: fulfillment_fee} = Edenflowers.Fulfillment.Fee.calculate(fulfillment_option, 0)

    order =
      generate(
        order(
          fulfillment_option_id: fulfillment_option.id,
          quoted_fulfillment_fee: fulfillment_fee,
          fulfillment_tax_rate: tax_rate_1.percentage
        )
      )

    _line_item =
      generate(
        line_item(
          order_id: order.id,
          product_variant_id: product_variant.id,
          quantity: 2
        )
      )

    order = Ash.load!(order, [:grand_total, :vat], authorize?: false)

    assert order.grand_total
           |> Decimal.round(2)
           |> Decimal.equal?("64.97")

    # 59.98 goods × 25.5/125.5 + 4.99 fee × 15/115 — both quoted tax-inclusive.
    assert order.vat
           |> Decimal.round(2)
           |> Decimal.equal?("12.84")
  end

  test "rounds VAT per rate before calculating total tax" do
    tax_rate = generate(tax_rate(percentage: "0.255"))
    product = generate(product(tax_rate_id: tax_rate.id))
    product_variant = generate(product_variant(product_id: product.id, price: "0.02"))

    order =
      generate(
        order(
          quoted_fulfillment_fee: "0.03",
          fulfillment_tax_rate: "0.14"
        )
      )

    generate(line_item(order_id: order.id, product_variant_id: product_variant.id))

    order = Ash.load!(order, :vat, authorize?: false)

    assert Decimal.equal?(order.vat, "0.00")
  end

  test "finalize_checkout snapshots the VAT breakdown" do
    tax_rate = generate(tax_rate(percentage: "0.255"))
    product = generate(product(tax_rate_id: tax_rate.id))
    variant = generate(product_variant(product_id: product.id, price: "39.90"))
    order = generate(order(state: :payment, payment_intent_id: "pi_test", order_reference: nil))
    generate(line_item(order_id: order.id, product_variant_id: variant.id))

    assert {:ok, order} =
             Orders.finalize_checkout(order.id, order.payment_intent_id, %{amount_paid: "39.90"}, authorize?: false)

    assert order.state == :placed
    assert order.payment_status == :paid
    assert %DateTime{} = order.ordered_at
    assert order.order_reference =~ ~r/^\d+$/
    assert [%{rate: rate, vat: vat}] = order.vat_breakdown
    assert Decimal.equal?(rate, "0.255")
    assert Decimal.equal?(vat, "8.11")

    reloaded = Ash.get!(Edenflowers.Orders.Order, order.id, authorize?: false)
    assert reloaded.vat_breakdown == order.vat_breakdown
    assert_stores_live_grand_total(order)
  end

  test "finalize_checkout places an order past its promotion's usage limit and logs it" do
    promotion = generate(promotion(usage_limit: 1))
    use_promotion(promotion)
    order = generate(order(state: :payment, payment_intent_id: "pi_test", promotion_id: promotion.id))

    log =
      capture_log(fn ->
        assert {:ok, %{state: :placed}} =
                 Orders.finalize_checkout(order.id, order.payment_intent_id, %{amount_paid: "0.00"}, authorize?: false)
      end)

    assert log =~ "Order #{order.id} placed with promotion #{promotion.code} past its usage limit"
  end

  test "finalize_checkout logs nothing for a promotion within its usage limit" do
    promotion = generate(promotion(usage_limit: 1))
    order = generate(order(state: :payment, payment_intent_id: "pi_test", promotion_id: promotion.id))

    log =
      capture_log(fn ->
        Orders.finalize_checkout!(order.id, order.payment_intent_id, %{amount_paid: "0.00"}, authorize?: false)
      end)

    refute log =~ "Order #{order.id} placed with promotion #{promotion.code} past its usage limit"
  end

  # Most carts are never placed, so the reference is minted at placement
  # rather than at creation.
  test "a cart created for checkout carries no order reference" do
    assert {:ok, cart} = Orders.create_for_checkout(authorize?: false)
    assert cart.state == :contact_details
    refute cart.order_reference
  end

  describe "a browser's cart" do
    test "two tabs adding at once share one cart" do
      visitor_id = Ecto.UUID.generate()

      first = Orders.create_for_checkout!(%{visitor_id: visitor_id}, authorize?: false)
      second = Orders.create_for_checkout!(%{visitor_id: visitor_id}, authorize?: false)

      assert second.id == first.id
      assert Orders.get_storefront_cart!(visitor_id, authorize?: false).id == first.id
    end

    test "once placed, the next add opens a new cart" do
      visitor_id = Ecto.UUID.generate()
      placed = Orders.create_for_checkout!(%{visitor_id: visitor_id}, authorize?: false)
      seed_placed(placed)

      assert Orders.get_storefront_cart!(visitor_id, authorize?: false) == nil
      refute Orders.create_for_checkout!(%{visitor_id: visitor_id}, authorize?: false).id == placed.id
    end

    test "only the browser whose cart it is can release it" do
      visitor_id = Ecto.UUID.generate()
      cart = Orders.create_for_checkout!(%{visitor_id: visitor_id}, authorize?: false)

      assert {:error, _} = Orders.release_cart(cart.id, Ecto.UUID.generate(), authorize?: false)
      assert Orders.get_storefront_cart!(visitor_id, authorize?: false).id == cart.id

      assert {:ok, _} = Orders.release_cart(cart.id, visitor_id, authorize?: false)
      assert Orders.get_storefront_cart!(visitor_id, authorize?: false) == nil
    end
  end

  describe "a code from a link" do
    test "opens the browser's cart with the code, even under the code's minimum total" do
      visitor_id = Ecto.UUID.generate()
      generate(promotion(code: "LINK15", minimum_cart_total: "50"))

      assert Orders.open_cart_with_code!(visitor_id, "link15", actor: nil)
      assert Orders.get_storefront_cart!(visitor_id, actor: nil).promotion_code == "LINK15"
    end

    test "replaces a code already on the cart, with the new code's terms" do
      visitor_id = Ecto.UUID.generate()
      generate(promotion(code: "FIRST", discount_rate: "0.10"))
      generate(promotion(code: "SECOND", discount_rate: "0.15"))
      Orders.open_cart_with_code!(visitor_id, "FIRST", actor: nil)

      assert Orders.open_cart_with_code!(visitor_id, "SECOND", actor: nil)
      cart = Orders.get_storefront_cart!(visitor_id, actor: nil)
      assert cart.promotion_code == "SECOND"
      assert Decimal.equal?(cart.discount_rate, "0.15")
    end

    test "an unknown or used-up code opens no cart" do
      visitor_id = Ecto.UUID.generate()
      used_up = generate(promotion(code: "USED", usage_limit: 1))
      use_promotion(used_up)

      refute Orders.open_cart_with_code!(visitor_id, "NOPE", actor: nil)
      refute Orders.open_cart_with_code!(visitor_id, "USED", actor: nil)
      assert Orders.get_storefront_cart!(visitor_id, actor: nil) == nil
    end

    test "an unusable code leaves the cart's code alone" do
      visitor_id = Ecto.UUID.generate()
      generate(promotion(code: "FIRST"))
      Orders.open_cart_with_code!(visitor_id, "FIRST", actor: nil)

      refute Orders.open_cart_with_code!(visitor_id, "NOPE", actor: nil)
      assert Orders.get_storefront_cart!(visitor_id, actor: nil).promotion_code == "FIRST"
    end
  end

  describe "Gift flow validation" do
    test "requires recipient_name when gift is true" do
      order = generate(order(state: :gift_options))

      assert {:error, error} =
               order
               |> Ash.Changeset.for_update(:submit_gift_options, %{
                 gift: true,
                 recipient_name: nil
               })
               |> Ash.update(authorize?: false)

      assert %Ash.Error.Invalid{} = error
    end

    test "does not require recipient_name when gift is false" do
      order = generate(order(state: :gift_options))

      assert {:ok, order} =
               order
               |> Ash.Changeset.for_update(:submit_gift_options, %{
                 gift: false,
                 recipient_name: nil
               })
               |> Ash.update(authorize?: false)

      assert order.gift == false
      assert is_nil(order.recipient_name)
    end

    test "clears recipient_name and card_message when switching from gift=true to gift=false" do
      tax_rate = generate(tax_rate())
      cards_category = generate(product_category(slug: "cards"))
      card_product = generate(product(product_category_id: cards_category.id, tax_rate_id: tax_rate.id))
      order = gift_order_with_card(card_product, :medium)

      {:ok, order} =
        order
        |> Ash.Changeset.for_update(:submit_gift_options, %{
          gift: true,
          recipient_name: "John Smith",
          card_message: "Happy birthday!"
        })
        |> Ash.update(authorize?: false)

      assert order.recipient_name == "John Smith"
      assert order.card_message == "Happy birthday!"

      # Production flow: customer hits "Edit" on the gift step, returning the
      # order to :gift_options before re-submitting.
      {:ok, order} = Orders.return_to_gift_options(order, authorize?: false)

      {:ok, order} =
        order
        |> Ash.Changeset.for_update(:submit_gift_options, %{
          gift: false
        })
        |> Ash.update(authorize?: false)

      assert order.gift == false
      assert is_nil(order.recipient_name)
      assert is_nil(order.card_message)
      assert Ash.load!(order, :line_items, authorize?: false, reuse_values?: false).line_items == []
    end
  end

  defp gift_order_with_card(card_product, size) do
    variant = generate(product_variant(product_id: card_product.id, size: size))

    order =
      generate(order(state: :gift_options, gift: true))

    Orders.add_card!(order, variant.id, authorize?: false, load: [:line_items])
  end

  describe "Card message length validation" do
    setup do
      tax_rate = generate(tax_rate())
      cards_category = generate(product_category(slug: "cards"))
      card_product = generate(product(product_category_id: cards_category.id, tax_rate_id: tax_rate.id))
      %{card_product: card_product}
    end

    test "trims leading and trailing whitespace before validation", %{card_product: card_product} do
      order = gift_order_with_card(card_product, :small)
      message = "   " <> String.duplicate("a", 80) <> "   "

      assert {:ok, updated} =
               order
               |> Ash.Changeset.for_update(:submit_gift_options, %{
                 gift: true,
                 recipient_name: "Jane",
                 card_message: message
               })
               |> Ash.update(authorize?: false)

      assert updated.card_message == String.duplicate("a", 80)
    end

    test "rejects non-empty card_message when no card line item exists" do
      order =
        Orders.create_for_checkout!(authorize?: false)
        |> Ash.Changeset.for_update(:set_gift, %{gift: true})
        |> Ash.update!(authorize?: false)

      reloaded = Orders.get_order_for_checkout!(order.id, actor: nil)

      assert {:error, %Ash.Error.Invalid{} = error} =
               reloaded
               |> Ash.Changeset.for_update(:submit_gift_options, %{
                 gift: true,
                 recipient_name: "Jane",
                 card_message: "Hello"
               })
               |> Ash.update(authorize?: false)

      assert Enum.any?(error.errors, &match?(%{field: :card_message}, &1))
    end

    test "counts graphemes not bytes", %{card_product: card_product} do
      order = gift_order_with_card(card_product, :small)
      message = String.duplicate("🌸", 80)

      assert {:ok, _updated} =
               order
               |> Ash.Changeset.for_update(:submit_gift_options, %{
                 gift: true,
                 recipient_name: "Jane",
                 card_message: message
               })
               |> Ash.update(authorize?: false)

      over_limit = String.duplicate("🌸", 81)

      assert {:error, %Ash.Error.Invalid{} = error} =
               order
               |> Ash.Changeset.for_update(:submit_gift_options, %{
                 gift: true,
                 recipient_name: "Jane",
                 card_message: over_limit
               })
               |> Ash.update(authorize?: false)

      assert Enum.any?(error.errors, &match?(%{field: :card_message}, &1))
    end
  end

  describe "Promotion code validation" do
    test "rejects invalid promotion code" do
      tax_rate = generate(tax_rate())
      product = generate(product(tax_rate_id: tax_rate.id))
      product_variant = generate(product_variant(product_id: product.id))

      order = Orders.create_for_checkout!(authorize?: false)

      generate(
        line_item(
          order_id: order.id,
          product_variant_id: product_variant.id
        )
      )

      assert {:error, error} = Orders.add_promotion_with_code(order, "INVALID", authorize?: false)
      assert %Ash.Error.Invalid{} = error
    end
  end

  describe "User upsert during checkout" do
    test "creates new user when saving step 1 with new email" do
      alias Edenflowers.Accounts.User

      order = Orders.create_for_checkout!(authorize?: false)

      assert {:error, %Ash.Error.Invalid{}} = Accounts.get_user_by_email("newcustomer@example.com", authorize?: false)

      assert {:ok, order} =
               order
               |> Ash.Changeset.for_update(:submit_contact_details, %{
                 customer_name: "New Customer",
                 customer_email: "newcustomer@example.com"
               })
               |> Ash.update(authorize?: false)

      assert {:ok, user} = Accounts.get_user_by_email("newcustomer@example.com", authorize?: false)
      assert user.name == "New Customer"
      assert to_string(user.email) == "newcustomer@example.com"

      assert order.user_id == user.id
    end

    test "keeps an existing user's name when the email already exists" do
      alias Edenflowers.Accounts.User

      {:ok, existing_user} = Edenflowers.Accounts.upsert_user("existing@example.com", "Old Name", authorize?: false)
      assert existing_user.name == "Old Name"

      order = Orders.create_for_checkout!(authorize?: false)

      assert {:ok, order} =
               order
               |> Ash.Changeset.for_update(:submit_contact_details, %{
                 customer_name: "Updated Name",
                 customer_email: "existing@example.com"
               })
               |> Ash.update(authorize?: false)

      {:ok, updated_user} = Accounts.get_user_by_email("existing@example.com", authorize?: false)
      assert updated_user.name == "Old Name"
      assert updated_user.id == existing_user.id

      assert order.user_id == existing_user.id
    end

    test "handles case-insensitive email matching" do
      alias Edenflowers.Accounts.User

      {:ok, user1} = Edenflowers.Accounts.upsert_user("customer@example.com", "Customer", authorize?: false)

      order = Orders.create_for_checkout!(authorize?: false)

      {:ok, order} =
        order
        |> Ash.Changeset.for_update(:submit_contact_details, %{
          customer_name: "Customer",
          customer_email: "CUSTOMER@EXAMPLE.COM"
        })
        |> Ash.update(authorize?: false)

      # The case-insensitive email field must match the existing user instead of creating another.
      assert order.user_id == user1.id

      all_users = Ash.read!(User, authorize?: false)
      matching_users = Enum.filter(all_users, fn u -> to_string(u.email) == "customer@example.com" end)
      assert length(matching_users) == 1
    end

    test "preserves user_id through subsequent step updates" do
      alias Edenflowers.Accounts.User

      order = Orders.create_for_checkout!(authorize?: false)

      {:ok, order} =
        order
        |> Ash.Changeset.for_update(:submit_contact_details, %{
          customer_name: "Test User",
          customer_email: "test@example.com"
        })
        |> Ash.update(authorize?: false)

      original_user_id = order.user_id
      {:ok, user} = Accounts.get_user_by_email("test@example.com", authorize?: false)
      assert original_user_id == user.id

      {:ok, order} =
        order
        |> Ash.Changeset.for_update(:submit_gift_options, %{gift: false})
        |> Ash.update(authorize?: false)

      assert order.user_id == original_user_id
    end

    test "allows nil customer_name but requires customer_email" do
      alias Edenflowers.Accounts.User

      order = Orders.create_for_checkout!(authorize?: false)

      assert {:ok, order} =
               order
               |> Ash.Changeset.for_update(:submit_contact_details, %{
                 customer_email: "nametest@example.com"
               })
               |> Ash.update(authorize?: false)

      {:ok, user} = Accounts.get_user_by_email("nametest@example.com", authorize?: false)
      assert is_nil(user.name)
      assert order.user_id == user.id

      order2 = Orders.create_for_checkout!(authorize?: false)

      assert {:error, %Ash.Error.Invalid{errors: [%{field: :customer_email}]}} =
               order2
               |> Ash.Changeset.for_update(:submit_contact_details, %{customer_name: "Test User"})
               |> Ash.update(authorize?: false)
    end
  end

  describe "Newsletter opt-in during checkout" do
    alias Edenflowers.Accounts.User
    alias Edenflowers.Pricing.Workers.SendNewsletterPromoEmail

    test "checkbox checked subscribes the user, hides the offer, and enqueues the welcome email worker" do
      order = Orders.create_for_checkout!(authorize?: false)

      assert {:ok, updated_order} =
               order
               |> Ash.Changeset.for_update(:submit_contact_details, %{
                 customer_name: "Subscriber",
                 customer_email: "subscriber@example.com",
                 newsletter_opt_in: true
               })
               |> Ash.update(authorize?: false)

      assert Ash.load!(updated_order, :newsletter_offer_hidden?, authorize?: false).newsletter_offer_hidden? == true

      {:ok, user} = Accounts.get_user_by_email("subscriber@example.com", authorize?: false, load: [:newsletter_promo])
      assert user.newsletter_opt_in == true

      assert updated_order.promotion_id == user.newsletter_promo_id
      assert updated_order.promotion_code == to_string(user.newsletter_promo.code)
      assert Decimal.equal?(updated_order.discount_rate, "0.15")

      assert_enqueued(
        worker: SendNewsletterPromoEmail,
        args: %{"email" => "subscriber@example.com", "locale" => order.locale, "welcome" => true}
      )
    end

    test "checkbox checked keeps a code already on the cart and still emails the welcome code" do
      promotion = generate(promotion(discount_rate: "0.20"))
      order = Orders.create_for_checkout!(authorize?: false)
      order = Orders.add_promotion_with_code!(order, to_string(promotion.code), authorize?: false)

      assert {:ok, updated_order} =
               order
               |> Ash.Changeset.for_update(:submit_contact_details, %{
                 customer_name: "Bargain",
                 customer_email: "bargain@example.com",
                 newsletter_opt_in: true
               })
               |> Ash.update(authorize?: false)

      assert updated_order.promotion_id == promotion.id

      assert_enqueued(
        worker: SendNewsletterPromoEmail,
        args: %{"email" => "bargain@example.com", "welcome" => true}
      )
    end

    test "checkbox checked by a lapsed subscriber applies their unused code" do
      {:ok, promo} = Edenflowers.Pricing.create_newsletter_promotion(authorize?: false)
      user = Ash.Seed.seed!(User, %{name: "Lapsed", email: "lapsed@example.com", newsletter_promo_id: promo.id})
      order = Orders.create_for_checkout!(authorize?: false)

      assert {:ok, updated_order} =
               order
               |> Ash.Changeset.for_update(:submit_contact_details, %{
                 customer_name: user.name,
                 customer_email: "lapsed@example.com",
                 newsletter_opt_in: true
               })
               |> Ash.update(authorize?: false)

      assert updated_order.promotion_id == promo.id
      assert_enqueued(worker: SendNewsletterPromoEmail, args: %{"email" => "lapsed@example.com", "welcome" => false})
    end

    test "checkbox unchecked leaves newsletter_opt_in false, the offer shown, and enqueues no job" do
      order = Orders.create_for_checkout!(authorize?: false)

      assert {:ok, updated_order} =
               order
               |> Ash.Changeset.for_update(:submit_contact_details, %{
                 customer_name: "Bystander",
                 customer_email: "bystander@example.com",
                 newsletter_opt_in: false
               })
               |> Ash.update(authorize?: false)

      assert Ash.load!(updated_order, :newsletter_offer_hidden?, authorize?: false).newsletter_offer_hidden? == false

      {:ok, user} = Accounts.get_user_by_email("bystander@example.com", authorize?: false)
      assert user.newsletter_opt_in == false

      refute_enqueued(worker: SendNewsletterPromoEmail)
    end

    test "a failed signup is logged and leaves the order submitted" do
      order = Orders.create_for_checkout!(authorize?: false)
      order = Ash.Seed.update!(order, %{locale: "xx"})

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:ok, updated_order} =
                   order
                   |> Ash.Changeset.for_update(:submit_contact_details, %{
                     customer_name: "Unlucky",
                     customer_email: "unlucky@example.com",
                     newsletter_opt_in: true
                   })
                   |> Ash.update(authorize?: false)

          assert updated_order.state == :gift_options
        end)

      assert log =~ "Newsletter opt-in for order #{order.id} failed"
      {:ok, user} = Accounts.get_user_by_email("unlucky@example.com", authorize?: false)
      refute user.newsletter_opt_in
      refute_enqueued(worker: SendNewsletterPromoEmail)
    end

    test "an already-subscribed user hides the offer even when the box is left unticked" do
      Ash.Seed.seed!(User, %{name: "Existing", email: "existing@example.com", newsletter_opt_in: true})
      order = Orders.create_for_checkout!(authorize?: false)

      assert {:ok, updated_order} =
               order
               |> Ash.Changeset.for_update(:submit_contact_details, %{
                 customer_name: "Existing",
                 customer_email: "existing@example.com",
                 newsletter_opt_in: false
               })
               |> Ash.update(authorize?: false)

      assert Ash.load!(updated_order, :newsletter_offer_hidden?, authorize?: false).newsletter_offer_hidden? == true
    end
  end

  describe "Promotion minimum cart total validation" do
    test "applies promotion when cart total meets minimum requirement" do
      tax_rate = generate(tax_rate(percentage: "0.255"))
      product = generate(product(tax_rate_id: tax_rate.id))
      product_variant = generate(product_variant(product_id: product.id, price: "25.00"))

      promotion = generate(promotion(discount_rate: "0.20", minimum_cart_total: "40.00"))

      order = Orders.create_for_checkout!(authorize?: false)

      generate(
        line_item(
          order_id: order.id,
          product_variant_id: product_variant.id,
          quantity: 2
        )
      )

      assert {:ok, order} =
               Orders.add_promotion_with_code(order, to_string(promotion.code),
                 authorize?: false,
                 load: [:items_subtotal, :items_total]
               )

      assert order.promotion_id == promotion.id
      assert Decimal.equal?(order.items_subtotal, "50.00")
      assert Decimal.equal?(order.items_total, "40.00")
    end

    test "rejects promotion when cart total is below minimum requirement" do
      tax_rate = generate(tax_rate(percentage: "0.255"))
      product = generate(product(tax_rate_id: tax_rate.id))
      product_variant = generate(product_variant(product_id: product.id, price: "15.00"))

      promotion = generate(promotion(discount_rate: "0.20", minimum_cart_total: "50.00"))

      order = Orders.create_for_checkout!(authorize?: false)

      generate(
        line_item(
          order_id: order.id,
          product_variant_id: product_variant.id,
          quantity: 2
        )
      )

      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               Orders.add_promotion_with_code(order, to_string(promotion.code), authorize?: false)

      assert error.message =~ "Cart total must be at least"
    end

    test "applies promotion when cart total exactly meets minimum requirement" do
      tax_rate = generate(tax_rate(percentage: "0.10"))
      product = generate(product(tax_rate_id: tax_rate.id))
      product_variant = generate(product_variant(product_id: product.id, price: "50.00"))

      promotion = generate(promotion(discount_rate: "0.15", minimum_cart_total: "50.00"))

      order = Orders.create_for_checkout!(authorize?: false)

      generate(
        line_item(
          order_id: order.id,
          product_variant_id: product_variant.id,
          quantity: 1
        )
      )

      assert {:ok, order} =
               Orders.add_promotion_with_code(order, to_string(promotion.code),
                 authorize?: false,
                 load: [:items_subtotal, :items_total]
               )

      assert order.promotion_id == promotion.id
      assert Decimal.equal?(order.items_subtotal, "50.00")
      assert Decimal.equal?(order.items_total, "42.50")
    end

    test "rejects promotion on an empty cart, as it is below the minimum" do
      promotion = generate(promotion(discount_rate: "0.10", minimum_cart_total: "20.00"))

      order = Orders.create_for_checkout!(authorize?: false)

      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               Orders.add_promotion_with_code(order, to_string(promotion.code), authorize?: false)

      assert error.message =~ "Cart total must be at least"
    end

    test "stops discounting once the cart drops below the minimum" do
      tax_rate = generate(tax_rate(percentage: "0.10"))
      product = generate(product(tax_rate_id: tax_rate.id))
      product_variant = generate(product_variant(product_id: product.id, price: "25.00"))

      promotion = generate(promotion(discount_rate: "0.20", minimum_cart_total: "50.00"))

      order = Orders.create_for_checkout!(authorize?: false)

      line_item =
        generate(line_item(order_id: order.id, product_variant_id: product_variant.id, quantity: 2))

      order = Orders.add_promotion_with_code!(order, to_string(promotion.code), authorize?: false)
      Orders.decrement_line_item!(line_item, authorize?: false)

      order = Ash.load!(order, [:promotion_applied?, :discount, :grand_total, line_items: [:total]], authorize?: false)

      assert order.promotion_id == promotion.id
      refute order.promotion_applied?
      assert Decimal.equal?(order.discount, "0")
      assert Decimal.equal?(order.grand_total, "25.00")
      assert [%{total: total}] = order.line_items
      assert Decimal.equal?(total, "25.00")
    end
  end

  describe "Order Step 3 - Fulfillment and delivery" do
    setup do
      tax_rate = generate(tax_rate())

      pickup_option =
        generate(
          fulfillment_option(
            tax_rate_id: tax_rate.id,
            name: "Store Pickup",
            fulfillment_method: :pickup,
            rate_type: :fixed,
            base_price: "5.00"
          )
        )

      delivery_fixed =
        generate(
          fulfillment_option(
            tax_rate_id: tax_rate.id,
            name: "Delivery - Fixed",
            fulfillment_method: :delivery,
            rate_type: :fixed,
            base_price: "10.00"
          )
        )

      delivery_dynamic =
        generate(
          fulfillment_option(
            tax_rate_id: tax_rate.id,
            name: "Delivery - Dynamic",
            fulfillment_method: :delivery,
            rate_type: :dynamic,
            base_price: "5.00",
            price_per_km: "2.00",
            free_dist_km: 3,
            max_dist_km: 15
          )
        )

      %{
        tax_rate: tax_rate,
        pickup_option: pickup_option,
        delivery_fixed: delivery_fixed,
        delivery_dynamic: delivery_dynamic
      }
    end

    test "save_step_3 requires fulfillment_date", %{pickup_option: pickup_option} do
      order = generate(order(state: :delivery))

      assert {:error, %Ash.Error.Invalid{errors: errors}} =
               order
               |> Ash.Changeset.for_update(:submit_delivery, %{
                 fulfillment_option_id: pickup_option.id,
                 contact_phone_number: "045 1234567"
               })
               |> Ash.update(authorize?: false)

      assert Enum.any?(errors, &(&1.field == :fulfillment_date))
    end

    test "save_step_3 requires a phone number", %{pickup_option: pickup_option} do
      order = generate(order(state: :delivery))

      assert {:error, %Ash.Error.Invalid{errors: errors}} =
               order
               |> Ash.Changeset.for_update(:submit_delivery, %{
                 fulfillment_option_id: pickup_option.id,
                 fulfillment_date: Date.add(Edenflowers.ShopTime.today(), 1)
               })
               |> Ash.update(authorize?: false)

      assert Enum.any?(errors, &(&1.field == :contact_phone_number))
    end

    test "save_step_3 stores the phone number in international format", %{pickup_option: pickup_option} do
      for {typed, stored} <- [
            {"040-123 45 67", "040 1234567"},
            {"+46 70 123 45 67", "+46 70 123 45 67"}
          ] do
        order = generate(order(state: :delivery))

        assert {:ok, order} =
                 order
                 |> Ash.Changeset.for_update(:submit_delivery, %{
                   fulfillment_option_id: pickup_option.id,
                   fulfillment_date: Date.add(Edenflowers.ShopTime.today(), 1),
                   contact_phone_number: typed
                 })
                 |> Ash.update(authorize?: false)

        assert order.customer_phone_number == stored
      end
    end

    test "save_step_3 rejects an invalid phone number", %{pickup_option: pickup_option} do
      order = generate(order(state: :delivery))

      assert {:error, %Ash.Error.Invalid{errors: errors}} =
               order
               |> Ash.Changeset.for_update(:submit_delivery, %{
                 fulfillment_option_id: pickup_option.id,
                 fulfillment_date: Date.add(Edenflowers.ShopTime.today(), 1),
                 contact_phone_number: "123"
               })
               |> Ash.update(authorize?: false)

      assert Enum.any?(errors, &(&1.field == :contact_phone_number))
    end

    test "save_step_3 with pickup clears delivery fields", %{pickup_option: pickup_option} do
      order = generate(order(state: :delivery))

      assert {:ok, order} =
               order
               |> Ash.Changeset.for_update(:submit_delivery, %{
                 fulfillment_option_id: pickup_option.id,
                 fulfillment_date: Date.add(Edenflowers.ShopTime.today(), 1),
                 contact_phone_number: "045 1234567"
               })
               |> Ash.update(authorize?: false)

      assert order.fulfillment_option_id == pickup_option.id
      assert order.fulfillment_fee == Decimal.new("5.00")
      assert order.state == :payment

      assert is_nil(order.delivery_address)
      assert is_nil(order.geocoded_address)
      assert is_nil(order.here_id)
      assert is_nil(order.distance)
      assert is_nil(order.position)
    end

    test "save_step_3 validates fulfillment_date is not in the past", %{pickup_option: pickup_option} do
      order = generate(order(state: :delivery))

      yesterday = Date.add(Edenflowers.ShopTime.today(), -1)

      assert {:error, %Ash.Error.Invalid{errors: errors}} =
               order
               |> Ash.Changeset.for_update(:submit_delivery, %{
                 fulfillment_option_id: pickup_option.id,
                 fulfillment_date: yesterday,
                 contact_phone_number: "045 1234567"
               })
               |> Ash.update(authorize?: false)

      assert Enum.any?(errors, &(&1.field == :fulfillment_date))
    end

    test "save_step_3 charges today's price again without geocoding an address it already located",
         %{delivery_dynamic: option} do
      Mox.verify_on_exit!()

      Mox.expect(Edenflowers.External.HereAPI.Mock, :geocode, 1, fn _query ->
        {:ok, {%{fi: "Kyrkvägen 5, Vasa", sv: "Kyrkvägen 5, Vasa"}, "63.09,21.61", "here:1"}}
      end)

      Mox.expect(Edenflowers.External.HereAPI.Mock, :route_distance, 1, fn _position -> {:ok, 8_000} end)

      submit = fn order ->
        order
        |> Ash.Changeset.for_update(:submit_delivery, %{
          fulfillment_option_id: option.id,
          delivery_address: "Kyrkvägen 5",
          fulfillment_date: Date.add(Edenflowers.ShopTime.today(), 1),
          contact_phone_number: "045 1234567"
        })
        |> Ash.update!(authorize?: false)
      end

      order = submit.(generate(order(state: :delivery)))
      assert order.quoted_fulfillment_fee == Decimal.new("21.00")

      Ash.Seed.update!(option, %{base_price: Decimal.new("6.00")})
      order = order |> Ash.Changeset.for_update(:return_to_delivery) |> Ash.update!(authorize?: false) |> submit.()

      assert order.quoted_fulfillment_fee == Decimal.new("22.00")
      assert order.distance == 8_000
    end

    test "save_step_3 tells the customer why an address can't be delivered to", %{delivery_dynamic: option} do
      Mox.stub(Edenflowers.External.HereAPI.Mock, :geocode, fn _query ->
        {:ok, {%{fi: "Far away 1", sv: "Far away 1"}, "64.0,22.0", "here:2"}}
      end)

      Mox.stub(Edenflowers.External.HereAPI.Mock, :route_distance, fn _position -> {:ok, 50_000} end)

      assert {:error, %Ash.Error.Invalid{errors: errors}} =
               generate(order(state: :delivery))
               |> Ash.Changeset.for_update(:submit_delivery, %{
                 fulfillment_option_id: option.id,
                 delivery_address: "Far away 1",
                 fulfillment_date: Date.add(Edenflowers.ShopTime.today(), 1),
                 contact_phone_number: "045 1234567"
               })
               |> Ash.update(authorize?: false)

      assert [%{message: "Outside delivery range"}] = Enum.filter(errors, &(&1.field == :delivery_address))
    end

    test "save_step_3 reports an unknown option instead of raising" do
      order = generate(order(state: :delivery))

      assert {:error, %Ash.Error.Invalid{errors: errors}} =
               order
               |> Ash.Changeset.for_update(:submit_delivery, %{
                 fulfillment_option_id: Ash.UUID.generate(),
                 fulfillment_date: Date.add(Edenflowers.ShopTime.today(), 1)
               })
               |> Ash.update(authorize?: false)

      assert Enum.any?(errors, &(&1.field == :fulfillment_option_id))
    end
  end

  describe "Order state transitions" do
    test "a zero payment leaves payment_status pending" do
      order =
        generate(order(state: :payment, payment_intent_id: "pi_test", quoted_fulfillment_fee: Decimal.new("10.00")))

      log =
        capture_log(fn ->
          assert {:ok, order} =
                   Orders.finalize_checkout(order.id, order.payment_intent_id, %{amount_paid: "0.00"},
                     authorize?: false
                   )

          assert order.payment_status == :pending
        end)

      assert log =~ "Amount mismatch for order #{order.id}"
    end

    test "cannot finalize order already in :order state" do
      order = generate(order(state: :placed, payment_intent_id: "pi_test"))

      assert {:error, error} =
               Orders.finalize_checkout(order.id, order.payment_intent_id, %{amount_paid: "0.00"}, authorize?: false)

      assert %Ash.Error.Invalid{} = error
    end
  end

  describe "what an order owes" do
    defp payment_view(order) do
      Ash.load!(order, [:balance, :payment_status, :payable?], authorize?: false, reuse_values?: false)
    end

    defp cancel(order), do: Ash.Seed.update!(order, %{fulfillment_status: :cancelled})

    test "any update that reprices a placed order keeps its stored total" do
      order = placed_order(paid: true)

      # An action that knows nothing of the snapshot, as a future one might.
      order
      |> Ash.Changeset.for_update(:update_florist_note, %{florist_note: "Rush"}, authorize?: false)
      |> Ash.Changeset.force_change_attribute(:quoted_fulfillment_fee, Decimal.new("10.00"))
      |> Ash.update!()

      assert_stores_live_grand_total(order)
      assert Decimal.equal?(payment_view(order).balance, "5.50")
    end

    test "an order edited up after it was paid has the difference to collect" do
      order = placed_order(paid: true)
      [line_item] = Ash.load!(order, :line_items, authorize?: false).line_items
      line_item |> Ash.Changeset.for_update(:set_quantity, %{quantity: 3}) |> Ash.update!(authorize?: false)

      assert_stores_live_grand_total(order)
      order = payment_view(order)
      assert Decimal.equal?(order.balance, "42.00")
      assert order.payment_status == :pending
      assert order.payable?
    end

    test "payment status" do
      assert payment_view(placed_order(paid: "40.00")).payment_status == :pending
      assert payment_view(placed_order(refunded: true)).payment_status == :refunded
      assert payment_view(cancel(placed_order())).payment_status == nil
      assert payment_view(cancel(placed_order(paid: true))).payment_status == :paid
    end

    test "the payment link charges nothing once the order is cancelled or refunded" do
      assert payment_view(placed_order(paid: "40.00")).payable?
      refute payment_view(cancel(placed_order(paid: "40.00"))).payable?
      refute payment_view(placed_order(refunded: true)).payable?
    end
  end

  describe "Order reset action" do
    test "reset clears all checkout fields and returns to step 1" do
      tax_rate = generate(tax_rate())

      fulfillment_option =
        generate(
          fulfillment_option(
            tax_rate_id: tax_rate.id,
            name: "Pickup",
            fulfillment_method: :pickup,
            rate_type: :fixed,
            base_price: "5.00"
          )
        )

      promotion = generate(promotion(minimum_cart_total: "0"))

      order =
        generate(
          order(
            state: :payment,
            customer_name: "Test Customer",
            customer_email: "test@example.com",
            gift: true,
            recipient_name: "Recipient",
            card_message: "With love",
            customer_phone_number: "+358407654321",
            recipient_phone_number: "+358401234567",
            delivery_address: "Test Address",
            delivery_instructions: "Ring twice",
            fulfillment_date: Date.add(Edenflowers.ShopTime.today(), 1),
            quoted_fulfillment_fee: "5.00",
            geocoded_address: "Calculated Address",
            here_id: "here123",
            distance: 5000,
            position: "60.1699,24.9384",
            promotion_id: promotion.id,
            fulfillment_option_id: fulfillment_option.id
          )
        )

      assert {:ok, reset_order} = Orders.restart_checkout(order, authorize?: false)

      assert reset_order.state == :contact_details
      assert is_nil(reset_order.customer_name)
      assert is_nil(reset_order.customer_email)
      assert reset_order.gift == false
      assert is_nil(reset_order.recipient_name)
      assert is_nil(reset_order.card_message)
      assert is_nil(reset_order.customer_phone_number)
      assert is_nil(reset_order.recipient_phone_number)
      assert is_nil(reset_order.delivery_address)
      assert is_nil(reset_order.delivery_instructions)
      assert is_nil(reset_order.fulfillment_date)
      assert is_nil(reset_order.fulfillment_fee)
      assert is_nil(reset_order.geocoded_address)
      assert is_nil(reset_order.here_id)
      assert is_nil(reset_order.distance)
      assert is_nil(reset_order.position)
      assert is_nil(reset_order.promotion_id)
      assert is_nil(reset_order.fulfillment_option_id)
      assert Ash.load!(reset_order, :newsletter_offer_hidden?, authorize?: false).newsletter_offer_hidden? == false
    end

    test "reset keeps the PaymentIntent and who is paying, so a payment in flight still reaches them" do
      {:ok, user} = Edenflowers.Accounts.upsert_user("paying@example.com", "Paying Customer", authorize?: false)

      order =
        generate(
          order(
            state: :payment,
            customer_name: "Paying Customer",
            customer_email: "paying@example.com",
            user_id: user.id,
            recipient_name: "Recipient",
            payment_intent_id: "pi_in_flight"
          )
        )

      assert {:ok, reset_order} = Orders.restart_checkout(order, authorize?: false)

      assert reset_order.state == :contact_details
      assert reset_order.payment_intent_id == "pi_in_flight"
      assert reset_order.customer_name == "Paying Customer"
      assert reset_order.customer_email == "paying@example.com"
      assert reset_order.user_id == user.id
      assert is_nil(reset_order.recipient_name)
    end

    test "reset destroys all line items, including any leftover card" do
      tax_rate = generate(tax_rate())
      product = generate(product(tax_rate_id: tax_rate.id))
      variant = generate(product_variant(product_id: product.id))

      cards_category = generate(product_category(slug: "cards"))
      card_product = generate(product(product_category_id: cards_category.id, tax_rate_id: tax_rate.id))

      order = gift_order_with_card(card_product, :medium)
      generate(line_item(order_id: order.id, product_variant_id: variant.id, quantity: 2))

      order = Ash.load!(order, [:line_items], authorize?: false)
      assert length(order.line_items) == 2

      assert {:ok, reset_order} = Orders.restart_checkout(order, authorize?: false)
      reset_order = Ash.load!(reset_order, [:line_items, :cart_effectively_empty?], authorize?: false)

      assert reset_order.line_items == []
      assert reset_order.cart_effectively_empty? == true
    end
  end

  describe "Orders.remove_line_item action" do
    test "removes a single line item without resetting checkout when others remain" do
      tax_rate = generate(tax_rate())
      product = generate(product(tax_rate_id: tax_rate.id))
      variant_1 = generate(product_variant(product_id: product.id))
      variant_2 = generate(product_variant(product_id: product.id))

      order =
        generate(
          order(
            state: :delivery,
            customer_name: "Keep Me",
            customer_email: "keep@example.com"
          )
        )

      to_remove = generate(line_item(order_id: order.id, product_variant_id: variant_1.id, quantity: 1))
      _keep = generate(line_item(order_id: order.id, product_variant_id: variant_2.id, quantity: 1))

      Phoenix.PubSub.subscribe(Edenflowers.PubSub, "order:checkout_restarted:#{order.id}")

      assert {:ok, updated} =
               Orders.remove_line_item(order, to_remove.id,
                 authorize?: false,
                 load: [:line_items, :cart_effectively_empty?]
               )

      assert updated.state == :delivery
      assert updated.customer_name == "Keep Me"
      assert length(updated.line_items) == 1
      refute updated.cart_effectively_empty?
      refute_receive %Phoenix.Socket.Broadcast{topic: _}, 100
    end

    test "removing the last non-card line item resets checkout fields" do
      tax_rate = generate(tax_rate())
      product = generate(product(tax_rate_id: tax_rate.id))
      variant = generate(product_variant(product_id: product.id))

      order =
        generate(
          order(
            state: :payment,
            customer_name: "Stale Customer",
            customer_email: "stale@example.com",
            recipient_name: "Recipient"
          )
        )

      line_item = generate(line_item(order_id: order.id, product_variant_id: variant.id, quantity: 1))

      Phoenix.PubSub.subscribe(Edenflowers.PubSub, "order:checkout_restarted:#{order.id}")

      assert {:ok, updated} = Orders.remove_line_item(order, line_item.id, authorize?: false, load: [:line_items])

      assert updated.state == :contact_details
      assert is_nil(updated.customer_name)
      assert is_nil(updated.customer_email)
      assert is_nil(updated.recipient_name)
      assert updated.line_items == []
      assert_receive %Phoenix.Socket.Broadcast{topic: topic}
      assert topic == "order:checkout_restarted:#{order.id}"
    end
  end

  describe "one_item_left? and checkout_details_saved? calculations" do
    defp cart_with(order_opts, item_count) do
      order = generate(order(order_opts))

      for _ <- 1..item_count do
        variant = generate(product_variant(product_id: generate(product()).id))
        generate(line_item(order_id: order.id, product_variant_id: variant.id))
      end

      Ash.load!(order, [:one_item_left?, :checkout_details_saved?], authorize?: false)
    end

    test "a fresh cart has nothing saved for a checkout restart to lose" do
      refute cart_with([], 1).checkout_details_saved?
    end

    test "saved contact details, a later step or a promotion code would be lost" do
      assert cart_with([customer_email: "jane@example.com"], 1).checkout_details_saved?
      assert cart_with([customer_name: "Jane"], 1).checkout_details_saved?
      assert cart_with([state: :delivery], 1).checkout_details_saved?
      assert cart_with([promotion_id: generate(promotion()).id], 1).checkout_details_saved?
    end

    test "only the last item's removal restarts checkout" do
      assert cart_with([], 1).one_item_left?
      refute cart_with([], 2).one_item_left?
    end
  end

  describe "cart_effectively_empty? calculation" do
    test "true when the only remaining line item is a card" do
      tax_rate = generate(tax_rate())
      cards_category = generate(product_category(slug: "cards"))
      card_product = generate(product(product_category_id: cards_category.id, tax_rate_id: tax_rate.id))

      order = gift_order_with_card(card_product, :medium)
      order = Ash.load!(order, [:cart_effectively_empty?], authorize?: false)

      assert order.cart_effectively_empty? == true
    end
  end

  describe "add_ons_only? calculation" do
    setup do
      add_ons = generate(product_category(add_on: true))
      chocolate = generate(product(product_category_id: add_ons.id))
      card = generate(product(product_category_id: add_ons.id))
      flowers = generate(product())

      %{
        chocolate_variant: generate(product_variant(product_id: chocolate.id)),
        card_variant: generate(product_variant(product_id: card.id)),
        flowers_variant: generate(product_variant(product_id: flowers.id))
      }
    end

    test "true when the cart holds only add-ons", ctx do
      order = generate(order())
      Orders.add_line_item!(order.id, ctx.chocolate_variant.id, 1, authorize?: false)
      Orders.add_line_item!(order.id, ctx.card_variant.id, 1, %{is_card: true}, authorize?: false)

      assert Ash.load!(order, :add_ons_only?, authorize?: false).add_ons_only?
    end

    test "false once flowers are in the cart", ctx do
      order = generate(order())
      Orders.add_line_item!(order.id, ctx.chocolate_variant.id, 1, authorize?: false)
      Orders.add_line_item!(order.id, ctx.flowers_variant.id, 1, authorize?: false)

      refute Ash.load!(order, :add_ons_only?, authorize?: false).add_ons_only?
    end

    test "false for an empty cart" do
      order = generate(order())

      refute Ash.load!(order, :add_ons_only?, authorize?: false).add_ons_only?
    end
  end

  describe "Order update_locale action" do
    test "rejects locale that is not in the configured set" do
      order = Orders.create_for_checkout!(authorize?: false)

      assert {:error, error} = Orders.update_locale(order, "en-US", authorize?: false)
      assert %Ash.Error.Invalid{} = error
    end

    test "renames the cart's lines in the new locale" do
      order = Orders.create_for_checkout!(authorize?: false)

      product =
        generate(
          product(
            name: "Bouquet of the week",
            translations: %{"sv-FI": %{name: "Veckans bukett"}, fi: %{name: "Viikon kimppu"}}
          )
        )

      variant = generate(product_variant(product_id: product.id))
      line = Orders.add_line_item!(order.id, variant.id, 1, authorize?: false)
      assert line.product_name == "Veckans bukett"

      Orders.update_locale!(order, "fi", authorize?: false)

      assert Ash.reload!(line, authorize?: false).product_name == "Viikon kimppu"

      Orders.update_locale!(order, "en-GB", authorize?: false)
      assert Ash.reload!(line, authorize?: false).product_name == "Bouquet of the week"
    end
  end

  describe "Card line items via Order" do
    setup do
      tax_rate = generate(tax_rate())
      cards_category = generate(product_category(slug: "cards", visibility: :public))

      card_product =
        generate(product(product_category_id: cards_category.id, tax_rate_id: tax_rate.id, draft: false))

      card_variant_a = generate(product_variant(product_id: card_product.id, size: :small, draft: false))
      card_variant_b = generate(product_variant(product_id: card_product.id, size: :large, draft: false))

      order = Orders.create_for_checkout!(authorize?: false)

      %{order: order, card_variant_a: card_variant_a, card_variant_b: card_variant_b}
    end

    test "add_card replaces an existing card line item rather than appending", %{
      order: order,
      card_variant_a: card_variant_a,
      card_variant_b: card_variant_b
    } do
      {:ok, _} = Orders.add_card(order, card_variant_a.id, authorize?: false, load: [:line_items])
      assert {:ok, order} = Orders.add_card(order, card_variant_b.id, authorize?: false, load: [:line_items])

      cards = Enum.filter(order.line_items, & &1.is_card)
      assert length(cards) == 1
      assert hd(cards).product_variant_id == card_variant_b.id
      assert hd(cards).variant_size == card_variant_b.size
    end

    test "remove_card destroys the card line item and clears card_message", %{
      card_variant_a: card_variant_a
    } do
      gift_order = generate(order(state: :gift_options, gift: true))

      {:ok, with_card} = Orders.add_card(gift_order, card_variant_a.id, authorize?: false, load: [:line_items])

      with_message =
        with_card
        |> Ash.Changeset.for_update(:submit_gift_options, %{
          gift: true,
          recipient_name: "Jane",
          card_message: "Hello"
        })
        |> Ash.update!(authorize?: false)

      assert with_message.card_message == "Hello"

      assert {:ok, order} = Orders.remove_card(with_message, authorize?: false, load: [:line_items])

      refute Enum.any?(order.line_items, & &1.is_card)
      assert is_nil(order.card_message)
    end

    test "remove_line_item on the card also clears card_message", %{card_variant_a: card_variant_a} do
      gift_order = generate(order(state: :gift_options, gift: true))
      # A bouquet stays in the cart, so removing the card doesn't restart checkout.
      bouquet = generate(product_variant(product_id: generate(product()).id))
      generate(line_item(order_id: gift_order.id, product_variant_id: bouquet.id, quantity: 1))
      {:ok, with_card} = Orders.add_card(gift_order, card_variant_a.id, authorize?: false, load: [:line_items])

      with_message =
        with_card
        |> Ash.Changeset.for_update(:submit_gift_options, %{gift: true, recipient_name: "Jane", card_message: "Hello"})
        |> Ash.update!(authorize?: false)

      card = Enum.find(with_card.line_items, & &1.is_card)

      assert {:ok, order} =
               Orders.remove_line_item(with_message, card.id, authorize?: false, load: [:line_items])

      refute Enum.any?(order.line_items, & &1.is_card)
      assert is_nil(order.card_message)
    end

    test "remove_card is a no-op when there is no card line item", %{order: order} do
      order = Orders.get_order_for_checkout!(order.id, authorize?: false)
      refute Enum.any?(order.line_items, & &1.is_card)

      assert {:ok, order} = Orders.remove_card(order, authorize?: false, load: [:line_items])
      refute Enum.any?(order.line_items, & &1.is_card)
    end
  end

  describe "add_payment_intent_id policy" do
    test "guest can attach payment intent during checkout" do
      order = generate(order(state: :payment, quoted_fulfillment_fee: "1.00"))

      assert {:ok, updated} = Orders.add_payment_intent_id(order, "pi_guest_test", actor: nil)
      assert updated.payment_intent_id == "pi_guest_test"
    end

    test "system actor can attach payment intent during checkout" do
      order = generate(order(state: :payment, quoted_fulfillment_fee: "1.00"))

      assert {:ok, updated} =
               Orders.add_payment_intent_id(order, "pi_system_test", actor: %{system: true})

      assert updated.payment_intent_id == "pi_system_test"
    end

    test "cannot attach payment intent to a placed order" do
      order = generate(order(state: :placed, payment_intent_id: "pi_old"))

      assert {:error, error} = Orders.add_payment_intent_id(order, "pi_new", actor: nil)
      assert match?(%Ash.Error.Forbidden{}, error) or match?(%Ash.Error.Invalid{}, error)
    end

    test "cannot attach payment intent to a cancelled order" do
      order = generate(order(state: :placed, quoted_fulfillment_fee: "1.00", fulfillment_status: :cancelled))

      assert {:error, %Ash.Error.Invalid{} = error} =
               Orders.add_payment_intent_id(order, "pi_new", actor: %{system: true})

      assert Exception.message(error) =~ "is not payable"
    end
  end

  describe "Config snapshots are frozen on placed orders" do
    # These tests simulate config drift by bypassing Ash and writing directly
    # via Ecto — the snapshot must hold even if config is edited that way.
    test "promotion discount_rate is snapshotted and immune to later edits" do
      tax_rate = generate(tax_rate())
      product = generate(product(tax_rate_id: tax_rate.id))
      variant = generate(product_variant(product_id: product.id, price: "100.00"))
      promotion = generate(promotion(discount_rate: "0.20", minimum_cart_total: "0"))

      order = Orders.create_for_checkout!(authorize?: false)

      generate(line_item(order_id: order.id, product_variant_id: variant.id, quantity: 1))

      {:ok, order} = Orders.add_promotion_with_code(order, to_string(promotion.code), authorize?: false)
      assert Decimal.equal?(order.discount_rate, Decimal.new("0.20"))

      Edenflowers.Repo.update_all(
        from(p in "promotions", where: p.id == ^Ecto.UUID.dump!(promotion.id)),
        set: [discount_rate: Decimal.new("0.99")]
      )

      order = Orders.get_order_for_checkout!(order.id, authorize?: false)
      assert Decimal.equal?(order.discount_rate, Decimal.new("0.20"))

      [line_item] = order.line_items
      line_item = Ash.load!(line_item, [:discount], authorize?: false)
      assert Decimal.equal?(line_item.discount, Decimal.new("20.00"))
    end

    test "clearing the promotion clears the snapshotted percentage" do
      promotion = generate(promotion(discount_rate: "0.20", minimum_cart_total: "0"))
      order = Orders.create_for_checkout!(authorize?: false)

      {:ok, order} = Orders.add_promotion_with_code(order, to_string(promotion.code), authorize?: false)
      assert Decimal.equal?(order.discount_rate, Decimal.new("0.20"))

      {:ok, order} = Orders.clear_promotion(order, authorize?: false)
      assert is_nil(order.discount_rate)
    end

    test "fulfillment_tax_rate is snapshotted and immune to later edits" do
      tax_rate = generate(tax_rate(percentage: "0.10"))

      option =
        generate(
          fulfillment_option(
            fulfillment_method: :pickup,
            rate_type: :fixed,
            base_price: "10.00",
            tax_rate_id: tax_rate.id
          )
        )

      order = Orders.create_for_checkout!(authorize?: false)

      {:ok, order} = Orders.update_fulfillment_option(order, option.id, authorize?: false)
      assert Decimal.equal?(order.fulfillment_tax_rate, Decimal.new("0.10"))

      Edenflowers.Repo.update_all(
        from(t in "tax_rates", where: t.id == ^Ecto.UUID.dump!(tax_rate.id)),
        set: [percentage: Decimal.new("0.25")]
      )

      order = Orders.get_order_for_checkout!(order.id, authorize?: false)
      assert Decimal.equal?(order.fulfillment_tax_rate, Decimal.new("0.10"))
    end

    test "promotion name and code are snapshotted and immune to later edits" do
      promotion =
        generate(
          promotion(
            name: "Spring Sale",
            code: "SPRING20",
            discount_rate: "0.20",
            minimum_cart_total: "0"
          )
        )

      order = Orders.create_for_checkout!(authorize?: false)
      {:ok, order} = Orders.add_promotion_with_code(order, to_string(promotion.code), authorize?: false)

      assert order.promotion_name == "Spring Sale"
      assert order.promotion_code == "SPRING20"

      Edenflowers.Repo.update_all(
        from(p in "promotions", where: p.id == ^Ecto.UUID.dump!(promotion.id)),
        set: [name: "Renamed", code: "RENAMED"]
      )

      order = Orders.get_order_for_checkout!(order.id, authorize?: false)
      assert order.promotion_name == "Spring Sale"
      assert order.promotion_code == "SPRING20"
    end

    test "fulfillment option name is snapshotted and immune to later edits" do
      tax_rate = generate(tax_rate(percentage: "0.10"))

      option =
        generate(
          fulfillment_option(
            name: "Pickup at Studio",
            fulfillment_method: :pickup,
            rate_type: :fixed,
            base_price: "5.00",
            tax_rate_id: tax_rate.id
          )
        )

      order = Orders.create_for_checkout!(authorize?: false)
      {:ok, order} = Orders.update_fulfillment_option(order, option.id, authorize?: false)

      assert order.fulfillment_option_name == "Pickup at Studio"

      Edenflowers.Repo.update_all(
        from(o in "fulfillment_options", where: o.id == ^Ecto.UUID.dump!(option.id)),
        set: [name: "Renamed Option"]
      )

      order = Orders.get_order_for_checkout!(order.id, authorize?: false)
      assert order.fulfillment_option_name == "Pickup at Studio"
    end

    test "changing the fulfillment option re-snapshots method and tax percentage" do
      vat_low = generate(tax_rate(percentage: "0.10"))
      vat_high = generate(tax_rate(percentage: "0.25"))

      pickup =
        generate(
          fulfillment_option(
            fulfillment_method: :pickup,
            rate_type: :fixed,
            base_price: "5.00",
            tax_rate_id: vat_low.id
          )
        )

      delivery =
        generate(
          fulfillment_option(
            fulfillment_method: :delivery,
            rate_type: :fixed,
            base_price: "15.00",
            tax_rate_id: vat_high.id
          )
        )

      order = Orders.create_for_checkout!(authorize?: false)

      {:ok, order} = Orders.update_fulfillment_option(order, pickup.id, authorize?: false)
      assert order.fulfillment_method == :pickup
      assert Decimal.equal?(order.fulfillment_tax_rate, Decimal.new("0.10"))

      {:ok, order} = Orders.update_fulfillment_option(order, delivery.id, authorize?: false)
      assert order.fulfillment_method == :delivery
      assert Decimal.equal?(order.fulfillment_tax_rate, Decimal.new("0.25"))
    end
  end
end
