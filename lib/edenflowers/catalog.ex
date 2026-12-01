defmodule Edenflowers.Catalog do
  @moduledoc """
  Entry point for the shop catalogue.

  `Product` holds translated copy and photos, `ProductCategory` controls
  storefront grouping and visibility, and `ProductVariant` carries each size's
  price and optional stock. The generated reads distinguish admin data from
  products visible in the store.
  """

  use Ash.Domain,
    otp_app: :edenflowers,
    extensions: [AshAdmin.Domain]

  admin do
    show?(true)
  end

  resources do
    resource Edenflowers.Catalog.Product do
      define :list_store_products, action: :for_store
      define :list_featured_products, action: :featured
      define :list_featured_cards, action: :featured_cards
      define :list_subscribable_products, action: :subscribable
      define :list_bouquets, action: :bouquets
      define :list_products_by_category, action: :by_category, args: [:category_id]
      define :get_product_by_id, action: :for_product_page, get_by: [:id]
      define :get_product_by_slug, action: :for_product_page, get_by: [:slug]
      define :current_product_slug, action: :current_slug, args: [:param]
    end

    resource Edenflowers.Catalog.FormerProductSlug

    resource Edenflowers.Catalog.ProductVariant do
      define :list_card_drawer_variants, action: :for_card_drawer
      define :list_invoice_subscription_bouquets, action: :invoice_subscription_bouquets
      define :list_custom_order_variants, action: :for_custom_order
      define :list_subscription_sizes, action: :subscription_sizes, args: [:current_variant_id]
      define :get_variant_by_id, action: :read, get_by: [:id]
    end

    resource Edenflowers.Catalog.ProductCategory do
      define :list_categories, action: :public
      define :list_all_categories, action: :in_store_order
      define :set_category_visibility, action: :set_visibility, args: [:visibility]
      define :move_category, action: :move, args: [:direction]
      define :get_category_by_slug, action: :public_by_slug, args: [:slug]
    end
  end
end
