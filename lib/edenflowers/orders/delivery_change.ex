defmodule Edenflowers.Orders.DeliveryChange do
  @moduledoc """
  A one-off change to a single scheduled delivery of a Subscription: skipped,
  or moved to another day. The occurrence job follows it when it places that
  delivery's order. Made, changed and undone only through the Subscription's
  `:skip_delivery`, `:move_delivery` and `:undo_delivery_change`, which check
  who may and until when.
  """
  use Ash.Resource,
    domain: Edenflowers.Orders,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  attributes do
    uuid_primary_key :id

    attribute :date, :date do
      allow_nil? false
      public? true
      description "The scheduled delivery date it changes."
    end

    attribute :moved_to, :date do
      public? true
      description "The day the delivery goes on instead, or nil when it is skipped."
    end

    timestamps()
  end

  relationships do
    belongs_to :subscription, Edenflowers.Orders.Subscription, allow_nil?: false, public?: true
  end

  identities do
    identity :unique_date, [:subscription_id, :date]
  end

  actions do
    defaults [:read, :destroy]

    create :upsert do
      accept [:subscription_id, :date, :moved_to]
      upsert? true
      upsert_identity :unique_date
      upsert_fields [:moved_to, :updated_at]
    end
  end

  # The Subscription's actions authorize making and undoing them, then do so
  # without authorizing again. Reading follows the subscription's owner.
  policies do
    bypass actor_attribute_equals(:admin, true) do
      authorize_if action_type(:read)
    end

    bypass actor_attribute_equals(:system, true) do
      authorize_if action_type(:read)
    end

    policy action_type(:read) do
      authorize_if expr(subscription.user_id == ^actor(:id))
    end
  end

  postgres do
    repo Edenflowers.Repo
    table "delivery_changes"

    references do
      reference :subscription, on_delete: :delete
    end
  end
end
