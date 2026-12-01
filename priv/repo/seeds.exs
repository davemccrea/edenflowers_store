# This script builds development fixtures on top of the production seed. Run it with:
#
#     just seed-db
#
# The fixtures cover each feature or variation the store and admin show. Add a new
# fixture only when it shows something none of the existing ones do.

alias Edenflowers.Accounts
alias Edenflowers.Accounts.User
alias Edenflowers.Actors
alias Edenflowers.Repo
alias Edenflowers.Catalog.ProductCategory
alias Edenflowers.Catalog.{Product, ProductVariant}
alias Edenflowers.Courses.{Course, CourseRegistration}
alias Edenflowers.Fulfillment.{Availability, Fee, FulfillmentOption, Weekday}
alias Edenflowers.Orders.{Order, LineItem}
alias Edenflowers.Payments.Payment
alias Edenflowers.Orders.Calculations.Vat
alias Edenflowers.Pricing.{TaxRate, Promotion}
alias Edenflowers.Expenses.Expense

alias Edenflowers.External.StripeAPI

require Ash.Query

# With `just seed-db --stripe`, every seeded Stripe payment, refund and
# subscription customer is created in Stripe test mode. Without it, nothing
# calls Stripe and the ids are made up. Stripe can't backdate, so its objects
# are all dated the day of seeding while the seeded payments keep their
# relative dates: the monthly report's Stripe sheet only matches this month.
seed_stripe? = Process.get(:seed_stripe, false)

if seed_stripe? and not String.starts_with?(Application.fetch_env!(:stripity_stripe, :api_key), "sk_test_") do
  raise "Seeding with Stripe needs a test-mode key (sk_test_…). Nothing was written."
end

# This helper returns a PaymentIntent confirmed with Stripe's test card for the
# requested brand, or a made-up PaymentIntent with the same fields.
seed_payment_intent = fn amount, card_brand, metadata ->
  cents = StripeAPI.to_stripe_amount(amount)

  if seed_stripe? do
    {:ok, payment_intent} =
      StripeAPI.charge_off_session(
        cents,
        %{payment_method: "pm_card_#{card_brand}", metadata: metadata},
        "seed-#{Ecto.UUID.generate()}"
      )

    payment_intent
  else
    %{id: "pi_seed_#{:crypto.strong_rand_bytes(4) |> Base.encode16()}", amount_received: cents, metadata: metadata}
  end
end

# This helper refunds a seeded Stripe payment in full and records it as the webhook would.
seed_refund = fn payment, fake_id ->
  cents = StripeAPI.to_stripe_amount(payment.amount)

  refund =
    if seed_stripe? do
      {:ok, refund} = StripeAPI.create_refund(payment.payment_intent_id, cents, "seed-#{Ecto.UUID.generate()}")
      refund
    else
      %{id: fake_id, payment_intent: payment.payment_intent_id, amount: cents, status: "succeeded"}
    end

  # The refund.created webhook can record it first.
  {:ok, outcome} = Edenflowers.Payments.record_stripe_refund(refund)
  true = outcome in [:recorded, :already_recorded]
end

Code.eval_file("seeds/production.exs", __DIR__)
Code.eval_file("seeds/cards.exs", __DIR__)

# Every date below is relative to today in the shop's time zone, so a fresh seed
# always looks like the shop's recent past and near future.
now = DateTime.now!("Europe/Helsinki")
today = DateTime.to_date(now)

# The latest `month`/`day` before today, and the next one after it.
last_on = fn month, day ->
  date = Date.new!(today.year, month, day)
  if Date.before?(date, today), do: date, else: Date.new!(today.year - 1, month, day)
end

next_on = fn month, day ->
  date = Date.new!(today.year, month, day)
  if Date.after?(date, today), do: date, else: Date.new!(today.year + 1, month, day)
end

# Ash.Seed skips the actions, so draw from the same sequence they use.
next_reference = fn ->
  %{rows: [[reference]]} = Repo.query!("SELECT nextval('reference_seq')::text")
  reference
end

tax_rate = Ash.get!(TaxRate, %{name: "Standard 25.5%"}, authorize?: false)
reduced_tax_rate = Ash.get!(TaxRate, %{name: "Reduced 13.5%"}, authorize?: false)

category = fn slug -> Ash.get!(ProductCategory, %{slug: slug}, authorize?: false) end
bouquets_category = category.("bouquets")

# `details` maps a size to the details its category's product type shows.
create_product = fn attrs, prices, details ->
  product =
    Ash.Changeset.for_create(
      Product,
      :create,
      Map.merge(
        %{
          tax_rate_id: tax_rate.id,
          photo_slugs: ["https://placehold.co/1000x1250", "https://placehold.co/1000x1250?text=Side"],
          description:
            "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed do eiusmod tempor incididunt ut labore et dolore magna aliqua.",
          draft: false
        },
        attrs
      )
    )
    |> Ash.create!(authorize?: false)

  for {size, price} <- prices do
    Ash.Changeset.for_create(
      ProductVariant,
      :create,
      Map.merge(%{product_id: product.id, price: price, size: size, draft: false}, Map.get(details, size, %{}))
    )
    |> Ash.create!(authorize?: false)
  end

  product
end

bouquet_prices = [small: "40", medium: "50", large: "60"]

bouquet_details = %{
  small: %{height_cm: "30–40", stem_count: "10–12"},
  medium: %{height_cm: "40–50", stem_count: "15–20"},
  large: %{height_cm: "50–60", stem_count: "25–30"}
}

create_product.(
  %{product_category_id: bouquets_category.id, name: "Bouquet 1", featured: true, free_delivery: true},
  bouquet_prices,
  bouquet_details
)

# One size has only a height because the florist sometimes leaves the stem count blank.
create_product.(
  %{product_category_id: bouquets_category.id, name: "Bouquet 2", featured: true},
  bouquet_prices,
  %{bouquet_details | large: %{height_cm: "50–60"}}
)

create_product.(
  %{product_category_id: category.("plants").id, name: "Plant"},
  [small: "18", medium: "32", large: "55"],
  %{
    small: %{height_cm: "20–25", pot_cm: "12"},
    medium: %{height_cm: "40–50", pot_cm: "17"},
    large: %{height_cm: "80–90", pot_cm: "24"}
  }
)

# Each variant is one of a kind, and the small one has sold, so the Overview flags it as sold out.
pre_loved =
  create_product.(
    %{product_category_id: category.("pre-loved").id, name: "Pre-Loved Item"},
    [small: "15", medium: "25"],
    %{}
  )

ProductVariant
|> Ash.Query.filter(product_id == ^pre_loved.id)
|> Ash.read!(authorize?: false)
|> Enum.each(&Ash.Seed.update!(&1, %{stock_quantity: if(&1.size == :small, do: 0, else: 1)}))

# Chocolate is an add-on: it shows in the store but can only be checked out
# alongside flowers.
chocolate_category =
  Ash.Changeset.for_create(ProductCategory, :create, %{
    name: "Chocolate",
    slug: "chocolate",
    visibility: :public,
    add_on: true,
    product_type: :chocolate,
    description: "Handmade chocolates to go with your flowers.",
    translations: %{
      "sv-FI": %{name: "Choklad", description: "Handgjord choklad till dina blommor."},
      fi: %{name: "Suklaa", description: "Käsintehtyä suklaata kukkiesi kanssa."}
    }
  })
  |> Ash.create!(authorize?: false)

# The truffles come in one size, so their page has no size to choose.
create_product.(
  %{
    product_category_id: chocolate_category.id,
    tax_rate_id: reduced_tax_rate.id,
    name: "Dark Chocolate Truffles",
    description: "A box of handmade chocolates, sold with a bouquet."
  },
  [{nil, "8"}],
  %{nil => %{weight_g: "120", pieces: "9"}}
)

# Its one product is a draft, so the store shows an empty collection and the
# admin a draft product.
wreaths_category =
  Ash.Changeset.for_create(ProductCategory, :create, %{
    name: "Wreaths",
    slug: "wreaths",
    visibility: :public,
    product_type: :wreath,
    description: "Seasonal wreaths for doors and tables.",
    translations: %{
      "sv-FI": %{name: "Kransar", description: "Säsongens kransar för dörrar och bord."},
      fi: %{name: "Seppeleet", description: "Kauden seppeleitä oviin ja pöydille."}
    }
  })
  |> Ash.create!(authorize?: false)

