defmodule EdenflowersWeb.Admin.SalesCard do
  @moduledoc """
  The Overview's sales card: this month against last month's pace, the last two full
  weeks, what placed orders still owe and the expenses paid this month.
  """

  use EdenflowersWeb, {:html, gettext_domain: "admin"}

  import EdenflowersWeb.Admin.Components

  alias Edenflowers.Expenses
  alias Edenflowers.Format
  alias Edenflowers.Orders

  @doc """
  The card's attributes as of `today`. `balances` are `AttentionCard.balance_rows/1`,
  read once for both cards.
  """
  def load(actor, today, balances) do
    summary = &Orders.sales_summary!(&1, &2, actor: actor)
    # Date.shift clamps to the month's last day, so 31.3. compares with 28.2.
    same_day_last_month = Date.shift(today, month: -1)
    last_monday = Date.add(Date.beginning_of_week(today), -7)

    %{
      today: today,
      sales: summary.(Date.beginning_of_month(today), today),
      last_month_to: same_day_last_month,
      last_month: summary.(Date.beginning_of_month(same_day_last_month), same_day_last_month),
      last_month_whole: summary.(Date.beginning_of_month(same_day_last_month), Date.end_of_month(same_day_last_month)),
      last_week: summary.(last_monday, Date.add(last_monday, 6)),
      week_before: summary.(Date.add(last_monday, -7), Date.add(last_monday, -1)),
      owed:
        balances
        |> Enum.filter(&(&1.kind == :order and Decimal.positive?(&1.amount)))
        |> Enum.reduce(Decimal.new(0), &Decimal.add(&1.amount, &2)),
      expenses: Expenses.expenses_paid_totals!(Date.beginning_of_month(today), today, actor: actor)
    }
  end

  attr :sales, :map, required: true, doc: "this month to today, from `sales_summary`"
  attr :last_month, :map, required: true, doc: "last month to `last_month_to`"
  attr :last_month_whole, :map, required: true, doc: "all of last month, for the chart"
  attr :last_month_to, Date, required: true
  attr :today, Date, required: true
  attr :owed, :any, required: true, doc: "what placed orders still owe, overdue or not"
  attr :expenses, :list, required: true, doc: "this month's paid expenses to today, from `paid_totals`"
  attr :last_week, :map, required: true, doc: "last Monday to Sunday"
  attr :week_before, :map, required: true, doc: "the Monday to Sunday before `last_week`"
  attr :locale, :any, required: true

  def card(assigns) do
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

      <%!-- Full Monday-to-Sunday weeks, for the Monday check of orders per week. --%>
      <dl
        id="weeks"
        class="border-base-content/12 text-base-content/75 grid-cols-[minmax(0,1fr)_auto_auto] mt-4 grid gap-x-4 gap-y-1 border-t pt-3 text-sm"
      >
        <dt>{~t"Last week"}</dt>
        <dd id="revenue-last-week" class="text-base-content text-right font-semibold tabular-nums">
          {Format.currency(@last_week.revenue, @locale)}
        </dd>
        <dd id="sales-last-week" class="text-base-content text-right tabular-nums">{@last_week.order_count}</dd>
        <dt>{~t"Week before"}</dt>
        <dd id="revenue-week-before" class="text-right tabular-nums">{Format.currency(@week_before.revenue, @locale)}</dd>
        <dd id="sales-week-before" class="text-right tabular-nums">{@week_before.order_count}</dd>
      </dl>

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
end
