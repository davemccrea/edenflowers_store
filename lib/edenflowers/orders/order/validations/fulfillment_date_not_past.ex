defmodule Edenflowers.Orders.Order.Validations.FulfillmentDateNotPast do
  @moduledoc """
  The one date rule Jennie can't override when she edits an order still to
  make: closed days and deadlines only warn her, but moving it into the past is
  always a mistake. A new Custom Order may be past-dated; see FulfilPastOrder.
  """
  use Ash.Resource.Validation
  use GettextSigils, backend: EdenflowersWeb.Gettext

  @impl true
  def validate(changeset, _opts, _context) do
    case Ash.Changeset.get_attribute(changeset, :fulfillment_date) do
      %Date{} = date ->
        if Date.before?(date, Edenflowers.ShopTime.today()) do
          {:error, field: :fulfillment_date, message: ~t"Fulfillment date cannot be in the past"}
        else
          :ok
        end

      _ ->
        :ok
    end
  end
end
