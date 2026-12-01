defmodule Edenflowers.Orders.Subscription.Validations.DeliverableAddress do
  @moduledoc """
  A customer moves their invoice subscription only to an address its delivery
  option can find and reach: Jennie set its fee for where they were, and
  pricing accepts any address once a fee is set. Jennie may move it anywhere.
  """
  use Ash.Resource.Validation

  alias Edenflowers.Fulfillment
  alias Edenflowers.Fulfillment.DeliveryError

  @impl true
  def validate(_changeset, _opts, %{actor: %{admin: true}}), do: :ok

  def validate(changeset, _opts, _context) do
    address = Ash.Changeset.get_attribute(changeset, :delivery_address)

    if Ash.Changeset.changing_attribute?(changeset, :delivery_address) and address do
      case Fulfillment.calculate_delivery(address, changeset.data.fulfillment_option_id, authorize?: false) do
        {:ok, %{error: nil}} -> :ok
        {:ok, %{error: reason}} -> error(reason)
        {:error, _error} -> error(:unknown)
      end
    else
      :ok
    end
  end

  defp error(reason), do: {:error, field: :delivery_address, message: DeliveryError.message(reason)}
end