create_product.(
  %{product_category_id: wreaths_category.id, name: "Advent Wreath", draft: true},
  [medium: "65"],
  %{medium: %{diameter_cm: "35"}}
)

create_product.(
  %{
    product_category_id: bouquets_category.id,
    name: "Florist's choice bouquet",
    description:
      "A florist's-choice bouquet of whatever is best that week. Buy one, or subscribe to have it delivered every one, two or four weeks.",
    translations: %{
      "sv-FI": %{
        name: "Floristens val",
        description:
          "En bukett av veckans finaste blommor, vald av floristen. Köp en, eller prenumerera och få den levererad varje, varannan eller var fjärde vecka."
      },
      fi: %{
        name: "Floristin valinta",
        description:
          "Floristin valitsema kimppu viikon parhaista kukista. Osta yksi tai tilaa se toimitettavaksi viikon, kahden tai neljän viikon välein."
      }
    },
    featured: true,
    position: 0,
    free_delivery: true,
    subscribable: true
  },
  [small: "45", medium: "60", large: "75"],
  bouquet_details
)

# These promotions cover each state in the admin list: running, ended, not
# started yet, and used up. The overdue order below uses the last promotion's only redemption.
for attrs <- [
      %{
        name: "Welcome offer, 15% off",
        code: "WELCOME15",
        discount_rate: "0.15",
        minimum_cart_total: "30.00",
        start_date: nil,
        expiration_date: Date.add(today, 60)
      },
      %{
        name: "Valentine's, 20% off",
        code: "LOVE20",
        discount_rate: "0.20",
        minimum_cart_total: "40.00",
        start_date: Date.add(last_on.(2, 14), -13),
        expiration_date: last_on.(2, 14)
      },
      %{
        name: "Christmas, 10% off",
        code: "JUL10",
        discount_rate: "0.10",
        minimum_cart_total: "0.00",
        start_date: next_on.(12, 10),
        expiration_date: Date.new!(next_on.(12, 10).year, 12, 24)
      },
      %{
        name: "Mother's Day, one customer",
        code: "MOR10",
        discount_rate: "0.10",
        minimum_cart_total: "0.00",
        usage_limit: 1
      }
    ] do
  Promotion
  |> Ash.Changeset.for_create(:create, attrs)
  |> Ash.create!(authorize?: false)
end

# Hanna's gift leads to Karin's order, then to Elin's order and to Olle's, which
# was cancelled and so isn't listed. Olle's cancelled gift leads to Nils's order. Sanna's source order was never
# linked to her card. Mikael's card is unopened, and one card is spare to scan.
[linked_card_code, used_card_code, karin_card_code, cancelled_card_code, unlinked_card_code, _spare_card_code] =
  Edenflowers.Pricing.create_pass_it_on_batch!("Skicka vidare 2026-11", 6, actor: Edenflowers.Actors.system_actor())

Edenflowers.Pricing.create_newsletter_promotion!(authorize?: false)

# Records created "now" would all share the seed's minute, which no shop has.
# This gives a moment `days_before` the date, during opening hours and varied by
# `key`. One that would be in the future moves to yesterday or the day before.
seeded_at = fn date, days_before, key ->
  n = :erlang.phash2(key, 1000)
  time = Time.new!(8 + rem(n, 12), rem(n * 7, 60), 0)
  helsinki_today = Edenflowers.ShopTime.today()
  date = Enum.min([Date.add(date, -days_before), Date.add(helsinki_today, -1 - rem(n, 2))], Date)
  date |> DateTime.new!(time, "Europe/Helsinki") |> DateTime.shift_zone!("Etc/UTC")
end

this_month = Date.beginning_of_month(today)

# These expenses cover sure and unsure extractions and the unpaid, overdue
# and paid states. The pizza is from a vendor without a VAT number. The last
# two were paid this month, in euros and kronor, for the Overview's expenses
# paid this month and this month's report.
for {document_id, vendor, vat, date, total, vat_amount, currency, category, description, sure, paid_on, due_on} <-
      [
        {"doc-001", "Pohjanmaan Kukkutukku", "FI89012345", Date.add(today, -10), "875.00", "178.65", :eur,
         :flowers_and_plants, "Bulk flower stock", true, nil, Date.add(today, 4)},
        {"doc-002", "Ravintola Faros", "FI34567890", Date.add(today, -45), "68.40", "13.96", :eur, :entertainment,
         "Lunch with wedding client", false, nil, Date.add(today, -31)},
        {"doc-003", "Kotipizza", nil, Date.add(today, -60), "31.50", "6.43", :eur, :entertainment,
         "Lunch with venue coordinator", false, Date.add(today, -60), nil},
        {"doc-004", "Pohjanmaan Kukkutukku", "FI89012345", this_month, "412.00", "84.12", :eur, :flowers_and_plants,
         "Chrysanthemums and greenery", true, this_month, nil},
        {"doc-005", "Blomsterlandet Umeå", "SE556123456701", this_month, "1250.00", "250.00", :sek, :florist_supplies,
         "Vases and floral foam", true, this_month, nil}
      ] do
  Expense
  |> Ash.Changeset.for_create(:ingest, %{
    document_id: document_id,
    vendor_name: vendor,
    vendor_vat_number: vat,
    date: date,
    paid_on: paid_on,
    due_on: due_on,
    total_amount: total,
    vat_amount: vat_amount,
    currency: currency,
    category: category,
    description: description,
    sure: sure
  })
  |> Ash.create!(authorize?: false)
  # Papra imports a receipt the day after it is dated.
  |> Ash.Seed.update!(%{
    processed_at: seeded_at.(date, -1, document_id),
    inserted_at: seeded_at.(date, -1, document_id)
  })
end

# Bank payments the sync would have kept. The supplier payment misses its
# invoice, which the picker offers; the fuel one has no expense near it; the
# bank fee is dismissed; and the pizza and this month's flowers are linked to
# their receipts, so the report shows their archive IDs.
for {bank_id, payee, booked_on, amount, message} <- [
      {"seed-tx-1", "Pohjanmaan Kukkutukku", Date.add(today, -6), "875.00", "Lasku 1043"},
      {"seed-tx-2", "Neste Vaasa", Date.add(today, -9), "54.20", nil},
      {"seed-tx-3", "S-Pankki", Date.add(today, -20), "6.00", "Palvelumaksu"},
      {"seed-tx-4", "Kotipizza", Date.add(today, -59), "31.50", nil},
      {"seed-tx-5", "Pohjanmaan Kukkutukku", this_month, "412.00", "Lasku 1187"}
    ] do
  Ash.Seed.seed!(Edenflowers.Bank.Transaction, %{
    bank_id: bank_id,
    counterparty: payee,
    booked_on: booked_on,
    amount: Decimal.new(amount),
    currency: "eur",
    message: message,
    dismissed_at: if(payee == "S-Pankki", do: DateTime.utc_now(:second))
  })
end

for {document_id, bank_id} <- [{"doc-003", "seed-tx-4"}, {"doc-004", "seed-tx-5"}] do
  Expense
  |> Ash.Query.filter(document_id == ^document_id)
  |> Ash.read_one!(authorize?: false)
  |> Ash.Seed.update!(%{bank_transaction_id: bank_id})
end

# One course is filled by the bookings below, one is open, one already held,
# and one a draft. Their names name no season, as their dates follow today.

