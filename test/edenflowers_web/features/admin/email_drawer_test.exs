defmodule EdenflowersWeb.Admin.EmailDrawerTest do
  # Issuing an invoice holds the number series lock until the test ends.
  use Edenflowers.DataCase, async: true, group: :invoice_numbers

  import Generator

  alias Edenflowers.Courses.CourseRegistration
  alias Edenflowers.Orders.Order
  alias Edenflowers.Orders.Order.Calculations.AdminMenuActions
  alias Edenflowers.Payments
  alias Edenflowers.Payments.CreditNote
  alias Edenflowers.Payments.Invoice
  alias EdenflowersWeb.Admin.DrawerPreview
  alias EdenflowersWeb.Admin.EmailDrawer

  # A new hand-sent email that misses a part fails here, not in Jennie's drawer.
  test "every hand-sent email has a sending action, drawer labels, flash wording and a preview" do
    records = records()

    for {{type, kind}, email} <- EmailDrawer.emails() do
      record = Map.fetch!(records, type)
      name = "#{inspect(type)} #{kind}"

      assert %{type: :update} = Ash.Resource.Info.action(type, email.action), "#{name} has no update action"
      assert is_binary(email.sent) and is_binary(email.failed), "#{name} has no flash wording"

      text = EmailDrawer.text(kind, record, "en")
      assert is_binary(text.title) and is_binary(text.submit_label), "#{name} has no drawer labels"
      assert text.to, "#{name} has no recipient"

      assert DrawerPreview.build(kind, record, nil), "#{name} has no preview"
    end
  end

  test "the order menu can offer every order email in the drawer" do
    flags = Map.new(AdminMenuActions.load(nil, [], %{}), &{&1, true})

    orders = [
      %{flags | cancelled?: false, gift_voucher_sale?: true},
      %{flags | cancelled?: false, gift_voucher_sale?: false},
      %{flags | receipt_available?: false}
    ]

    offered = orders |> AdminMenuActions.calculate([], %{}) |> List.flatten() |> MapSet.new()
    order_emails = for {{Order, kind}, _email} <- EmailDrawer.emails(), into: MapSet.new(), do: kind

    assert MapSet.subset?(order_emails, offered),
           "the order menu never offers #{inspect(MapSet.difference(order_emails, offered))}"
  end

  defp records do
    admin = generate(admin_user())

    {:ok, draft} =
      Payments.create_invoice(
        %{
          buyer_name: "Emma Buyer",
          buyer_email: "emma@example.com",
          supply_date: ~D[2026-11-02],
          locale: "en-GB",
          lines: [%{description: "Wedding booking advance", quantity: "1", unit_price: "300", vat_rate: "25.5"}]
        },
        actor: admin
      )

    {:ok, invoice} = Payments.issue_invoice(draft, actor: admin)
    {:ok, credit_note} = Payments.cancel_invoice(%{invoice_id: invoice.id}, actor: admin)

    %{
      Order => placed_order(paid: true),
      CourseRegistration =>
        generate(course_registration(status: :confirmed, seats: 1))
        |> Ash.load!(:payment_link_open?, authorize?: false),
      Invoice => Ash.load!(invoice, :overdue?, authorize?: false),
      CreditNote => Ash.load!(credit_note, :invoice, authorize?: false)
    }
  end
end
