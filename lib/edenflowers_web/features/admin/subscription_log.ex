defmodule EdenflowersWeb.Admin.SubscriptionLog do
  @moduledoc """
  Turns a subscription's paper trail versions into the log on its admin page,
  newest first.

  Each scheduled occurrence creates an order that is already listed on the page.
  Omit routine occurrence versions to avoid duplicating that list, but retain
  versions that put the subscription on hold after a payment failure. Changes
  made by a person name that user; system changes from jobs and webhooks do not.
  """
  use GettextSigils, backend: EdenflowersWeb.Gettext, sigils: [domain: "admin"]

  import EdenflowersWeb.CoreComponents, only: [variant_size_label: 1]

  alias Edenflowers.Format
  alias EdenflowersWeb.Checkout.Fields

  @doc "`sizes` maps each of the product's variant ids to its size, since a version holds only the id."
  def entries(versions, sizes, locale) do
    versions
    |> Enum.reject(&routine_occurrence?/1)
    |> Enum.map(&entry(&1, sizes, locale))
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
  end

  defp routine_occurrence?(%{version_action_name: :create_occurrence, changes: changes}),
    do: changes["state"] != "payment_failed"

  defp routine_occurrence?(_version), do: false

  defp entry(version, sizes, locale) do
    %{
      id: "version-#{version.id}",
      at: version.version_inserted_at,
      title: title(version),
      warning?: version.version_action_name == :create_occurrence,
      details: details(version, sizes, locale)
    }
  end

  defp title(%{user: %{name: name}} = version) when is_binary(name),
    do: ~t"#{event = event(version)} · #{name = name}"

  defp title(%{user: %{email: email}} = version) when email != nil,
    do: ~t"#{event = event(version)} · #{name = to_string(email)}"

  defp title(version), do: event(version)

  defp event(%{version_action_name: :activate}), do: ~t"Started"
  defp event(%{version_action_name: :create_invoiced}), do: ~t"Set up, paid by invoice"
  defp event(%{version_action_name: :send_setup_email}), do: ~t"Confirmation emailed"
  defp event(%{version_action_name: :send_heads_up_email}), do: ~t"Reminder emailed"
  defp event(%{version_action_name: :send_cancelled_email}), do: ~t"Cancellation emailed"
  defp event(%{version_action_name: :send_cancellation_confirmed_email}), do: ~t"Cancellation emailed"
  defp event(%{version_action_name: :create_occurrence}), do: ~t"Card refused, held until the payment link is paid"
  defp event(%{version_action_name: :reactivate}), do: ~t"Payment received, deliveries restarted"
  defp event(%{version_action_name: :pause}), do: ~t"Paused"
  defp event(%{version_action_name: :resume}), do: ~t"Resumed"
  defp event(%{version_action_name: :change}), do: ~t"Changed"
  defp event(%{version_action_name: :change_delivery_details}), do: ~t"Delivery details changed"
  defp event(%{version_action_name: :skip_delivery}), do: ~t"Delivery skipped"
  defp event(%{version_action_name: :move_delivery}), do: ~t"Delivery moved"
  defp event(%{version_action_name: :undo_delivery_change}), do: ~t"Delivery put back on its day"
  defp event(%{version_action_name: :replace_card}), do: ~t"Card replaced"
  defp event(%{version_action_name: :cancel}), do: dpgettext("admin", "subscription", "Cancelled")
  # Never show Jennie an action's code name.
  defp event(_version), do: ~t"Changed"

  # Omit creation details because they repeat the subscription fields already shown on the page.
  defp details(%{version_action_type: :create}, _sizes, _locale), do: []

  defp details(%{version_action_name: :replace_card, changes: changes}, _sizes, _locale) do
    card =
      Fields.card_label(%{
        card_brand: changes["card_brand"],
        card_last4: changes["card_last4"],
        card_exp_month: changes["card_exp_month"],
        card_exp_year: changes["card_exp_year"]
      })

    if card, do: [{~t"Card", card}], else: []
  end

  defp details(%{changes: changes}, sizes, locale) do
    Enum.flat_map(
      [
        {"product_variant_id", ~t"Size", &size(&1, sizes)},
        {"interval_weeks", ~t"Interval", &Fields.interval_label/1},
        {"next_fulfillment_date", ~t"Next delivery", &Format.date(Date.from_iso8601!(&1), locale)}
      ],
      fn {field, label, show} ->
        if Map.has_key?(changes, field), do: [{label, show.(changes[field])}], else: []
      end
    )
  end

  defp size(variant_id, sizes) do
    case Map.fetch(sizes, variant_id) do
      {:ok, size} -> variant_size_label(size)
      :error -> "—"
    end
  end
end
