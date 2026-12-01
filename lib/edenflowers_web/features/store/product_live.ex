defmodule EdenflowersWeb.Store.ProductLive do
  @moduledoc """
  Public product page for choosing a size and adding it to the cart or starting a subscription.

  A link can start the page on a choice: `?every=1|2|4` for a subscription every so many
  weeks (Small, unless `size` says otherwise) and `?size=small|medium|large` for a size.
  `?subscribe=1`, every four weeks, is kept for links shared before `every` existed.
  """

  use EdenflowersWeb, :live_view

  alias Edenflowers.Events
  alias Edenflowers.Orders
  alias Edenflowers.Orders.LineItem.Changes.KeepSubscriptionAlone
  alias Edenflowers.Orders.Subscription
  alias EdenflowersWeb.Checkout.Fields
  alias EdenflowersWeb.FaqComponents
  alias EdenflowersWeb.Hooks.HandleLineItemChanged

  alias Edenflowers.Catalog
  alias Edenflowers.Catalog.BowColour
  alias Edenflowers.Catalog.ProductType
  alias Edenflowers.Fulfillment
  alias Edenflowers.Translations
  alias EdenflowersWeb.Analytics

  on_mount {EdenflowersWeb.Auth.LiveUserAuth, :live_user_optional}

  @impl true
  def mount(%{"slug" => slug} = params, _session, socket) do
    case get_product!(slug, socket.assigns.current_user) do
      %{product_variants: []} -> {:ok, push_navigate(socket, to: ~q"/#{language}/store")}
      # Only a draft may have none, such as a business's own bouquet an admin opens.
      %{photo_slugs: []} -> {:ok, push_navigate(socket, to: ~q"/#{language}/store")}
      product -> mount_product(product, params, socket)
    end
  end

  defp mount_product(product, params, socket) do
    if connected?(socket),
      do: Events.subscribe(Events.product_variant_changed(product.id))

    product_variants = product.product_variants
    product_category = Translations.translate(product.product_category)
    # Keep the English product name for analytics so add-to-cart events for the
    # same product are grouped together across storefront languages.
    english_name = product.name
    product = Translations.translate(product)

    # A link that picks a size or a subscription, like the home page's subscription button or
    # a link Jennie shares, starts on its pick rather than on what's already in the cart.
    cart_line = if linked_choice?(params), do: nil, else: cart_line(socket.assigns.order, product.id)

    subscribe? = initial_subscribe?(params, product, cart_line)
    selected_variant = initial_variant(params, subscribe?, product_variants, cart_line)

    {:ok,
     socket
     |> assign(product: product, english_name: english_name)
     |> assign(gallery: product.photo_slugs -- product.hidden_photo_slugs)
     |> assign(
       page_title: product.name,
       alternates: alternates("/#{language}/product/#{product.slug}"),
       page_description: product.description,
       og_image: image_url(product.main_photo_slug, 1200, 630),
       json_ld: json_ld(product, product_variants)
     )
     |> assign(product_category: product_category)
     |> assign(product_variants: product_variants)
     |> assign(selected_variant: selected_variant)
     |> assign(bow_colour: initial_bow_colour(product.bow_colours, cart_line && cart_line.bow_colour))
     |> assign(photo_slug: selected_variant.photo_slug)
     |> assign(subscribe?: subscribe?)
     |> assign(interval_weeks: to_string(linked_interval(params) || (cart_line && cart_line.interval_weeks) || 4))
     |> assign(has_subscription?: has_subscription?(socket.assigns.current_user))
     |> assign(free_dist_km: product.free_delivery && Fulfillment.free_dist_km())}
  end

  defp linked_choice?(params), do: Enum.any?(["size", "subscribe", "every"], &Map.has_key?(params, &1))

  defp linked_interval(%{"every" => every}), do: Enum.find(Subscription.intervals(), &(to_string(&1) == every))
  defp linked_interval(_params), do: nil

  # A linked size that's sold out or missing falls back to the default.
  defp initial_variant(%{"size" => size}, subscribe?, product_variants, nil) do
    variants = selectable_variants(product_variants)
    Enum.find(variants, &(to_string(&1.size) == size)) || default_variant(subscribe?, variants)
  end

  defp initial_variant(_params, subscribe?, product_variants, nil),
    do: default_variant(subscribe?, selectable_variants(product_variants))

  defp initial_variant(params, subscribe?, product_variants, cart_line) do
    Enum.find(product_variants, &(&1.id == cart_line.product_variant_id)) ||
      initial_variant(params, subscribe?, product_variants, nil)
  end

  defp initial_subscribe?(%{"subscribe" => "1"}, product, _cart_line), do: product.subscribable
  defp initial_subscribe?(%{"every" => _every}, product, _cart_line), do: product.subscribable
  defp initial_subscribe?(_params, _product, nil), do: false
  defp initial_subscribe?(_params, _product, cart_line), do: cart_line.interval_weeks != nil

  # Reuse the cart line's bow colour when it is still offered; otherwise select
  # the first available colour so adding the product always submits a choice.
  defp initial_bow_colour([], _chosen), do: nil

  defp initial_bow_colour(colours, chosen), do: if(chosen in colours, do: chosen, else: hd(colours))

  # An unknown colour keeps the current one; add_to_cart refuses an unoffered one.
  defp bow_colour_param(nil, current), do: current

  defp bow_colour_param(value, current) do
    case BowColour.match(value) do
      {:ok, colour} -> colour
      :error -> current
    end
  end

  @impl true
  def render(assigns) do
    %{order: order, product: product, subscribe?: subscribe?} = assigns
    lines = Enum.reject(cart_lines(order), & &1.is_card)
    replaces_cart? = KeepSubscriptionAlone.replaces?(cart_lines(order), product.id, subscribe?)

    assigns =
      assign(assigns,
        in_cart?: in_cart?(assigns),
        replaces_cart?: replaces_cart?,
        cart_note: replaces_cart? && replace_note(lines),
        pictured_caption: pictured_caption(product, assigns.photo_slug, assigns.selected_variant),
        blocked?: lines != [] and not replaces_cart? and (subscribe? or Enum.any?(lines, & &1.interval_weeks))
      )

    ~H"""
    <Layouts.app
      current_user={@current_user}
      order={@order}
      flash={@flash}
      current_path={@current_path}
      notice_bar={@notice_bar}
      alternates={@alternates}
    >
      <.container>
        <div class="grid gap-10 md:grid-cols-[minmax(0,480px)_1fr] md:grid-rows-[auto_1fr] md:items-start md:gap-x-16 md:gap-y-8">
          <header class="md:col-start-2 md:row-start-1 md:max-w-prose">
            <.link
              navigate={~q"/#{language}/store/#{@product_category.slug}"}
              class="eyebrow text-base-content/70 link-underline-hover touch-target mb-5 inline-block w-fit"
            >
              {@product_category.name}
            </.link>
            <h1 id="product-details-heading" data-testid="product-name" class="page-title mb-3">
              {@product.name}
            </h1>
            <p data-testid="product-price" class="font-serif text-base-content text-2xl">
              {Edenflowers.Format.storefront_price(@selected_variant.price, Edenflowers.Format.locale())}
              <span :if={@subscribe?} class="text-base-content/70 text-lg" data-testid="per-delivery">
                {~t"per delivery"}
              </span>
            </p>
          </header>

          <div class="md:col-start-1 md:row-span-2 md:row-start-1">
            <figure>
              <div class="morph-photo bg-cream aspect-square relative overflow-hidden md:aspect-[4/5]">
                <.image
                  data-testid="product-image"
                  src={@photo_slug}
                  alt={photo_alt(@product, @photo_slug)}
                  width={1000}
                  height={1250}
                  sources={[%{media: "(max-width: 767px)", width: 1000, height: 1000}]}
                  sizes="(min-width: 768px) 480px, 100vw"
                  priority
                  class="h-full w-full object-cover"
                />
                <span
                  :if={@free_dist_km}
                  class="bg-base-100/90 text-base-content absolute top-3 left-3 px-2.5 py-1 text-xs"
                  data-testid="free-delivery-tag"
                >
                  {~t"Free delivery"}
                </span>
              </div>
              <figcaption
                :if={@pictured_caption}
                class="text-base-content/80 font-serif mt-2 text-lg italic"
                data-testid="pictured-size"
              >
                {@pictured_caption}
              </figcaption>
            </figure>
            <%!-- Eight columns whatever the count, so eight photos still fit one row on a phone. --%>
            <ul
              :if={length(@gallery) > 1}
              aria-label={~t"Photos"}
              class="mt-2 grid grid-cols-8 gap-2"
              data-testid="product-photos"
            >
              <li :for={{slug, index} <- Enum.with_index(@gallery, 1)}>
                <button
                  type="button"
                  phx-click="show_photo"
                  phx-value-slug={slug}
                  aria-pressed={to_string(slug == @photo_slug)}
                  class={["bg-cream aspect-square outline-primary relative block w-full overflow-hidden outline-offset-2 focus-visible:outline-2 md:aspect-[4/5]", slug == @photo_slug && "outline-base-content outline-1", slug != @photo_slug && "opacity-70 hover:opacity-100"]}
                >
                  <span class="sr-only">{~t"Photo #{index}"}</span>
                  <.image
                    src={slug}
                    alt=""
                    width={120}
                    height={150}
                    sources={[%{media: "(max-width: 767px)", width: 120, height: 120}]}
                    class="absolute inset-0 h-full w-full object-cover"
                  />
                </button>
              </li>
            </ul>
          </div>

          <div class="flex flex-col gap-8 md:col-start-2 md:row-start-2 md:max-w-prose">
            <p data-testid="product-description" class="text-base-content text-lg leading-relaxed">
              {@product.description}
            </p>

            <p
              :if={@free_dist_km}
              data-testid="product-free-delivery"
              class="text-base-content/80 flex items-center gap-2"
            >
              <.icon name="hero-truck" class="h-5 w-5" />
              {~t"The first #{km = @free_dist_km} km of delivery from Minimossen are free"}
            </p>

            <.form
              id="product-form"
              for={%{}}
              phx-submit="submit"
              phx-change="change"
              class="flex flex-col gap-6"
              data-testid="product-form"
            >
              <fieldset :if={not one_size?(@product_variants)} class="flex flex-col gap-3">
                <legend class="eyebrow text-base-content/70 mb-1">{~t"Size"}</legend>
                <input type="hidden" name="product_variant_id" value="" />
                <div
                  :if={@product_category.product_type == :flowers}
                  class="grid max-w-sm grid-cols-3 gap-3"
                >
                  <label
                    :for={variant <- @product_variants}
                    class="size-card"
                    data-active={(@selected_variant.id == variant.id && "true") || nil}
                  >
                    <input
                      type="radio"
                      name="product_variant_id"
                      value={variant.id}
                      checked={@selected_variant.id == variant.id}
                      disabled={sold_out?(variant)}
                      class="sr-only"
                      data-testid={"variant-option-#{variant.size}"}
                    />
                    <span class="flex h-11 items-end">
                      <.flower
                        name={bouquet_drawing(variant.size)}
                        spin={false}
                        class={["text-primary", bouquet_drawing_size(variant.size)]}
                      />
                    </span>
                    <span class="font-serif text-xl leading-tight">{variant_size_label(variant.size)}</span>
                    <span class="text-base-content/80 font-serif text-lg leading-tight">
                      <%= if sold_out?(variant) do %>
                        {~t"Sold out"}
                      <% else %>
                        {Edenflowers.Format.storefront_price(variant.price, Edenflowers.Format.locale())}
                      <% end %>
                    </span>
                  </label>
                </div>
                <div :if={@product_category.product_type != :flowers} class="flex flex-wrap gap-x-6 gap-y-2">
                  <label
                    :for={variant <- @product_variants}
                    class="size-option touch-target"
                    data-active={(@selected_variant.id == variant.id && "true") || nil}
                  >
                    <input
                      type="radio"
                      name="product_variant_id"
                      value={variant.id}
                      checked={@selected_variant.id == variant.id}
                      disabled={sold_out?(variant)}
                      class="sr-only"
                      data-testid={"variant-option-#{variant.size}"}
                    />
                    <span class="size-option__label font-serif text-xl">
                      {variant_size_label(variant.size)}
                    </span>
                    <span class="size-option__price text-base-content font-serif ml-2 text-lg">
                      <%= if sold_out?(variant) do %>
                        {~t"Sold out"}
                      <% else %>
                        {Edenflowers.Format.storefront_price(variant.price, Edenflowers.Format.locale())}
                      <% end %>
                    </span>
                  </label>
                </div>
              </fieldset>

              <p
                :if={details(@product_category, @selected_variant)}
                class="text-base-content/80 font-serif -mt-4 text-lg italic"
                data-testid="variant-dimensions"
              >
                {details(@product_category, @selected_variant)}
              </p>

              <fieldset
                :if={@product.bow_colours != []}
                class="flex flex-col gap-3"
                data-testid="bow-colour-options"
              >
                <legend class="eyebrow text-base-content/70 mb-1">{~t"Bow colour"}</legend>
                <div class="flex flex-wrap gap-x-6 gap-y-2">
                  <label
                    :for={colour <- @product.bow_colours}
                    class="size-option touch-target"
                    data-active={(colour == @bow_colour && "true") || nil}
                  >
                    <input
                      type="radio"
                      name="bow_colour"
                      value={colour}
                      checked={colour == @bow_colour}
                      class="sr-only"
                      data-testid={"bow-colour-option-#{colour}"}
                    />
                    <span class="size-option__label font-serif text-xl">{BowColour.label(colour)}</span>
                  </label>
                </div>
              </fieldset>

              <fieldset :if={@product.subscribable} class="flex flex-col gap-3">
                <legend class="eyebrow text-base-content/70 mb-1">{~t"How to buy"}</legend>
                <div class="grid max-w-sm grid-cols-2 gap-3">
                  <label class="size-card" data-active={(not @subscribe? && "true") || nil}>
                    <input
                      type="radio"
                      name="subscribe"
                      value="false"
                      checked={not @subscribe?}
                      class="sr-only"
                      data-testid="buy-once-option"
                    />
                    <span class="font-serif text-xl leading-tight">{~t"Buy once"}</span>
                    <span class="text-base-content/80 font-serif text-lg leading-tight">
                      {Edenflowers.Format.storefront_price(@selected_variant.price, Edenflowers.Format.locale())}
                    </span>
                  </label>
                  <label class="size-card" data-active={(@subscribe? && "true") || nil}>
                    <input
                      type="radio"
                      name="subscribe"
                      value="true"
                      checked={@subscribe?}
                      class="sr-only"
                      data-testid="subscribe-option"
                    />
                    <span class="font-serif text-xl leading-tight">{~t"Subscription"}</span>
                    <span class="text-base-content/80 font-serif text-lg leading-tight">
                      {Edenflowers.Format.storefront_price(@selected_variant.price, Edenflowers.Format.locale())}
                      {~t"per delivery"}
                    </span>
                  </label>
                </div>
              </fieldset>

              <fieldset
                :if={@product.subscribable and @subscribe?}
                class="flex flex-col gap-3"
                data-testid="interval-options"
              >
                <legend class="eyebrow text-base-content/70 mb-1">{~t"How often"}</legend>
                <div class="flex flex-wrap gap-x-6 gap-y-2">
                  <label
                    :for={weeks <- Subscription.intervals()}
                    class="size-option touch-target"
                    data-active={(to_string(weeks) == @interval_weeks && "true") || nil}
                  >
                    <input
                      type="radio"
                      name="interval_weeks"
                      value={weeks}
                      checked={to_string(weeks) == @interval_weeks}
                      class="sr-only"
                      data-testid={"interval-option-#{weeks}"}
                    />
                    <span class="size-option__label font-serif text-xl">{Fields.interval_label(weeks)}</span>
                  </label>
                </div>
                <div class="text-base-content/75 flex flex-col gap-1 text-base" data-testid="subscription-explainer">
                  <p>{~t"Pause or cancel anytime."}</p>
                  <p :if={@has_subscription?} data-testid="already-subscribed">
                    {~t"You already have a subscription."}
                    <.link navigate={~p"/account"} class="link-underline-hover text-base-content">
                      {~t"Manage it from your account."}
                    </.link>
                  </p>
                </div>
              </fieldset>

              <%= cond do %>
                <% @in_cart? -> %>
                  <.button
                    type="button"
                    variant="primary"
                    size="lg"
                    phx-click={JS.exec("phx-show", to: "#cart-drawer")}
                    data-testid="add-to-cart-button"
                    class="w-full"
                  >
                    {~t"Show cart"}
                  </.button>
                <% @blocked? -> %>
                  <p class="text-base-content/75 text-base" data-testid="blocked-note">
                    {~t"A subscription is checked out on its own. Empty your cart to add this."}
                  </p>
                  <.button
                    type="button"
                    variant="secondary"
                    size="lg"
                    phx-click={JS.exec("phx-show", to: "#cart-drawer")}
                    data-testid="add-to-cart-button"
                    class="w-full"
                  >
                    {~t"View cart"}
                  </.button>
                <% true -> %>
                  <p :if={@cart_note} class="text-base-content/75 text-base" data-testid="replaces-cart-note">
                    {@cart_note}
                  </p>
                  <p
                    :if={@product.waiting_until && not sold_out?(@selected_variant)}
                    class="text-base-content/80 text-base"
                    data-testid="available-from"
                  >
                    {Edenflowers.Format.available_from(@product.first_open_day)}
                  </p>
                  <.button
                    :if={sold_out?(@selected_variant)}
                    type="button"
                    variant="primary"
                    size="lg"
                    disabled
                    data-testid="add-to-cart-button"
                    class="w-full"
                  >
                    {~t"Sold out"}
                  </.button>
                  <.button
                    :if={not sold_out?(@selected_variant)}
                    type="submit"
                    variant="primary"
                    size="lg"
                    data-testid="add-to-cart-button"
                    class="w-full"
                  >
                    {if @replaces_cart?, do: ~t"Update cart", else: ~t"Add to cart"}
                  </.button>
              <% end %>
            </.form>

            <p class="text-base-content/75 text-base">
              {~t"Have a question?"}
              <.link navigate={~q"/#{language}/faq"} class="link-underline-hover whitespace-nowrap">
                {~t"See the FAQ"}
              </.link>
            </p>
          </div>
        </div>

        <section
          :if={@product.subscribable and @subscribe?}
          aria-labelledby="subscription-faq-heading"
          class="mt-20 max-w-3xl md:mt-28"
          data-testid="subscription-faq"
        >
          <h2 id="subscription-faq-heading" class="section-title mb-6">
            {~t"How subscriptions work"}
          </h2>
          <FaqComponents.faq_item
            :for={{{question, answer}, index} <- Enum.with_index(FaqComponents.subscription_questions())}
            id={"subscription-question-#{index}"}
            question={question}
            variant="product"
          >
            <p>{answer}</p>
          </FaqComponents.faq_item>
        </section>
      </.container>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("change", params, socket) do
    variant =
      Enum.find(socket.assigns.product_variants, &(&1.id == params["product_variant_id"])) ||
        socket.assigns.selected_variant

    # Toggling a subscription also sends the size, which mustn't undo a thumbnail pick.
    photo_slug =
      if variant.id == socket.assigns.selected_variant.id, do: socket.assigns.photo_slug, else: variant.photo_slug

    {:noreply,
     assign(socket,
       selected_variant: variant,
       photo_slug: photo_slug,
       bow_colour: bow_colour_param(params["bow_colour"], socket.assigns.bow_colour),
       subscribe?: params["subscribe"] == "true",
       interval_weeks: params["interval_weeks"] || socket.assigns.interval_weeks
     )}
  end

  def handle_event("show_photo", %{"slug" => slug}, socket) do
    if slug in socket.assigns.gallery,
      do: {:noreply, assign(socket, photo_slug: slug)},
      else: {:noreply, socket}
  end

  def handle_event("submit", _params, socket) do
    subscription = if socket.assigns.subscribe?, do: %{interval_weeks: socket.assigns.interval_weeks}, else: %{}

    choice =
      if socket.assigns.bow_colour,
        do: Map.put(subscription, :bow_colour, socket.assigns.bow_colour),
        else: subscription

    socket = open_cart(socket)

    case Orders.add_line_item(socket.assigns.order.id, socket.assigns.selected_variant.id, 1, choice) do
      {:ok, _line_item} ->
        {:noreply,
         socket
         |> push_event("js-exec", %{to: "#cart-drawer", attr: "phx-show"})
         |> Analytics.track("Add to cart", %{
           product: socket.assigns.english_name,
           size: socket.assigns.selected_variant.size,
           subscription: socket.assigns.subscribe?
         })}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, add_error_message(error))}
    end
  end

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{topic: topic}, socket) do
    if topic == Events.topic(Events.product_variant_changed(socket.assigns.product.id)) do
      {:ok, product} = Catalog.get_product_by_id(socket.assigns.product.id, actor: socket.assigns.current_user)

      case product.product_variants do
        [] ->
          {:noreply, push_navigate(socket, to: ~q"/#{language}/store")}

        variants ->
          selected_variant =
            Enum.find(variants, &(&1.id == socket.assigns.selected_variant.id)) ||
              default_variant(socket.assigns.subscribe?, selectable_variants(variants))

          photo_slug =
            if selected_variant.id == socket.assigns.selected_variant.id,
              do: socket.assigns.photo_slug,
              else: selected_variant.photo_slug

          {:noreply,
           assign(socket,
             product_variants: variants,
             selected_variant: selected_variant,
             bow_colour: initial_bow_colour(product.bow_colours, socket.assigns.bow_colour),
             photo_slug: photo_slug
           )}
      end
    else
      {:noreply, socket}
    end
  end

  defp get_product!(slug, actor) do
    case Catalog.get_product_by_slug(slug, actor: actor) do
      {:ok, product} -> product
      {:error, _} -> raise Ash.Error.Query.NotFound, resource: Edenflowers.Catalog.Product
    end
  end

  defp photo_alt(product, photo_slug) do
    case product.pictured_sizes[photo_slug] do
      nil -> product.name
      size -> "#{product.name} #{variant_size_label(size)}"
    end
  end

  # Names the size the photo shows, when that's known and isn't the chosen size.
  defp pictured_caption(product, photo_slug, selected_variant) do
    pictured_size = product.pictured_sizes[photo_slug]

    if pictured_size && pictured_size != selected_variant.size do
      gettext_comment("Over the product photo when it shows another size. %{size} is Small, Medium or Large.")
      ~t"Pictured: #{size = variant_size_label(pictured_size)}"
    end
  end

  defp sold_out?(variant), do: variant.stock_quantity == 0

  defp details(category, variant), do: ProductType.describe(category.product_type, variant)

  defp bouquet_drawing(:small), do: "flower-bouquet-small"
  defp bouquet_drawing(:medium), do: "flower-bouquet-medium"
  defp bouquet_drawing(:large), do: "flower-bouquet-large"

  # The drawings grow with the size, so the difference shows before the labels are read.
  defp bouquet_drawing_size(:small), do: "h-9 w-9"
  defp bouquet_drawing_size(:medium), do: "h-10 w-10"
  defp bouquet_drawing_size(:large), do: "h-11 w-11"

  # Sold-out sizes can't be picked, unless every size is sold out.
  defp selectable_variants(variants) do
    case Enum.reject(variants, &sold_out?/1) do
      [] -> variants
      in_stock -> in_stock
    end
  end

  defp default_variant(true = _subscribe?, variants),
    do: Enum.find(variants, &(&1.size == :small)) || middle_variant(variants)

  defp default_variant(false = _subscribe?, variants), do: middle_variant(variants)

  defp middle_variant([first, _second]), do: first
  defp middle_variant(variants), do: Enum.at(variants, div(length(variants), 2))

  # One Offer per size rather than an AggregateOffer: Google's merchant listings
  # (price and stock in Shopping results) only read plain Offers.
  defp json_ld(product, variants) do
    %{
      "@context" => "https://schema.org",
      "@type" => "Product",
      "name" => product.name,
      "description" => product.description,
      "image" => image_url(product.main_photo_slug, 1200, 1200),
      "offers" =>
        for variant <- variants do
          %{
            "@type" => "Offer",
            "price" => Decimal.to_string(variant.price, :normal),
            "priceCurrency" => "EUR"
          }
          |> Map.merge(availability(product, variant))
        end
    }
  end

  defp availability(product, variant) do
    cond do
      sold_out?(variant) ->
        %{"availability" => "https://schema.org/OutOfStock"}

      product.waiting_until ->
        %{
          "availability" => "https://schema.org/PreOrder",
          "availabilityStarts" => Date.to_iso8601(product.first_open_day)
        }

      true ->
        %{"availability" => "https://schema.org/InStock"}
    end
  end

  # A single size-less variant has nothing to choose; the header shows its price.
  defp one_size?([%{size: nil}]), do: true
  defp one_size?(_variants), do: false

  # A browser's cart is opened on its first add, not when it arrives.
  defp open_cart(%{assigns: %{order: nil}} = socket) do
    %{visitor_id: visitor_id, current_user: actor} = socket.assigns
    Orders.create_for_checkout!(%{visitor_id: visitor_id}, actor: actor)
    order = Orders.get_storefront_cart!(visitor_id, actor: actor)
    if connected?(socket), do: HandleLineItemChanged.subscribe(order)
    assign(socket, :order, order)
  end

  defp open_cart(socket), do: socket

  defp cart_lines(nil), do: []
  defp cart_lines(order), do: order.line_items

  defp cart_line(order, product_id),
    do: Enum.find(cart_lines(order), &(not &1.is_card and &1.product_id == product_id))

  defp in_cart?(%{order: order, product: product, selected_variant: variant, bow_colour: bow_colour} = assigns) do
    interval = if assigns.subscribe?, do: String.to_integer(assigns.interval_weeks)

    case Enum.reject(cart_lines(order), & &1.is_card) do
      [%{product_id: product_id, product_variant_id: variant_id, quantity: 1, interval_weeks: ^interval} = line] ->
        product_id == product.id and variant_id == variant.id and line.bow_colour == bow_colour

      _ ->
        false
    end
  end

  # Swapping a single bouquet is plain from the "Update cart" button; replacing
  # several is spelled out so nothing goes silently.
  defp replace_note([%{quantity: 1}]), do: nil

  defp replace_note(lines) do
    count = Enum.sum_by(lines, & &1.quantity)
    amount = Enum.reduce(lines, Decimal.new(0), &Decimal.add(&2, &1.subtotal))

    ~t"Replaces the #{count = count} bouquets (#{amount = Edenflowers.Format.currency(amount, Edenflowers.Format.locale())}) in your cart."
  end

  defp has_subscription?(nil), do: false

  defp has_subscription?(user), do: Orders.list_my_running_subscriptions!(actor: user) != []

  # The cart's rules say why in their own message, already translated.
  defp add_error_message(%Ash.Error.Invalid{errors: [%{message: message} | _]}) when is_binary(message), do: message
  defp add_error_message(_error), do: ~t"This couldn't be added to your cart."
end
