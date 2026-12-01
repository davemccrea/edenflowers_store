defmodule Edenflowers.Orders.Subscription.Validations.DeliveryAddress do
  @moduledoc """
  A subscription that delivers needs an address. Its Occurrences are made
  without one being checked again, so a missing address would recur on every
  order.
  """
  use Ash.Resource.Validation

  alias Edenflowers.Fulfillment
  alias Edenflowers.Fulfillment.DeliveryError

  @impl true
  def validate(changeset, _opts, _context) do
    option_id = Ash.Changeset.get_attribute(changeset, :fulfillment_option_id)
    address = Ash.Changeset.get_attribute(changeset, :delivery_address)

    case option_id && is_nil(address) && Fulfillment.get_option_by_id(option_id, authorize?: false) do
      {:ok, %{fulfillment_method: :delivery}} ->
        {:error, field: :delivery_address, message: DeliveryError.message(:address_required)}

      _pickup_unknown_or_has_address ->
        :ok
    end
  end
end
