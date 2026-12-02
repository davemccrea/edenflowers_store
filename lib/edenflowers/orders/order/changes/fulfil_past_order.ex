defmodule Edenflowers.Orders.Order.Changes.FulfilPastOrder do
  @moduledoc """
  A Custom Order entered with a past fulfillment date has already gone out:
  Jennie is recording it after the fact, so it is placed fulfilled.
  """
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    case Ash.Changeset.get_attribute(changeset, :fulfillment_date) do
      %Date{} = date ->
        if Date.before?(date, Edenflowers.ShopTime.today()) do
          Ash.Changeset.force_change_attribute(changeset, :fulfillment_status, :fulfilled)
        else
          changeset
        end

      _ ->
        changeset
    end
  end
end