[wreath_workshop, table_arrangement, flower_crown, _bulb_planters] =
  [
    %{
      name: "Wreath Workshop",
      description:
        "Make a wreath for your front door from the season's greenery, dried flowers and whatever the forest " <>
          "has to offer. I provide the base, the materials and the tools; you take home a finished " <>
          "wreath. Coffee and something sweet included.",
      translations: %{
        "sv-FI": %{
          name: "Kranskurs",
          description:
            "Gör en krans till ytterdörren av säsongens grönt, torkade blommor och det skogen har att erbjuda. " <>
              "Jag står för stomme, material och verktyg, du tar hem en färdig krans. Kaffe och något sött ingår."
        },
        fi: %{
          name: "Kranssikurssi",
          description:
            "Tee ulko-oveen kranssi kauden vihreästä, kuivatuista kukista ja metsän antimista. " <>
              "Minä tuon pohjan, materiaalit ja työkalut, sinä viet kotiin valmiin kranssin. Kahvi ja jotain makeaa kuuluu hintaan."
        }
      },
      date: Date.add(today, 18),
      start_time: ~T[10:00:00],
      end_time: ~T[13:00:00],
      register_before: Date.add(today, 11),
      total_places: 7,
      price: "75.00"
    },
    %{
      name: "Table Arrangement Workshop",
      description:
        "A low arrangement for the table in a bowl of your choosing, with the season's flowers, moss " <>
          "and greenery. I'll show you how to keep it fresh for longer.",
      date: Date.add(today, 78),
      start_time: ~T[17:30:00],
      end_time: ~T[20:00:00],
      register_before: Date.add(today, 71),
      total_places: 10,
      price: "80.00",
      language: :fi,
      cancellation_fee_percent: 50
    },
    %{
      name: "Flower Crown Workshop",
      description:
        "Bind a crown from fresh flowers and garden greenery. Suitable for " <>
          "beginners and children from ten years old with an adult.",
      date: Date.add(today, -90),
      start_time: ~T[13:00:00],
      end_time: ~T[15:00:00],
      register_before: Date.add(today, -97),
      total_places: 12,
      price: "45.00"
    },
    %{
      name: "Bulb Planters",
      description: "Plant a pot of tulips, crocus and grape hyacinth to flower on your windowsill.",
      date: Date.add(today, 150),
      start_time: ~T[17:30:00],
      end_time: ~T[19:30:00],
      register_before: Date.add(today, 143),
      total_places: 8,
      price: "55.00",
      draft: true
    }
  ]
  |> Enum.map(fn attrs ->
    Course
    |> Ash.Changeset.for_create(
      :create,
      Map.merge(%{draft: false}, attrs)
      |> Map.merge(%{
        location_name: "Minimossen",
        location_address: "Myrvägen 1, 65230 Vasa",
        image_slug: "https://placehold.co/1000x1250",
        tax_rate_id: tax_rate.id
      })
    )
    |> Ash.create!(authorize?: false)
  end)

jennie = Ash.get!(User, %{email: "info@edenflowers.fi"}, authorize?: false)

# These online course bookings use Ash.Seed because checkout only confirms a
# booking after Stripe has taken payment. As with placed orders below, the
# PaymentIntent is stored on the payment, not the booking. Elin's booking is
# cancelled and refunded, and the past course has a confirmed booking in its history.
[
  {wreath_workshop, "Anna Svensson", "anna.svensson@example.com", 3, :confirmed, "sv-FI"},
  {wreath_workshop, "Elin Sjöberg", "elin.sjoberg@example.com", 1, :cancelled, "sv-FI"},
  # Leave the PaymentIntent unset so this remains an abandoned checkout.
  # A fake PaymentIntent would make the ReconcilePayment job fail against Stripe.
  {wreath_workshop, "Pekka Mäkinen", "pekka.makinen@example.com", 1, :pending, "fi"},
  {flower_crown, "Ida Westerlund", "ida.westerlund@example.com", 2, :confirmed, "sv-FI"}
]
|> Enum.each(fn {course, name, email, seats, status, locale} ->
  registration =
    Ash.Seed.seed!(CourseRegistration, %{
      course_id: course.id,
      name: name,
      email: email,
      seats: seats,
      status: status,
      locale: locale,
      reference: next_reference.(),
      tax_rate: tax_rate.percentage,
      amount: Decimal.mult(course.price, seats),
      confirmed_at: if(status != :pending, do: seeded_at.(course.date, 12, email)),
      confirmation_emailed_at: if(status != :pending, do: seeded_at.(course.date, 12, email)),
      cancelled_at: if(status == :cancelled, do: seeded_at.(course.date, 5, email)),
      inserted_at: seeded_at.(course.date, 12, email)
    })

  if status != :pending do
    payment =
      Ash.Seed.seed!(Payment, %{
        course_registration_id: registration.id,
        amount: registration.amount,
        method: :stripe,
        payment_intent_id: seed_payment_intent.(registration.amount, "mastercard", %{}).id,
        paid_at: registration.confirmed_at,
        payment_method_type: "card",
        card_brand: "mastercard",
        card_last4: "4444"
      })

    # Record the refund as the webhook would. The cancellation action would
    # ask Stripe to refund a payment that may be made up.
    if status == :cancelled, do: seed_refund.(payment, "re_seed_#{registration.reference}")
  end
end)

# One of Anna's group of three dropped out, and is still owed a refund.
CourseRegistration
|> Ash.Query.filter(email == "anna.svensson@example.com")
|> Ash.read_one!(authorize?: false)
|> Edenflowers.Courses.remove_registration_seat!(authorize?: false)

# These manual bookings cover payment at the course, payment already received
# in cash, and payment by Payment Link.
for {name, email, seats, attrs} <- [
      {"Emma Nyström", "emma.nystrom@example.com", 1, %{payment_terms: :on_fulfillment}},
      {"Kristina Ahlroos", "kristina.ahlroos@example.com", 2,
       %{payment_terms: :on_fulfillment, amount: Decimal.mult(wreath_workshop.price, 2), payment_method: :cash}},
      {"Maria Nyberg", "maria.nyberg@example.com", 2, %{payment_terms: :payment_link}}
    ] do
  attrs
  |> Map.merge(%{
    course_id: wreath_workshop.id,
    name: name,
    email: email,
    seats: seats,
    locale: "sv-FI",
    email_customer?: false
  })
  |> Edenflowers.Courses.add_registration_manually!(actor: jennie)
end

# Checkout drives orders through a state machine and seals them
# once placed, so normal Ash actions can't construct a finished order. Ash.Seed
# writes attributes directly, bypassing transitions and policies: the right
# escape hatch for fixtures.
home_delivery =
  FulfillmentOption
  |> Ash.Query.filter(fulfillment_method == :delivery)
  |> Ash.read_first!(authorize?: false)

store_pickup =
  FulfillmentOption
  |> Ash.Query.filter(fulfillment_method == :pickup)
  |> Ash.read_first!(authorize?: false)

promotion_by_code = fn code ->
  Promotion
  |> Ash.Query.filter(code == ^code)
  |> Ash.read_first!(authorize?: false)
end

variants =
  ProductVariant
  |> Ash.Query.load([:photo_slug, product: [:tax_rate]])
  |> Ash.read!(authorize?: false)

variant_for = fn product_name, size ->
  Enum.find(variants, fn v -> v.product.name == product_name and v.size == size end)
end

# Line items snapshot the variant the same way PopulateFromVariant does at
# checkout, so the Overview's subtotal/tax aggregates add up.
line_item = fn product_name, size, quantity ->
  variant = variant_for.(product_name, size)

  %{
    product_id: variant.product.id,
    product_variant_id: variant.id,
    quantity: quantity,
    unit_price: variant.price,
    tax_rate: variant.product.tax_rate.percentage,
    product_name: variant.product.name,
    product_image_slug: variant.photo_slug,
    variant_size: variant.size,
    free_delivery: variant.product.free_delivery,
    is_card: false
  }
end

# Checkout enforces one card per order (SwapCardLineItem).
card_line_item = fn -> %{line_item.("Dahlias", :medium, 1) | is_card: true} end

# This address is inside the free delivery radius.
nearby_address = %{
  delivery_address: "Gerbyntie 16, 65230 Vaasa",
  geocoded_address: "Gerbyvägen 16, 65230 Vasa",
  position: "63.1157,21.61864",
  here_id: "here:af:streetsection:olhtF0fcY2Tg2P7kFPBnMB:EAIaAjE2",
  distance: 1651
}

# This address is far enough from the shop to incur a delivery fee.
distant_address = %{
  delivery_address: "Sundomintie 130, 65410 Sundom",
  geocoded_address: "Sundomvägen 130, 65410 Vasa",
  position: "63.03232,21.54662",
  here_id: "here:af:streetsection:DnEELU-r45CN9NK9d3YMnB:EAIaAzEzMA",
  distance: 12_711
}

