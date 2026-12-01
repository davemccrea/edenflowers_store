defmodule Edenflowers.Catalog.ProductVariant do
  @moduledoc """
  A product size with its own price, optional photo, and optional tracked stock. Removed sizes are archived so past order lines keep their reference.
  """

  use Ash.Resource,
    otp_app: :edenflowers,
    domain: Edenflowers.Catalog,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshArchival.Resource],
    notifiers: [Ash.Notifier.PubSub]

  require Ash.Sort

  alias Edenflowers.Events
  alias Edenflowers.Orders.Validations

  attributes do
    uuid_primary_key :id

    attribute :price, :decimal do
      description "In euros, VAT included."
      allow_nil? false
      constraints min: 0, scale: 2
    end

    attribute :size, Edenflowers.Catalog.ProductVariantSize

    attribute :height_cm, :string do
      description "Display text such as \"30–40\", so a range or a single value both fit, as are the other " <>
                    "measurements below. The category's product type says which of them its sizes have; see " <>
                    "ProductType."
    end

    attribute :stem_count, :string
    attribute :diameter_cm, :string
    attribute :dimensions_cm, :string
    attribute :pot_cm, :string
    attribute :weight_g, :string
    attribute :pieces, :string

    attribute :own_photo_slug, :string do
      description "One of the product's photos, or nil to show its main photo; see `photo_slug`."
    end

    attribute :stock_quantity, :integer do
      description "The size's Stock. Nil for a size made to order, which never runs out."
      constraints min: 0
    end

    attribute :draft, :boolean do
      description "Not on sale yet, or no longer: the store reads leave a draft size out while the product's others stay."
      allow_nil? false
      default true
    end
  end

  relationships do
    belongs_to :product, Edenflowers.Catalog.Product do
      description "The product this is a size of."
      allow_nil? false
    end
  end

  calculations do
    calculate :size_rank,
              :integer,
              {Edenflowers.Calculations.Rank, field: :size, order: Edenflowers.Catalog.ProductVariantSize.values()} do
      description "Small 1, medium 2, large 3: what the admin tables sort sizes by."
    end

    calculate :photo_slug, :string, expr(own_photo_slug || product.main_photo_slug) do
      description "The photo to show for this size: its own, else the product's main photo."
    end
  end

  actions do
    defaults [
      :read,
      create: [
        :price,
        :size,
        :height_cm,
        :stem_count,
        :diameter_cm,
        :dimensions_cm,
        :pot_cm,
        :weight_g,
        :pieces,
        :own_photo_slug,
        :stock_quantity,
        :product_id,
        :draft
      ],
      update: [
        :price,
        :size,
        :height_cm,
        :stem_count,
        :diameter_cm,
        :dimensions_cm,
        :pot_cm,
        :weight_g,
        :pieces,
        :own_photo_slug,
        :stock_quantity,
        :draft
      ]
    ]

    update :adjust_stock do
      description "Adds `by` to the Stock, negative to take it. Placing an order takes Stock and cancelling puts it " <>
                    "back; it never goes below 0. See Orders.Order.Changes.AdjustStock."

      argument :by, :integer, allow_nil?: false

      change atomic_update(
               :stock_quantity,
               expr(if(stock_quantity + ^arg(:by) < 0, 0, stock_quantity + ^arg(:by)))
             )
    end

    destroy :destroy do
      description "Archives a removed size, so past orders keep it. Refused while a current Subscription is for it."
      primary? true
      require_atomic? false

      validate {Validations.NotReferencedByCurrentSubscription, reference: :product_variant, field: :id}
    end

    read :for_card_drawer do
      description "Card sizes offered in checkout's card drawer, as cards are hidden from the storefront. Only " <>
                    "published sizes in stock."

      filter expr(
               draft == false and
                 (is_nil(stock_quantity) or stock_quantity > 0) and
                 product.draft == false and
                 product.product_category.slug == "cards" and
                 product.product_category.visibility != :draft
             )

      prepare build(load: [:photo_slug, product: [:tax_rate]])
    end

    read :for_custom_order do
      description "Sizes Jennie can add to a Custom Order, grouped by product. Draft and sold-out sizes stay, as a " <>
                    "custom order can be priced for anything the shop can make; cards are added through the card " <>
                    "drawer instead."

      filter expr(product.product_category.slug != "cards")
      prepare build(load: [:product])

      # Ahead of the resource's own price sort, so each product's sizes stay together.
      prepare fn query, _context ->
        Ash.Query.sort(query, [{Ash.Sort.expr_sort(product.name, :string), :asc}], prepend?: true)
      end
    end

    read :invoice_subscription_bouquets do
      description "The sizes Jennie can make an invoice Subscription's bouquet: those of draft subscribable " <>
                    "products, which she makes per business and the store never shows."

      filter expr(product.subscribable == true and product.draft == true)
      prepare build(load: [:product])

      prepare fn query, _context ->
        Ash.Query.sort(query, [{Ash.Sort.expr_sort(product.name, :string), :asc}], prepend?: true)
      end
    end

    read :subscription_sizes do
      description "The sizes a Subscription can switch to. Its current size stays on offer even once it's a draft, " <>
                    "so the customer can keep it."

      argument :current_variant_id, :uuid do
        allow_nil? false
        description "The Subscription's current size. The other sizes listed are its product's."
      end

      filter expr(
               exists(product.product_variants, id == ^arg(:current_variant_id)) and
                 (draft == false or id == ^arg(:current_variant_id))
             )
    end
  end

  preparations do
    prepare build(sort: [price: :asc])
  end

  policies do
    bypass actor_attribute_equals(:admin, true) do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if always()
    end

    policy action_type([:create, :update, :destroy]) do
      description "All mutations require admin actor (covered by bypass above)."
      forbid_if always()
    end
  end

  # Product pages listen so a size that sells out elsewhere shows as sold out;
  # the admin follows the same change through its product list.
  pub_sub do
    module EdenflowersWeb.Endpoint

    publish_all :create, Events.product_variant_changed(:product_id)
    publish_all :update, Events.product_variant_changed(:product_id)
    publish_all :destroy, Events.product_variant_changed(:product_id), previous_values?: true

    publish_all :create, Events.admin_products()
    publish_all :update, Events.admin_products()
    publish_all :destroy, Events.admin_products(), previous_values?: true

    publish_all :create, Events.admin_product(:product_id)
    publish_all :update, Events.admin_product(:product_id)
    publish_all :destroy, Events.admin_product(:product_id), previous_values?: true
  end

  # Removing a size archives it: past orders still reference it. The base
  # filter (rather than a read-action filter) also hides archived sizes from
  # relationship expressions like the store's `exists(product_variants)` and
  # the `cheapest_price` aggregate.
  resource do
    base_filter expr(is_nil(archived_at))
  end

  archive do
    base_filter? true
  end

  postgres do
    table "product_variants"
    repo Edenflowers.Repo
    base_filter_sql "(archived_at IS NULL)"

    # The generator would carry `scale: 2` into the migration, which Ecto
    # rejects without a precision. Ash still validates the scale; the check
    # constraint enforces cents at the database.
    migration_types price: :decimal

    check_constraints do
      check_constraint :price, "product_variants_valid_price",
        check: "price >= 0 AND price = round(price, 2)",
        message: "must be a non-negative amount in whole cents"
    end
  end
end
