defmodule EdenflowersWeb.Admin.Components do
  @moduledoc """
  Shared back-office components for forms, tables, page headers, and status displays.
  """

  use EdenflowersWeb, {:html, gettext_domain: "admin"}

  attr :stale, :boolean, required: true
  attr :reload, :string, default: "reload_editor"
  attr :id, :string, default: "editor-stale-notice"

  def stale_editor_notice(assigns) do
    ~H"""
    <div
      :if={@stale}
      id={@id}
      role="alert"
      class="border-warning bg-warning/10 mb-6 flex flex-wrap items-center justify-between gap-3 border p-4"
    >
      <p class="min-w-0 text-sm font-semibold">
        {~t"Saved data changed elsewhere. Saving now may overwrite those changes. Reload to use the latest saved data, or save anyway."}
      </p>
      <.button
        type="button"
        phx-click={@reload}
        data-confirm={~t"Discard your unsaved changes and load the latest saved data?"}
        variant="secondary"
        size="sm"
      >
        {~t"Discard changes and reload"}
      </.button>
    </div>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :label_class, :any, default: nil
  attr :class, :any, default: nil

  @doc "A publication toggle whose checked state is the opposite of the draft field."
  def live_toggle(assigns) do
    assigns = assign(assigns, :live?, assigns.field.value in [false, "false"])

    ~H"""
    <label class={["text-base-content flex cursor-pointer items-center gap-1.5 text-sm", @class]}>
      <input type="hidden" name={@field.name} value="true" />
      <input
        type="checkbox"
        id={@field.id}
        name={@field.name}
        value="false"
        checked={@live?}
        class="toggle toggle-primary"
      /><span class={@label_class}>{@label}</span>
    </label>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :id, :string, default: "customer-select"
  attr :empty?, :boolean, default: false
  attr :focus, :string, default: nil, doc: "Event sent to the LiveView when the search box gains focus."

  @doc "The searchable customer picker shared by admin entry forms."
  def customer_picker(assigns) do
    ~H"""
    <div class="mb-4">
      <label for={@field.id <> "_text_input"} class="mb-1 block">{~t"Find an existing customer"}</label>
      <LiveSelect.live_select
        field={@field}
        id={@id}
        allow_clear
        phx-focus={@focus}
        debounce={300}
        update_min_len={0}
        style={:daisyui}
        container_class="relative"
        dropdown_class="absolute z-10 mt-2 max-h-64 w-full flex-nowrap overflow-y-auto menu bg-base-100 border-base-content/12 border p-1 shadow"
        option_class="break-words whitespace-normal pointer-coarse:min-h-11"
        active_option_class="bg-primary text-primary-content"
        available_option_class="cursor-pointer"
        selected_option_class="cursor-pointer font-semibold"
        text_input_class="input w-full pr-10 placeholder:text-base-content/75"
        text_input_selected_class=""
        no_basic_styles_for_clear_buttons
        clear_button_class="btn btn-ghost btn-square absolute inset-y-0 right-0 z-10 h-full"
      >
        <:option :let={option}>
          <span data-selected={to_string(option.selected)}>{option.label}</span>
        </:option>
        <:clear_button>
          <.icon name="hero-x-mark" class="size-5" />
          <span class="sr-only">{~t"Clear customer selection"}</span>
        </:clear_button>
      </LiveSelect.live_select>
      <div id="customer-results" role="status">
        <p :if={@empty?} class="text-base-content/75 mt-2 text-sm">
          {~t"No customers found."}
        </p>
      </div>
    </div>
    """
  end

  attr :count, :integer, required: true
  attr :active, :boolean, required: true
  attr :tone, :atom, default: :primary, values: [:primary, :warning]

  def count_badge(assigns) do
    ~H"""
    <span class={["badge badge-sm rounded-full font-semibold tabular-nums", count_badge_class(@active, @tone)]}>
      {@count}
    </span>
    """
  end

  defp count_badge_class(false, _tone), do: "border-0 bg-base-300/60 text-base-content/75"
  defp count_badge_class(true, :primary), do: "border-0 bg-primary/10 text-primary"
  defp count_badge_class(true, :warning), do: "admin-badge-warning"

  attr :tone, :atom, required: true, values: [:success, :warning, :attention, :error, :neutral, :tag]
  attr :icon, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(href navigate type)
  slot :inner_block, required: true

  @doc """
  The one pill every admin badge is drawn with, so they can't drift apart.

  The coloured tones are states; `:tag` is a quieter fill for facts about a
  record, like its category or that it's a gift.
  """
  def badge(%{rest: %{type: "button"}} = assigns) do
    ~H"""
    <button class={[badge_class(@tone, @class), "touch-target cursor-pointer hover:brightness-95"]} {@rest}>
      <.icon :if={@icon} name={@icon} class="h-3.5 w-3.5 shrink-0" />
      {render_slot(@inner_block)}
    </button>
    """
  end

  def badge(%{rest: %{href: _}} = assigns) do
    ~H"""
    <a class={badge_class(@tone, @class)} {@rest}>
      <.icon :if={@icon} name={@icon} class="h-3.5 w-3.5 shrink-0" />
      {render_slot(@inner_block)}
    </a>
    """
  end

  def badge(%{rest: %{navigate: _}} = assigns) do
    ~H"""
    <.link class={[badge_class(@tone, @class), "hover:brightness-95"]} {@rest}>
      <.icon :if={@icon} name={@icon} class="h-3.5 w-3.5 shrink-0" />
      {render_slot(@inner_block)}
      <%!-- Tells a pill that opens another page from a plain label, where there's no hover. --%>
      <.icon name="hero-chevron-right-mini" class="-mr-0.5 h-3.5 w-3.5 shrink-0 opacity-60" />
    </.link>
    """
  end

  def badge(assigns) do
    ~H"""
    <span class={badge_class(@tone, @class)} {@rest}>
      <.icon :if={@icon} name={@icon} class="h-3.5 w-3.5 shrink-0" />
      {render_slot(@inner_block)}
    </span>
    """
  end

  attr :card, :any, required: true
  attr :locale, :string, required: true

  @doc """
  Where a pass-it-on card is (`Promotion.card_status`). A used card gets no badge: the page shows the orders it
  brought in, or its usage, instead.
  """
  def card_status_badge(%{card: %{card_status: :used}} = assigns) do
    ~H"""
    """
  end

  def card_status_badge(%{card: %{card_status: :opened}} = assigns) do
    ~H"""
    <.badge tone={:attention}>
      {~t"Opened · valid until #{date = Edenflowers.Format.date(@card.expiration_date, @locale)}"}
    </.badge>
    """
  end

  def card_status_badge(%{card: %{card_status: :expired}} = assigns) do
    ~H"""
    <.badge tone={:warning}>{~t"Expired"}</.badge>
    """
  end

  def card_status_badge(assigns) do
    ~H"""
    <.badge tone={:neutral}>{~t"Not opened yet"}</.badge>
    """
  end

  defp badge_class(tone, class),
    do: ["badge badge-sm inline-flex items-center gap-1 whitespace-nowrap", badge_tone_class(tone), class]

  defp badge_tone_class(:success), do: "admin-badge-success"
  defp badge_tone_class(:warning), do: "admin-badge-warning"
  defp badge_tone_class(:attention), do: "admin-badge-attention"
  defp badge_tone_class(:error), do: "admin-badge-error"
  defp badge_tone_class(:neutral), do: "admin-badge-neutral"
  defp badge_tone_class(:tag), do: "admin-badge-tag"

  attr :category, :atom, default: nil

  @doc "Neutral tag for an expense category. Humanises the enum and renders an em-dash when unset."
  def category_badge(assigns) do
    ~H"""
    <.badge :if={@category} tone={:tag}>{category_label(@category)}</.badge>
    <.blank :if={is_nil(@category)} />
    """
  end

  attr :id, :string, required: true, doc: "the menu's id, which its items name to close it"
  attr :class, :any, default: "w-44", doc: "the menu's width"
  slot :inner_block, required: true, doc: "`actions_menu_button`s, links or other `<li>` items"

  @doc """
  A page's ⋯ "More actions" menu.

  A popover anchored to its trigger rather than a focus dropdown, so it sits in
  the top layer and closes on Esc or a click outside.

  Its trigger always sits at the right edge (the page header's `menu` slot, or
  the end of a row), so the menu opens below it aligned to its right edge. Avoid
  `position-try-fallbacks` for flipping: iOS Safari 26 draws the flipped menu
  without its border and shadow.
  """
  def actions_menu(assigns) do
    ~H"""
    <.icon_button popovertarget={@id} style={"anchor-name: --#{@id}"} size="sm" aria_label={~t"More actions"}>
      <.icon name="hero-ellipsis-horizontal" class="h-5 w-5" />
    </.icon_button>
    <ul
      id={@id}
      popover
      style={"position-anchor: --#{@id}"}
      class={["dropdown dropdown-end menu bg-base-100 border-base-content/12 mt-2 border p-1 shadow", @class]}
    >
      {render_slot(@inner_block)}
    </ul>
    """
  end

  attr :menu, :string, required: true, doc: "id of the `actions_menu` it closes"
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  @doc """
  An item in an `actions_menu` that closes the menu when chosen. A declined
  `data-confirm` cancels the click, so the menu stays open.
  """
  def actions_menu_button(assigns) do
    ~H"""
    <li>
      <button type="button" popovertarget={@menu} popovertargetaction="hide" class={@class} {@rest}>
        {render_slot(@inner_block)}
      </button>
    </li>
    """
  end

  attr :id, :string, required: true
  attr :target, :string, required: true, doc: "selector of the element whose text or value is copied"
  attr :label, :string, required: true
  attr :size, :string, default: "sm", values: ~w(xs sm)
  attr :class, :any, default: nil

  @doc "Icon button that copies `target` and turns into a tick once it has."
  def copy_button(assigns) do
    ~H"""
    <script :type={Phoenix.LiveView.ColocatedJS}>
      // detail.trigger names the button to mark data-copied for a moment, so it can
      // show (and, inside an aria-live region, announce) that the copy worked.
      window.addEventListener("edenflowers:copy", async (event) => {
        const el = event.target;
        const text = "value" in el ? el.value : el.textContent.trim();
        // Needs a secure page (HTTPS or localhost); plain http has no Clipboard API.
        const copied = await navigator.clipboard
          ?.writeText(text)
          .then(() => true)
          .catch(() => false);

        const trigger =
          event.detail?.trigger && document.querySelector(event.detail.trigger);
        if (!copied || !trigger) return;

        trigger.dataset.copied = "";
        clearTimeout(trigger.copiedTimer);
        trigger.copiedTimer = setTimeout(() => delete trigger.dataset.copied, 2000);
      });
    </script>
    <button
      id={@id}
      type="button"
      phx-click={JS.dispatch("edenflowers:copy", to: @target, detail: %{trigger: "##{@id}"})}
      class={["btn btn-ghost btn-square group shadow-none", if(@size == "xs", do: "btn-xs", else: "btn-sm"), @class]}
      title={@label}
      aria-label={@label}
    >
      <.icon name="hero-clipboard" class="h-4 w-4 group-data-copied:hidden" />
      <.icon name="hero-check" class="text-success hidden h-4 w-4 group-data-copied:inline-block" />
      <span class="sr-only" aria-live="polite">
        <span class="hidden group-data-copied:inline">{~t"Copied"}</span>
      </span>
    </button>
    """
  end

  attr :recipient_name, :string, default: nil

  @doc "Marks a gift order, naming who it's for when the customer said."
  def gift_badge(assigns) do
    ~H"""
    <.badge
      tone={:tag}
      icon="hero-gift"
      title={if @recipient_name, do: ~t"Gift for #{order_recipient_name = @recipient_name}", else: ~t"Gift order"}
    >
      <span :if={@recipient_name} class="max-w-[10rem] truncate">{~t"For #{name = @recipient_name}"}</span>
      <span :if={is_nil(@recipient_name)}>{~t"Gift"}</span>
    </.badge>
    """
  end

  @doc "Placeholder for an empty table value. Hidden from screen readers, which would otherwise read out \"em dash\"."
  def blank(assigns) do
    ~H"""
    <span class="text-base-content/30" aria-hidden="true">—</span>
    """
  end

  attr :method, :atom, required: true
  attr :label, :string, default: nil, doc: "overrides the method name, e.g. with the fulfillment option's own name"
  attr :class, :any, default: nil

  def fulfillment_method(assigns) do
    ~H"""
    <span class={["inline-flex items-center gap-1.5 whitespace-nowrap", @class]}>
      <.icon name={fulfillment_method_icon(@method)} class="text-base-content/60 h-[1.2em] w-[1.2em] shrink-0" />
      {@label || fulfillment_method_label(@method)}
    </span>
    """
  end

  def fulfillment_method_label(:delivery), do: ~t"Delivery"
  def fulfillment_method_label(:pickup), do: ~t"Pickup"
  def fulfillment_method_label(_), do: ~t"Unknown method"

  def fulfillment_method_icon(:delivery), do: "hero-truck"
  def fulfillment_method_icon(:pickup), do: "hero-building-storefront"
  def fulfillment_method_icon(_), do: "hero-question-mark-circle"

  def category_options do
    Edenflowers.Expenses.Expense.Category.values()
    |> Enum.map(fn value -> {category_label(value), value} end)
  end

  def category_label(:flowers_and_plants), do: ~t"Flowers and plants"
  def category_label(:florist_supplies), do: ~t"Florist supplies"
  def category_label(:rent), do: ~t"Rent"
  def category_label(:entertainment), do: ~t"Entertainment"
  def category_label(:bank_fees), do: ~t"Bank fees"
  def category_label(:vehicle), do: ~t"Vehicle"
  def category_label(:travel), do: ~t"Travel"
  def category_label(:marketing), do: ~t"Marketing"
  def category_label(:software), do: ~t"Software"
  def category_label(:utilities), do: ~t"Utilities"
  def category_label(:office_supplies), do: ~t"Office supplies"
  def category_label(:equipment), do: ~t"Equipment"
  def category_label(:insurance), do: ~t"Insurance"
  def category_label(:professional_services), do: ~t"Professional services"
  def category_label(:other), do: ~t"Other"
  def category_label(:unknown), do: ~t"Unknown"
  def category_label(value), do: to_string(value)

  attr :expense, :map, required: true, doc: "an expense with `overdue` and `scheduled` loaded"
  attr :locale, :any, required: true

  @doc "When an expense was paid, a Scheduled pill with its payment date, or an Unpaid or Overdue pill with its due date."
  def expense_payment_status(%{expense: %{paid_on: nil}} = assigns) do
    ~H"""
    <span class="inline-flex flex-wrap items-center gap-x-2 gap-y-1">
      <.badge :if={@expense.overdue} tone={:error}>{~t"Overdue"}</.badge>
      <.badge :if={!@expense.overdue} tone={:warning}>{~t"Unpaid"}</.badge>
      <span :if={@expense.due_on} class="text-base-content/75 whitespace-nowrap text-sm tabular-nums">
        {~t"due #{date = Edenflowers.Format.date(@expense.due_on, @locale)}"}
      </span>
    </span>
    """
  end

  def expense_payment_status(%{expense: %{scheduled: true}} = assigns) do
    ~H"""
    <span class="inline-flex flex-wrap items-center gap-x-2 gap-y-1">
      <.badge tone={:neutral} icon="hero-calendar">{~t"Scheduled"}</.badge>
      <span class="text-base-content/75 whitespace-nowrap text-sm tabular-nums">
        {Edenflowers.Format.date(@expense.paid_on, @locale)}
      </span>
    </span>
    """
  end

  def expense_payment_status(assigns) do
    ~H"""
    <span class="whitespace-nowrap tabular-nums">{Edenflowers.Format.date(@expense.paid_on, @locale)}</span>
    """
  end

  attr :status, :atom, required: true, doc: "nil shows a dash, for a payment status with nothing to say"

  @doc """
  Renders an order's payment status: paid uses success, refunded uses attention,
  pending uses warning with "Unpaid", and invoiced uses neutral. Nil shows a dash.
  """
  def payment_status_badge(%{status: nil} = assigns) do
    ~H"""
    <.blank />
    """
  end

  def payment_status_badge(assigns) do
    ~H"""
    <.badge tone={payment_status_tone(@status)}>{payment_status_label(@status)}</.badge>
    """
  end

  attr :status, :atom, required: true

  attr :method, :atom, default: nil

  @doc "Fulfillment-status pill, naming what a ready order is waiting for when its method is known."
  def fulfillment_status_badge(assigns) do
    ~H"""
    <.badge tone={fulfillment_status_tone(@status)}>
      <%= cond do %>
        <% @status == :ready and @method == :pickup -> %>
          {~t"Ready for pickup"}
        <% @status == :ready and @method == :delivery -> %>
          {~t"Ready for delivery"}
        <% true -> %>
          {fulfillment_status_label(@status)}
      <% end %>
    </.badge>
    """
  end

  attr :state, :atom, required: true

  def subscription_state_badge(assigns) do
    ~H"""
    <.badge tone={subscription_state_tone(@state)}>{subscription_state_label(@state)}</.badge>
    """
  end

  attr :subscription, :map, required: true, doc: "with `paid_by_invoice?` loaded"

  @doc "Marks a subscription a business pays by invoice; card is the usual case, so it shows nothing."
  def subscription_payment_badge(assigns) do
    ~H"""
    <.badge :if={@subscription.paid_by_invoice?} tone={:tag}>{~t"Invoice"}</.badge>
    """
  end

  @doc """
  What a subscription delivers: the product and size, or just the product for
  an invoice subscription, whose own bouquet comes in one size. Needs
  `paid_by_invoice?` and `product_variant: :product` loaded.
  """
  def subscription_bouquet(%{paid_by_invoice?: true} = subscription),
    do: Edenflowers.Translations.translate(subscription.product_variant.product).name

  def subscription_bouquet(subscription) do
    "#{Edenflowers.Translations.translate(subscription.product_variant.product).name} · " <>
      variant_size_label(subscription.product_variant.size)
  end

  def subscription_state_label(:active), do: ~t"Active"
  def subscription_state_label(:paused), do: ~t"Paused"
  def subscription_state_label(:payment_failed), do: ~t"Payment failed"
  def subscription_state_label(:cancelled), do: dpgettext("admin", "subscription", "Cancelled")

  defp subscription_state_tone(:active), do: :success
  defp subscription_state_tone(:payment_failed), do: :error
  defp subscription_state_tone(_), do: :neutral

  attr :class, :any, default: nil

  attr :rest, :global, include: ~w(navigate)

  @doc "Marks an order that belongs to a Subscription, linking to it when given `navigate`."
  def subscription_badge(assigns) do
    ~H"""
    <.badge tone={:tag} icon="hero-arrow-path" class={@class} {@rest}>{~t"Subscription"}</.badge>
    """
  end

  attr :email, :string, required: true

  @doc "A customer's email address, linked to a Fastmail search for their correspondence."
  def email_link(assigns) do
    ~H"""
    <script :type={Phoenix.LiveView.ColocatedJS}>
      // Fastmail's iOS app doesn't claim app.fastmail.com links, so on phones a
      // Fastmail compose link opens the app through its fastmail:// scheme instead.
      // The scheme ignores search paths, so search links open in Safari, where
      // Jennie stays signed in, rather than the installed app's in-app browser.
      document.addEventListener("click", (event) => {
        const link = event.target.closest?.("a[data-app-href]");
        if (!link || !matchMedia("(pointer: coarse)").matches) return;
        event.preventDefault();
        location.href = link.dataset.appHref;
      });
    </script>
    <a
      href={"https://app.fastmail.com/mail/search:#{URI.encode_www_form(to_string(@email))}"}
      data-app-href={"x-safari-https://app.fastmail.com/mail/search:#{URI.encode_www_form(to_string(@email))}"}
      target="_blank"
      rel="noopener"
      class="link link-primary touch-target inline-flex items-center gap-1.5"
      title={~t"Search Fastmail for this address"}
    >
      <.icon name="hero-envelope" class="h-3.5 w-3.5 shrink-0" />
      <span class="break-all">{@email}</span>
    </a>
    """
  end

  attr :handle, :string, required: true

  # Opens the DM thread in Instagram, where these orders are agreed.
  def instagram_link(assigns) do
    assigns = assign(assigns, :handle, String.trim_leading(assigns.handle, "@"))

    ~H"""
    <a
      href={"https://ig.me/m/#{URI.encode_www_form(@handle)}"}
      target="_blank"
      rel="noopener"
      class="link link-primary touch-target inline-flex items-center gap-1.5"
      title={~t"Message on Instagram"}
    >
      <.icon name="hero-chat-bubble-left" class="h-3.5 w-3.5 shrink-0" />
      <span class="break-all">@{@handle}</span>
    </a>
    """
  end

  attr :name, :string, default: nil
  slot :contact

  def person_block(assigns) do
    ~H"""
    <div class="space-y-1.5">
      <p :if={@name} class="text-base-content text-base">{@name}</p>
      <div :for={contact <- @contact} class="text-sm">{render_slot(contact)}</div>
    </div>
    """
  end

  attr :phone_number, :string, required: true

  def phone_link(assigns) do
    ~H"""
    <a
      href={"tel:#{@phone_number}"}
      class="link link-primary touch-target inline-flex items-center gap-1.5"
    >
      <.icon name="hero-phone" class="h-3.5 w-3.5 shrink-0" />
      {@phone_number}
    </a>
    """
  end

  attr :order, :map, required: true, doc: "needs `fulfillment_date`, `order_reference` and `balance`"
  attr :locale, :string, required: true

  @doc "An order offered for an invoice: its date, number and the Balance it would bill."
  def invoice_candidate(assigns) do
    ~H"""
    <span class="flex flex-1 items-center justify-between gap-3">
      <span>
        <span class="tabular-nums">{Edenflowers.Format.date(@order.fulfillment_date, @locale)}</span>
        <span class="text-base-content/75">{~t"Order #{@order.order_reference}"}</span>
      </span>
      <span class="tabular-nums">{Edenflowers.Format.currency(@order.balance, @locale)}</span>
    </span>
    """
  end

  attr :order, :map,
    required: true,
    doc: "needs `payment_status`, `settled?`, `to_collect?`, `amount_paid` and `balance`"

  attr :locale, :string, required: true

  @doc "An order's payment status, or the amount still to collect or refund when it was part-paid or overpaid."
  def order_payment_badge(%{order: order} = assigns) do
    # An order that took nothing yet reads as Unpaid rather than as its total to collect.
    assigns = assign(assigns, :owes_money?, not order.settled? and Decimal.positive?(order.amount_paid))

    ~H"""
    <.badge
      :if={@owes_money?}
      tone={if @order.to_collect?, do: :warning, else: :error}
      class="tabular-nums"
    >
      <%= if @order.to_collect? do %>
        {~t"To collect #{amount = Edenflowers.Format.currency(@order.balance, @locale)}"}
      <% else %>
        {~t"To refund #{amount = Edenflowers.Format.currency(Decimal.abs(@order.balance), @locale)}"}
      <% end %>
    </.badge>
    <.payment_status_badge :if={!@owes_money?} status={@order.payment_status} />
    """
  end

  attr :id, :string, required: true
  attr :record, :map, required: true, doc: "an order, with `balance`, `settled?` and `to_collect?` loaded"
  attr :locale, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, doc: "more ways to settle it, like the order page's payment link"

  @doc """
  What's still owed on an order. Hidden once settled. Its button sends
  `open_settlement`, for the page to open a drawer with `record_payment_form`
  or, when money is owed back, `refund_form`.
  """
  def balance_panel(%{record: %{settled?: true}} = assigns) do
    ~H""
  end

  def balance_panel(assigns) do
    assigns = assign(assigns, :collect?, assigns.record.to_collect?)

    ~H"""
    <div id={@id} class={@class}>
      <p class="text-base-content flex items-baseline justify-between gap-4 text-base font-semibold">
        {if @collect?, do: ~t"To collect", else: ~t"To refund"}
        <span class="tabular-nums">{Edenflowers.Format.currency(Decimal.abs(@record.balance), @locale)}</span>
      </p>

      <div class="mt-3 flex flex-wrap items-center gap-2">
        <.button
          id={"#{@id}-settle"}
          type="button"
          variant="secondary"
          size="sm"
          aria-haspopup="dialog"
          aria-controls="settlement-drawer"
          phx-click="open_settlement"
        >
          <.icon name={if @collect?, do: "hero-banknotes", else: "hero-arrow-uturn-left"} class="h-4 w-4" />
          {if @collect?, do: ~t"Record payment", else: ~t"Refund"}
        </.button>
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :class, :any, default: nil
  attr :joined, :boolean, default: false, doc: "render inside a shared admin-card with divided sections"
  slot :description
  slot :inner_block, required: true

  @doc "A titled group of fields in an admin form, framed like a `widget` so forms and detail pages match."
  def form_section(assigns) do
    ~H"""
    <section class={["p-4 sm:p-5", !@joined && "admin-card", @class]}>
      <header class="mb-4">
        <h2 class="text-base-content text-base font-semibold">{@title}</h2>
        <p :if={@description != []} class="text-base-content/75 mt-1 text-sm">{render_slot(@description)}</p>
      </header>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :label, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def summary_fact(assigns) do
    ~H"""
    <div class={@class}>
      <p class="eyebrow text-base-content/75 mb-1.5">{@label}</p>
      <div class="text-base-content text-base leading-relaxed">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  slot :inner_block, required: true

  @doc "Page shell for admin screens: owns the padding, so individual LiveViews don't each invent their own."
  def admin_page(assigns) do
    ~H"""
    <div class="px-4 py-5 sm:px-6 sm:py-6 lg:px-8 lg:py-8">
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :id, :string, default: nil
  attr :title, :string, default: nil, doc: "left out where the page's own header already names it"
  attr :navigate, :string, default: nil, doc: "a page that shows more, linked from the title"
  attr :count, :integer, default: nil, doc: "shown as a count badge beside the title"
  attr :class, :any, default: nil
  slot :inner_block, required: true

  @doc """
  Surface shell for a dashboard widget. Owns the card treatment (border,
  radius, padding) and the title row so every widget agrees on its frame —
  the *content* is free to differ.
  """
  def widget(assigns) do
    ~H"""
    <section id={@id} class={["admin-card p-4 sm:p-5", @class]}>
      <div :if={@title} class="mb-4 flex items-start justify-between gap-3">
        <h2 class="text-base-content text-base font-semibold">
          <.link :if={@navigate} navigate={@navigate} class="group inline-flex items-center gap-1 hover:underline">
            {@title}
            <.icon name="hero-chevron-right" class="text-base-content/50 h-4 w-4 group-hover:text-base-content" />
          </.link>
          <span :if={!@navigate}>{@title}</span>
        </h2>
        <.count_badge :if={@count != nil} count={@count} active={@count > 0} />
      </div>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, default: nil
  attr :branched?, :boolean, default: false
  attr :rest, :global
  slot :inner_block, required: true

  @doc "An ordered timeline; nested branches share the same rail and indentation."
  def timeline(assigns) do
    ~H"""
    <ol id={@id} class={["text-sm", @branched? && "border-base-content/20 ml-[5px] border-l pl-5"]} {@rest}>
      {render_slot(@inner_block)}
    </ol>
    """
  end

  attr :id, :string, required: true
  attr :connect?, :boolean, default: true
  attr :branched?, :boolean, default: false
  attr :compact?, :boolean, default: false
  attr :markers?, :boolean, default: true
  slot :inner_block, required: true
  slot :children

  @doc """
  The shared timeline geometry. Callers supply a stable record id. `markers?` hides the markers and gutter for a standalone
  entry. `children` holds a nested timeline; `connect?` can stop
  a chain at a leaf, while flat histories hide the final connector themselves.
  """
  def timeline_item(assigns) do
    ~H"""
    <li id={@id} class={["group/timeline relative last:pb-0", if(@compact?, do: "pb-2", else: "pb-5")]}>
      <div class={[@markers? && "pl-7", @children != [] && "relative", @children != [] && if(@compact?, do: "pb-2", else: "pb-5")]}>
        <span
          :if={@markers? && @connect?}
          class={["bg-base-content/20 left-[5px] absolute top-5 -bottom-1 w-px", @children == [] && "group-last/timeline:hidden"]}
          aria-hidden="true"
        />
        <span
          :if={@markers? && @branched?}
          class="bg-base-content/20 absolute top-3 -left-5 h-px w-6"
          aria-hidden="true"
        />
        <span
          :if={@markers?}
          class="bg-base-content/30 left-[1.5px] size-2 absolute top-2 rounded-full"
          aria-hidden="true"
        />
        {render_slot(@inner_block)}
      </div>
      {render_slot(@children)}
    </li>
    """
  end

  attr :id, :string, required: true
  attr :entries, :list, required: true
  attr :locale, :string, required: true
  slot :details

  @doc "Groups newest-first history by Helsinki day, with one date label and compact event times."
  def history_timeline(assigns) do
    today = Edenflowers.ShopTime.today()

    groups =
      assigns.entries
      |> Enum.chunk_by(&Edenflowers.ShopTime.today(&1.at))
      |> Enum.map(fn entries ->
        date = Edenflowers.ShopTime.today(hd(entries).at)
        %{date: Date.to_iso8601(date), label: history_day_label(date, today, assigns.locale), entries: entries}
      end)

    assigns = assign(assigns, groups: groups, markers?: length(assigns.entries) > 1)

    ~H"""
    <.timeline id={@id}>
      <.history_day
        :for={group <- @groups}
        :key={group.date}
        id={@id}
        group={group}
        locale={@locale}
        markers?={@markers?}
        connect?={group.date != hd(@groups).date}
      >
        <:details :let={entry} :if={@details != []}>
          {render_slot(@details, entry)}
        </:details>
      </.history_day>
    </.timeline>
    """
  end

  attr :id, :string, required: true
  attr :group, :map, required: true
  attr :locale, :string, required: true
  attr :connect?, :boolean, default: false
  attr :markers?, :boolean, default: true
  slot :details

  defp history_day(assigns) do
    ~H"""
    <li id={"#{@id}-day-#{@group.date}"} role="presentation" class={["relative pb-2 not-first:pt-4", @markers? && "pl-7"]}>
      <span
        :if={@markers? && @connect?}
        class="bg-base-content/20 left-[5px] absolute top-1 -bottom-1 w-px"
        aria-hidden="true"
      />
      <h3 id={"#{@id}-date-#{@group.date}"} class="text-base-content/65 text-sm font-semibold">
        {@group.label}
      </h3>
    </li>
    <.history_entry
      :for={entry <- @group.entries}
      :key={entry.id}
      id={"#{@id}-entry-#{entry.id}"}
      markers?={@markers?}
      warning?={Map.get(entry, :warning?, false)}
      title={entry.title}
      at={entry.at}
      locale={@locale}
    >
      <:details :if={entry.details != [] && @details != []}>
        {render_slot(@details, entry)}
      </:details>
    </.history_entry>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :at, DateTime, required: true
  attr :locale, :string, required: true
  attr :markers?, :boolean, default: true
  attr :warning?, :boolean, default: false
  slot :details

  def history_entry(assigns) do
    ~H"""
    <.timeline_item id={@id} markers?={@markers?} compact?={true}>
      <.history_heading :if={@details == []} title={@title} at={@at} locale={@locale} warning?={@warning?} />
      <details
        :if={@details != []}
        id={"#{@id}-details"}
        phx-mounted={JS.ignore_attributes(["open"])}
        class="group"
      >
        <%!-- The 36px touch target overhangs the row, so expandable rows keep the same pitch as plain ones. --%>
        <summary class="-mx-1 cursor-pointer list-none px-1 pointer-coarse:-my-2 pointer-coarse:py-2 hover:bg-base-content/5 focus-visible:bg-base-content/5 group-open:pointer-coarse:mb-0">
          <.history_heading title={@title} at={@at} locale={@locale} warning?={@warning?} expandable />
        </summary>
        {render_slot(@details)}
      </details>
    </.timeline_item>
    """
  end

  attr :title, :string, required: true
  attr :at, DateTime, required: true
  attr :locale, :string, required: true
  attr :expandable, :boolean, default: false
  attr :warning?, :boolean, default: false

  defp history_heading(assigns) do
    ~H"""
    <div class="flex items-baseline gap-3 text-sm">
      <p class="text-base-content flex min-w-0 flex-1 items-start gap-1">
        <span :if={@warning?} class="text-warning-content mt-0.5 shrink-0" aria-hidden="true">
          <.icon name="hero-exclamation-triangle" class="block h-4 w-4" />
        </span>
        <span class="min-w-0 break-words">{@title}</span>
      </p>
      <time
        datetime={DateTime.to_iso8601(@at)}
        title={Edenflowers.Format.datetime(@at, @locale)}
        class="text-base-content/65 shrink-0 tabular-nums"
      >
        {history_time(@at, @locale)}
      </time>
      <span
        class={["text-base-content/50 mt-1 shrink-0 self-start", !@expandable && "invisible"]}
        aria-hidden="true"
      >
        <.icon
          name="hero-chevron-right"
          class="block h-3.5 w-3.5 group-open:rotate-90 motion-safe:transition-transform"
        />
      </span>
    </div>
    """
  end

  attr :title, :string, required: true

  attr :back, :any, default: nil, doc: "{label, path} of the page above this one, shown as a back link"
  attr :sticky, :boolean, default: false, doc: "compact persistent header for long admin forms"
  slot :subtitle, doc: "supporting text rendered under the title"
  slot :status, doc: "brief state beside a sticky title, hidden on phones"
  slot :actions
  slot :menu, doc: "the page's `actions_menu`, kept beside the title on phones while the actions wrap below it"
  slot :nav, doc: "sibling navigation rendered opposite the back link"

  def admin_page_header(assigns) do
    ~H"""
    <header
      :if={@sticky}
      class="bg-base-100 border-base-content/12 top-[calc(env(safe-area-inset-top)+4.5rem)] sticky z-20 -mx-4 -mt-5 mb-6 flex items-center gap-3 border-b px-4 py-2.5 sm:-mx-6 sm:-mt-6 sm:px-6 lg:top-0 lg:-mx-8 lg:-mt-8 lg:mb-8 lg:px-8 lg:py-3"
    >
      <.link
        :if={@back}
        navigate={elem(@back, 1)}
        class="text-base-content/70 -m-2 inline-flex shrink-0 items-center gap-1.5 p-2 text-sm font-semibold transition-colors hover:text-base-content"
      >
        <.icon name="hero-arrow-left" class="h-4 w-4" />
        <span class="sr-only">{elem(@back, 0)}</span>
      </.link>
      <h1 class="text-base-content min-w-0 truncate text-lg font-semibold tracking-tight">{@title}</h1>
      <div :if={@status != []} class="shrink-0 max-sm:hidden">{render_slot(@status)}</div>
      <div :if={@actions != [] || @menu != []} class="ml-auto flex shrink-0 items-center gap-2 sm:gap-3">
        {render_slot(@actions)}
        {render_slot(@menu)}
      </div>
    </header>
    <p :if={@sticky && @subtitle != []} class="text-base-content/75 mb-6 text-sm leading-relaxed sm:mb-8">
      {render_slot(@subtitle)}
    </p>
    <header :if={!@sticky} class="mb-6 sm:mb-8">
      <div :if={@back || @nav != []} class="mb-4 flex flex-wrap items-center justify-between gap-x-6 gap-y-4">
        <.link
          :if={@back}
          navigate={elem(@back, 1)}
          class="text-base-content/70 -my-2 inline-flex min-w-0 items-center gap-1.5 py-2 text-sm font-semibold transition-colors pointer-coarse:-my-3 pointer-coarse:py-3 hover:text-base-content"
        >
          <.icon name="hero-arrow-left" class="h-4 w-4 shrink-0" />
          <span class="max-w-[14rem] truncate">{elem(@back, 0)}</span>
        </.link>
        {render_slot(@nav)}
      </div>
      <div class="flex items-start gap-2">
        <div class="flex min-w-0 flex-1 flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
          <div class="min-w-0">
            <h1 class="font-sans text-base-content text-xl font-semibold tracking-tight sm:text-2xl">
              {@title}
            </h1>
            <p :if={@subtitle != []} class="text-base-content/75 mt-1.5 text-sm leading-relaxed">
              {render_slot(@subtitle)}
            </p>
          </div>
          <div :if={@actions != []} class="flex flex-wrap items-center gap-2 sm:mt-0.5 sm:shrink-0 sm:justify-end">
            {render_slot(@actions)}
          </div>
        </div>
        <div :if={@menu != []} class="-mt-1 shrink-0 sm:mt-0.5">
          {render_slot(@menu)}
        </div>
      </div>
    </header>
    """
  end

  defp payment_status_tone(:paid), do: :success
  defp payment_status_tone(:invoice_paid), do: :success
  defp payment_status_tone(:refunded), do: :attention
  defp payment_status_tone(:pending), do: :warning
  defp payment_status_tone(_), do: :neutral

  def payment_status_label(:paid), do: ~t"Paid"
  def payment_status_label(:refunded), do: ~t"Refunded"
  def payment_status_label(:invoiced), do: ~t"Invoiced"
  def payment_status_label(:invoice_paid), do: ~t"Invoice paid"
  def payment_status_label(:pending), do: ~t"Unpaid"
  def payment_status_label(value), do: to_string(value)

  defp fulfillment_status_tone(:fulfilled), do: :success
  defp fulfillment_status_tone(:ready), do: :attention
  defp fulfillment_status_tone(:cancelled), do: :error
  defp fulfillment_status_tone(_), do: :neutral

  defp fulfillment_status_label(:fulfilled), do: ~t"Fulfilled"
  defp fulfillment_status_label(:pending), do: ~t"To make"
  defp fulfillment_status_label(:ready), do: ~t"Ready"
  defp fulfillment_status_label(:cancelled), do: ~t"Cancelled"
  defp fulfillment_status_label(value), do: to_string(value)

  attr :order, :map, required: true, doc: "anything with `geocoded_address` (Finnish) and `geocoded_address_sv`"

  @doc """
  A geocoded delivery address in Swedish, with the Finnish name under it
  where the street has one. Orders from before Swedish names were kept show
  the one name they have.
  """
  def geocoded_address(assigns) do
    ~H"""
    {@order.geocoded_address_sv || @order.geocoded_address}
    <span
      :if={@order.geocoded_address_sv && @order.geocoded_address != @order.geocoded_address_sv}
      lang="fi"
      class="text-base-content/60 block text-xs"
    >
      {@order.geocoded_address}
    </span>
    """
  end

  @doc "Only a string with non-whitespace content is present."
  def present?(value), do: is_binary(value) and String.trim(value) != ""

  def presence(value), do: if(present?(value), do: value)

  # The year only shows once it differs from this one.
  defp history_day_label(date, today, locale) do
    cond do
      date == today -> ~t"Today"
      date == Date.add(today, -1) -> ~t"Yesterday"
      date.year == today.year -> Localize.Date.to_string!(date, locale: locale, format: "ccc d.M.")
      true -> Localize.Date.to_string!(date, locale: locale, format: "ccc d.M.yyyy")
    end
  end

  defp history_time(at, locale) do
    local = DateTime.shift_zone!(at, Edenflowers.ShopTime.timezone())

    Edenflowers.Format.time(DateTime.to_time(local), locale)
  end

  attr :label, :string, required: true
  attr :amount, :any, default: nil
  attr :locale, :string, required: true
  attr :strong, :boolean, default: false
  attr :muted, :boolean, default: false, doc: "for figures already counted in the total, like included VAT"
  attr :ruled, :boolean, default: false, doc: "starts a new group under the rows above"
  slot :inner_block, doc: "shown after the label, such as an action on the row"

  @doc "A label and an amount in a list of money, as the order page's Payment section shows them."
  def money_row(assigns) do
    ~H"""
    <div class={["flex items-center justify-between gap-4 py-0.5", @ruled && "border-base-content/12 mt-1.5 border-t pt-2", @strong && "border-base-content/12 text-base-content mt-1.5 border-t pt-3 font-semibold first:mt-0 first:border-t-0 first:pt-0.5", @muted && "text-base-content/75"]}>
      <dt class={money_row_tone(@strong, @muted, "text-base-content/75")}>
        {@label}
        {render_slot(@inner_block)}
      </dt>
      <dd class={["tabular-nums", money_row_tone(@strong, @muted, "text-base-content/90")]}>
        {Edenflowers.Format.currency(@amount, @locale)}
      </dd>
    </div>
    """
  end

  defp money_row_tone(true = _strong, _muted, _default), do: "text-base-content"
  defp money_row_tone(_strong, true = _muted, _default), do: nil
  defp money_row_tone(_strong, _muted, default), do: default
end
