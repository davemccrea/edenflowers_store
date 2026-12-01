defmodule EdenflowersWeb.Admin.OverviewLive do
  @moduledoc """
  Back-office home page with a nine-day fulfillment calendar, items needing
  attention, sales, Minimossen sales, recent course bookings, the monthly accounting report and the bank
  connection.
  """

  use EdenflowersWeb, {:live_view, gettext_domain: "admin"}

  import EdenflowersWeb.Admin.Components

  alias Edenflowers.Bank
  alias Edenflowers.Courses
  alias Edenflowers.Events
  alias Edenflowers.Expenses
  alias Edenflowers.External.EnableBankingAPI
  alias Edenflowers.External.WeatherAPI
  alias Edenflowers.Format
  alias Edenflowers.Fulfillment
  alias Edenflowers.Fulfillment.Availability
  alias Edenflowers.Minimossen
  alias Edenflowers.Orders
  alias Edenflowers.Orders.Subscription
  alias Edenflowers.Translations
  alias EdenflowersWeb.Admin.BankConnection
  alias EdenflowersWeb.Admin.DeliveryChanges
  alias EdenflowersWeb.Admin.MinimossenCard
  alias EdenflowersWeb.Admin.OrderDetailComponents
  alias EdenflowersWeb.Admin.PubSub
  alias EdenflowersWeb.Admin.PushSubscriptions
  alias EdenflowersWeb.Admin.RouteDrawer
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
          <.attention_widget :if={@attention != []} groups={@attention} locale={@locale} />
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
              <.accounting_widget month={@report_month} bank_connection={@bank_connection} locale={@locale} />
              <.online_customers customers={@connected_customers} />
            </div>
          </div>
          <%!-- A gap rather than space-y, so a hidden Minimossen card leaves no space behind. --%>
          <div class="flex min-w-0 flex-col gap-6 xl:col-start-2">
            <.recent_bookings :if={@recent_bookings != []} bookings={@recent_bookings} locale={@locale} />
            <.sales_widget
              sales={@sales}
              last_month={@last_month_sales}
              last_month_whole={@last_month_whole}
              last_month_to={@last_month_to}
              today={@today}
              owed={@owed}
              expenses={@expenses}
              locale={@locale}
            />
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

  # Only production can reach the bank, so elsewhere there's nothing to connect.
  defp bank_connection(actor) do
    if EnableBankingAPI.configured?() do
      {:ok, connection} =
        Bank.current_bank_connection(actor: actor, load: [:expired, :renewal_due, :balance, :reserved])

      {:configured, connection}
    else
      :not_configured
    end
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

    {owed, to_refund} = actor |> balance_rows() |> Enum.split_with(&Decimal.positive?(&1.amount))
    payment_overdue = Enum.filter(owed, & &1.overdue?)

    attention =
      Enum.reject(
        [
          {"overdue-orders", "hero-clock", ~t"Overdue orders", Enum.map(overdue, &overdue_order_row/1)},
          {"failed-subscriptions", "hero-credit-card", ~t"Subscription payment failed",
           Enum.map(Orders.list_failed_subscriptions!(actor: actor), &subscription_row/1)},
          {"closed-day-subscriptions", "hero-calendar-days", ~t"Subscriptions on closed days",
           Enum.map(
             Orders.list_subscriptions_on_closed_days!(actor: actor),
             &closed_day_subscription_row(&1, socket.assigns.locale)
           )},
          {"refund", "hero-arrow-uturn-left", ~t"To refund", to_refund},
          {"payment-overdue", "hero-banknotes", ~t"Payment overdue", payment_overdue},
          {"unpaid-expenses", "hero-receipt-percent", ~t"Unpaid expenses",
           Enum.map(Expenses.list_unpaid_expenses!(actor: actor), &unpaid_expense_row(&1, socket.assigns.locale))},
          {"missing-receipts", "hero-document-magnifying-glass", ~t"Bank payments without a receipt",
           Enum.map(Bank.bank_payments_missing_receipt!(actor: actor), &missing_receipt_row(&1, socket.assigns.locale))}
        ],
        fn {_key, _icon, _title, rows} -> rows == [] end
      )

    # Date.shift clamps to the month's last day, so 31.3. compares with 28.2.
    same_day_last_month = Date.shift(today, month: -1)

    socket
    |> fetch_weather()
    |> assign(:calendar, Fulfillment.get_shop_calendar!(actor: actor))
    |> assign(:bank_connection, bank_connection(actor))
    |> assign(:report_month, previous_month())
    |> assign(:days, Enum.to_list(Date.range(today, Date.add(today, 8))))
    |> assign(:orders_by_date, Enum.group_by(due, & &1.fulfillment_date))
    |> assign(:projected_by_date, projected_by_date(actor))
    |> assign(:attention, attention)
    |> assign(
      :recent_bookings,
      Translations.translate_assoc(Courses.list_recent_registrations!(actor: actor), :course)
    )
    |> assign(:today, today)
    |> assign(:delivery_run, Orders.list_delivery_run!(today, actor: actor))
    |> assign(:owed, owed |> Enum.filter(&(&1.kind == :order)) |> sum_amounts())
    |> assign(:sales, Orders.sales_summary!(Date.beginning_of_month(today), today, actor: actor))
    |> assign(:expenses, Expenses.expenses_paid_totals!(Date.beginning_of_month(today), today, actor: actor))
    |> assign(:last_month_to, same_day_last_month)
    |> assign(
      :last_month_whole,
      Orders.sales_summary!(
        Date.beginning_of_month(same_day_last_month),
        Date.end_of_month(same_day_last_month),
        actor: actor
      )
    )
    |> assign(
      :last_month_sales,
      Orders.sales_summary!(Date.beginning_of_month(same_day_last_month), same_day_last_month, actor: actor)
    )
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

  # Largest first, either way.
  defp balance_rows(actor) do
    order_rows =
      for order <- Orders.list_unsettled_orders!(actor: actor) do
        %{
          id: "order-#{order.id}",
          who: order.customer_name || order.order_reference,
          what: if(order.customer_name, do: order.order_reference),
          kind: :order,
          amount: order.balance,
          overdue?: order.payment_overdue?,
          href: ~p"/admin/orders/#{order.id}"
        }
      end

    booking_rows =
      for registration <- Translations.translate_assoc(Courses.list_unsettled_registrations!(actor: actor), :course) do
        %{
          id: "booking-#{registration.id}",
          who: registration.name,
          what: registration.course.name,
          kind: :booking,
          amount: registration.balance,
          overdue?: registration.payment_overdue?,
          href:
            ~p"/admin/courses/#{registration.course_id}?#{[booking: registration.id]}" <>
              "#registration-#{registration.id}"
        }
      end

    Enum.sort_by(order_rows ++ booking_rows, &Decimal.abs(&1.amount), {:desc, Decimal})
  end

  defp missing_receipt_row(payment, locale) do
    %{
      id: payment.id,
      who: payment.counterparty || ~t"Unknown payee",
      what: Format.date(payment.booked_on, locale),
      amount: payment.amount,
      href: ~p"/admin/expenses?#{[payment: payment.id]}" <> "#bank-payment-#{payment.id}"
    }
  end

  # A note rather than an amount: expenses can be in other currencies, so the group shows no euro total.
  defp unpaid_expense_row(expense, locale) do
    %{
      id: expense.id,
      who: expense.vendor_name || ~t"Unknown vendor",
      what: if(expense.due_on, do: ~t"Due #{date = Format.date(expense.due_on, locale)}"),
      note: Format.currency_in(expense.total_amount, expense.currency, locale),
      href: ~p"/admin/expenses/#{expense.id}"
    }
  end

  defp order_row_link(order) do
    %{
      id: "order-#{order.id}",
      who: order.customer_name || ~t"Unnamed customer",
      what: Format.weekday_day_month(order.fulfillment_date, Format.locale()),
      href: ~p"/admin/orders/#{order.id}"
    }
  end

  defp overdue_order_row(order) do
    row = order_row_link(order)
    %{row | what: "#{row.what} · #{fulfillment_method_label(order.fulfillment_method)}"}
  end

  defp subscription_row(subscription) do
    %{
      id: "subscription-#{subscription.id}",
      who: subscription.user.name || ~t"Unnamed customer",
      what: Translations.translate(subscription.product_variant.product).name,
      href: ~p"/admin/subscriptions/#{subscription.id}"
    }
  end

  # The calendar doesn't move these: Jennie delivers anyway or moves the order once it's booked.
  defp closed_day_subscription_row(subscription, locale) do
    row = subscription_row(subscription)
    dates = Enum.map_join(subscription.closed_delivery_dates, ", ", &Format.weekday_day_month(&1, locale))
    %{row | what: "#{row.what} · #{dates}"}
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
        <.link_row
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

  attr :sales, :map, required: true, doc: "this month to today, from `sales_summary`"
  attr :last_month, :map, required: true, doc: "last month to `last_month_to`"
  attr :last_month_whole, :map, required: true, doc: "all of last month, for the chart"
  attr :last_month_to, Date, required: true
  attr :today, Date, required: true
  attr :owed, :any, required: true, doc: "what placed orders still owe, overdue or not"
  attr :expenses, :list, required: true, doc: "this month's paid expenses to today, from `paid_totals`"
  attr :locale, :any, required: true

  defp sales_widget(assigns) do
    assigns =
      assign(assigns, :chart, pace_chart(assigns.sales.revenue_by_day, assigns.last_month_whole.revenue_by_day))

    ~H"""
    <.widget title={~t"This month"}>
      <div class="grid-cols-[minmax(0,1fr)_auto] grid items-start gap-x-6">
        <dl id="revenue" class="min-w-0">
          <dt class="text-base-content/75 text-sm">{~t"Revenue"}</dt>
          <dd class="text-base-content text-3xl font-semibold tabular-nums tracking-tight">
            {Format.currency(@sales.revenue, @locale)}
          </dd>
        </dl>

        <dl id="sales" class="text-right">
          <dt class="text-base-content/75 text-sm">{~t"Sales"}</dt>
          <dd class="text-base-content text-xl font-semibold tabular-nums">{@sales.order_count}</dd>
        </dl>
      </div>

      <%!-- The date once, then each figure under the one it compares with. --%>
      <dl id="last-month" class="text-base-content/75 mt-3 text-sm">
        <dt class="text-xs">{~t"Last month by #{date = Format.day_month(@last_month_to, @locale)}"}</dt>
        <dd class="flex justify-between gap-4 tabular-nums">
          <span id="revenue-last-month">{Format.currency(@last_month.revenue, @locale)}</span>
          <span id="sales-last-month">{@last_month.order_count}</span>
        </dd>
      </dl>

      <figure id="revenue-pace" class="mt-4" aria-hidden="true">
        <div class="border-base-content/12 relative h-28 border-b">
          <svg viewBox="0 0 100 100" preserveAspectRatio="none" class="absolute inset-0 h-full w-full overflow-visible">
            <defs>
              <linearGradient id="revenue-pace-fill" x1="0" y1="0" x2="0" y2="1">
                <stop offset="0" class="[stop-color:var(--color-primary)] [stop-opacity:0.35]" />
                <stop offset="1" class="[stop-color:var(--color-primary)] [stop-opacity:0.02]" />
              </linearGradient>
            </defs>
            <path d={@chart.this_area} fill="url(#revenue-pace-fill)" />
            <path
              d={@chart.last_line}
              fill="none"
              stroke-dasharray="3 3"
              vector-effect="non-scaling-stroke"
              class="stroke-base-content/35 stroke-[1.5]"
            />
            <path
              d={@chart.this_line}
              fill="none"
              stroke-linejoin="round"
              vector-effect="non-scaling-stroke"
              class="stroke-primary stroke-2"
            />
          </svg>
          <%!-- Where last month stood on the same day: the figure in the row above. --%>
          <span
            class="border-base-content/50 bg-base-100 absolute h-2.5 w-2.5 -translate-x-1/2 -translate-y-1/2 rounded-full border-2"
            style={"left: #{@chart.last_today_x}%; top: #{@chart.last_today_y}%"}
          />
          <span
            class="absolute h-2.5 w-2.5 -translate-x-1/2 -translate-y-1/2"
            style={"left: #{@chart.today_x}%; top: #{@chart.today_y}%"}
          >
            <span class="bg-primary/40 absolute inset-0 rounded-full motion-safe:animate-ping" />
            <span class="bg-primary ring-base-100 absolute inset-0 rounded-full ring-2" />
          </span>
        </div>
        <div class="text-base-content/75 mt-1 flex justify-between text-xs tabular-nums">
          <span>{Format.day_month(Date.beginning_of_month(@today), @locale)}</span>
          <span>{Format.day_month(Date.end_of_month(@today), @locale)}</span>
        </div>
        <figcaption class="text-base-content/75 mt-2 flex flex-wrap gap-x-4 gap-y-1 text-xs">
          <span class="flex items-center gap-1.5">
            <span class="bg-primary h-0.5 w-4 rounded-full" /> {~t"This month"}
          </span>
          <span class="flex items-center gap-1.5">
            <span class="border-base-content/35 border-t-[1.5px] w-4 border-dashed" />
            {~t"Last month"}
            <span class="text-base-content/85 tabular-nums">{Format.currency(@last_month_whole.revenue, @locale)}</span>
          </span>
        </figcaption>
      </figure>

      <p
        :if={Decimal.positive?(@owed)}
        id="still-owed"
        class="border-base-content/12 text-base-content/75 mt-4 flex items-baseline justify-between gap-4 border-t pt-3 text-sm"
      >
        {~t"Still to come in"}
        <span class="text-base-content font-semibold tabular-nums">{Format.currency(@owed, @locale)}</span>
      </p>

      <p
        :if={@expenses != []}
        id="expenses-paid"
        class="border-base-content/12 text-base-content/75 mt-4 flex items-baseline justify-between gap-4 border-t pt-3 text-sm"
      >
        {~t"Expenses paid"}
        <span class="text-base-content text-right font-semibold tabular-nums">
          <span :for={%{currency: currency, total: total} <- @expenses} class="block">
            {Format.currency_in(total, currency, @locale)}
          </span>
        </span>
      </p>
    </.widget>
    """
  end

  # Running revenue totals by day of month, in a 100×100 box with the y-axis
  # flipped, so this month reads against where last month stood on the same day.
  defp pace_chart(this_month, last_month) do
    this = running_totals(this_month)
    last = running_totals(last_month)
    span = max(Date.days_in_month(hd(this_month).date), length(last_month))
    values = this ++ last
    low = min(0, Enum.min(values))
    high = max(Enum.max(values), low + 1)

    point = fn index, value ->
      {Float.round(index / (span - 1) * 100, 2), Float.round(96 - (value - low) / (high - low) * 92, 2)}
    end

    this_points = this |> Enum.with_index() |> Enum.map(fn {value, index} -> point.(index, value) end)
    last_points = last |> Enum.with_index() |> Enum.map(fn {value, index} -> point.(index, value) end)
    {today_x, today_y} = List.last(this_points)
    # Date.shift clamps the same day last month, so 31.3. compares with 28.2., the line's end.
    {last_today_x, last_today_y} = Enum.at(last_points, min(length(this), length(last)) - 1)
    {_, baseline} = point.(0, low)

    %{
      this_line: svg_path(this_points),
      this_area: svg_path(this_points) <> " L#{today_x},#{baseline} L0,#{baseline} Z",
      last_line: svg_path(last_points),
      today_x: today_x,
      today_y: today_y,
      last_today_x: last_today_x,
      last_today_y: last_today_y
    }
  end

  defp running_totals(days) do
    days
    |> Enum.scan(Decimal.new(0), &Decimal.add(&1.revenue, &2))
    |> Enum.map(&Decimal.to_float/1)
  end

  defp svg_path([{x, y} | rest]), do: Enum.reduce(rest, "M#{x},#{y}", fn {x, y}, path -> path <> " L#{x},#{y}" end)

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

  # A plain GET, not a LiveView event, so the browser downloads the zip itself. The
  # new tab loads while the zip builds and closes once the download starts; on an
  # error it shows Overview with the flash.
  attr :month, :string, required: true
  attr :bank_connection, :any, required: true, doc: "`:not_configured` or `{:configured, connection or nil}`"
  attr :locale, :any, required: true

  defp accounting_widget(assigns) do
    ~H"""
    <.widget title={~t"Accounting"}>
      <h3 class="text-base-content mb-2 text-sm font-semibold">{~t"Accountant report"}</h3>
      <form
        id="report-form"
        action={~p"/admin/reports"}
        method="get"
        target="_blank"
        class="flex flex-wrap items-end gap-3"
      >
        <label class="min-w-40 flex flex-1 flex-col gap-1 text-sm">
          {~t"Month"}
          <input type="month" name="month" value={@month} required class="input w-full" />
        </label>
        <.button type="submit" variant="secondary">
          <.icon name="hero-arrow-down-tray" class="h-4 w-4" />
          {~t"Download"}
        </.button>
      </form>
      <.bank_status
        :if={@bank_connection != :not_configured}
        connection={elem(@bank_connection, 1)}
        locale={@locale}
      />
    </.widget>
    """
  end

  attr :connection, :any, required: true
  attr :locale, :any, required: true

  # The bank marks expenses and invoices paid from its payments.
  defp bank_status(assigns) do
    ~H"""
    <div id="bank-status" role="status" class="border-base-content/12 mt-5 border-t pt-4 text-sm">
      <h3 class="text-base-content mb-2 flex flex-wrap items-center gap-2 font-semibold">
        {~t"Bank"}
        <%= cond do %>
          <% is_nil(@connection) -> %>
            <.badge tone={:neutral}>{~t"Not connected"}</.badge>
          <% @connection.expired -> %>
            <.badge tone={:error}>{~t"Disconnected"}</.badge>
          <% @connection.renewal_due -> %>
            <.badge tone={:warning}>{~t"Ending soon"}</.badge>
          <% true -> %>
            <.badge tone={:success}>{~t"Connected"}</.badge>
        <% end %>
      </h3>
      <dl :if={@connection && @connection.balance} id="bank-balance" class="[&:not(:last-child)]:mb-3">
        <dt class="text-base-content/75">
          {if @connection.available_balance, do: ~t"Available", else: ~t"Balance"}
        </dt>
        <dd class="text-base-content text-2xl font-semibold tabular-nums tracking-tight">
          {Format.currency(@connection.balance, @locale)}
        </dd>
        <dd class="text-base-content/75 text-xs">
          <span :if={@connection.reserved} id="bank-balance-booked" class="tabular-nums">
            {~t"Booked #{amount = Format.currency(@connection.booked_balance, @locale)}"} ·
          </span>
          {balance_read(@connection.balance_read_at, @locale)}
        </dd>
      </dl>
      <p
        :if={is_nil(@connection) or @connection.expired or @connection.renewal_due}
        class="text-base-content/75 [&:not(:last-child)]:mb-3"
      >
        <%= cond do %>
          <% is_nil(@connection) -> %>
            {~t"Connect it to mark expenses and invoices paid as payments leave or arrive."}
          <% @connection.expired -> %>
            {~t"The connection ended on #{date = Format.date(@connection.valid_until, @locale)}. Connect again to keep payments up to date."}
          <% true -> %>
            {~t"It ends on #{date = Format.date(@connection.valid_until, @locale)}. Connect again to keep payments up to date."}
        <% end %>
      </p>
      <.button
        :if={is_nil(@connection) or @connection.renewal_due}
        phx-click="connect_bank"
        variant="secondary"
        size="sm"
      >
        <.icon name="hero-building-library" class="h-4 w-4" />
        {if @connection, do: ~t"Reconnect", else: ~t"Connect bank"}
      </.button>
    </div>
    """
  end

  # Read four times a day, so a date instead of "today" tells Jennie the figure is old.
  defp balance_read(read_at, locale) do
    read_at = DateTime.shift_zone!(read_at, Edenflowers.ShopTime.timezone())

    if DateTime.to_date(read_at) == Edenflowers.ShopTime.today() do
      ~t"Updated today at #{time = Format.time(DateTime.to_time(read_at), locale)}"
    else
      ~t"Updated #{time = Format.datetime(read_at, locale)}"
    end
  end

  defp previous_month do
    Edenflowers.ShopTime.today()
    |> Date.beginning_of_month()
    |> Date.add(-1)
    |> Date.to_iso8601()
    |> String.slice(0, 7)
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

  attr :groups, :list, required: true, doc: "`{key, icon, title, rows}`, each with at least one row"
  attr :locale, :any, required: true

  # Collapsed to a line per kind of problem, so it stays short on a phone.
  defp attention_widget(assigns) do
    ~H"""
    <section
      id="attention"
      aria-labelledby="attention-title"
      class="admin-card shadow-[inset_4px_0_0_var(--color-warning)] min-w-0 p-4 sm:p-5 xl:col-start-2"
    >
      <h2 id="attention-title" class="text-base-content mb-2 text-base font-semibold">
        {~t"Needs attention"}
      </h2>
      <ul class="divide-base-content/12 divide-y text-sm">
        <li :for={{key, icon, title, rows} <- @groups}>
          <details id={"attention-#{key}"} phx-mounted={JS.ignore_attributes(["open"])} class="group">
            <summary class="touch-target flex cursor-pointer list-none items-center gap-3 py-2">
              <.icon name={icon} class="text-base-content/60 h-4 w-4 shrink-0" />
              <%!-- Inline, so a title that wraps keeps its count beside the last word. --%>
              <span class="text-base-content min-w-0 flex-1">
                {title}
                <span class="ml-1.5 inline-block align-middle">
                  <.count_badge count={length(rows)} active={true} tone={:warning} />
                </span>
              </span>
              <span :if={Map.has_key?(hd(rows), :amount)} class="text-base-content shrink-0 tabular-nums">
                {Format.currency(sum_amounts(rows), @locale)}
              </span>
              <.icon
                name="hero-chevron-down"
                class="text-base-content/60 h-4 w-4 shrink-0 transition-transform group-open:rotate-180"
              />
            </summary>
            <ul class="border-base-content/12 divide-base-content/12 mb-2 ml-2 divide-y border-l pl-5">
              <.link_row :for={row <- rows} id={"attention-#{key}-#{row.id}"} row={row} locale={@locale} />
            </ul>
          </details>
        </li>
      </ul>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true, doc: "`who`, `what` (or nil), `href`, and an optional `amount` or `note`"
  attr :locale, :any, required: true

  defp link_row(assigns) do
    ~H"""
    <li id={@id}>
      <.link
        navigate={@row.href}
        class="-mx-2 flex items-baseline justify-between gap-4 px-2 py-2 transition-colors hover:bg-base-200/60 focus-visible:bg-base-200/60"
      >
        <span class="min-w-0">
          <span class="text-base-content block truncate font-semibold">{@row.who}</span>
          <span :if={@row.what} class="text-base-content/75 block truncate text-sm">{@row.what}</span>
        </span>
        <span :if={@row[:amount]} class="text-base-content shrink-0 tabular-nums">
          {Format.currency(Decimal.abs(@row.amount), @locale)}
        </span>
        <span :if={@row[:note]} class="text-base-content/75 shrink-0 tabular-nums">{@row.note}</span>
      </.link>
    </li>
    """
  end

  defp sum_amounts(rows), do: rows |> Enum.map(&Decimal.abs(&1.amount)) |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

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
              <span>{projected_item(subscription)}</span>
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

  # An invoice subscription's bouquet has one size, so its product says more.
  defp projected_item(%{paid_by_invoice?: true} = subscription),
    do: Translations.translate(subscription.product_variant.product).name

  defp projected_item(subscription) do
    "#{Translations.translate(subscription.product_variant.product).name} · " <>
      variant_size_label(subscription.product_variant.size)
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