# This helper takes the order's attributes plus :fulfillment_option, :items (line item maps),
# an optional :promotion, and :payment_card ({brand, last4}, or nil if unpaid).
seed_placed_order = fn attrs ->
  {option, attrs} = Map.pop!(attrs, :fulfillment_option)
  {items, attrs} = Map.pop!(attrs, :items)
  {promotion, attrs} = Map.pop(attrs, :promotion)
  {payment_card, attrs} = Map.pop(attrs, :payment_card)
  {fulfillment_status, attrs} = Map.pop(attrs, :fulfillment_status)
  fulfillment_status = fulfillment_status || :pending
  %{error: nil} = fee = Fee.calculate(option, attrs[:distance] || 0)
  {reference, attrs} = Map.pop_lazy(attrs, :order_reference, next_reference)
  # Ordered a few days before it's fulfilled, as most are.
  {ordered_at, attrs} =
    Map.pop_lazy(attrs, :ordered_at, fn ->
      seeded_at.(attrs[:fulfillment_date] || today, 1 + rem(:erlang.phash2(reference), 6), reference)
    end)

  order =
    Ash.Seed.seed!(
      Order,
      Map.merge(
        %{
          order_reference: reference,
          state: :placed,
          # Stored once the line items exist, below.
          stored_grand_total: 0,
          fulfillment_status: fulfillment_status,
          # Mark the receipt as already emailed so the admin menu offers to resend it.
          receipt_emailed_at: ordered_at,
          fulfillment_emailed_at: if(fulfillment_status == :fulfilled, do: DateTime.utc_now()),
          ordered_at: ordered_at,
          inserted_at: ordered_at,
          locale: "sv-FI",
          fulfillment_option_id: option.id,
          fulfillment_option_name: option.name,
          fulfillment_method: option.fulfillment_method,
          quoted_fulfillment_fee: fee.fulfillment_fee,
          quoted_free_delivery_fee: fee.free_delivery_fee,
          fulfillment_tax_rate: tax_rate.percentage,
          # Snapshot the promotion the same way ApplyPromotion does at checkout.
          # LineItem.discount depends on order.discount_rate and promotion_id, so both
          # the relationship and the frozen columns must be set for totals to match.
          promotion_id: promotion && promotion.id,
          discount_rate: promotion && promotion.discount_rate,
          promotion_name: promotion && promotion.name,
          promotion_code: promotion && to_string(promotion.code)
        },
        attrs
      )
    )

  for item <- items do
    Ash.Seed.seed!(LineItem, Map.put(item, :order_id, order.id))
  end

  # Snapshot the VAT breakdown and grand total the same way SnapshotVatBreakdown does at checkout.
  # Clearing state makes Vat.breakdown compute from the line items rather than
  # read the snapshot this is about to write.
  order = Ash.load!(order, [:grand_total | Vat.load(nil, nil, nil)], authorize?: false)
  Ash.Seed.update!(order, %{vat_breakdown: Vat.breakdown(%{order | state: nil}), stored_grand_total: order.grand_total})

  if payment_card do
    {card_brand, card_last4} = payment_card

    Ash.Seed.seed!(Payment, %{
      order_id: order.id,
      amount: order.grand_total,
      method: :stripe,
      payment_intent_id: seed_payment_intent.(order.grand_total, card_brand, %{}).id,
      paid_at: order.ordered_at,
      payment_method_type: "card",
      card_brand: card_brand,
      card_last4: card_last4
    })
  end

  order
end

# Fulfillment dates are relative to whenever the seed runs. Future dates are
# resolved through the same availability rules as checkout, so running seeds on
# a Monday or after a same-day deadline cannot create an impossible order.
shop_calendar = Edenflowers.Fulfillment.get_shop_calendar!(authorize?: false)

fulfillment_date_for = fn days_out ->
  requested_date = Date.add(today, days_out)

  if days_out < 0 do
    Stream.iterate(requested_date, &Date.add(&1, -1))
    |> Enum.find(fn date ->
      date not in shop_calendar.disabled_dates and
        (date in shop_calendar.enabled_dates or Weekday.from_date(date) in shop_calendar.available_days)
    end)
  else
    Stream.iterate(requested_date, &Date.add(&1, 1))
    |> Enum.find(fn date -> Availability.unavailable_reason(shop_calendar, date, now) == nil end)
  end
end

orders = [
  # This gift includes a card and is due today, outside the free delivery radius.
  Map.merge(distant_address, %{
    customer_name: "Mikael Lindholm",
    customer_email: "mikael.lindholm@example.fi",
    fulfillment_option: home_delivery,
    fulfillment_date: today,
    gift: true,
    recipient_name: "Sofia Lindholm",
    recipient_phone_number: "050 9876543",
    card_message: "Happy birthday, with love.",
    items: [line_item.("Bouquet 2", :large, 1), card_line_item.()]
  }),
  # The cart total is well above the promotion's €30 minimum, so the discount applies.
  Map.merge(nearby_address, %{
    customer_name: "Liisa Mäkinen",
    customer_email: "liisa.makinen@example.fi",
    fulfillment_option: home_delivery,
    fulfillment_date: fulfillment_date_for.(4),
    recipient_name: "Liisa Mäkinen",
    customer_phone_number: "041 5550099",
    locale: "fi",
    promotion: promotion_by_code.("WELCOME15"),
    items: [line_item.("Bouquet 2", :large, 2), line_item.("Plant", :medium, 1)]
  }),
  # This order was placed a few days ago and is already delivered, so it appears
  # in the Overview's completed section. Its order date precedes its delivery date.
  # Its pass-it-on card brought in Karin's order.
  Map.merge(nearby_address, %{
    customer_name: "Hanna Järvinen",
    customer_email: "hanna.jarvinen@example.fi",
    fulfillment_option: home_delivery,
    ordered_at: DateTime.add(DateTime.utc_now(), -6, :day),
    fulfillment_date: fulfillment_date_for.(-2),
    gift: true,
    recipient_name: "Karin Öst",
    recipient_phone_number: "040 1112233",
    customer_phone_number: "045 3217654",
    fulfillment_status: :fulfilled,
    items: [line_item.("Bouquet 2", :medium, 1)]
  }),
  # This order is paid, but its pickup day has passed without Jennie marking it collected.
  %{
    customer_name: "Tuula Rantanen",
    customer_email: "tuula.rantanen@example.fi",
    fulfillment_option: store_pickup,
    ordered_at: DateTime.add(DateTime.utc_now(), -4, :day),
    fulfillment_date: fulfillment_date_for.(-1),
    locale: "fi",
    promotion: promotion_by_code.("MOR10"),
    items: [line_item.("Bouquet 2", :medium, 1)]
  },
  # This large mixed cart covers both VAT rates. Erik's, Petra's, Oskar's and
  # Nora's orders are edited or cancelled later in this script, after placement.
  %{
    customer_name: "Erik Sundström",
    customer_email: "erik.sundstrom@example.fi",
    fulfillment_option: store_pickup,
    fulfillment_date: fulfillment_date_for.(5),
    items: [
      line_item.("Bouquet 1", :large, 1),
      line_item.("Bouquet 2", :small, 2),
      line_item.("Plant", :large, 1),
      line_item.("Dark Chocolate Truffles", nil, 1)
    ]
  },
  %{
    customer_name: "Petra Holm",
    customer_email: "petra.holm@example.fi",
    fulfillment_option: store_pickup,
    fulfillment_date: fulfillment_date_for.(2),
    items: [line_item.("Bouquet 1", :small, 1)]
  },
  %{
    customer_name: "Oskar Wikström",
    customer_email: "oskar.wikstrom@example.fi",
    fulfillment_option: store_pickup,
    fulfillment_date: fulfillment_date_for.(3),
    locale: "en-GB",
    items: [line_item.("Plant", :large, 1)]
  },
  %{
    customer_name: "Nora Back",
    customer_email: "nora.back@example.fi",
    fulfillment_option: store_pickup,
    fulfillment_date: fulfillment_date_for.(4),
    items: [line_item.("Bouquet 1", :small, 1), line_item.("Plant", :medium, 1)]
  },
  # Together with Mikael's delivery and Ida's pickup, this gives today's Overview
  # a timed delivery, an untimed delivery and a pickup. Karin received Hanna's
  # gift and uses its code to send flowers to Elin.
  Map.merge(nearby_address, %{
    promotion: promotion_by_code.(used_card_code),
    customer_name: "Karin Öst",
    customer_email: "karin.ost@example.fi",
    ordered_at: DateTime.add(DateTime.utc_now(), -1, :day),
    fulfillment_option: home_delivery,
    fulfillment_date: today,
    fulfillment_time_start: ~T[10:00:00],
    fulfillment_time_end: ~T[12:00:00],
    gift: true,
    recipient_name: "Elin Järvinen",
    recipient_phone_number: "045 3217655",
    customer_phone_number: "040 1112233",
    items: [line_item.("Bouquet 2", :medium, 1)]
  }),
  %{
    customer_name: "Ida Nyberg",
    customer_email: "ida.nyberg@example.fi",
    fulfillment_option: store_pickup,
    fulfillment_date: today,
    fulfillment_time_start: ~T[15:00:00],
    items: [line_item.("Bouquet 1", :medium, 2)]
  },
  # Use tomorrow rather than the next open day so the Overview's Tomorrow section always has a delivery.
  Map.merge(distant_address, %{
    customer_name: "Anders Björk",
    customer_email: "anders.bjork@example.fi",
    fulfillment_option: home_delivery,
    fulfillment_date: Date.add(today, 1),
    gift: true,
    recipient_name: "Maja Björk",
    items: [line_item.("Bouquet 2", :small, 1)]
  }),
  # Karin's page shows both redemptions, including the cancelled gift. It does
  # not show Nils: following Olle's link reveals that next handoff.
  %{
    customer_name: "Elin Järvinen",
    customer_email: "elin.jarvinen@example.fi",
    ordered_at: DateTime.add(DateTime.utc_now(), -2, :hour),
    fulfillment_option: store_pickup,
    fulfillment_date: fulfillment_date_for.(2),
    promotion: promotion_by_code.(karin_card_code),
    items: [line_item.("Bouquet 1", :medium, 1)]
  },
  %{
    customer_name: "Olle Berg",
    customer_email: "olle.berg@example.fi",
    ordered_at: DateTime.add(DateTime.utc_now(), -1, :hour),
    fulfillment_option: store_pickup,
    fulfillment_date: fulfillment_date_for.(3),
    fulfillment_status: :cancelled,
    cancelled_at: DateTime.utc_now(),
    gift: true,
    recipient_name: "Nils Ek",
    promotion: promotion_by_code.(karin_card_code),
    items: [line_item.("Bouquet 2", :small, 1)]
  },
  %{
    customer_name: "Nils Ek",
    customer_email: "nils.ek@example.fi",
    fulfillment_option: store_pickup,
    fulfillment_date: fulfillment_date_for.(4),
    promotion: promotion_by_code.(cancelled_card_code),
    items: [line_item.("Bouquet 1", :small, 1)]
  },
  %{
    customer_name: "Sanna Holm",
    customer_email: "sanna.holm@example.fi",
    fulfillment_option: store_pickup,
    fulfillment_date: fulfillment_date_for.(5),
    promotion: promotion_by_code.(unlinked_card_code),
    items: [line_item.("Bouquet 2", :medium, 1)]
  }
]

