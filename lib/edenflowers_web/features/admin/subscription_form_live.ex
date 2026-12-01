defmodule EdenflowersWeb.Admin.SubscriptionFormLive do
  @moduledoc "Admin page for setting up a Subscription a business pays by invoice."
  use EdenflowersWeb, {:live_view, gettext_domain: "admin"}

  import EdenflowersWeb.Admin.Components

  alias Edenflowers.Catalog
  alias Edenflowers.Format
  alias Edenflowers.Fulfillment
  alias Edenflowers.Orders.Subscription
  alias Edenflowers.ShopTime
  alias Edenflowers.Translations
  alias EdenflowersWeb.Admin.CustomerSearch
  alias EdenflowersWeb.Checkout.Fields
  alias EdenflowersWeb.Layouts

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_user
    locale = Localize.get_locale()

    form =
      AshPhoenix.Form.for_create(Subscription, :create_invoiced,
        actor: actor,
        params: %{"interval_weeks" => "1", "locale" => "sv-FI", "fulfillment_fee_override" => "0"}
      )

    bouquets =
      for variant <- Catalog.list_invoice_subscription_bouquets!(actor: actor) do
        {"#{Translations.translate(variant.product).name} · #{Format.currency(variant.price, locale)}", variant.id}
      end

    {:ok,
     socket
     |> assign(:page_title, ~t"New subscription")
     |> assign(:bouquets, bouquets)
     |> assign(:fulfillment_options, Fulfillment.list_options!(actor: actor) |> Translations.translate())
     |> assign(:customer_search_empty?, false)
     |> assign(:customer_term, "")
     |> assign(:form, to_form(form))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.admin flash={@flash} current_path={@current_path} current_user={@current_user}>
      <.admin_page>
        <.admin_page_header title={@page_title} back={{~t"Subscriptions", ~p"/admin/subscriptions"}} sticky>
          <:subtitle>{~t"Paid by invoice: each order is placed two days ahead, for you to invoice."}</:subtitle>
          <:actions>
            <.button navigate={~p"/admin/subscriptions"} variant="secondary" size="sm">{~t"Cancel"}</.button>
            <.button type="submit" form="subscription-form" variant="primary" size="sm">
              {~t"Create subscription"}
            </.button>
          </:actions>
        </.admin_page_header>

        <.form
          for={@form}
          id="subscription-form"
          phx-change="validate"
          phx-submit="save"
          data-warn-unsaved={~t"You have unsaved changes. Leave without saving?"}
          class="admin-card divide-base-content/12 max-w-3xl divide-y"
        >
          <.form_section title={~t"Customer"} joined>
            <.customer_picker field={@form[:customer_id]} empty?={@customer_search_empty?} focus="customer_focus" />
            <div class="grid grid-cols-1 gap-4 sm:grid-cols-2">
              <.input field={@form[:customer_name]} type="text" label={~t"Name"} class="input w-full" />
              <.input field={@form[:customer_email]} type="email" label={~t"Email"} class="input w-full" />
              <.input field={@form[:customer_phone_number]} type="tel" label={~t"Phone"} class="input w-full" />
              <.input
                field={@form[:locale]}
                type="select"
                label={~t"Language"}
                options={Edenflowers.Locales.options()}
                class="select w-full"
              />
            </div>
            <div class="mt-4"></div>
          </.form_section>

          <.form_section title={~t"Bouquet"} joined>
            <.input
              field={@form[:product_variant_id]}
              type="select"
              label={~t"Product"}
              prompt={~t"Choose…"}
              options={@bouquets}
              class="select w-full"
            />
            <p class="text-base-content/75 mt-2 text-sm">
              {~t"A draft product that can be bought as a subscription, with one size at the agreed price."}
              <.link navigate={~p"/admin/products/new"} class="link link-primary">{~t"New product"}</.link>
            </p>
            <div class="mt-4"></div>
          </.form_section>

          <.form_section title={~t"Delivery or pickup"} joined>
            <div class="grid grid-cols-1 gap-4 sm:grid-cols-2">
              <.input
                field={@form[:fulfillment_option_id]}
                type="select"
                label={~t"Method"}
                prompt={~t"Choose…"}
                options={Enum.map(@fulfillment_options, &{&1.name, &1.id})}
                class="select w-full"
              />
              <.input
                field={@form[:fulfillment_fee_override]}
                type="text"
                inputmode="decimal"
                label={~t"Fee per order"}
                class="input w-full"
              />
              <div class="sm:col-span-2">
                <.input field={@form[:delivery_address]} type="text" label={~t"Address"} class="input w-full" />
              </div>
              <div class="sm:col-span-2">
                <.input
                  field={@form[:delivery_instructions]}
                  type="textarea"
                  label={~t"Delivery instructions"}
                  class="textarea w-full"
                />
              </div>
            </div>
            <div class="mt-4"></div>
          </.form_section>

          <.form_section title={~t"Schedule"} joined>
            <div class="grid grid-cols-1 gap-4 sm:grid-cols-2">
              <.input
                field={@form[:interval_weeks]}
                type="select"
                label={~t"How often"}
                options={Enum.map(Subscription.intervals(), &{Fields.interval_label(&1), &1})}
                class="select w-full"
              />
              <.input
                field={@form[:next_fulfillment_date]}
                type="date"
                label={~t"First delivery"}
                min={Date.to_iso8601(ShopTime.today())}
                class="input w-full"
              />
            </div>
            <div class="mt-4"></div>
          </.form_section>

          <.form_section title={~t"Confirmation"} joined>
            <.input
              field={@form[:email_customer?]}
              type="checkbox"
              label={~t"Email the customer that it is set up"}
            />
            <div class="mt-4"></div>
          </.form_section>
        </.form>
      </.admin_page>
    </Layouts.admin>
    """
  end

  @impl true
  def handle_event("live_select_change", %{"id" => "customer-select", "text" => term}, socket),
    do: {:noreply, CustomerSearch.search(socket, term)}

  def handle_event("customer_focus", _params, socket), do: {:noreply, CustomerSearch.focus(socket)}

  def handle_event("validate", %{"form" => params}, socket) do
    params = CustomerSearch.prefill(params, socket.assigns.form[:customer_id].value, socket.assigns.current_user)
    {:noreply, assign(socket, :form, to_form(AshPhoenix.Form.validate(socket.assigns.form, params)))}
  end

  def handle_event("save", %{"form" => params}, socket) do
    case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
      {:ok, subscription} ->
        {:noreply,
         socket
         |> put_flash(:success, ~t"Subscription created.")
         |> push_navigate(to: ~p"/admin/subscriptions/#{subscription.id}")}

      {:error, form} ->
        {:noreply, assign(socket, :form, to_form(form))}
    end
  end
end
