defmodule Edenflowers.Orders.Subscription.Validations.SubscribableVariant do
  @moduledoc """
  A new subscription's bouquet is a size of a subscribable product, published
  or a draft, so the product can't stop being subscribable under it. Without
  one, CreateBouquet makes it.
  """
  use Ash.Resource.Validation
  use GettextSigils, backend: EdenflowersWeb.Gettext, sigils: [domain: "admin"]

  alias Edenflowers.Catalog

  @impl true
  def validate(changeset, _opts, _context) do
    variant_id = Ash.Changeset.get_attribute(changeset, :product_variant_id)

    case variant_id && Catalog.get_variant_by_id(variant_id, load: [:product], authorize?: false) do
      nil -> :ok
      {:ok, %{product: %{subscribable: true}}} -> :ok
      _ -> {:error, field: :product_variant_id, message: ~t"Choose a subscribable product."}
    end
  end
end