for {attrs, index} <- Enum.with_index(orders) do
  user = Accounts.upsert_user!(attrs.customer_email, attrs.customer_name, actor: Actors.system_actor())

  seed_placed_order.(
    Map.merge(attrs, %{
      user_id: user.id,
      gift: Map.get(attrs, :gift, false),
      payment_card: Enum.at([{"visa", "4242"}, {"mastercard", "4444"}, {"amex", "0005"}], rem(index, 3))
    })
  )
end

# Tomorrow's deliveries, with Anders's, give the Overview's route planner each
# kind of stop: Ready ones start ticked and Ville's, not yet Ready, doesn't.
# Matti's tight window and Lotta's single time constrain the order, and Pekka's
# address HERE couldn't find, so his order stays off the route. Positions and
# distances are HERE's for each address.
#
# Today's untimed deliveries aren't on the started run below, so the route
# drawer can plan them in: Kaisa's and Johan's are Ready, Leena's isn't.
todays_deliveries = [
  {"Kaisa Mäkelä", "kaisa.makela@example.fi", "Pitkäkatu 40, 65100 Vaasa", "63.09539,21.61913", 4150,
   [fulfillment_status: :ready]},
  {"Johan Sjöberg", "johan.sjoberg@example.fi", "Gerbyntie 18, 65230 Vaasa", "63.11646,21.61816", 1656,
   [fulfillment_status: :ready]},
  {"Leena Koskinen", "leena.koskinen@example.fi", "Palosaarentie 58, 65200 Vaasa", "63.1133,21.60582", 1583, []}
]

tomorrows_deliveries = [
  {"Aino Virtanen", "aino.virtanen@example.fi", "Hovioikeudenpuistikko 9, 65100 Vaasa", "63.0957,21.61003", 4161,
   [fulfillment_status: :ready]},
  {"Matti Laine", "matti.laine@example.fi", "Koulukatu 44, 65100 Vaasa", "63.09004,21.61049", 4885,
   [fulfillment_status: :ready, fulfillment_time_start: ~T[09:30:00], fulfillment_time_end: ~T[10:00:00]]},
  {"Lotta Westerlund", "lotta.westerlund@example.fi", "Kuninkaantie 22, 65320 Vaasa", "63.09472,21.66741", 6085,
   [fulfillment_status: :ready, fulfillment_time_start: ~T[13:00:00]]},
  {"Ville Heikkinen", "ville.heikkinen@example.fi", "Vanhan Vaasan katu 20, 65370 Vaasa", "63.08621,21.72555", 8909,
   []},
  {"Pekka Rinne", "pekka.rinne@example.fi", "Sommarstugan vid ån, Replot", nil, nil, [fulfillment_status: :ready]}
]

for {date, deliveries} <- [{today, todays_deliveries}, {Date.add(today, 1), tomorrows_deliveries}],
    {name, email, address, position, distance, extra} <- deliveries do
  user = Accounts.upsert_user!(email, name, actor: Actors.system_actor())

  seed_placed_order.(
    Map.merge(
      %{
        user_id: user.id,
        customer_name: name,
        customer_email: email,
        fulfillment_option: home_delivery,
        fulfillment_date: date,
        delivery_address: address,
        geocoded_address: position && address,
        position: position,
        distance: distance,
        gift: false,
        payment_card: {"visa", "4242"},
        items: [line_item.("Bouquet 1", :medium, 1)]
      },
      Map.new(extra)
    )
  )
end

# Today's two deliveries are on a started Delivery run, in the order HERE gives
# for leaving the shop at 9: Sofia's far one first, then Elin's 10-12 window.
# The Overview's day list and the order page's next arrow follow it. Sofia's is
# Ready; Jennie ticked Elin's by hand, so the Overview can still mark it Ready.
# The plan has her back at the shop at 10:30, which the order pages' run bar shows.
planned = fn time -> DateTime.new!(today, time, Edenflowers.ShopTime.timezone()) end

for {recipient, attrs} <- [
      {"Sofia Lindholm", %{route_position: 1, route_planned_at: planned.(~T[09:25:00]), fulfillment_status: :ready}},
      {"Elin Järvinen", %{route_position: 2, route_planned_at: planned.(~T[10:00:00])}}
    ] do
  attrs = Map.put(attrs, :route_planned_back_at, planned.(~T[10:30:00]))

  Order
  |> Ash.Query.filter(fulfillment_date == ^today and recipient_name == ^recipient)
  |> Ash.read_one!(authorize?: false)
  |> Ash.Seed.update!(attrs)
end

# These card subscriptions cover each state shown in the admin list and account
# page. The active ones' upcoming dates show on the Overview as not yet ordered.
# Each has its initial order, and some have later delivery orders (Occurrences).
# They use Ash.Seed to bypass checkout, as the placed orders above do.
# Delivery dates advance by whole subscription intervals from the first order's
# date, preserving its weekday. next_fulfillment_date follows the latest occurrence.
# Active subscriptions' next dates are beyond the lead time and change cutoff,
# so the hourly occurrence job does not charge them immediately after seeding
# and customers can still change them.
alias Edenflowers.Orders.Subscription

weekly_bouquet = fn size -> variant_for.("Florist's choice bouquet", size) end

