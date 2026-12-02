defmodule EdenflowersWeb.Admin.EmailDrawer do
  @moduledoc """
  Manages the state for `EdenflowersWeb.Admin.Drawers.email_drawer`, shared by
  order, course and invoice pages. Each email Jennie sends by hand is one entry in
  `emails/0`: its sending action, the drawer's labels and the flash after sending.

  Failed sends preserve Jennie's edits and show address validation errors beside
  the field. Detailed send failures are logged here rather than shown to the admin.
  """

  use GettextSigils, backend: EdenflowersWeb.Gettext, sigils: [domain: "admin"]

  require Logger

  import Phoenix.Component, only: [assign: 2, assign: 3, to_form: 1]
  import Phoenix.LiveView, only: [clear_flash: 2, push_event: 3, put_flash: 3]

  alias Edenflowers.Courses.CourseRegistration
  alias Edenflowers.Format
  alias Edenflowers.Orders.Order
  alias Edenflowers.Payments.CreditNote
  alias Edenflowers.Payments.Invoice
  alias EdenflowersWeb.Admin.DrawerPreview
  alias EdenflowersWeb.Admin.Drawers

  @doc """
  Opens the drawer for `kind`, previewing the email as it would go now.
  `assigns` is for what else the page tracks about it, like which booking.
  """
  def open(socket, kind, record, assigns \\ []) do
    kind = String.to_existing_atom(kind)

    form =
      record
      |> AshPhoenix.Form.for_update(email(record, kind).action,
        as: "email",
        actor: socket.assigns.current_user,
        transform_params: &Drawers.keep_email_edits/3
      )
      |> to_form()

    socket
    |> assign(assigns)
    |> assign(email_kind: kind, email_form: form)
    |> assign(:preview, DrawerPreview.build(kind, record, form))
    |> push_event("js-exec", %{to: "#email-drawer", attr: "phx-show"})
  end

  @doc "Closes the drawer, forgetting its form and preview."
  def close(socket, assigns \\ []) do
    socket
    |> assign(assigns)
    |> assign(email_form: nil, email_kind: nil, preview: nil)
    |> push_event("js-exec", %{to: "#email-drawer", attr: "phx-hide"})
  end

  @doc "Validates the email edits, keeping the template preview from when the drawer opened."
  def validate(socket, params),
    do: assign(socket, :email_form, AshPhoenix.Form.validate(socket.assigns.email_form, params))

  @doc """
  Sends the email and says how it went: `{:ok, socket}` once it went, for the
  page to close the drawer, or `{:error, socket}` with the drawer still open as
  Jennie filled it in.
  """
  def submit(socket, params) do
    %{email_form: form, email_kind: kind} = socket.assigns
    email = email(form.source.data, kind)

    case AshPhoenix.Form.submit(form, params: params) do
      # Clear any error flash from an earlier failed attempt after a successful send.
      {:ok, _record} ->
        {:ok, socket |> clear_flash(:error) |> put_flash(:success, email.sent)}

      {:error, form} ->
        Logger.warning("#{kind} email not sent: #{inspect(AshPhoenix.Form.raw_errors(form))}")
        {:error, socket |> assign(email_form: form) |> put_flash(:error, email.failed)}
    end
  end

  @doc "The drawer's heading, button and recipient for `kind`."
  def text(nil, _record, _locale), do: %{}
  def text(_kind, nil, _locale), do: %{}

  def text(kind, record, locale) do
    email = email(record, kind)
    last_sent_at = email.last_sent.(record)

    %{
      title: email.title,
      submit_label: if(is_function(email.submit_label), do: email.submit_label.(record), else: email.submit_label),
      to: email.to.(record),
      last_sent: last_sent_at && Format.datetime(last_sent_at, locale)
    }
  end

  defp email(record, kind), do: Map.fetch!(emails(), {record.__struct__, kind})

  @doc """
  Every email Jennie sends by hand from a drawer, by record type and kind: the
  action that sends it, the drawer's heading and button, who it goes to, when
  it last went, and the flash once it went or didn't.
  """
  def emails do
    order_failed = ~t"Could not send the email. Try again in a moment."

    %{
      {Order, :order_details} => %{
        action: :send_order_details_email,
        title: ~t"Email order details",
        submit_label: ~t"Send order details",
        to: & &1.customer_email,
        last_sent: & &1.order_details_emailed_at,
        sent: ~t"Order details sent.",
        failed: order_failed
      },
      {Order, :receipt} => %{
        action: :email_receipt,
        title: ~t"Email receipt",
        submit_label: ~t"Send receipt",
        to: & &1.customer_email,
        last_sent: & &1.receipt_emailed_at,
        sent: ~t"Receipt sent.",
        failed: ~t"Could not send the receipt. Try again in a moment."
      },
      {Order, :fulfillment} => %{
        action: :email_fulfillment_confirmation,
        title: ~t"Email confirmation",
        submit_label: ~t"Send confirmation",
        to: & &1.customer_email,
        last_sent: & &1.fulfillment_emailed_at,
        sent: ~t"Confirmation queued.",
        failed: ~t"Could not queue the confirmation."
      },
      {Order, :payment_reminder} => %{
        action: :send_payment_reminder,
        title: ~t"Send payment reminder",
        submit_label: ~t"Send reminder",
        to: & &1.customer_email,
        last_sent: fn _order -> nil end,
        sent: ~t"Payment reminder sent.",
        failed: order_failed
      },
      {Order, :gift_voucher} => %{
        action: :email_gift_voucher,
        title: ~t"Email gift voucher",
        submit_label: ~t"Send gift voucher",
        to: & &1.customer_email,
        last_sent: & &1.receipt_emailed_at,
        sent: ~t"Gift voucher sent.",
        failed: ~t"Could not send the gift voucher. Check the address and try again."
      },
      {CourseRegistration, :confirmation} => %{
        action: :email_receipt,
        title: ~t"Email confirmation",
        submit_label: ~t"Send confirmation",
        to: & &1.email,
        last_sent: & &1.confirmation_emailed_at,
        sent: ~t"Confirmation emailed.",
        failed: ~t"Could not email the confirmation."
      },
      {CourseRegistration, :payment_reminder} => %{
        action: :send_payment_reminder,
        title: ~t"Send payment reminder",
        submit_label: ~t"Send reminder",
        to: & &1.email,
        last_sent: & &1.payment_link_emailed_at,
        sent: ~t"Payment reminder sent.",
        failed: ~t"Could not send the email. Try again in a moment."
      },
      {CourseRegistration, :payment_link} => %{
        action: :email_payment_link,
        title: ~t"Email payment link",
        submit_label: ~t"Send payment link",
        to: & &1.email,
        last_sent: &(&1.payment_link_open? && &1.payment_link_emailed_at),
        sent: ~t"Payment link emailed.",
        failed: ~t"Could not email the payment link."
      },
      {Invoice, :invoice} => %{
        action: :send,
        title: ~t"Email invoice",
        submit_label: &invoice_send_label/1,
        to: & &1.buyer_email,
        last_sent: & &1.sent_at,
        sent: ~t"Invoice emailed.",
        failed: ~t"Could not email the invoice. It remains issued; try sending again."
      },
      {CreditNote, :credit_note} => %{
        action: :send,
        title: ~t"Email credit note",
        submit_label: ~t"Send credit note",
        to: & &1.invoice.buyer_email,
        last_sent: & &1.sent_at,
        sent: ~t"Credit note emailed.",
        failed: ~t"Could not email the credit note. Try again in a moment."
      }
    }
  end

  defp invoice_send_label(%{overdue?: true}), do: ~t"Send reminder"
  defp invoice_send_label(%{sent_at: nil}), do: ~t"Send invoice"
  defp invoice_send_label(_invoice), do: ~t"Resend invoice"
end
