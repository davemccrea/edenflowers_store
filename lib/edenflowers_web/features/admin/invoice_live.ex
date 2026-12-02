defmodule EdenflowersWeb.Admin.InvoiceLive do
  @moduledoc "Standalone invoice drafting and issued document management."
  use EdenflowersWeb, {:live_view, gettext_domain: "admin"}
  import EdenflowersWeb.Admin.Components
  import EdenflowersWeb.Admin.Drawers

  alias Edenflowers.Events
  alias Edenflowers.Format
  alias Edenflowers.Locales
  alias Edenflowers.Orders
  alias Edenflowers.Payments
  alias Edenflowers.Payments.Invoice
  alias Edenflowers.Payments.InvoiceFinancials
  alias Edenflowers.Pricing
  alias Edenflowers.ShopTime
  alias EdenflowersWeb.Admin.EmailDrawer
  alias EdenflowersWeb.Admin.InvoiceLog
  alias EdenflowersWeb.Admin.InvoicesLive
  alias EdenflowersWeb.Admin.OrderLog
  alias EdenflowersWeb.Admin.PubSub
  alias EdenflowersWeb.Layouts

  @load [
    :editable?,
    :status,
    :buyer,
    :overdue?,
    :amount_paid,
    :amount_unpaid,
    :sendable?,
    :payable?,
    :ledger_open?,
    :cancellable?,
    :paper_trail_versions,
    :orders,
    payments: [:undoable?],
    credit_note: [:invoice, :paper_trail_versions, :sendable?]
  ]
  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       locale: Localize.get_locale(),
       error: nil,
       stale: false,
       subscribed_invoice_id: nil,
       submitted: false,
       issue_attempted: false,
       customer_search_empty?: false,
       customer_term: "",
       customers: %{},
       invoice_orders: nil,
       email_form: nil,
       email_kind: nil,
       preview: nil,
       log: [],
       tax_rates: Pricing.list_selectable_tax_rates!(actor: socket.assigns.current_user)
     )}
  end

  # Keep the current form when issuing saved the draft but then failed. The URL
  # has changed to the saved invoice, but reloading would discard its form state.
  @impl true
  def handle_params(%{"id" => id}, _uri, %{assigns: %{invoice: %{id: id}}} = socket),
    do: {:noreply, subscribe_invoice(socket, id)}

  def handle_params(%{"id" => id}, _uri, socket) do
    socket = subscribe_invoice(socket, id)

    case Payments.get_invoice(id, actor: socket.assigns.current_user, load: @load) do
      {:ok, invoice} -> {:noreply, show_invoice(socket, invoice)}
      _ -> {:noreply, socket |> put_flash(:error, ~t"Invoice not found.") |> push_navigate(to: ~p"/admin/invoices")}
    end
  end

  def handle_params(_params, _uri, socket) do
    socket = subscribe_invoice(socket, nil)

    form =
      Invoice
      |> AshPhoenix.Form.for_create(
        :create,
        form_opts(socket, %{
          "payment_term_days" => to_string(Invoice.default_payment_term_days()),
          "locale" => Locales.default(),
          "business_customer" => "false"
        })
      )
      |> AshPhoenix.Form.add_form(:lines, params: empty_line(socket.assigns.tax_rates), validate?: false)

    {:noreply, socket |> assign(invoice: nil, page_title: ~t"New invoice", editable: true) |> put_form(form)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.admin flash={@flash} current_path={@current_path} current_user={@current_user}>
      <.admin_page>
        <.stale_editor_notice stale={@stale} />
        <.admin_page_header title={@page_title} back={back(@invoice)} sticky={@editable}>
          <:subtitle :if={!@editable}>
            <span class="block">
              {@invoice.buyer} · <span class="tabular-nums">{Format.currency(@invoice.amount, @locale)}</span>
            </span>
            <span class="mt-2 flex flex-wrap items-center gap-1.5">
              <.badge tone={InvoicesLive.status_tone(@invoice.status, @invoice.overdue?)}>
                {InvoicesLive.status_label(@invoice.status, @invoice.overdue?)}
              </.badge>
              <.badge :if={@invoice.sendable? && is_nil(@invoice.sent_at)} tone={:neutral}>{~t"Not sent"}</.badge>
              <.badge
                :if={@invoice.payable?}
                href="#invoice-payment"
                tone={:warning}
                class="tabular-nums xl:hidden"
              >
                {~t"To collect #{amount = Format.currency(@invoice.amount_unpaid, @locale)}"}
                <.icon name="hero-arrow-down" class="h-3 w-3" />
              </.badge>
            </span>
          </:subtitle>
          <:actions>
            <.button
              :if={is_nil(@invoice)}
              type="button"
              phx-click="open_invoice_orders"
              aria-haspopup="dialog"
              variant="secondary"
              size="sm"
            >
              <.icon name="hero-shopping-bag" class="h-4 w-4" /> {~t"Invoice orders"}
            </.button>
            <.button
              :if={@editable && @invoice}
              type="button"
              phx-click="destroy_draft"
              variant="secondary"
              size="sm"
              class="max-sm:btn-square"
              aria-label={~t"Delete draft"}
              data-confirm={~t"Delete this draft? This cannot be undone."}
            >
              <.icon name="hero-trash" class="h-4 w-4 sm:hidden" />
              <span class="max-sm:sr-only">{~t"Delete draft"}</span>
            </.button>
            <.button
              :if={@editable}
              type="submit"
              form="invoice-form"
              variant="secondary"
              size="sm"
              class="max-sm:btn-square"
              aria-label={~t"Save draft"}
            >
              <.icon name="hero-document-check" class="h-4 w-4 sm:hidden" />
              <span class="max-sm:sr-only">{~t"Save draft"}</span>
            </.button>
            <.button
              :if={@editable}
              type="submit"
              form="invoice-form"
              name="intent"
              value="issue"
              variant="primary"
              size="sm"
              data-confirm={~t"Issue this invoice? Its number, buyer details and amounts will be frozen."}
            >{~t"Issue invoice"}</.button>
            <.button
              :if={!@editable && @invoice.sendable?}
              type="button"
              phx-click="open_email"
              aria-haspopup="dialog"
              phx-value-kind="invoice"
              variant={if @invoice.sent_at && !@invoice.overdue?, do: "secondary", else: "primary"}
              size="sm"
            >
              <.icon name="hero-envelope" class="h-4 w-4" />
              {send_label(@invoice)}
            </.button>
            <.button
              :if={!@editable}
              href={~p"/admin/invoices/#{@invoice.id}/pdf"}
              target="_blank"
              rel="noopener"
              variant="secondary"
              size="sm"
            >
              <.icon name="hero-arrow-down-tray" class="h-4 w-4" /> {~t"Download PDF"}
            </.button>
          </:actions>
        </.admin_page_header>
        <p :if={@error} id="invoice-error" role="alert" class="text-error mb-5 whitespace-pre-line">{@error}</p>
        <.admin_drawer
          :if={is_nil(@invoice)}
          id="invoice-orders-drawer"
          title={~t"Invoice orders"}
          on_close={JS.push("close_invoice_orders")}
        >
          <form
            :if={@invoice_orders}
            id="invoice-orders-form"
            phx-submit="create_invoice_for_orders"
            class="flex min-h-0 flex-1 flex-col"
          >
            <.drawer_body>
              <p :if={@invoice_orders == []} class="text-base-content/75 text-sm">
                {~t"No orders on invoice terms are waiting to be invoiced."}
              </p>
              <fieldset :for={{customer, orders} <- @invoice_orders} class="space-y-2">
                <legend class="text-base-content mb-2 text-sm font-semibold">
                  {hd(orders).customer_name || hd(orders).customer_email}
                </legend>
                <label :for={order <- orders} class="flex items-center gap-3 text-sm">
                  <input
                    type="checkbox"
                    class="checkbox checkbox-sm"
                    name={"orders[#{customer}][]"}
                    value={order.id}
                    checked={same_month?(order, hd(orders))}
                  />
                  <.invoice_candidate order={order} locale={@locale} />
                </label>
                <.button
                  type="submit"
                  name="customer"
                  value={customer}
                  variant="primary"
                  size="sm"
                  aria-label={~t"Create invoice for #{name = hd(orders).customer_name || hd(orders).customer_email}"}
                >
                  {~t"Create invoice"}
                </.button>
              </fieldset>
            </.drawer_body>
          </form>
        </.admin_drawer>
        <.email_drawer
          :if={!@editable}
          stale={@stale}
          form={@email_form}
          preview={@preview}
          {EmailDrawer.text(@email_kind, email_record(@email_kind, @invoice), @locale)}
        />
        <.form
          :if={@editable}
          for={@form}
          id="invoice-form"
          phx-auto-recover="recover"
          novalidate
          phx-change="validate"
          phx-submit="save"
          data-warn-unsaved={~t"You have unsaved changes. Leave without saving?"}
        >
          <%!-- The same sheet the issued invoice shows, with fields where its values will be. --%>
          <article id="invoice-sheet" class="admin-card min-w-0 p-4 sm:p-8">
            <div class="grid grid-cols-1 gap-x-12 gap-y-8 xl:grid-cols-[minmax(0,1fr)_20rem]">
              <section id="invoice-customer" class="min-w-0" aria-labelledby="invoice-bill-to">
                <h2 id="invoice-bill-to" class="text-base-content mb-4 text-base font-semibold">{~t"Bill to"}</h2>
                <.customer_picker
                  field={@form[:customer]}
                  empty?={@customer_search_empty?}
                  focus="customer_focus"
                />
                <%!-- Language sits with the customer it is picked for, keeping the details column short enough for a laptop screen. --%>
                <div class="grid gap-4 md:grid-cols-[minmax(0,4fr)_minmax(0,5fr)_9rem]">
                  <.input
                    field={@form[:buyer_name]}
                    label={~t"Name"}
                    required={!business_customer?(@form)}
                    class="input w-full"
                    autocomplete="off"
                    autocapitalize="words"
                  />
                  <.input
                    field={@form[:buyer_email]}
                    type="email"
                    label={~t"Email"}
                    required={!business_customer?(@form)}
                    class="input w-full"
                    autocomplete="off"
                  />
                  <.input
                    field={@form[:locale]}
                    type="select"
                    label={~t"Invoice language"}
                    options={Enum.map(Locales.all(), &{Locales.name(&1), &1})}
                    class="select w-full"
                  />
                </div>
                <div class="mt-4">
                  <.input field={@form[:business_customer]} type="checkbox" label={~t"Business customer"} />
                </div>
                <div :if={business_customer?(@form)} class="mt-4 grid gap-4 sm:grid-cols-2">
                  <.input field={@form[:company_name]} label={~t"Company name"} required class="input w-full" />
                  <.input field={@form[:business_id]} label={~t"Y-tunnus"} required class="input w-full" />
                  <div class="sm:col-span-2">
                    <.input
                      field={@form[:billing_address]}
                      type="textarea"
                      label={~t"Billing address"}
                      required
                      class="textarea w-full"
                      rows="3"
                    />
                  </div>
                </div>
              </section>

              <section id="invoice-details" class="min-w-0" aria-labelledby="invoice-details-heading">
                <h2 id="invoice-details-heading" class="text-base-content mb-4 text-base font-semibold">
                  {~t"Invoice details"}
                </h2>
                <div class="space-y-4">
                  <.input
                    field={@form[:payment_term_days]}
                    type="number"
                    min="0"
                    max="365"
                    label={~t"Payment term (days)"}
                    class="input w-24 tabular-nums xl:w-full"
                    help={issue_dates_hint(@form[:payment_term_days].value, @locale)}
                  />
                  <.input
                    :if={@form[:supply_period_start].value}
                    field={@form[:supply_period_start]}
                    type="date"
                    label={~t"First day of supply"}
                    class="input w-44 xl:w-full"
                  />
                  <.input
                    field={@form[:supply_date]}
                    type="date"
                    label={~t"Date of supply or advance payment"}
                    required
                    class="input w-44 xl:w-full"
                  />
                </div>
                <details
                  id="invoice-additional-details"
                  class="group mt-5"
                  open={additional_details?(@form)}
                  phx-mounted={JS.ignore_attributes(["open"])}
                >
                  <summary class="text-base-content flex cursor-pointer list-none items-center gap-1 text-sm font-semibold">
                    {~t"Additional details"}
                    <.icon
                      name="hero-chevron-right"
                      class="text-base-content/50 h-3.5 w-3.5 transition-transform group-open:rotate-90"
                    />
                  </summary>
                  <div class="mt-4 max-w-xs space-y-4">
                    <.input
                      field={@form[:customer_reference]}
                      label={~t"Customer reference"}
                      class="input w-full"
                    />
                    <.input
                      field={@form[:supply_description]}
                      label={~t"Label for the date of supply"}
                      placeholder={~t"Wedding date"}
                      class="input w-full"
                    />
                  </div>
                </details>
              </section>
            </div>

            <section id="invoice-lines" class="mt-8" aria-labelledby="invoice-lines-heading">
              <h2 id="invoice-lines-heading" class="text-base-content text-base font-semibold xl:sr-only">{~t"Items"}</h2>
              <div
                aria-hidden="true"
                class={["text-base-content/75 border-base-content/12 hidden gap-3 border-b pb-2 text-xs font-semibold xl:grid", line_columns()]}
              >
                <span>{~t"Description"} *</span>
                <span>{~t"Qty"} *</span>
                <span>{~t"Price each (€)"} *</span>
                <span>{~t"VAT"} *</span>
                <span class="text-right">{~t"Total"}</span>
              </div>
              <div class="divide-base-content/12 divide-y">
                <.inputs_for :let={line_form} field={@form[:lines]}>
                  <fieldset
                    id={"invoice-line-#{line_form.index}"}
                    class={["relative flex flex-wrap items-start gap-3 py-4 xl:[&_label>span:first-child]:sr-only xl:grid", line_columns()]}
                  >
                    <legend class="sr-only">{~t"Item"} {line_form.index + 1}</legend>
                    <div class="w-full min-w-0">
                      <.input
                        field={line_form[:description]}
                        id={"line-#{line_form.index}-description"}
                        label={~t"Description"}
                        required
                        class="input w-full"
                      />
                    </div>
                    <%!-- Below xl the fields keep the widths their values need instead of stretching. --%>
                    <div class="w-18 xl:w-auto">
                      <.input
                        field={line_form[:quantity]}
                        value={decimal_comma(line_form[:quantity].value)}
                        id={"line-#{line_form.index}-quantity"}
                        label={~t"Qty"}
                        required
                        inputmode="decimal"
                        class="input w-full tabular-nums"
                      />
                    </div>
                    <div class="w-28 xl:w-auto">
                      <.input
                        field={line_form[:unit_price]}
                        value={decimal_comma(line_form[:unit_price].value)}
                        id={"line-#{line_form.index}-price"}
                        label={~t"Price each (€)"}
                        required
                        inputmode="decimal"
                        class="input w-full tabular-nums"
                      />
                    </div>
                    <div class="w-38 xl:w-auto">
                      <.input
                        field={line_form[:vat_rate]}
                        id={"line-#{line_form.index}-vat"}
                        type="select"
                        label={~t"VAT"}
                        required
                        value={normalize_decimal(line_form[:vat_rate].value)}
                        options={vat_options(@tax_rates, line_form[:vat_rate].value)}
                        class="select w-full"
                      />
                    </div>
                    <p class="text-base-content ml-auto self-end pb-2.5 text-right tabular-nums xl:self-start xl:pt-2.5 xl:pb-0">
                      <span class="sr-only">{~t"Total"}</span>
                      {line_total(line_form, @locale)}
                    </p>
                    <.button
                      :if={length(@form.source.forms[:lines]) > 1}
                      type="button"
                      phx-click="remove_line"
                      phx-value-path={line_form.name}
                      variant="ghost"
                      size="sm"
                      class="btn-square absolute top-2.5 right-0 xl:static xl:mt-1"
                      aria-label={~t"Remove item #{number = line_form.index + 1}"}
                    >
                      <.icon name="hero-trash" class="h-4 w-4" />
                    </.button>
                  </fieldset>
                </.inputs_for>
              </div>
              <div class="border-base-content/12 flex flex-col gap-6 border-t pt-4 sm:flex-row sm:items-start sm:justify-between">
                <div>
                  <.button type="button" phx-click="add_line" variant="secondary" size="sm">
                    <.icon name="hero-plus" class="h-4 w-4" /> {~t"Add item"}
                  </.button>
                  <p class="text-base-content/75 mt-2 text-sm">{~t"Prices include VAT."}</p>
                </div>
                <div id="invoice-totals" class="w-full sm:max-w-xs">
                  <%= case @totals_preview do %>
                    <% {:ok, snapshot} -> %>
                      <.sheet_totals snapshot={snapshot} locale={@locale} />
                    <% {:error, message} -> %>
                      <p role="status" class="text-base-content/75 text-sm sm:text-right">
                        {if @submitted, do: message, else: ~t"Complete the items to see the total."}
                      </p>
                  <% end %>
                </div>
              </div>
            </section>
          </article>
        </.form>
        <div :if={@editable && @invoice && @log != []} class="mt-6">
          <.invoice_history log={@log} locale={@locale} />
        </div>
        <div :if={!@editable} class="grid grid-cols-1 gap-6 xl:grid-cols-[minmax(0,1fr)_24rem] xl:items-start">
          <%!-- The invoice as the customer receives it, laid out like the PDF. --%>
          <article id="invoice-sheet" class="admin-card min-w-0 p-4 sm:p-8">
            <div class="grid grid-cols-1 gap-x-10 gap-y-6 sm:grid-cols-[minmax(0,1fr)_auto]">
              <section id="invoice-customer" class="min-w-0 text-sm">
                <h2 class="text-base-content/75 mb-1.5">{~t"Bill to"}</h2>
                <p class="text-base-content text-base font-semibold">{@invoice.buyer}</p>
                <p
                  :if={@invoice.business_customer}
                  class="text-base-content/90 mt-1 whitespace-pre-line break-words"
                  phx-no-format
                >{@invoice.billing_address}</p>
                <p :if={@invoice.business_customer && @invoice.business_id} class="text-base-content/90 mt-1">
                  {~t"Y-tunnus"} {@invoice.business_id}
                </p>
              </section>
              <dl
                id="invoice-details"
                class="grid-cols-[auto_auto] grid content-start gap-x-6 gap-y-1.5 text-sm sm:justify-end"
              >
                <.sheet_fact label={~t"Invoice number"}>{@invoice.number}</.sheet_fact>
                <.sheet_fact label={~t"Invoice date"}>{Format.date(@invoice.invoice_date, @locale)}</.sheet_fact>
                <.sheet_fact label={~t"Due date"} class={@invoice.overdue? && "text-error font-semibold"}>
                  {Format.date(@invoice.due_date, @locale)}
                </.sheet_fact>
                <.sheet_fact label={~t"Reference number"}>
                  {Edenflowers.Payments.ReferenceNumber.format(@invoice.reference_number)}
                </.sheet_fact>
                <.sheet_fact :if={@invoice.supply_date} label={@invoice.supply_description || ~t"Date of supply"}>
                  {Format.date_period(@invoice.supply_period_start, @invoice.supply_date, @locale)}
                </.sheet_fact>
                <.sheet_fact :if={@invoice.customer_reference} label={~t"Customer reference"}>
                  {@invoice.customer_reference}
                </.sheet_fact>
              </dl>
            </div>

            <table id="invoice-lines" class="mt-8 w-full text-sm">
              <thead class="text-base-content/75 border-base-content/12 border-b text-left text-xs">
                <tr>
                  <th scope="col" class="pb-2 font-semibold">{~t"Description"}</th>
                  <th scope="col" class="pb-2 pl-4 text-right font-semibold max-sm:hidden">{~t"Qty"}</th>
                  <th scope="col" class="pb-2 pl-4 text-right font-semibold max-sm:hidden">{~t"Price each"}</th>
                  <th scope="col" class="pb-2 pl-4 text-right font-semibold max-sm:hidden">{~t"VAT"}</th>
                  <th scope="col" class="pb-2 pl-4 text-right font-semibold">{~t"Total"}</th>
                </tr>
              </thead>
              <tbody class="divide-base-content/12 divide-y">
                <tr :for={line <- @invoice.financial_snapshot["lines"]} class="align-top">
                  <td class="text-base-content break-words py-3">
                    {line["description"]}
                    <span class="text-base-content/75 mt-0.5 block tabular-nums sm:hidden">
                      {line["quantity"]} × {Format.currency(Decimal.new(line["unit_price"]), @locale)} · {~t"VAT"} {line[
                        "vat_rate"
                      ]}%
                    </span>
                  </td>
                  <td class="py-3 pl-4 text-right tabular-nums max-sm:hidden">{line["quantity"]}</td>
                  <td class="whitespace-nowrap py-3 pl-4 text-right tabular-nums max-sm:hidden">
                    {Format.currency(Decimal.new(line["unit_price"]), @locale)}
                  </td>
                  <td class="whitespace-nowrap py-3 pl-4 text-right tabular-nums max-sm:hidden">{line["vat_rate"]}%</td>
                  <td class="whitespace-nowrap py-3 pl-4 text-right tabular-nums">
                    {Format.currency(Decimal.new(line["gross"]), @locale)}
                  </td>
                </tr>
              </tbody>
            </table>

            <.sheet_totals
              snapshot={@invoice.financial_snapshot}
              locale={@locale}
              class="border-base-content/12 ml-auto border-t pt-3 sm:max-w-xs"
            />
          </article>

          <aside class="min-w-0 space-y-6">
            <.widget id="invoice-payment" title={~t"Payment"} class="scroll-mt-[calc(env(safe-area-inset-top)+6rem)]">
              <dl class="text-sm">
                <.money_row
                  :if={@invoice.payments != []}
                  label={~t"Invoice total"}
                  amount={@invoice.amount}
                  locale={@locale}
                />
                <.money_row
                  :for={payment <- Enum.sort_by(@invoice.payments, & &1.paid_at, DateTime)}
                  label={payment_label(payment, @locale)}
                  amount={Decimal.negate(payment.amount)}
                  locale={@locale}
                >
                  <.button
                    :if={@invoice.ledger_open? && payment.undoable?}
                    type="button"
                    phx-click="undo_payment"
                    phx-value-id={payment.id}
                    size="sm"
                    class="ml-1"
                    data-confirm={
                      ~t"Undo the #{amount = Format.currency(payment.amount, @locale)} payment by #{how = OrderLog.payment_method_label(payment.method)}? This records the opposite amount."
                    }
                  >{~t"Undo"}</.button>
                </.money_row>
                <.money_row
                  :if={@invoice.ledger_open?}
                  strong
                  label={~t"Balance due"}
                  amount={@invoice.amount_unpaid}
                  locale={@locale}
                />
              </dl>
              <p
                :if={@invoice.payable?}
                class={["mt-1 text-sm", if(@invoice.overdue?, do: "text-error font-semibold", else: "text-base-content/75")]}
              >
                {~t"Due #{date = Format.date(@invoice.due_date, @locale)}"}
              </p>
              <p :if={@invoice.sent_at} class="text-base-content/75 mt-1 text-sm">
                {~t"Last sent"}: {Format.datetime(@invoice.sent_at, @locale)}
              </p>
              <p :if={@invoice.buyer_email} class="text-base-content/75 mt-1 text-sm">
                {~t"Sent to"}: <.email_link email={@invoice.buyer_email} />
              </p>
              <.form
                :if={@invoice.payable?}
                for={@payment_form}
                id="invoice-payment-form"
                novalidate
                phx-change="validate_payment"
                phx-submit="record_payment"
                class="mt-8"
              >
                <h3 class="text-base-content mb-3 text-base font-semibold">{~t"Record bank transfer"}</h3>
                <div class="grid grid-cols-2 gap-3">
                  <.input
                    field={@payment_form[:amount]}
                    value={@payment_form.source.raw_params["amount"]}
                    label={~t"Amount (€)"}
                    inputmode="decimal"
                    class="input w-full tabular-nums"
                  />
                  <.input
                    field={@payment_form[:paid_on]}
                    type="date"
                    label={~t"Payment date"}
                    class="input w-full"
                  />
                </div>
                <.button
                  type="submit"
                  variant={if @invoice.sent_at, do: "primary", else: "secondary"}
                  size="sm"
                  class="mt-3"
                >
                  <.icon name="hero-banknotes" class="h-4 w-4" /> {~t"Record payment"}
                </.button>
              </.form>
            </.widget>
            <details
              :if={@invoice.cancellable?}
              id="invoice-corrections"
              class="admin-card group p-4 sm:p-5"
              phx-mounted={JS.ignore_attributes(["open"])}
            >
              <summary class="text-base-content flex cursor-pointer list-none items-center gap-1 text-base font-semibold">
                {~t"Correct this invoice"}
                <.icon
                  name="hero-chevron-right"
                  class="text-base-content/50 h-4 w-4 transition-transform group-open:rotate-90"
                />
              </summary>
              <.form
                for={@credit_form}
                id="invoice-credit-form"
                phx-change="validate_credit"
                phx-submit="credit"
                class="mt-4 space-y-4"
              >
                <.refusal form={@credit_form} />
                <p class="text-base-content/75 text-sm">
                  {~t"A full credit note reverses this unpaid invoice and its VAT."}
                </p>
                <.input
                  field={@credit_form[:reason]}
                  type="textarea"
                  label={~t"Reason"}
                  class="textarea w-full"
                  rows="2"
                />
                <.button
                  type="submit"
                  variant="destructive"
                  data-confirm={~t"Credit the entire unpaid invoice? This cannot be undone."}
                >{~t"Issue full credit note"}</.button>
              </.form>
            </details>
            <.widget :if={@invoice.credit_note} title={~t"Credit note"}>
              <div class="flex flex-wrap items-center gap-3">
                <p class="w-full text-sm tabular-nums">
                  {~t"Credit note"} {@invoice.credit_note.number} · {Format.date(@invoice.credit_note.credit_date, @locale)}
                </p>
                <.button
                  href={~p"/admin/credit-notes/#{@invoice.credit_note.id}"}
                  target="_blank"
                  rel="noopener"
                  variant="secondary"
                  size="sm"
                >{~t"Download credit note"}</.button>
                <.button
                  :if={@invoice.credit_note.sendable?}
                  type="button"
                  phx-click="open_email"
                  phx-value-kind="credit_note"
                  aria-haspopup="dialog"
                  variant="primary"
                  size="sm"
                >
                  <.icon name="hero-envelope" class="h-4 w-4" /> {~t"Send credit note"}
                </.button>
              </div>
            </.widget>
            <.invoice_history log={@log} locale={@locale} />
          </aside>
        </div>
      </.admin_page>
    </Layouts.admin>
    """
  end

  attr :log, :list, required: true
  attr :locale, :string, required: true

  defp invoice_history(assigns) do
    ~H"""
    <.widget id="invoice-log" title={~t"History"}>
      <.history_timeline id="invoice-history" entries={@log} locale={@locale}>
        <:details :let={entry}>
          <dl class="mt-2 space-y-2">
            <div :for={{label, value} <- entry.details}>
              <dt :if={label} class="text-base-content/75 text-xs">{label}</dt>
              <dd class="text-base-content/85 whitespace-pre-line break-words">{value}</dd>
            </div>
          </dl>
        </:details>
      </.history_timeline>
    </.widget>
    """
  end

  attr :snapshot, :map, required: true
  attr :locale, :string, required: true
  attr :class, :any, default: nil

  defp sheet_totals(assigns) do
    ~H"""
    <dl class={["text-sm", @class]}>
      <.money_row label={~t"Total excl. VAT"} amount={Decimal.new(@snapshot["base"])} locale={@locale} />
      <.money_row
        :for={row <- @snapshot["vat_breakdown"]}
        label={~t"VAT #{rate = row["rate"]}%"}
        amount={Decimal.new(row["vat"])}
        locale={@locale}
      />
      <.money_row strong label={~t"Total incl. VAT"} amount={Decimal.new(@snapshot["gross"])} locale={@locale} />
    </dl>
    """
  end

  @impl true
  def handle_event("live_select_change", %{"id" => "customer-select", "text" => term}, socket),
    do: {:noreply, show_customers(socket, String.trim(term))}

  # An empty search lists the latest customers, so a repeat invoice is a click away.
  def handle_event("customer_focus", _params, %{assigns: %{customer_term: ""}} = socket),
    do: {:noreply, show_customers(socket, "")}

  def handle_event("customer_focus", _params, socket), do: {:noreply, socket}

  def handle_event("validate", %{"invoice" => params}, socket) do
    params = prefill_customer(params, socket.assigns)
    {:noreply, socket |> assign(error: nil) |> validate_form(params)}
  end

  def handle_event("recover", %{"invoice" => params}, socket),
    do: {:noreply, socket |> assign(error: nil) |> validate_form(params)}

  def handle_event("validate_payment", %{"payment" => params}, socket),
    do:
      {:noreply,
       assign(socket,
         payment_form: AshPhoenix.Form.validate(socket.assigns.payment_form, params),
         error: nil
       )}

  def handle_event("open_email", %{"kind" => kind}, socket) when kind in ["invoice", "credit_note"] do
    record = email_record(String.to_existing_atom(kind), socket.assigns.invoice)

    if record && record.sendable? == true,
      do: {:noreply, EmailDrawer.open(socket, kind, record)},
      else: {:noreply, socket}
  end

  def handle_event("reload_editor", _params, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/admin/invoices/#{socket.assigns.invoice.id}")}

  def handle_event("close_email", _params, socket), do: {:noreply, EmailDrawer.close(socket)}

  def handle_event("validate_email", %{"email" => params}, %{assigns: %{email_form: form}} = socket)
      when form != nil,
      do: {:noreply, EmailDrawer.validate(socket, params)}

  def handle_event("validate_credit", %{"credit" => params}, socket),
    do: {:noreply, assign(socket, credit_form: AshPhoenix.Form.validate(socket.assigns.credit_form, params))}

  def handle_event("add_line", _params, socket) do
    params = empty_line(socket.assigns.tax_rates)

    {:noreply,
     socket
     |> put_form(AshPhoenix.Form.add_form(socket.assigns.form, :lines, params: params))}
  end

  def handle_event("remove_line", %{"path" => path}, socket),
    do:
      {:noreply,
       socket
       |> put_form(AshPhoenix.Form.remove_form(socket.assigns.form, path))}

  def handle_event("save", %{"invoice" => params} = input, socket) do
    params = used_params(params)
    socket = assign(socket, submitted: true, issue_attempted: input["intent"] == "issue")
    result = AshPhoenix.Form.submit(socket.assigns.form, params: params)

    socket =
      case result do
        {:ok, draft} -> assign(socket, :invoice, draft)
        {:error, form} -> put_form(socket, AshPhoenix.Form.validate(form, check_issue(socket, params)))
      end

    intent = input["intent"]

    result =
      case result do
        {:ok, draft} when intent == "issue" ->
          Payments.issue_invoice(draft, actor: socket.assigns.current_user)

        result ->
          result
      end

    case result do
      {:ok, invoice} ->
        message = if invoice.issued_at, do: ~t"Invoice issued. It is ready to email.", else: ~t"Draft saved."

        {:noreply,
         socket
         |> assign(error: nil)
         |> put_flash(:info, message)
         |> push_navigate(to: ~p"/admin/invoices/#{invoice.id}")}

      {:error, %Phoenix.HTML.Form{}} ->
        {:noreply, assign(socket, error: ~t"Check the fields marked below and try again.")}

      {:error, issue_error} ->
        {:noreply,
         socket
         |> put_form(
           socket
           |> draft_form(socket.assigns.invoice)
           |> AshPhoenix.Form.validate(check_issue(socket, params))
         )
         |> assign(error: issue_message(issue_error), page_title: ~t"Invoice draft")
         |> push_patch(to: ~p"/admin/invoices/#{socket.assigns.invoice.id}", replace: true)}
    end
  end

  def handle_event("send_email", %{"email" => params}, %{assigns: %{email_form: form, preview: preview}} = socket)
      when form != nil and preview != nil do
    case EmailDrawer.submit(socket, params) do
      {:ok, socket} -> {:noreply, socket |> EmailDrawer.close() |> refresh()}
      {:error, socket} -> {:noreply, socket}
    end
  end

  def handle_event("send_email", _params, socket), do: {:noreply, socket}

  def handle_event("destroy_draft", _params, %{assigns: %{invoice: invoice}} = socket) do
    case Payments.destroy_invoice_draft(invoice, actor: socket.assigns.current_user) do
      :ok ->
        {_label, path} = back(invoice)
        {:noreply, socket |> put_flash(:info, ~t"Draft deleted.") |> push_navigate(to: path)}

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, ~t"This invoice is no longer a draft, so it can't be deleted.")}
    end
  end

  def handle_event("record_payment", %{"payment" => params}, socket) do
    case AshPhoenix.Form.submit(socket.assigns.payment_form, params: used_params(params)) do
      {:ok, _invoice} ->
        finish(socket, {:ok, nil}, ~t"Bank transfer recorded.")

      {:error, form} ->
        {:noreply, assign(socket, payment_form: form, error: ~t"Check the fields marked below and try again.")}
    end
  end

  def handle_event("undo_payment", %{"id" => id}, socket),
    do:
      finish(
        socket,
        Payments.undo_invoice_payment(socket.assigns.invoice, id, actor: socket.assigns.current_user),
        ~t"Payment reversed."
      )

  def handle_event("credit", %{"credit" => params}, socket) do
    case AshPhoenix.Form.submit(socket.assigns.credit_form, params: params) do
      {:ok, _credit_note} -> finish(socket, {:ok, nil}, ~t"Credit note issued.")
      {:error, form} -> {:noreply, assign(socket, credit_form: form)}
    end
  end

  def handle_event("open_invoice_orders", _params, socket) do
    orders = Orders.list_invoiceable_orders!(actor: socket.assigns.current_user)

    # Only one customer's orders can share an invoice; an order without an account bills alone.
    groups =
      orders
      |> Enum.group_by(&(&1.user_id || &1.id))
      |> Enum.sort_by(fn {_customer, [order | _]} -> order.customer_name || order.customer_email end)

    {:noreply,
     socket
     |> assign(:invoice_orders, groups)
     |> push_event("js-exec", %{to: "#invoice-orders-drawer", attr: "phx-show"})}
  end

  def handle_event("close_invoice_orders", _params, socket), do: {:noreply, assign(socket, :invoice_orders, nil)}

  def handle_event("create_invoice_for_orders", %{"customer" => customer} = params, socket) do
    # A browser sends no unticked boxes, so a customer with none ticked sends nothing.
    case get_in(params, ["orders", customer]) do
      nil ->
        {:noreply, socket}

      order_ids ->
        case Payments.create_invoice_for_orders(order_ids, actor: socket.assigns.current_user) do
          {:ok, invoice} -> {:noreply, push_navigate(socket, to: ~p"/admin/invoices/#{invoice.id}")}
          {:error, _} -> {:noreply, put_flash(socket, :error, ~t"These orders can't be invoiced now.")}
        end
    end
  end

  defp same_month?(%{fulfillment_date: a}, %{fulfillment_date: b}), do: {a.year, a.month} == {b.year, b.month}

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{} = notification, socket),
    do: {:noreply, PubSub.mark_stale(socket, notification)}

  def handle_info(_message, socket), do: {:noreply, socket}

  attr :label, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  defp sheet_fact(assigns) do
    ~H"""
    <dt class="text-base-content/75">{@label}</dt>
    <dd class={["text-base-content break-words text-right tabular-nums", @class]}>{render_slot(@inner_block)}</dd>
    """
  end

  defp send_label(%{overdue?: true}), do: ~t"Send reminder"
  defp send_label(%{sent_at: nil}), do: ~t"Send invoice"
  defp send_label(_invoice), do: ~t"Resend invoice"

  defp payment_label(%{reverses_payment_id: nil} = payment, locale),
    do: ~t"Paid #{date = Format.date(payment.paid_at, locale)}"

  defp payment_label(payment, locale), do: ~t"Undone #{date = Format.date(payment.paid_at, locale)}"

  defp back(%{orders: [%Edenflowers.Orders.Order{} = order]}),
    do: {~t"Order #{order.order_reference}", ~p"/admin/orders/#{order.id}"}

  defp back(_invoice), do: {~t"Invoices", ~p"/admin/invoices"}

  # Issuing can fail because of the linked order rather than an invoice input.
  # Show fieldless errors in the page message so the reason is not lost.
  defp issue_message(error) do
    error
    |> Ash.Error.to_error_class()
    |> Map.get(:errors, [])
    |> Enum.find_value(~t"Check the fields marked below and try again.", fn
      %Ash.Error.Changes.InvalidChanges{fields: [], message: message} when is_binary(message) -> message
      _field_error -> nil
    end)
  end

  defp finish(socket, {:ok, _}, message), do: {:noreply, socket |> refresh() |> put_flash(:info, message)}

  # Undoing a payment is a button, so its refusal goes in the page's error line.
  defp finish(socket, {:error, error}, _) do
    message =
      error
      |> Ash.Error.to_error_class()
      |> Map.get(:errors, [])
      |> Enum.find_value(~t"Could not undo the payment.", fn
        %{message: message} when is_binary(message) -> message
        _error -> nil
      end)

    {:noreply, assign(socket, :error, message)}
  end

  defp subscribe_invoice(socket, id) do
    previous_id = socket.assigns.subscribed_invoice_id

    if connected?(socket) && previous_id != id do
      if previous_id, do: Events.unsubscribe(Events.admin_invoice(previous_id))
      if id, do: PubSub.subscribe([Events.admin_invoice(id)])
    end

    assign(socket, :subscribed_invoice_id, id)
  end

  defp refresh(socket) do
    case Payments.get_invoice(socket.assigns.invoice.id, actor: socket.assigns.current_user, load: @load) do
      {:ok, invoice} ->
        show_invoice(socket, invoice)

      {:error, _error} ->
        socket
        |> put_flash(:error, ~t"Invoice not found.")
        |> push_navigate(to: ~p"/admin/invoices")
    end
  end

  defp show_invoice(socket, invoice) do
    socket
    |> assign(
      invoice: invoice,
      log: InvoiceLog.entries(invoice, socket.assigns.locale),
      editable: invoice.editable?,
      stale: false,
      error: nil,
      page_title: if(invoice.number, do: ~t"Invoice #{number = invoice.number}", else: ~t"Invoice draft"),
      email_form: nil,
      email_kind: nil,
      preview: nil,
      credit_form: credit_form(invoice, socket.assigns.current_user),
      submitted: false,
      issue_attempted: false,
      payment_form: payment_form(invoice, socket.assigns.current_user)
    )
    |> put_form(draft_form(socket, invoice))
  end

  defp form_opts(socket, params) do
    [as: "invoice", actor: socket.assigns.current_user, params: params, forms: [auto?: true]]
  end

  defp draft_form(socket, invoice), do: AshPhoenix.Form.for_update(invoice, :update_draft, form_opts(socket, %{}))

  defp validate_form(socket, params),
    do: put_form(socket, AshPhoenix.Form.validate(socket.assigns.form, check_issue(socket, params)))

  # After a failed issue, the fields issuing needs stay marked as Jennie corrects them.
  defp check_issue(%{assigns: %{issue_attempted: true}}, params), do: Map.put(params, "check_issue?", "true")
  defp check_issue(_socket, params), do: params

  defp put_form(socket, %Phoenix.HTML.Form{source: form}), do: put_form(socket, form)

  defp put_form(socket, form), do: assign(socket, form: to_form(form), totals_preview: totals_preview(form.source))

  defp totals_preview(changeset) do
    if Enum.any?(changeset.errors, &(Map.get(&1, :field) == :lines or match?([:lines | _], Map.get(&1, :path)))),
      do: {:error, ~t"Complete the items to see the total."},
      else: InvoiceFinancials.build(Ash.Changeset.get_attribute(changeset, :lines))
  end

  defp line_total(line_form, locale) do
    case {line_form[:quantity].value, line_form[:unit_price].value} do
      {%Decimal{} = quantity, %Decimal{} = unit_price} ->
        Format.currency(InvoiceFinancials.line_gross(quantity, unit_price), locale)

      _incomplete ->
        nil
    end
  end

  defp line_columns, do: "xl:grid-cols-[minmax(0,1fr)_4.5rem_7rem_9.5rem_6.5rem_2.5rem]"

  defp additional_details?(form),
    do: Enum.any?([:customer_reference, :supply_description], &(form[&1].value not in [nil, ""]))

  # Issuing dates it today, so the due date shown is the one it gets if issued now.
  # A term that isn't valid yet stays as typed, not an integer.
  defp issue_dates_hint(term, locale) do
    with true <- is_integer(term),
         {:ok, due} <-
           Ash.calculate(Invoice, :due_date_if_issued,
             refs: %{payment_term_days: term},
             args: %{issued_on: ShopTime.today()},
             authorize?: false
           ) do
      ~t"Dated the day it is issued. Issued today, it is due #{date = Format.date(due, locale)}."
    else
      _invalid -> ~t"Dated the day it is issued."
    end
  end

  defp email_record(nil, _invoice), do: nil
  defp email_record(:invoice, invoice), do: invoice
  defp email_record(:credit_note, nil), do: nil
  defp email_record(:credit_note, invoice), do: invoice.credit_note

  defp show_customers(socket, term) do
    customers =
      Payments.find_invoice_customers!(if(term == "", do: nil, else: term), actor: socket.assigns.current_user)

    options = Enum.map(customers, &{customer_label(&1), &1.id})
    send_update(LiveSelect.Component, id: "customer-select", options: options)

    assign(socket,
      customer_term: term,
      customers: Map.new(customers, &{&1.id, &1.details}),
      customer_search_empty?: term != "" && customers == []
    )
  end

  defp business_customer?(form), do: form[:business_customer].value in [true, "true"]

  defp customer_label(customer),
    do: [customer.buyer, customer.buyer_email] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")

  # Fills the customer fields once, when a customer is picked; edits after that are kept.
  defp prefill_customer(%{"customer" => id} = params, assigns) when id not in [nil, ""] do
    picked = assigns.form[:customer].value

    case assigns.customers do
      %{^id => details} when id != picked -> Map.merge(params, customer_params(details))
      _ -> params
    end
  end

  defp prefill_customer(params, _assigns), do: params

  defp customer_params(details), do: Map.new(details, fn {field, value} -> {to_string(field), form_value(value)} end)

  defp vat_options(tax_rates, current) do
    options =
      Enum.map(tax_rates, &{&1.name, percent(&1)})

    current = normalize_decimal(current)

    if current in [nil, ""] or Enum.any?(options, fn {_label, value} -> value == current end),
      do: options,
      else: options ++ [{"#{current}%", current}]
  end

  # Only the reason comes from the page; the credit note is emailed from the email drawer, after its preview.
  defp credit_form(invoice, actor) do
    Edenflowers.Payments.CreditNote
    |> AshPhoenix.Form.for_create(:create,
      as: "credit",
      actor: actor,
      prepare_source: &Ash.Changeset.change_attribute(&1, :invoice_id, invoice.id),
      transform_params: fn _form, params, _action -> Map.take(params, ["reason"]) end
    )
    |> to_form()
  end

  defp payment_form(invoice, actor) do
    invoice
    |> AshPhoenix.Form.for_update(:record_payment,
      as: "payment",
      actor: actor,
      params: %{
        "amount" => Decimal.to_string(invoice.amount_unpaid, :normal),
        "paid_on" => Date.to_iso8601(ShopTime.today())
      }
    )
    |> to_form()
  end

  defp used_params(params) when is_map(params) do
    params
    |> Enum.reject(fn {key, _} -> String.starts_with?(key, "_unused_") end)
    |> Map.new(fn {key, value} -> {key, used_params(value)} end)
  end

  defp used_params(value), do: value

  defp normalize_decimal(value) when is_binary(value), do: value |> String.trim() |> String.replace(",", ".")
  defp normalize_decimal(%Decimal{} = value), do: value |> Decimal.normalize() |> Decimal.to_string(:normal)
  defp normalize_decimal(value), do: value

  # Display parsed decimals with the Finnish decimal comma, but leave partially
  # typed strings unchanged so formatting does not interfere with editing.
  defp decimal_comma(%Decimal{} = value), do: value |> Decimal.to_string(:normal) |> String.replace(".", ",")
  defp decimal_comma(value), do: value

  defp empty_line(tax_rates) do
    rate = if tax_rates == [], do: "25.5", else: percent(hd(tax_rates))

    %{"description" => "", "quantity" => "1", "unit_price" => "", "vat_rate" => rate}
    |> Map.merge(Map.new(~w(description quantity unit_price vat_rate), &{"_unused_" <> &1, ""}))
  end

  defp percent(tax_rate), do: tax_rate.percentage |> Decimal.mult(100) |> normalize_decimal()

  defp form_value(%Date{} = date), do: Date.to_iso8601(date)
  defp form_value(nil), do: ""
  defp form_value(value), do: value
end
