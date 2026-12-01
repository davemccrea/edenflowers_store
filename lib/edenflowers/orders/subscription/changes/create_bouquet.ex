defmodule Edenflowers.Orders.Subscription.Changes.CreateBouquet do
  @moduledoc """
  Makes the bouquet of an invoice subscription Jennie sets up from a name,
  price and VAT rate, when she picks no existing one: a hidden (draft)
  subscribable product in the bouquets category with one size at that price,
  so the store never shows it. She edits it later like any product.
  """
  use Ash.Resource.Change

  alias Edenflowers.Catalog.Product
  alias Edenflowers.Catalog.ProductCategory

  @impl true
  def change(changeset, _opts, _context) do
    if Ash.Changeset.get_attribute(changeset, :product_variant_id) do
      changeset
    else
      Ash.Changeset.before_action(changeset, &create/1)
    end
  end

  defp create(changeset) do
    name = Ash.Changeset.get_argument(changeset, :bouquet_name)

    with {:ok, category} <- Ash.get(ProductCategory, %{slug: "bouquets"}, authorize?: false),
         {:ok, product} <-
           Product
           |> Ash.Changeset.for_create(
             :create,
             %{
               name: name,
               description: name,
               photo_slugs: [],
               draft: true,
               subscribable: true,
               product_category_id: category.id,
               tax_rate_id: Ash.Changeset.get_argument(changeset, :tax_rate_id),
               product_variants: [%{price: Ash.Changeset.get_argument(changeset, :bouquet_price), size: :medium}]
             },
             authorize?: false
           )
           |> Ash.create(load: [:product_variants]) do
      [variant] = product.product_variants
      Ash.Changeset.force_change_attribute(changeset, :product_variant_id, variant.id)
    else
      {:error, error} -> Ash.Changeset.add_error(changeset, error)
    end
  end
end
