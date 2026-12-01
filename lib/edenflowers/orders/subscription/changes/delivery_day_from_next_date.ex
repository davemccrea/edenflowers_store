defmodule Edenflowers.Orders.Subscription.Changes.DeliveryDayFromNextDate do
  @moduledoc "Sets a new subscription's delivery day to the weekday of its first date."
  use Ash.Resource.Change

  alias Edenflowers.Fulfillment.Weekday

  @impl true
  def change(changeset, _opts, _context) do
    case Ash.Changeset.get_attribute(changeset, :next_fulfillment_date) do
      %Date{} = date -> Ash.Changeset.force_change_attribute(changeset, :delivery_day, Weekday.from_date(date))
      _none -> changeset
    end
  end
end
