defmodule Edenflowers.Orders.Subscription.Changes.SendSubscriptionSetupEmail do
  @moduledoc """
  Emails the customer after a subscription is set up, with Jennie's rewrite of
  it when she made one.
  """

  use Ash.Resource.Change

  require Logger

  alias Edenflowers.Email
  alias Edenflowers.Email.Edits
  alias Edenflowers.Mailer
  alias Edenflowers.Translations

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      subscription =
        Ash.load!(
          changeset.data,
          [
            :first_order_discounted?,
            :first_delivery_date,
            :price_per_order,
            :fulfillment_option,
            product_variant: :product,
            user: [:first_name]
          ],
          Ash.Context.to_opts(context)
        )
        |> Translations.in_own_locale()

      email = subscription |> Email.subscription_set_up() |> Edits.apply_to(Edits.from_changeset(changeset))

      case Mailer.deliver(email) do
        {:ok, _result} ->
          Logger.info("Sent set-up email for subscription #{subscription.id}")
          Ash.Changeset.force_change_attribute(changeset, :setup_emailed_at, DateTime.utc_now())

        {:error, error} ->
          Ash.Changeset.add_error(changeset, "Failed to send subscription set-up email: #{inspect(error)}")
      end
    end)
  end
end