seed_subscription_order = fn subscription, user, attrs ->
  paid? = Map.get(attrs, :paid?, true)
  online? = attrs.origin == :online

  item =
    line_item.("Florist's choice bouquet", attrs.size, 1)
    # Only the order that started the subscription carries the interval; an
    # Occurrence's line is a one-off.
    |> Map.put(:interval_weeks, if(online?, do: subscription.interval_weeks))

  nearby_address
  |> Map.merge(%{
    fulfillment_option: home_delivery,
    items: [item],
    payment_card: if(paid?, do: {subscription.card_brand, subscription.card_last4}),
    origin: attrs.origin,
    subscription_id: subscription.id,
    subscription_date: attrs[:subscription_date],
    fulfillment_status: attrs[:fulfillment_status],
    order_details_emailed_at: if(not paid?, do: DateTime.utc_now()),
    customer_name: user.name,
    customer_email: to_string(user.email),
    user_id: user.id,
    gift: subscription.recipient_name != user.name,
    card_message: attrs[:card_message],
    customer_phone_number: subscription.customer_phone_number,
    recipient_name: subscription.recipient_name,
    recipient_phone_number: subscription.recipient_phone_number,
    fulfillment_date: attrs.fulfillment_date,
    payment_link_token: if(not paid?, do: :crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false)),
    stripe_customer_id: if(online?, do: subscription.stripe_customer_id),
    stripe_payment_method_id: if(online?, do: subscription.stripe_payment_method_id),
    locale: subscription.locale
  })
  |> seed_placed_order.()
end

subscriptions = [
  # David's subscription lets him try pausing and changing it on his account page.
  %{
    email: "mail@dmccrea.me",
    name: "David McCrea",
    state: :active,
    size: :medium,
    interval_weeks: 1,
    first_days_out: -7,
    recipient_name: "David McCrea",
    locale: "sv-FI",
    occurrences: [%{fulfillment_status: :fulfilled}]
  },
  # This active subscription has no payment or scheduling problems, providing
  # another subscription to try besides David's own.
  %{
    email: "emma.lindqvist@example.fi",
    name: "Emma Lindqvist",
    state: :active,
    size: :large,
    interval_weeks: 2,
    first_days_out: -16,
    recipient_name: "Emma Lindqvist",
    locale: "sv-FI",
    occurrences: [%{fulfillment_status: :fulfilled}]
  },
  # This gift subscription was paused before its second delivery was charged,
  # so its next date stays unchanged until it resumes.
  %{
    email: "otto.makinen@example.fi",
    name: "Otto Mäkinen",
    state: :paused,
    size: :small,
    interval_weeks: 4,
    first_days_out: -20,
    recipient_name: "Ingrid Mäkinen",
    card_message: "Lots of love from Otto",
    locale: "fi",
    occurrences: []
  },
  # The card was refused today for the coming delivery, which is placed unpaid
  # with a payment link; the subscription waits until it is paid.
  %{
    email: "sara.holm@example.fi",
    name: "Sara Holm",
    state: :payment_failed,
    size: :medium,
    interval_weeks: 1,
    first_days_out: -12,
    recipient_name: "Sara Holm",
    locale: "en",
    occurrences: [%{fulfillment_status: :fulfilled}, %{paid?: false}]
  },
  # This subscription was cancelled after its latest delivery was charged.
  # That delivery is still due and is too late to cancel, so the account page
  # keeps showing the subscription until the delivery date.
  %{
    email: "jonas.berg@example.fi",
    name: "Jonas Berg",
    state: :cancelled,
    size: :large,
    interval_weeks: 2,
    first_days_out: -12,
    recipient_name: "Jonas Berg",
    locale: "sv-FI",
    occurrences: [%{}]
  },
  # This subscription delivers on Mondays, when the shop is now closed. The
  # customer's day picker still offers Monday, and the admin flags each Monday
  # delivery so Jennie can agree another day with the customer. The first delivery
  # was on the Monday four weeks before the next one.
  %{
    email: "kaisa.virtanen@example.fi",
    name: "Kaisa Virtanen",
    state: :active,
    size: :medium,
    interval_weeks: 4,
    first_date:
      today
      |> Date.add(Subscription.change_deadline_days())
      |> Stream.iterate(&Date.add(&1, 1))
      |> Enum.find(&(Weekday.from_date(&1) == :monday))
      |> Date.add(-28),
    recipient_name: "Kaisa Virtanen",
    locale: "fi",
    occurrences: []
  }
]

for attrs <- subscriptions do
  user = Accounts.upsert_user!(attrs.email, attrs.name, actor: Actors.system_actor())
  first_date = attrs[:first_date] || fulfillment_date_for.(attrs.first_days_out)
  scheduled_date = fn n -> Date.add(first_date, n * attrs.interval_weeks * 7) end

  {customer_id, payment_method_id} =
    if seed_stripe? do
      {:ok, customer} = StripeAPI.create_customer(%{email: attrs.email, name: attrs.name})
      {:ok, payment_method} = StripeAPI.attach_payment_method("pm_card_visa", customer.id)
      {customer.id, payment_method.id}
    else
      {"cus_seed_#{:crypto.strong_rand_bytes(4) |> Base.encode16()}",
       "pm_seed_#{:crypto.strong_rand_bytes(4) |> Base.encode16()}"}
    end

  subscription =
    Ash.Seed.seed!(Subscription, %{
      user_id: user.id,
      product_variant_id: weekly_bouquet.(attrs.size).id,
      fulfillment_option_id: home_delivery.id,
      state: attrs.state,
      interval_weeks: attrs.interval_weeks,
      delivery_day: Weekday.from_date(first_date),
      next_fulfillment_date: scheduled_date.(length(attrs.occurrences) + 1),
      customer_phone_number: "045 7651234",
      recipient_name: attrs.recipient_name,
      recipient_phone_number: if(attrs.recipient_name != attrs.name, do: "040 1234567"),
      delivery_address: nearby_address.delivery_address,
      card_message: attrs[:card_message],
      locale: attrs.locale,
      stripe_customer_id: customer_id,
      stripe_payment_method_id: payment_method_id,
      card_brand: "visa",
      card_last4: "4242",
      card_exp_month: 8,
      card_exp_year: 2028,
      setup_emailed_at: DateTime.utc_now()
    })

  seed_subscription_order.(subscription, user, %{
    origin: :online,
    size: attrs.size,
    fulfillment_date: first_date,
    fulfillment_status: :fulfilled,
    card_message: attrs[:card_message]
  })

  for {occurrence, n} <- Enum.with_index(attrs.occurrences, 1) do
    seed_subscription_order.(subscription, user, %{
      origin: :subscription,
      size: attrs.size,
      subscription_date: scheduled_date.(n),
      fulfillment_date: scheduled_date.(n),
      fulfillment_status: occurrence[:fulfillment_status],
      paid?: Map.get(occurrence, :paid?, true)
    })
  end
end

# These custom orders, payments and edits go through
# the real actions as Jennie, so the order log, the payment rows, balances and
# payment links come out exactly as the app makes them. All are pickups, so no
# address is geocoded, and only the seeded Stripe payments and refunds call
# Stripe. Customer emails are suppressed during order creation; seeded receipt
# timestamps let the admin offer to resend receipts instead of sending them for the first time.
alias Edenflowers.Orders
alias Edenflowers.Payments

custom_line = fn description, unit_price ->
  %{
    "kind" => "custom",
    "product_name" => description,
    "unit_price" => unit_price,
    "tax_rate_id" => tax_rate.id,
    "quantity" => "1"
  }
end

catalogue_line = fn product_name, size, quantity ->
  %{
    "kind" => "catalogue",
    "product_variant_id" => variant_for.(product_name, size).id,
    "quantity" => to_string(quantity)
  }
end

place_custom = fn attrs ->
  Map.merge(
    %{
      locale: "sv-FI",
      fulfillment_option_id: store_pickup.id,
      fulfillment_date: fulfillment_date_for.(attrs[:days_out] || 2),
      email_customer?: false
    },
    Map.delete(attrs, :days_out)
  )
  |> Orders.place_custom_order!(actor: jennie)
end

# This funeral order was phoned in without an email address, so Jennie can text the payment link.
place_custom.(%{
  customer_name: "Margareta Holm",
  customer_phone_number: "040 7654321",
  recipient_name: "Funeral of Gunnar Holm",
  card_message: "Tack för allt, vila i frid.",
  florist_note: "White roses and lilies only. The funeral home collects at 10:00, service at 11:00.",
  line_items: [
    custom_line.("Funeral spray, white roses and lilies", "120.00"),
    catalogue_line.("Condolence", :medium, 1)
  ]
})

# This order was collected three weeks ago by a phone-only customer who promised
# to pay, so the Overview flags the payment as overdue. Create it today and backdate it because
# Jennie can't place an order in the past.
fulfilled_unpaid =
  place_custom.(%{
    customer_name: "Bertil Ek",
    customer_phone_number: "044 2223344",
    days_out: 0,
    line_items: [catalogue_line.("Bouquet 1", :small, 1)]
  })
  |> Orders.mark_order_ready!(actor: jennie)
  |> Orders.mark_order_fulfilled!(actor: jennie)

