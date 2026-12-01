defmodule Edenflowers.Payments.InvoiceOrder do
  @moduledoc """
  One order an Invoice bills. An invoice may bill several orders of one
  customer, such as a month of a Repeating order's deliveries, and an order
  may be billed again after a Credit note cancels its invoice, so the link is
  its own row rather than a column on either.
  """
  use Ash.Resource,
    domain: Edenflowers.Payments,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub]

  alias Edenflowers.Events

  attributes do
    uuid_primary_key :id

    attribute :amount, :decimal do
      description "The order's Balance this invoice billed, in euros, set when it is issued. Nil on a draft."
      public? true
    end

    timestamps()
  end

  relationships do
    belongs_to :invoice, Edenflowers.Payments.Invoice do
      allow_nil? false
      public? true
    end

    belongs_to :order, Edenflowers.Orders.Order do
      allow_nil? false
      public? true
    end
  end

  calculations do
    calculate :other_order_count, :integer, expr(invoice.order_count - 1) do
      description "How many other orders the same invoice bills, for the order page."
    end
  end

  identities do
    identity :unique_order_per_invoice, [:invoice_id, :order_id]
  end

  actions do
    defaults [:read]

    create :create do
      primary? true
      accept [:invoice_id, :order_id]
    end

    update :bill do
      primary? true
      description "Records the Balance this order had when its invoice was issued."
      accept [:amount]
    end
  end

  policies do
    bypass actor_attribute_equals(:system, true) do
      authorize_if action_type(:read)
    end

    bypass actor_attribute_equals(:admin, true) do
      authorize_if action_type(:read)
      # Only a draft's own action links orders, after checking they can be invoiced together.
      authorize_if accessing_from(Edenflowers.Payments.Invoice, :invoice_orders)
    end
  end

  # The order page follows the invoices that bill it; issuing bills each link.
  pub_sub do
    module EdenflowersWeb.Endpoint

    publish_all :create, Events.admin_order(:order_id)
    publish_all :update, Events.admin_order(:order_id)
  end

  postgres do
    repo Edenflowers.Repo
    table "invoice_orders"

    custom_indexes do
      index [:order_id]
    end

    references do
      reference :invoice, on_delete: :delete
      reference :order, on_delete: :restrict
    end
  end
end
