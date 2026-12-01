defmodule Edenflowers.Catalog.Validations.PhotoBeforePublishing do
  @moduledoc """
  A product the store shows needs a photo. A draft may have none, such as a
  business's own bouquet Jennie makes while setting up its subscription.
  """
  use Ash.Resource.Validation
  use GettextSigils, backend: EdenflowersWeb.Gettext, sigils: [domain: "admin"]

  @impl true
  def validate(changeset, _opts, _context) do
    if Ash.Changeset.get_attribute(changeset, :draft) == false and
         (Ash.Changeset.get_attribute(changeset, :photo_slugs) || []) == [] do
      {:error, field: :photo_slugs, message: ~t"Add a photo before publishing."}
    else
      :ok
    end
  end
end