Ash.Seed.update!(fulfilled_unpaid, %{
  ordered_at: DateTime.add(DateTime.utc_now(), -24, :day),
  fulfillment_date: fulfillment_date_for.(-21)
})

# This order was cancelled before it was paid.
cancelled =
  place_custom.(%{
    customer_name: "Ulla Granqvist",
    customer_phone_number: "045 6781122",
    days_out: 4,
    florist_note: "Cancelled: the family ordered elsewhere.",
    line_items: [custom_line.("Table arrangement for 8", "75.00")]
  })

Orders.cancel_order!(cancelled, actor: jennie)

online_order = fn customer_name ->
  Order
  |> Ash.Query.filter(customer_name == ^customer_name)
  |> Ash.Query.load([:line_items, :payments])
  |> Ash.read_one!(authorize?: false)
end

Orders.link_pass_it_on_card!(online_order.("Mikael Lindholm"), linked_card_code, actor: jennie)
Orders.link_pass_it_on_card!(online_order.("Karin Öst"), karin_card_code, actor: jennie)

# Hanna's gift is seeded already delivered, too late for the order action, so
# the card is linked directly. Starting its validity simulates a scan and prevents reassignment.
used_card = promotion_by_code.(used_card_code)
Edenflowers.Pricing.link_card_to_gift_order!(used_card, online_order.("Hanna Järvinen").id, actor: jennie)

Edenflowers.Pricing.start_promotion_validity!(used_card, %{today: fulfillment_date_for.(-2)},
  actor: Actors.system_actor()
)

# The cancelled gift remains a recorded source, even though it cannot be
# linked through Jennie's order action anymore.
Edenflowers.Pricing.link_card_to_gift_order!(
  promotion_by_code.(cancelled_card_code),
  online_order.("Olle Berg").id,
  actor: jennie
)

for code <- [karin_card_code, cancelled_card_code, unlinked_card_code] do
  Edenflowers.Pricing.start_promotion_validity!(promotion_by_code.(code), actor: Actors.system_actor())
end

# This customer emailed to add an item after paying for an online order.
# The order now has an outstanding balance and a payment link for that balance.
erik = online_order.("Erik Sundström")

kept_lines = Enum.map(erik.line_items, &%{"id" => &1.id, "quantity" => to_string(&1.quantity)})

Orders.edit_order!(erik, %{line_items: kept_lines ++ [catalogue_line.("Plant", :small, 1)]}, actor: jennie)
Orders.open_payment_link!(erik, actor: jennie)

# This custom order is paid by link before an edit increases its total, leaving
# a balance owed. Record the payment as Stripe's webhook would; the webhook may arrive first.
part_paid =
  place_custom.(%{
    customer_name: "Johanna Lind",
    customer_email: "johanna.lind@example.fi",
    locale: "en-GB",
    days_out: 6,
    line_items: [catalogue_line.("Bouquet 1", :medium, 1)]
  })

part_paid = Orders.get_order_for_admin!(part_paid.id, actor: jennie)
link_payment = seed_payment_intent.(part_paid.balance, "visa", %{"order_id" => part_paid.id})
Ash.Seed.update!(part_paid, %{payment_intent_id: link_payment.id})

{:ok, outcome} = Payments.complete(link_payment)
true = outcome in [:completed, :already_completed]

# Payments.complete/1 looks up the payment method in Stripe. A made-up PaymentIntent
# does not exist there, so set its payment method type directly instead.
unless seed_stripe? do
  Payment
  |> Ash.Query.filter(payment_intent_id == ^link_payment.id)
  |> Ash.read_one!(authorize?: false)
  |> Ash.Seed.update!(%{payment_method_type: "mobilepay"})
end

part_paid = Orders.get_order_for_admin!(part_paid.id, actor: jennie, load: [:line_items])
Ash.Seed.update!(part_paid, %{receipt_emailed_at: DateTime.utc_now()})
[bouquet] = part_paid.line_items

Orders.edit_order!(
  part_paid,
  %{
    line_items: [
      %{"id" => bouquet.id, "quantity" => "1"},
      custom_line.("Vase, hand-thrown", "35.00")
    ]
  },
  actor: jennie
)

# This order is cancelled and refunded in full. Use Ash.Seed to cancel it because
# the cancellation action would ask Stripe to refund a possibly made-up payment.
# seed_refund records the refund separately.
petra = online_order.("Petra Holm")
Ash.Seed.update!(petra, %{fulfillment_status: :cancelled, cancelled_at: DateTime.utc_now()})
[petra_payment] = petra.payments

seed_refund.(petra_payment, "re_seed_#{petra.order_reference}")

# This order was cancelled at short notice, so Jennie kept the payment.
oskar = Ash.load!(online_order.("Oskar Wikström"), :amount_held, authorize?: false)
Orders.cancel_order!(oskar, %{cancellation_charge: oskar.amount_held}, actor: jennie)

# Removing an out-of-stock plant from this paid order leaves a refund owed through Stripe.
nora = online_order.("Nora Back")
[bouquet | _] = Enum.filter(nora.line_items, &(&1.product_name == "Bouquet 1"))

Orders.edit_order!(nora, %{line_items: [%{"id" => bouquet.id, "quantity" => "1"}]}, actor: jennie)

# Removing gift wrapping from this cash-paid order leaves a refund owed in person.
cash =
  place_custom.(%{
    customer_name: "Greta Lund",
    customer_phone_number: "040 5557788",
    days_out: 2,
    payment_terms: :on_fulfillment,
    line_items: [catalogue_line.("Bouquet 2", :medium, 1), custom_line.("Gift wrapping", "5.00")]
  })

cash = Orders.get_order_for_admin!(cash.id, actor: jennie, load: [:line_items])
[bouquet | _] = Enum.filter(cash.line_items, &(&1.product_variant_id != nil))
cash = Orders.record_payment!(cash, cash.balance, :cash, actor: jennie)

Orders.edit_order!(cash, %{line_items: [%{"id" => bouquet.id, "quantity" => "1"}]}, actor: jennie)

# This free replacement is for a returning customer whose first bouquet wilted.
place_custom.(%{
  customer_name: "Liisa Mäkinen",
  customer_email: "liisa.makinen@example.fi",
  locale: "fi",
  days_out: 1,
  payment_terms: :on_fulfillment,
  florist_note: "Replaces her earlier delivery, which wilted the next day.",
  line_items: [custom_line.("Replacement bouquet", "0.00")]
})

# These gift vouchers go through their own checkout and are placed as Stripe's
# webhook would place them. They cover an emailed voucher partly spent on a course,
# a voucher card awaiting collection, and an expired voucher with money left
# whose validity Jennie can extend.
sell_gift_voucher = fn amount, attrs ->
  sale =
    amount
    |> Orders.start_gift_voucher_sale!(Map.merge(%{locale: "sv-FI", voucher_locale: "sv-FI"}, attrs),
      authorize?: false
    )
    |> Ash.load!(:stripe_amount, authorize?: false)

  payment_intent = seed_payment_intent.(sale.stripe_amount, "visa", %{"order_id" => sale.id})
  Ash.Seed.update!(sale, %{payment_intent_id: payment_intent.id})

  {:ok, :completed} = Payments.complete(payment_intent)
  Orders.get_order_for_admin!(sale.id, actor: jennie, load: [line_items: :gift_voucher])
end

part_spent =
  sell_gift_voucher.(100, %{
    customer_name: "Linnea Forsman",
    customer_email: "linnea.forsman@example.fi",
    recipient_name: "Mamma",
    card_message: "Grattis på födelsedagen! Kram, Linnea"
  })

[%{gift_voucher: part_spent_voucher}] = part_spent.line_items

%{
  course_id: table_arrangement.id,
  name: "Mamma Forsman",
  email: "mamma.forsman@example.fi",
  seats: 1,
  locale: "fi",
  payment_terms: :on_fulfillment,
  email_customer?: false
}
|> Edenflowers.Courses.add_registration_manually!(actor: jennie)
|> Edenflowers.Courses.pay_registration_with_gift_voucher!(part_spent_voucher.code, actor: jennie)

sell_gift_voucher.(50, %{
  customer_name: "Mats Holmberg",
  customer_email: "mats.holmberg@example.fi",
  recipient_name: "Kaisa",
  collect_voucher_card: true,
  locale: "fi",
  voucher_locale: "fi"
})

