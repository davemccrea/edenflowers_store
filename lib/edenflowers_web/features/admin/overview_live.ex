defmodule EdenflowersWeb.Admin.OverviewLive do
  @moduledoc """
  Back-office home page with a nine-day fulfillment calendar and the delivery run.
  Its other cards (attention, sales, Minimossen, accounting) live in their own modules.
  """

  use EdenflowersWeb, {:live_view, gettext_domain: "admin"}

  import EdenflowersWeb.Admin.Components

  alias Edenflowers.Courses
  alias Edenflowers.Events
  alias Edenflowers.External.WeatherAPI
  alias Edenflowers.Format
  alias Edenflowers.Fulfillment
  alias Edenflowers.Fulfillment.Availability
  alias Edenflowers.Minimossen
  alias Edenflowers.Orders
  alias Edenflowers.Orders.Subscription
  alias Edenflowers.Translations
  alias EdenflowersWeb.Admin.AccountingCard
  alias EdenflowersWeb.Admin.AttentionCard
  alias EdenflowersWeb.Admin.BankConnection
  alias EdenflowersWeb.Admin.DeliveryChanges
  alias EdenflowersWeb.Admin.MinimossenCard
  alias EdenflowersWeb.Admin.OrderDetailComponents
  alias EdenflowersWeb.Admin.PubSub
  alias EdenflowersWeb.Admin.PushSubscriptions
  alias EdenflowersWeb.Admin.RouteDrawer
  alias EdenflowersWeb.Admin.SalesCard
  alias EdenflowersWeb.Layouts

  @store_presence Events.topic(Events.store_presence())

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      PubSub.subscribe([
        Events.admin_orders(),
        Events.admin_bookings(),
        Events.admin_subscriptions(),
        Events.shop_calendar_changed(),
        Events.admin_bank(),
        Events.admin_expenses(),
        Events.admin_report(socket.assigns.current_user.id)
      ])

      EdenflowersWeb.Presence.subscribe()
    end

    {:ok,
     socket
     |> assign(:page_title, ~t"Overview")
     |> assign(:locale, Localize.get_locale())
     |> assign(:vapid_public_key, Edenflowers.WebPush.public_key())
     |> assign(:connected_customers, EdenflowersWeb.Presence.connected_customers())
     |> assign(route_date: nil, route_form: nil, route: nil, route_stale?: false)
     |> assign(:ready_undo_id, nil)
     |> assign(:mapbox_token, Application.get_env(:edenflowers, :mapbox_token))
     # Once per visit, not on each refresh: a Winpos report arrives once a week.
     |> assign(:minimossen_sales, Minimossen.recent_minimossen_sales!(actor: socket.assigns.current_user))
     |> refresh()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.admin flash={@flash} current_path={@current_path} current_user={@current_user}>
      <.admin_page>
        <.admin_page_header title={greeting(@current_user, Edenflowers.ShopTime.now().hour)}>
          <:subtitle :if={@weather}><.weather weather={@weather} /></:subtitle>
          <:actions>
            <.button navigate={~p"/admin/orders/new"} variant="primary" size="sm" class="sm:order-last">
              <.icon name="hero-plus" class="h-4 w-4" /> {~t"New order"}
            </.button>
            <.button navigate={~p"/admin/orders/new-gift-voucher"} variant="secondary" size="sm">
              <.icon name="hero-plus" class="h-4 w-4" /> {~t"New voucher"}
            </.button>
          </:actions>
        </.admin_page_header>

        <.notifications_offer :if={@vapid_public_key} vapid_public_key={@vapid_public_key} />

        <.delivery_run run={@delivery_run} locale={@locale} />

        <div class="grid grid-cols-1 gap-6 xl:grid-cols-[minmax(0,1fr)_24rem] xl:grid-rows-[max-content_max-content_1fr] xl:items-start">
          <AttentionCard.card :if={@attention != []} groups={@attention} locale={@locale} />
          <%!-- Below xl the wrapper dissolves into the page grid, so a phone still reads
               sales before the monthly accounting. --%>
          <div class="contents xl:col-start-1 xl:row-span-3 xl:row-start-1 xl:block xl:min-w-0 xl:space-y-6">
            <.days_card
              days={@days}
              day={selected_day(@day, @days)}
              orders_by_date={@orders_by_date}
              projected_by_date={@projected_by_date}
              calendar={@calendar}
              today={@today}
              locale={@locale}
            />
            <div class="grid min-w-0 gap-6 max-xl:order-last sm:grid-cols-2 sm:items-start">
              <AccountingCard.card bank_connection={@bank_connection} locale={@locale} />
              <.online_customers customers={@connected_customers} />
            </div>
          </div>
          <%!-- A gap rather than space-y, so a hidden Minimossen card leaves no space behind. --%>
          <div class="flex min-w-0 flex-col gap-6 xl:col-start-2">
            <.recent_bookings :if={@recent_bookings != []} bookings={@recent_bookings} locale={@locale} />
            <SalesCard.card {@sales} locale={@locale} />
            <MinimossenCard.week :if={@minimossen_sales.periods != []} sales={@minimossen_sales} locale={@locale} />
          </div>
        </div>
      </.admin_page>
      <:flash_action :if={@ready_undo_id && Phoenix.Flash.get(@flash, :success) == ready_message()}>
        <.button
          id="undo-ready"
          type="button"
          variant="ghost"
          size="sm"
          class="-my-1"
          phx-click="undo_ready"
          phx-value-id={@ready_undo_id}
        >
          {~t"Undo"}
        </.button>
      </:flash_action>
      <RouteDrawer.route_drawer
        date={@route_date}
        orders={Map.get(@orders_by_date, @route_date, [])}
        form={@route_form}
        places={Fulfillment.route_places()}
        route={@route}
        route_stale?={@route_stale?}
        run={if @route_date == @today, do: run_left(@delivery_run), else: []}
        map_token={@mapbox_token}
        locale={@locale}
      />
    </Layouts.admin>
    """
  end

  @impl true
  def handle_params(params, _uri, socket) do
    day =
      case Date.from_iso8601(params["day"] || "") do
        {:ok, date} -> date
        {:error, _} -> nil
      end

    {:noreply, assign(socket, :day, day)}
  end

  @impl true
  def handle_event("push_subscribed", params, socket),
    do: {:reply, PushSubscriptions.subscribe(params, socket.assigns.current_user), socket}

  def handle_event("mark_ready", %{"id" => id}, socket) do
    actor = socket.assigns.current_user

    result =
      with {:ok, order} <- Orders.get_order_by_id(id, actor: actor) do
        Orders.mark_order_ready(order, actor: actor)
      end

    case result do
      {:ok, order} ->
        {:noreply,
         socket
         |> assign(:ready_undo_id, order.id)
         |> put_flash(:success, ready_message())
         |> push_event("order-ready", %{})}

      {:error, _error} ->
        {:noreply, order_changed(socket)}
    end
  end

  def handle_event("undo_ready", %{"id" => id}, socket) do
    actor = socket.assigns.current_user

    result =
      with {:ok, order} <- Orders.get_order_by_id(id, actor: actor) do
        Orders.undo_order_ready(order, actor: actor)
      end

    case result do
      {:ok, _order} ->
        {:noreply,
         socket
         |> assign(:ready_undo_id, nil)
         |> put_flash(:success, ~t"Order returned to To make.")}

      {:error, _error} ->
        {:noreply, order_changed(socket)}
    end
  end

  def handle_event("connect_bank", _params, socket), do: BankConnection.connect(socket)

  def handle_event(event, params, socket) when event in ["skip_delivery", "move_delivery", "undo_delivery_change"] do
    case DeliveryChanges.handle_event(event, params, socket.assigns.current_user) do
      {:ok, message} -> {:noreply, socket |> refresh() |> put_flash(:success, message)}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("open_route", %{"date" => date}, socket) do
    date = Date.from_iso8601!(date)
    orders = Map.get(socket.assigns.orders_by_date, date, [])
    run = if date == socket.assigns.today, do: run_left(socket.assigns.delivery_run), else: []

    {:noreply,
     socket
     |> assign(
       route_date: date,
       route_form: RouteDrawer.form(orders, date, run),
       route: nil,
       route_stale?: false
     )
     |> push_event("js-exec", %{to: "#route-drawer", attr: "phx-show"})}
  end

  def handle_event("close_route", _params, socket),
    do: {:noreply, assign(socket, route_date: nil, route_form: nil, route: nil, route_stale?: false)}

  # A changed form no longer matches the planned route: it stays to compare against, marked out of date.
  def handle_event("change_route", %{"route" => params}, socket),
    do: {:noreply, assign(socket, route_form: to_form(params, as: :route), route_stale?: socket.assigns.route != nil)}

  def handle_event("plan_route", %{"route" => params}, socket) do
    %{route_date: date, current_user: actor} = socket.assigns
    form = to_form(params, as: :route)

    # An input the browser let through, like a cleared time, shows as a route that couldn't be planned.
    route =
      case Fulfillment.plan_route(
             RouteDrawer.ticked(form),
             date,
             params["start"],
             params["finish"],
             params["departure"],
             %{ignore_times: params["ignore_times"] == "true"},
             actor: actor
           ) do
        {:ok, route} -> route
        {:error, _error} -> %{error: :invalid}
      end

    {:noreply, assign(socket, route_form: form, route: route, route_stale?: false)}
  end

  def handle_event("end_run", _params, socket) do
    case Orders.start_delivery_run(Edenflowers.ShopTime.today(), [], actor: socket.assigns.current_user) do
      :ok -> {:noreply, refresh(socket)}
      {:error, _error} -> {:noreply, put_flash(socket, :error, ~t"The delivery run couldn't be ended. Try again.")}
    end
  end

  def handle_event(
        "start_run",
        _params,
        %{assigns: %{route: %{stops: stops, back_at: back_at}, route_stale?: false}} = socket
      ) do
    %{route_date: date, current_user: actor} = socket.assigns

    case Orders.start_delivery_run(
           date,
           Enum.map(stops, & &1.order.id),
           %{planned_at: Enum.map(stops, & &1.starts_at), planned_back_at: back_at},
           actor: actor
         ) do
      # The run's own first stop: one planned first may have been handed over since.
      :ok ->
        case Orders.list_delivery_run!(date, actor: actor) do
          [first | _] -> {:noreply, push_navigate(socket, to: ~p"/admin/orders/#{first.id}")}
          [] -> {:noreply, refresh(socket)}
        end

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, ~t"The delivery run couldn't be started. Plan the route again.")}
    end
  end

  # A click that raced a form change: the route is out of date and the button is already gone.
  def handle_event("start_run", _params, socket), do: {:noreply, socket}

  # Only today, so a page left open overnight can't toggle yesterday.
  def handle_event("toggle-date", %{"date" => date}, socket) do
    date = Date.from_iso8601!(date)
    %{calendar: calendar, current_user: actor} = socket.assigns

    if date == Edenflowers.ShopTime.today() and Availability.today_toggle_state(calendar) do
      {:noreply, assign(socket, :calendar, Fulfillment.toggle_date!(calendar, date, actor: actor))}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{topic: @store_presence, event: "presence_diff"}, socket) do
    {:noreply, assign(socket, :connected_customers, EdenflowersWeb.Presence.connected_customers())}
  end

  def handle_info(%Phoenix.Socket.Broadcast{}, socket),
    do: {:noreply, PubSub.schedule_refresh(socket, :overview)}

  def handle_info({:admin_refresh, :overview}, socket), do: {:noreply, refresh(socket)}

  def handle_info({:bank_statement_missing, month}, socket) do
    {:noreply,
     put_flash(
       socket,
       :error,
       ~t"The #{month} report was downloaded without the bank transactions, because the bank couldn't be read. Try again later, or reconnect the bank if it has disconnected."
     )}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  # A forecast that can't be read leaves the weather out.
  @impl true
  def handle_async(:weather, {:ok, {:ok, weather}}, socket), do: {:noreply, assign(socket, :weather, weather)}
  def handle_async(:weather, _result, socket), do: {:noreply, assign(socket, :weather, nil)}

  # A day off the strip, such as yesterday's after midnight, falls back to today.
  defp selected_day(day, [today | _] = days), do: if(day in days, do: day, else: today)

  defp greeting(%{first_name: first_name}, hour) when is_binary(first_name) do
    cond do
      hour in 5..11 -> ~t"Good morning, #{first_name}"
      hour in 12..17 -> ~t"Good afternoon, #{first_name}"
      true -> ~t"Good evening, #{first_name}"
    end
  end

  defp greeting(_user, hour) do
    cond do
      hour in 5..11 -> ~t"Good morning"
      hour in 12..17 -> ~t"Good afternoon"
      true -> ~t"Good evening"
    end
  end

  defp refresh(socket) do
    actor = socket.assigns.current_user
    today = Edenflowers.ShopTime.today()

    {overdue, due} = Enum.split_with(Orders.list_orders_due_soon!(actor: actor), & &1.overdue?)

    balances = AttentionCard.balance_rows(actor)

    socket
    |> fetch_weather()
    |> assign(:calendar, Fulfillment.get_shop_calendar!(actor: actor))
    |> assign(:bank_connection, AccountingCard.bank_connection(actor))
    |> assign(:days, Enum.to_list(Date.range(today, Date.add(today, 8))))
    |> assign(:orders_by_date, Enum.group_by(due, & &1.fulfillment_date))
    |> assign(:projected_by_date, projected_by_date(actor))
    |> assign(:attention, AttentionCard.groups(actor, overdue, balances, socket.assigns.locale))
    |> assign(
      :recent_bookings,
      Translations.translate_assoc(Courses.list_recent_registrations!(actor: actor), :course)
    )
    |> assign(:today, today)
    |> assign(:delivery_run, Orders.list_delivery_run!(today, actor: actor))
    |> assign(:sales, SalesCard.load(actor, today, balances))
  end

  # A forecast already held shows at once. Otherwise it is read in the background,
  # with the weather on the page left as it is until the answer comes.
  defp fetch_weather(socket) do
    case WeatherAPI.cached() do
      nil ->
        socket = assign_new(socket, :weather, fn -> nil end)
        if connected?(socket), do: start_async(socket, :weather, &WeatherAPI.today/0), else: socket

      weather ->
        assign(socket, :weather, weather)
    end
  end

  attr :vapid_public_key, :string, required: true

  # Starts hidden: the PushNudge hook shows it only in the installed app, before
  # it has asked for notification permission.
  defp notifications_offer(assigns) do
    ~H"""
    <section
      id="notifications-offer"
      phx-hook=".PushNudge"
      phx-update="ignore"
      hidden
      data-vapid-public-key={@vapid_public_key}
      aria-labelledby="notifications-offer-title"
      class="admin-card mb-6 flex flex-col gap-4 p-4 sm:flex-row sm:items-center sm:justify-between sm:p-5"
    >
      <div class="flex items-start gap-3">
        <.icon name="hero-bell" class="text-primary mt-0.5 h-5 w-5 shrink-0" />
        <div>
          <h2 id="notifications-offer-title" class="text-base-content text-base font-semibold">
            {~t"Get new orders on this phone"}
          </h2>
          <p class="text-base-content/75 text-sm">{~t"Same-day orders arrive straight away."}</p>
        </div>
      </div>
      <div class="flex justify-end gap-2">
        <.button type="button" variant="ghost" size="sm" data-push-nudge="dismiss">{~t"Not now"}</.button>
        <.button type="button" variant="primary" size="sm" data-push-nudge="enable">{~t"Turn on"}</.button>
      </div>
    </section>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".PushNudge">
      import { pushSupported, resyncSubscription, subscribeDevice } from "@/js/push";

      /**
       * The Overview card offering order notifications, shown once in the installed
       * app before it has asked for permission. Either button hides it for good on
       * this device; the account page's switch is there after that.
       */
      const PUSH_NUDGE_DISMISSED_KEY = "eden:push-nudge-dismissed";

      export default {
        mounted() {
          // The Overview is where the installed app opens, so every launch re-saves
          // this device's subscription.
          if (pushSupported()) resyncSubscription(this);

          const installed =
            window.matchMedia("(display-mode: standalone)").matches ||
            /** @type {any} */ (navigator).standalone === true;

          if (
            !installed ||
            !pushSupported() ||
            Notification.permission !== "default" ||
            this.dismissed()
          )
            return;

          this.js().removeAttribute(this.el, "hidden");

          this.el
            .querySelector("[data-push-nudge=dismiss]")
            ?.addEventListener("click", () => this.dismiss());

          this.el
            .querySelector("[data-push-nudge=enable]")
            ?.addEventListener("click", () => {
              subscribeDevice(this, this.el.dataset.vapidPublicKey);
              this.dismiss();
            });
        },

        dismissed() {
          try {
            return localStorage.getItem(PUSH_NUDGE_DISMISSED_KEY) !== null;
          } catch {
            return false;
          }
        },

        dismiss() {
          try {
            localStorage.setItem(PUSH_NUDGE_DISMISSED_KEY, "1");
          } catch {
            // Without storage the card simply comes back next time.
          }
          this.js().setAttribute(this.el, "hidden", "");
        },
      };
    </script>
    """
  end

  attr :bookings, :list, required: true, doc: "from `list_recent_registrations`, newest first"
  attr :locale, :any, required: true

  defp recent_bookings(assigns) do
    ~H"""
    <.widget id="recent-bookings" title={~t"Recent bookings"} navigate={~p"/admin/courses"}>
      <ul class="divide-base-content/12 divide-y text-sm">
        <AttentionCard.link_row
          :for={booking <- @bookings}
          id={"recent-booking-#{booking.id}"}
          row={recent_booking_row(booking, @locale)}
          locale={@locale}
        />
      </ul>
    </.widget>
    """
  end

  defp recent_booking_row(booking, locale) do
    %{
      who: booking.name,
      what: "#{booking.course.name} · #{Format.day_month(booking.course.date, locale)}",
      note: dngettext("admin", "%{count} seat", "%{count} seats", booking.seats_held),
      href: ~p"/admin/courses/#{booking.course_id}?#{[booking: booking.id]}" <> "#registration-#{booking.id}"
    }
  end

  attr :customers, :list, required: true

  defp online_customers(assigns) do
    {named, anonymous} = Enum.split_with(assigns.customers, & &1.user_id)
    assigns = assign(assigns, named: named, anonymous_count: length(anonymous))

    ~H"""
    <div id="connected-customers" class="min-w-0">
      <.widget title={~t"Online customers"}>
        <p class="text-2xl font-semibold tabular-nums" id="connected-customers-count">
          {length(@customers)}
        </p>
        <p :if={@customers == []} class="text-base-content/75 mt-2 text-sm">
          {~t"No customers online"}
        </p>
        <p :if={@anonymous_count > 0} id="anonymous-visitors-count" class="text-base-content/75 mt-2 text-sm">
          {dngettext("admin", "%{count} anonymous visitor", "%{count} anonymous visitors", @anonymous_count)}
        </p>
        <ul :if={@named != []} id="online-customers-list" class="mt-2 max-h-60 space-y-2 overflow-y-auto text-sm">
          <li :for={customer <- @named} id={"connected-#{customer.key}"}>
            <.link navigate={~p"/admin/customers/#{customer.user_id}"} class="break-words hover:underline">
              {customer.name}
            </.link>
          </li>
        </ul>
      </.widget>
    </div>
    """
  end

  # The stops still to deliver; handed-over ones stay in the run only to count progress.
  defp run_left(run), do: Enum.filter(run, & &1.fulfillable?)

  attr :run, :list, required: true, doc: "today's `Orders.list_delivery_run`"
  attr :locale, :any, required: true

  # Shown while stops are left; the order pages say when the last one is delivered.
  defp delivery_run(assigns) do
    ~H"""
    <OrderDetailComponents.run_bar :if={run_left(@run) != []} id="delivery-run" run={@run} locale={@locale}>
      <:actions>
        <.button
          id="end-delivery-run"
          type="button"
          variant="ghost"
          size="sm"
          phx-click="end_run"
          data-confirm={~t"End the delivery run? Its orders stay as they are, still due today."}
        >
          {~t"End run"}
        </.button>
      </:actions>
    </OrderDetailComponents.run_bar>
    """
  end

  attr :id, :string, required: true
  attr :texts, :any, required: true, doc: "`{label, empty}` from `day_texts/2`"
  attr :date, Date, required: true
  attr :orders, :list, required: true

  attr :projected, :list,
    required: true,
    doc: "`%{subscription, delivery}` for that day's subscription deliveries with no order yet"

  attr :booking, :atom, required: true, doc: "`:open`, `:closed` or nil, see `booking/2`"
  attr :locale, :any, required: true
  attr :class, :any, default: nil

  defp day_section(assigns) do
    {label, empty} = assigns.texts
    # A skipped subscription delivery is listed but makes nothing.
    to_make? = assigns.orders != [] or Enum.any?(assigns.projected, & &1.delivery.on)
    assigns = assign(assigns, label: label, empty: empty, groups: by_method(assigns.orders), to_make?: to_make?)

    ~H"""
    <section id={@id} aria-labelledby={"#{@id}-title"} class={@class}>
      <h3 id={"#{@id}-title"} class="sr-only">
        {@label} {Format.weekday_day_month(@date, @locale)}
      </h3>

      <div class="space-y-4">
        <div
          :for={{{method, orders}, index} <- Enum.with_index(@groups)}
          id={"#{@id}-#{method}"}
          class={index > 0 && "pt-4"}
        >
          <div class="flex flex-wrap items-center justify-between gap-x-3 gap-y-2 pb-2">
            <h4 class="eyebrow text-base-content/75 flex items-center gap-1.5">
              <.icon name={fulfillment_method_icon(method)} class="text-base-content/50 h-4 w-4 shrink-0" />
              {method_heading(method)}
              <.count_badge count={length(orders)} active={true} />
            </h4>
            <.button
              :if={method == :delivery}
              id={"#{@id}-route"}
              type="button"
              variant="ghost"
              size="sm"
              phx-click="open_route"
              phx-value-date={Date.to_iso8601(@date)}
            >
              <.icon name="hero-map" class="h-4 w-4" /> {~t"Plan route"}
            </.button>
          </div>
          <ul class="divide-base-content/12 -mx-4 divide-y sm:-mx-5">
            <.order_row :for={order <- orders} order={order} />
          </ul>
        </div>
      </div>

      <div :if={@projected != []} id={"#{@id}-projected"} class="pt-4">
        <h4 class="eyebrow text-base-content/75 flex items-center gap-1.5 pb-2">
          <.icon name="hero-arrow-path" class="text-base-content/50 h-4 w-4 shrink-0" />
          {~t"Subscriptions, not yet ordered"}
          <.count_badge count={Enum.count(@projected, & &1.delivery.on)} active={false} />
        </h4>
        <p class="text-base-content/65 pb-2 text-sm">
          {~t"Each becomes an order #{count = Subscription.lead_days()} day(s) before."N}
        </p>
        <ul class="divide-base-content/12 border-base-content/20 -mx-4 divide-y border-y border-dashed sm:-mx-5">
          <li
            :for={%{subscription: subscription, delivery: delivery} <- @projected}
            id={"day-projected-#{subscription.id}"}
            class="text-base-content/75 flex flex-wrap items-center justify-between gap-x-3 gap-y-2 px-4 py-3 text-sm sm:px-5"
          >
            <div class={["flex flex-wrap items-center gap-x-3 gap-y-1", is_nil(delivery.on) && "line-through"]}>
              <.link
                navigate={~p"/admin/subscriptions/#{subscription.id}"}
                class="text-base-content font-semibold hover:underline"
              >
                {subscription.user.name || ~t"Unnamed customer"}
              </.link>
              <.subscription_payment_badge subscription={subscription} />
              <span>{subscription_bouquet(subscription)}</span>
              <span>{Translations.translate(subscription.fulfillment_option).name}</span>
            </div>
            <DeliveryChanges.controls
              id={"day-projected-#{subscription.id}-controls"}
              subscription_id={subscription.id}
              delivery={delivery}
              locale={@locale}
            />
          </li>
        </ul>
      </div>

      <div :if={@to_make? && @booking} class="pt-4">
        <.day_booking_controls id={@id} date={@date} booking={@booking} />
      </div>

      <div :if={!@to_make?} class="flex flex-wrap items-center justify-between gap-3 py-5">
        <p class="text-base-content/75 flex items-center gap-2 text-sm">
          <.icon name="hero-check-circle" class="h-5 w-5 shrink-0" />
          {@empty}
        </p>
        <.day_booking_controls id={@id} date={@date} booking={@booking} />
      </div>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :date, Date, required: true
  attr :booking, :atom, required: true

  defp day_booking_controls(assigns) do
    ~H"""
    <div :if={@booking} class="ml-auto flex flex-wrap items-center justify-end gap-2">
      <.badge :if={@booking == :closed} id={"#{@id}-closed"} tone={:warning}>{~t"Closed"}</.badge>
      <.button
        id={"#{@id}-toggle"}
        type="button"
        variant="ghost"
        size="sm"
        aria-describedby={"#{@id}-title"}
        phx-click="toggle-date"
        phx-value-date={Date.to_iso8601(@date)}
        data-confirm={@booking == :open && ~t"Stop orders for this day? Customers can't order for it until you reopen it."}
      >
        <%= if @booking == :open do %>
          <.icon name="hero-no-symbol" class="h-4 w-4" /> {~t"Stop orders"}
        <% else %>
          <.icon name="hero-arrow-path" class="h-4 w-4" /> {~t"Reopen orders"}
        <% end %>
      </.button>
    </div>
    """
  end

  attr :days, :list, required: true, doc: "today and the 8 days after it"
  attr :day, Date, required: true, doc: "the day whose orders are listed"
  attr :orders_by_date, :map, required: true

  attr :projected_by_date, :map,
    required: true,
    doc: "`%{subscription, delivery}` by the day each goes, or its scheduled day when skipped"

  attr :calendar, :map, required: true
  attr :today, Date, required: true
  attr :locale, :any, required: true

  # Nine days because Jennie buys from the wholesaler anywhere from a day to a week ahead.
  defp days_card(assigns) do
    ~H"""
    <section id="overview-orders" aria-labelledby="overview-orders-title" class="admin-card p-4 sm:p-5">
      <div class="mb-4 flex flex-wrap items-center justify-between gap-x-4 gap-y-1">
        <h2 id="overview-orders-title" class="text-base-content text-base font-semibold">{~t"Orders"}</h2>
        <.link
          navigate={~p"/admin/orders"}
          class="text-primary touch-target inline-flex items-center py-1 text-sm hover:underline"
        >
          {~t"View all orders"} →
        </.link>
      </div>
      <%!-- Scrolls sideways on a phone, bleeding to the card's edges. --%>
      <ol
        id="days"
        phx-hook=".ScrollToCurrent"
        aria-label={~t"Days"}
        class="admin-scroll-fade [scrollbar-width:none] relative -mx-4 flex snap-x scroll-px-4 gap-1 overflow-x-auto px-4 sm:mx-0 sm:grid sm:grid-cols-9 sm:overflow-visible sm:px-0"
      >
        <li :for={date <- @days} id={"day-#{date}"} class="w-13 shrink-0 snap-start sm:w-auto">
          <.day_cell
            date={date}
            count={length(Map.get(@orders_by_date, date, []))}
            projected={Enum.count(Map.get(@projected_by_date, date, []), & &1.delivery.on)}
            closed?={Availability.customer_cell_state(@calendar, date) == :closed}
            selected?={date == @day}
            today?={date == @today}
            locale={@locale}
          />
        </li>
      </ol>

      <.day_section
        id="day-orders"
        texts={day_texts(@day, @today)}
        date={@day}
        orders={Map.get(@orders_by_date, @day, [])}
        projected={Map.get(@projected_by_date, @day, [])}
        booking={if @day == @today, do: Availability.today_toggle_state(@calendar)}
        locale={@locale}
        class="mt-4 pt-4"
      />
    </section>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ScrollToCurrent">
      /**
       * Scrolls a sideways list so its `aria-current` item is in view, such as the
       * Overview's day strip opened on a day further out. Only on mount: a tapped
       * item is already in view.
       */
      export default {
        mounted() {
          const current = this.el.querySelector("[aria-current]")?.closest("li");
          if (!(current instanceof HTMLElement)) return;

          // scrollLeft rather than scrollIntoView, which can also scroll the page.
          this.el.scrollLeft =
            current.offsetLeft - (this.el.clientWidth - current.offsetWidth) / 2;
        },
      };
    </script>
    """
  end

  attr :weather, :map, required: true

  defp weather(assigns) do
    gettext_comment("Short for today's highest temperature, before e.g. \"3°\" in the Overview's weather. One letter.")
    high = ~t"H"
    gettext_comment("Short for today's lowest temperature, before e.g. \"-1°\" in the Overview's weather. One letter.")
    low = ~t"L"
    assigns = assign(assigns, label: weather_condition(assigns.weather.condition), high: high, low: low)

    ~H"""
    <span id="today-weather" class="flex items-center gap-1.5 tabular-nums">
      <img
        src={~p"/images/weather/#{@weather.symbol <> ".svg"}"}
        alt={@label}
        title={@label}
        width="28"
        height="28"
        class="size-7 -translate-y-0.5"
      />
      <span class="text-base-content/60 text-sm">{@high}</span>
      <span class="text-base-content text-sm">{@weather.high}°</span>
      <span class="text-base-content/60 ml-1 text-sm">{@low}</span>
      <span class="text-base-content text-sm">{@weather.low}°</span>
    </span>
    """
  end

  defp weather_condition(:thunder), do: ~t"Thunder"
  defp weather_condition(:sleet), do: ~t"Sleet"
  defp weather_condition(:snow), do: ~t"Snow"
  defp weather_condition(:rain), do: ~t"Rain"
  defp weather_condition(:fog), do: ~t"Fog"
  defp weather_condition(:partly_cloudy), do: ~t"Partly cloudy"
  defp weather_condition(:cloudy), do: ~t"Cloudy"
  defp weather_condition(:clear), do: ~t"Clear"

  attr :date, Date, required: true
  attr :count, :integer, required: true
  attr :projected, :integer, required: true
  attr :closed?, :boolean, required: true
  attr :selected?, :boolean, required: true
  attr :today?, :boolean, required: true
  attr :locale, :any, required: true

  # The count sits in a badge so it can't be read as part of the date. A closed day
  # is muted but still shows its orders, such as a custom order taken anyway.
  defp day_cell(assigns) do
    ~H"""
    <.link
      patch={if @today?, do: ~p"/admin", else: ~p"/admin?#{[day: Date.to_iso8601(@date)]}"}
      aria-current={@selected? && "true"}
      aria-label={day_cell_label(@date, @count, @projected, @closed?, @locale)}
      class={["flex flex-col items-center gap-0.5 border py-2 transition-colors", day_cell_class(@selected?, @closed?)]}
    >
      <span class={["text-xs", !@selected? && !@closed? && "text-base-content/75"]}>
        {Localize.Date.to_string!(@date, locale: @locale, format: "ccc")}
      </span>
      <span class="text-sm font-semibold tabular-nums">
        {@date.day}
      </span>
      <span class="flex h-5 items-center">
        <span
          :if={@count > 0}
          class="badge badge-sm bg-primary/10 text-primary rounded-full border-0 font-semibold tabular-nums"
        >
          {@count}
        </span>
        <%!-- Dashed, as the deliveries aren't orders yet. --%>
        <span
          :if={@projected > 0}
          class="badge badge-sm border-base-content/35 text-base-content/75 rounded-full border-dashed bg-transparent font-semibold tabular-nums"
        >
          {@projected}
        </span>
        <.icon :if={@count == 0 and @projected == 0 and @closed?} name="hero-no-symbol" class="h-4 w-4" />
      </span>
    </.link>
    """
  end

  defp day_cell_class(true = _selected?, _closed?), do: "border-primary bg-primary/5 text-base-content"
  defp day_cell_class(false, true), do: "border-transparent bg-base-200/70 text-base-content/60 hover:bg-base-200"
  defp day_cell_class(false, false), do: "border-transparent hover:bg-base-200/60"

  defp day_cell_label(date, count, projected, closed?, locale) do
    [
      Format.weekday_day_month(date, locale),
      closed? && ~t"Closed",
      count > 0 && ~t"#{count = count} order(s)"N,
      projected > 0 && ~t"#{count = projected} subscription delivery(ies) not yet ordered"N
    ]
    |> Enum.filter(& &1)
    |> Enum.join(", ")
  end

  # Return the relative heading and empty-state text. Dates after tomorrow have
  # no relative heading; the caller displays the date instead.
  defp day_texts(date, today) do
    case Date.diff(date, today) do
      0 -> {~t"Today", ~t"Nothing to make today"}
      1 -> {~t"Tomorrow", ~t"Nothing to make tomorrow"}
      _ -> {nil, ~t"Nothing to make"}
    end
  end

  attr :order, :map, required: true

  # A to-do list: the leading circle marks the order made, then turns into a tick. What
  # the florist needs follows in reading order: whose order and when, what to make,
  # where it goes, her note, and whether there's a card to write. Price lives on the
  # order page; it doesn't change what gets made.
  defp order_row(assigns) do
    assigns =
      assign(assigns,
        items: Enum.reject(assigns.order.line_items, & &1.is_card),
        time: Format.fulfillment_time_range(assigns.order, Format.locale()),
        whereabouts:
          Enum.reject(
            [assigns.order.delivery_area, assigns.order.distance_km && "#{assigns.order.distance_km} km"],
            &is_nil/1
          )
      )

    ~H"""
    <li
      id={"day-order-#{@order.id}"}
      class="relative flex items-start gap-3 px-4 py-4 transition-colors focus-within:bg-base-200/60 hover:bg-base-200/60 sm:px-5"
    >
      <button
        :if={@order.can_mark_ready?}
        type="button"
        phx-click="mark_ready"
        phx-value-id={@order.id}
        aria-label={~t"Mark order #{@order.order_reference} as ready"}
        class="touch-target border-base-content/35 group size-6 relative z-10 mt-px grid shrink-0 place-items-center rounded-full border-2 hover:border-primary hover:bg-primary/5 active:translate-y-px active:opacity-90"
      >
        <.icon name="hero-check-mini" class="text-primary size-4 opacity-0 group-hover:opacity-100" />
      </button>
      <button
        :if={@order.can_undo_ready?}
        type="button"
        phx-click="undo_ready"
        phx-value-id={@order.id}
        aria-label={~t"Undo ready for order #{@order.order_reference}"}
        class="touch-target text-primary size-6 relative z-10 mt-px grid shrink-0 place-items-center rounded-full hover:opacity-75 active:translate-y-px active:opacity-90"
      >
        <.icon name="hero-check-circle-solid" class="size-6" />
      </button>

      <div class="min-w-0 flex-1">
        <div class="flex items-baseline justify-between gap-x-3">
          <%!-- Its ::before covers the row, so a tap anywhere opens the order; the circle sits above it. --%>
          <.link
            navigate={~p"/admin/orders/#{@order.id}"}
            class="text-base-content min-w-0 break-words font-semibold before:absolute before:inset-0"
          >
            {@order.customer_name || ~t"Unnamed customer"}
          </.link>
          <span
            :if={@time}
            class="text-base-content flex shrink-0 items-center gap-1 whitespace-nowrap text-sm font-medium tabular-nums"
            data-testid="fulfillment-time"
          >
            <.icon name="hero-clock" class="text-base-content/50 h-3.5 w-3.5" />
            {@time}
          </span>
        </div>

        <ul
          :if={@items != []}
          class={["mt-0.5 min-w-0 space-y-0.5 text-sm", if(@order.can_mark_ready?, do: "text-base-content", else: "text-base-content/75")]}
        >
          <li :for={item <- @items} class="break-words" phx-no-format>
            <span class="tabular-nums">{item.quantity} ×</span>
            <span>{item.product_name}</span><span :if={item.variant_size || item.bow_colour} class="text-base-content/75">, {Format.line_item_choices(item)}</span>
          </li>
        </ul>

        <p
          :if={@whereabouts != []}
          class="text-base-content/75 mt-1 flex items-center gap-1 text-xs tabular-nums"
        >
          <.icon name="hero-map-pin" class="h-3.5 w-3.5 shrink-0" />
          {Enum.join(@whereabouts, " · ")}
        </p>

        <p
          :if={present?(@order.florist_note)}
          class="text-base-content/85 line-clamp-2 mt-1.5 text-sm italic"
          data-testid="florist-note"
        >
          <.icon name="hero-chat-bubble-bottom-center-text" class="text-base-content/50 align-[-2px] mr-1 h-3.5 w-3.5" />{@order.florist_note}
        </p>

        <div
          :if={@order.gift or present?(@order.card_message)}
          class="text-base-content/75 mt-1.5 flex flex-wrap items-center gap-x-3 gap-y-1 text-xs"
        >
          <span :if={@order.gift} class="inline-flex min-w-0 items-baseline gap-1.5">
            <.icon name="hero-gift" class="h-3.5 w-3.5 shrink-0 self-center" />
            <span class="break-words">
              {if presence(@order.recipient_name),
                do: ~t"Gift for #{order_recipient_name = @order.recipient_name}",
                else: ~t"Gift order"}
            </span>
          </span>
          <span :if={present?(@order.card_message)} class="inline-flex items-center gap-1.5">
            <.icon name="hero-pencil-square" class="h-3.5 w-3.5 shrink-0" /> {~t"Card to write"}
          </span>
        </div>

        <div
          :if={@order.to_collect? or !@order.can_mark_ready?}
          class="mt-2 flex flex-wrap items-center gap-2"
        >
          <.fulfillment_status_badge
            :if={!@order.can_mark_ready?}
            status={@order.fulfillment_status}
            method={@order.fulfillment_method}
          />
          <.badge :if={@order.to_collect?} tone={:warning}>
            <%= if Decimal.positive?(@order.amount_paid) do %>
              {~t"To collect #{amount = Format.currency(@order.balance, Format.locale())}"}
            <% else %>
              {~t"Unpaid"}
            <% end %>
          </.badge>
        </div>
      </div>
    </li>
    """
  end

  defp ready_message, do: ~t"Order marked as ready."

  defp order_changed(socket) do
    socket
    |> assign(:ready_undo_id, nil)
    |> refresh()
    |> put_flash(:error, ~t"The order has changed. Check its status and try again.")
  end

  # A skipped delivery stays on its scheduled day, so Jennie can put it back there.
  defp projected_by_date(actor) do
    for subscription <- Orders.list_projected_subscriptions!(actor: actor),
        delivery <- subscription.projected_deliveries,
        entry = %{subscription: subscription, delivery: delivery},
        reduce: %{} do
      by_date -> Map.update(by_date, delivery.on || delivery.date, [entry], &(&1 ++ [entry]))
    end
  end

  # Deliveries go out on a run, so they come first; the read already sorts each by time and distance.
  defp by_method(orders) do
    for method <- [:delivery, :pickup],
        group = Enum.filter(orders, &(&1.fulfillment_method == method)),
        group != [],
        do: {method, group}
  end

  defp method_heading(:delivery), do: ~t"Deliveries"
  defp method_heading(:pickup), do: ~t"Pickups"
end
