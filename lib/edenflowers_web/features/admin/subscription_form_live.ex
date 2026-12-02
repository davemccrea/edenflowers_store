defmodule EdenflowersWeb.Admin.SubscriptionFormLive do
  @moduledoc "Admin page for setting up a Subscription a business pays by invoice."
  use EdenflowersWeb, {:live_view, gettext_domain: "admin"}

  import EdenflowersWeb.Admin.Components
  import EdenflowersWeb.Admin.Drawers, only: [customer_email: 1, keep_email_edits: 3, refusal: 1]

  alias Edenflowers.Catalog
  alias Edenflowers.Email.Preview
  alias Edenflowers.Format
  alias Edenflowers.Fulfillment
  alias Edenflowers.Orders
  alias Edenflowers.Orders.Subscription
  alias Edenflowers.Pricing
  alias Edenflowers.ShopTime
  alias Edenflowers.Translations
  alias EdenflowersWeb.Admin.CustomerSearch
  alias EdenflowersWeb.Admin.DeliveryQuote
  alias EdenflowersWeb.Checkout.Fields
  alias EdenflowersWeb.Layouts

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_user
    locale = Localize.get_locale()

    form =
      AshPhoenix.Form.for_create(Subscription, :create_invoiced,
        actor: actor,
        params: %{
          "interval_weeks" => "1",
          "locale" => "sv-FI",
          "fulfillment_fee_override" => "0"
        },
        transform_params: &keep_email_edits/3
      )

    tax_rates = Pricing.list_selectable_tax_rates!(actor: actor)

    variants = Catalog.list_invoice_subscription_bouquets!(actor: actor)

    bouquets =
      for variant <- variants do
        {"#{Translations.translate(variant.product).name} · #{Format.currency(variant.price, locale)}", variant.id}
      end

    {:ok,
     socket
     |> assign(:page_title, ~t"New subscription")
     |> assign(:bouquets, bouquets)
     |> assign(:free_delivery_variant_ids, for(v <- variants, v.product.free_delivery, into: MapSet.new(), do: v.id))
     |> assign(
       :tax_rate_options,
       Enum.map(tax_rates, &{"#{&1.name} (#{Format.percentage(&1.percentage, locale)})", &1.id})
     )
     |> assign(:fulfillment_options, Fulfillment.list_options!(actor: actor) |> Translations.translate())
     |> assign(:customer_search_empty?, false)
     |> assign(:customer_term, "")
     |> assign(:delivery_quote, nil)
     |> assign(:locale, locale)
     |> assign(:past_dates, [])
     |> assign(:past_deliveries, [])
     |> assign_form(form)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.admin flash={@flash} current_path={@current_path} current_user={@current_user}>
      <.admin_page>
        <.admin_page_header title={@page_title} back={{~t"Subscriptions", ~p"/admin/subscriptions"}} sticky>
          <:subtitle>
            {~t"Paid by invoice: each order is placed #{count = Subscription.lead_days()} day(s) ahead, for you to invoice."N}
          </:subtitle>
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
            <div class="mb-4 empty:hidden"><.refusal form={@form} /></div>
            <.customer_picker field={@form[:customer_id]} empty?={@customer_search_empty?} focus="customer_focus" />
            <div class="grid grid-cols-1 gap-4 sm:grid-cols-2">
              <div class="sm:col-span-2">
                <.input
                  field={@form[:customer_name]}
                  type="text"
                  label={~t"Name"}
                  class="input w-full"
                  autocapitalize="words"
                />
              </div>
              <.input
                field={@form[:customer_phone_number]}
                type="tel"
                label={~t"Phone"}
                class="input w-full"
                autocomplete="off"
              />
              <%!-- A new customer's account is made from it; a picked one's comes filled in. --%>
              <.input
                field={@form[:customer_email]}
                type="email"
                label={~t"Email"}
                required={@form[:customer_id].value in [nil, ""]}
                class="input w-full"
                autocomplete="off"
              />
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
              prompt={~t"New bouquet"}
              options={@bouquets}
              class="select w-full"
            />
            <p class="text-base-content/75 mt-2 text-sm">
              {~t"Any product, or a new one made for a business at its agreed price, which the store never shows."}
            </p>
            <div :if={@form[:product_variant_id].value in [nil, ""]} class="mt-4 grid grid-cols-1 gap-4 sm:grid-cols-3">
              <.input field={@form[:bouquet_name]} type="text" label={~t"Name"} required class="input w-full" />
              <.input
                field={@form[:bouquet_price]}
                type="text"
                inputmode="decimal"
                label={~t"Price"}
                required
                class="input w-full"
              />
              <.input
                field={@form[:tax_rate_id]}
                type="select"
                label={~t"VAT rate"}
                options={@tax_rate_options}
                required
                class="select w-full"
              />
            </div>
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
              <div :if={@delivery?} class="sm:col-span-2">
                <.input
                  field={@form[:delivery_address]}
                  type="text"
                  label={~t"Delivery address"}
                  required
                  class="input w-full"
                  autocomplete="off"
                  phx-blur="quote_delivery"
                  loading={match?(%{status: :loading}, @quote)}
                  confirmed={match?(%{status: :ok}, @quote)}
                />
                <DeliveryQuote.delivery_quote
                  quote={@quote}
                  override={@form[:fulfillment_fee_override].value}
                  use_event="use_quoted_fee"
                />
              </div>
              <div :if={@delivery?} class="sm:col-span-2">
                <.input
                  field={@form[:delivery_instructions]}
                  type="text"
                  label={~t"Delivery instructions"}
                  class="input w-full"
                />
              </div>
            </div>
            <div class="mt-4"></div>
          </.form_section>

          <.form_section title={~t"Who it's for"} joined>
            <p class="text-base-content/75 mb-4 text-sm">{~t"Leave blank when the customer receives it."}</p>
            <div class="grid grid-cols-1 gap-4 sm:grid-cols-2">
              <.input
                field={@form[:recipient_name]}
                type="text"
                label={~t"Recipient name"}
                class="input w-full"
                autocapitalize="words"
              />
              <.input
                field={@form[:recipient_phone_number]}
                type="tel"
                label={if @delivery?, do: ~t"Recipient phone (for the delivery)", else: ~t"Recipient phone"}
                class="input w-full"
                autocomplete="off"
              />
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
                min={Date.to_iso8601(Subscription.earliest_first_date())}
                class="input w-full"
              />
            </div>
            <fieldset :if={@past_dates != []} id="past-deliveries" class="mt-4 space-y-2">
              <legend class="text-base-content mb-1 text-sm font-semibold">{~t"Deliveries already made"}</legend>
              <p class="text-base-content/75 text-sm">
                {~t"Each ticked date is saved as a delivered order, to invoice. Untick any that didn't go out, and change the day one went out on if it wasn't the scheduled one."}
              </p>
              <div
                :for={{date, index} <- Enum.with_index(@past_dates)}
                class="flex flex-wrap items-center gap-x-4 gap-y-1 text-sm"
              >
                <label class="min-w-48 flex items-center gap-3">
                  <input type="hidden" name={"#{@form[:past_deliveries].name}[#{index}][date]"} value="" />
                  <input
                    type="checkbox"
                    class="checkbox checkbox-sm"
                    name={"#{@form[:past_deliveries].name}[#{index}][date]"}
                    value={Date.to_iso8601(date)}
                    checked={past_delivery(@past_deliveries, date) != nil}
                  />
                  {Format.weekday_date(date, @locale)}
                </label>
                <label class="flex items-center gap-2">
                  {~t"Delivered on"}
                  <input
                    type="date"
                    class="input input-sm"
                    name={"#{@form[:past_deliveries].name}[#{index}][delivered_on]"}
                    value={delivered_on(@past_deliveries, date)}
                    max={Date.to_iso8601(ShopTime.today())}
                  />
                </label>
              </div>
              <.error :for={{message, _opts} <- @form[:past_deliveries].errors}>{message}</.error>
            </fieldset>
            <div class="mt-4"></div>
          </.form_section>

          <.form_section title={~t"Confirmation"} joined>
            <.customer_email
              id="subscription-email"
              send={@form[:email_customer?]}
              label={~t"Email the customer that it is set up"}
              form={@form}
              preview={@preview}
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
    {params, socket} = tick_past_deliveries(params, socket)
    option_before = socket.assigns.form[:fulfillment_option_id].value
    socket = assign_form(socket, AshPhoenix.Form.validate(socket.assigns.form, params))

    if socket.assigns.form[:fulfillment_option_id].value == option_before,
      do: {:noreply, socket},
      else: {:noreply, quote_delivery(socket)}
  end

  def handle_event("quote_delivery", %{"value" => address}, socket),
    do: {:noreply, quote_delivery(socket, address)}

  def handle_event("use_quoted_fee", %{"fee" => fee}, socket) do
    form = socket.assigns.form
    params = Map.put(form.params, "fulfillment_fee_override", fee)
    {:noreply, assign_form(socket, AshPhoenix.Form.validate(form.source, params))}
  end

  def handle_event("save", %{"form" => params}, socket) do
    {params, socket} = tick_past_deliveries(params, socket)

    case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
      {:ok, subscription} ->
        {:noreply,
         socket
         |> put_flash(:success, ~t"Subscription created.")
         |> push_navigate(to: ~p"/admin/subscriptions/#{subscription.id}")}

      {:error, form} ->
        {:noreply, assign_form(socket, form)}
    end
  end

  @impl true
  def handle_async(:delivery_quote, result, socket) do
    case DeliveryQuote.result(result, socket.assigns.delivery_quote) do
      :cancelled -> {:noreply, socket}
      quote -> {:noreply, put_delivery_quote(socket, quote)}
    end
  end

  # A first delivery in the past lists its scheduled dates before today, all
  # ticked and delivered on the day whenever the list changes, so Jennie only
  # unticks the ones that didn't go out and redates the ones that went late.
  # An unticked row sends an empty date.
  defp tick_past_deliveries(params, socket) do
    past_dates = past_dates(params["next_fulfillment_date"], params["interval_weeks"])

    past_deliveries =
      if past_dates == socket.assigns.past_dates do
        params |> Map.get("past_deliveries", %{}) |> Map.values() |> Enum.filter(&(&1["date"] not in [nil, ""]))
      else
        Enum.map(past_dates, &%{"date" => Date.to_iso8601(&1), "delivered_on" => Date.to_iso8601(&1)})
      end

    {Map.put(params, "past_deliveries", past_deliveries),
     assign(socket, past_dates: past_dates, past_deliveries: past_deliveries)}
  end

  defp past_delivery(past_deliveries, date) do
    Enum.find(past_deliveries, &(&1["date"] == Date.to_iso8601(date)))
  end

  defp delivered_on(past_deliveries, date) do
    case past_delivery(past_deliveries, date) do
      %{"delivered_on" => delivered_on} -> delivered_on
      _ -> Date.to_iso8601(date)
    end
  end

  defp past_dates(first, interval_weeks) do
    # A year typed digit by digit passes through 0002 and the like: list nothing that far back.
    with {:ok, first} <- Date.from_iso8601(to_string(first)),
         false <- Date.before?(first, Subscription.earliest_first_date()),
         {weeks, ""} when weeks > 0 <- Integer.parse(to_string(interval_weeks)) do
      Subscription.past_dates(first, weeks, ShopTime.today())
    else
      _ -> []
    end
  end

  defp quote_delivery(socket, address \\ nil) do
    if socket.assigns.delivery? do
      address = address || socket.assigns.form[:delivery_address].value
      DeliveryQuote.request(socket, address, socket.assigns.form[:fulfillment_option_id].value, &put_delivery_quote/2)
    else
      put_delivery_quote(socket, nil)
    end
  end

  defp put_delivery_quote(socket, quote), do: socket |> assign(:delivery_quote, quote) |> assign_quote()

  defp assign_quote(socket) do
    %{delivery_quote: quote, form: form} = socket.assigns
    free_delivery? = MapSet.member?(socket.assigns.free_delivery_variant_ids, form[:product_variant_id].value)

    quote =
      case DeliveryQuote.current(quote, form[:delivery_address].value, form[:fulfillment_option_id].value) do
        %{status: :ok} = quote ->
          %{quote | fee: Orders.charged_fulfillment_fee!(quote.fee, quote.free_delivery_fee, free_delivery?)}

        quote ->
          quote
      end

    assign(socket, :quote, quote)
  end

  defp assign_form(socket, form) do
    form = to_form(form)

    preview =
      if form[:email_customer?].value in [true, "true"],
        do: Preview.build_entered_subscription(form.source.source)

    option = Enum.find(socket.assigns.fulfillment_options, &(&1.id == form[:fulfillment_option_id].value))

    socket
    |> assign(form: form, preview: preview, delivery?: match?(%{fulfillment_method: :delivery}, option))
    |> assign_quote()
  end
end