expired =
  sell_gift_voucher.(30, %{
    customer_name: "Siv Engström",
    customer_email: "siv.engstrom@example.fi",
    recipient_name: "Siv"
  })

[%{gift_voucher: expired_voucher}] = expired.line_items
Ash.Seed.update!(expired, %{ordered_at: DateTime.add(DateTime.utc_now(), -380, :day)})
Ash.Seed.update!(expired_voucher, %{expires_on: Date.add(today, -15)})

# These invoices cover each state shown in the admin and use the real actions
# as Jennie. Sending goes to the dev mailbox (/dev/mailbox), so each invoice's
# history and email are the app's own. An invoice is dated the day it is issued,
# so the overdue one is backdated afterwards: its PDF still shows today.
invoice_line = fn description, unit_price, vat_rate ->
  %{description: description, quantity: "1", unit_price: unit_price, vat_rate: vat_rate}
end

issue_and_send = fn attrs ->
  attrs
  |> Map.put_new(:supply_date, fulfillment_date_for.(-7))
  |> Payments.create_invoice!(actor: jennie)
  |> Payments.issue_invoice!(actor: jennie)
  |> Payments.send_invoice!(actor: jennie)
end

# This wedding invoice is still being priced and is a consumer draft, which needs no address.
wedding_day = fulfillment_date_for.(30)

Payments.create_invoice!(
  %{
    buyer_name: "Anna Nyman",
    buyer_email: "anna.nyman@example.fi",
    locale: "sv-FI",
    supply_date: wedding_day,
    supply_description: "Bröllop #{wedding_day.day}.#{wedding_day.month}.",
    lines: [
      invoice_line.("Brudbukett", "180.00", "25.5"),
      invoice_line.("Bordsdekorationer, 10 st", "450.00", "25.5"),
      %{description: "Kyrkans dekoration", quantity: "1", unit_price: nil, vat_rate: "25.5"}
    ]
  },
  actor: jennie
)

# Kukka Oy Ab has weekly lobby flowers on invoice terms. Jennie entered them by
# hand, one order a week, and billed the first four together: one line per
# order and VAT rate, and their dates as the period of supply. The invoice is
# overdue and partly paid by bank transfer, and its sent email makes the next
# send a reminder. Last week's is delivered and not yet invoiced. Orders are
# created today and backdated, because Jennie can't place one in the past.
kukka = %{
  customer_name: "Mikael Lindqvist",
  customer_email: "office@kukka.fi",
  locale: "fi",
  payment_terms: :invoice
}

lobby_flowers = [custom_line.("Aulan kukat", "80.00"), catalogue_line.("Dark Chocolate Truffles", nil, 1)]

delivered_days_ago = fn attrs, days_ago ->
  attrs
  |> Map.put(:days_out, 0)
  |> place_custom.()
  |> Orders.mark_order_ready!(actor: jennie)
  |> Orders.mark_order_fulfilled!(actor: jennie)
  |> Ash.Seed.update!(%{
    ordered_at: DateTime.add(DateTime.utc_now(), -(days_ago + 3), :day),
    fulfillment_date: fulfillment_date_for.(-days_ago)
  })
end

{invoiced_weeks, [_last_week]} =
  [33, 26, 19, 12, 5]
  |> Enum.map(&delivered_days_ago.(Map.put(kukka, :line_items, lobby_flowers), &1))
  |> Enum.split(4)

overdue =
  invoiced_weeks
  |> Enum.map(& &1.id)
  |> Payments.create_invoice_for_orders!(actor: jennie)
  |> Payments.update_invoice_draft!(
    %{
      business_customer: true,
      company_name: "Kukka Oy Ab",
      business_id: "2944459-6",
      billing_address: "Kauppakatu 1\n65100 Vaasa",
      customer_reference: "PO 2026-114"
    },
    actor: jennie
  )
  |> Payments.issue_invoice!(actor: jennie)
  |> Payments.send_invoice!(actor: jennie)

overdue = Ash.Seed.update!(overdue, %{invoice_date: Date.add(today, -10), due_date: Date.add(today, -3)})

Payments.record_invoice_payment!(overdue, "120.00", %{paid_on: Date.add(today, -2)}, actor: jennie)

# From this week the lobby flowers are a subscription paid by invoice, a week
# after the last one, with its own hidden bouquet made inline. Each order is
# placed 2 days ahead for Jennie to invoice; until then the Overview shows its
# deliveries as not yet ordered. The office is closed the week after next, so
# Jennie skipped that delivery, and moved next week's a day earlier.
lobby_subscription =
  Orders.create_invoiced_subscription!(
    %{
      customer_name: kukka.customer_name,
      customer_email: kukka.customer_email,
      locale: kukka.locale,
      bouquet_name: "Aulan kukat",
      bouquet_price: "80.00",
      tax_rate_id: tax_rate.id,
      interval_weeks: 1,
      next_fulfillment_date: Date.add(fulfillment_date_for.(-5), 7),
      fulfillment_option_id: home_delivery.id,
      fulfillment_fee_override: "0",
      delivery_address: nearby_address.delivery_address,
      delivery_instructions: "Reception, ground floor"
    },
    actor: jennie
  )

next_week = Date.add(lobby_subscription.next_fulfillment_date, 7)
Orders.move_subscription_delivery!(lobby_subscription, next_week, Date.add(next_week, -1), actor: jennie)
Orders.skip_subscription_delivery!(lobby_subscription, Date.add(next_week, 7), actor: jennie)

# This invoice is paid in full by bank transfer.
paid =
  issue_and_send.(%{
    buyer_name: "Henrik Söderberg",
    buyer_email: "henrik.soderberg@example.fi",
    locale: "en-GB",
    lines: [invoice_line.("Wreath for the memorial, with a card", "95.00", "25.5")]
  })

Payments.record_invoice_payment!(paid, "95.00", actor: jennie)

# This invoice was sent to the wrong buyer, so Jennie cancelled it with a credit note.
credited =
  issue_and_send.(%{
    buyer_name: "Pirjo Laine",
    buyer_email: "pirjo.laine@example.fi",
    locale: "fi",
    lines: [invoice_line.("Kranssikurssi", "65.00", "25.5")]
  })

Payments.cancel_invoice!(%{invoice_id: credited.id, reason: "Laskutettu väärälle asiakkaalle"}, actor: jennie)

# This order for the same company is delivered today and invoiced on its own,
# so it is locked until the invoice is credited. Create invoice prefilled the
# company details from the company's latest invoice.
invoiced_order =
  place_custom.(%{
    customer_name: "Mikael Lindqvist",
    customer_email: "office@kukka.fi",
    locale: "fi",
    days_out: 0,
    payment_terms: :invoice,
    line_items: [custom_line.("Vastaanoton kukat", "240.00")]
  })
  |> Orders.mark_order_ready!(actor: jennie)
  |> Orders.mark_order_fulfilled!(actor: jennie)

Payments.create_invoice_for_orders!([invoiced_order.id], actor: jennie)
|> Payments.issue_invoice!(actor: jennie)
|> Payments.send_invoice!(actor: jennie)

# Next week's party flowers and next month's customer event. Create invoice on
# either offers the other and last week's lobby flowers, ticking those in its month.
place_custom.(
  Map.merge(kukka, %{
    days_out: 7,
    line_items: [custom_line.("Juhlan pöytäkukat", "380.00"), catalogue_line.("Bouquet 1", :large, 2)]
  })
)

place_custom.(Map.merge(kukka, %{days_out: 40, line_items: [custom_line.("Asiakastilaisuuden kukat", "260.00")]}))

# This café gave only a phone number, so it has no account. Its invoice needs
# its company details, and can be printed but not emailed.
place_custom.(%{
  customer_name: "Café Ruusu",
  customer_phone_number: "06 3177 200",
  locale: "sv-FI",
  payment_terms: :invoice,
  days_out: 2,
  line_items: [custom_line.("Bordsblommor, 6 vaser", "54.00")]
})

# These tags represent links Jennie has shared, giving the share drawer chips
# to pick and remove. Production starts with none.
for {parameter, value} <- [source: "newsletter", source: "instagram", medium: "social", campaign: "mothers-day-2026"] do
  Edenflowers.Marketing.use_tracking_tag!(parameter, value, actor: jennie)
end
