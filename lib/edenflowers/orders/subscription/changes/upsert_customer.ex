defmodule Edenflowers.Orders.Subscription.Changes.UpsertCustomer do
  @moduledoc """
  Gives a subscription Jennie sets up the customer account she picked as
  `customer_id`, or else the one `customer_email` names, made with
  `customer_name` if there is none, so the business can sign in and manage it.
  """
  use Ash.Resource.Change

  import Edenflowers.Actors

  alias Edenflowers.Accounts

  @impl true
  def change(changeset, _opts, _context) do
    customer =
      {Ash.Changeset.get_argument(changeset, :customer_id), Ash.Changeset.get_argument(changeset, :customer_email)}

    case customer do
      {nil, nil} -> changeset
      {nil, email} -> upsert(changeset, email)
      {id, _email} -> Ash.Changeset.force_change_attribute(changeset, :user_id, id)
    end
  end

  defp upsert(changeset, email) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      name = Ash.Changeset.get_argument(changeset, :customer_name)

      case Accounts.upsert_user(to_string(email), name, actor: system_actor()) do
        {:ok, user} -> Ash.Changeset.force_change_attribute(changeset, :user_id, user.id)
        {:error, error} -> Ash.Changeset.add_error(changeset, error)
      end
    end)
  end
end
