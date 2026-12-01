defmodule Edenflowers.Orders.Subscription.Changes.ChangeDelivery do
  @moduledoc """
  Records, or undoes, a one-off change to the scheduled delivery on the
  `date` argument: `kind: :skip` skips it, `:move` moves it to the `to`
  argument, `:undo` puts it back on its scheduled day.
  """
  use Ash.Resource.Change

  require Ash.Query

  alias Edenflowers.Orders.DeliveryChange

  @impl true
  def change(changeset, opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, subscription ->
      date = Ash.Changeset.get_argument(changeset, :date)

      with :ok <- record(opts[:kind], subscription, date, Ash.Changeset.get_argument(changeset, :to)) do
        {:ok, subscription}
      end
    end)
  end

  defp record(:undo, subscription, date, _to) do
    result =
      DeliveryChange
      |> Ash.Query.filter(subscription_id == ^subscription.id and date == ^date)
      |> Ash.bulk_destroy(:destroy, %{}, authorize?: false, return_errors?: true)

    if result.status == :success, do: :ok, else: {:error, result.errors}
  end

  defp record(kind, subscription, date, to) do
    params = %{subscription_id: subscription.id, date: date, moved_to: if(kind == :move, do: to)}

    with {:ok, _change} <- DeliveryChange |> Ash.Changeset.for_create(:upsert, params) |> Ash.create(authorize?: false),
         do: :ok
  end
end
