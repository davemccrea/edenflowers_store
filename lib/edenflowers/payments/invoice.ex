defmodule Edenflowers.Payments.Invoice do
  @moduledoc "Standalone editable drafts, numbered and frozen when issued."
  use Ash.Resource,
    domain: Edenflowers.Payments,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub],
    extensions: [AshPaperTrail.Resource]

  alias Edenflowers.Events
  alias Edenflowers.Payments.Changes
  alias Edenflowers.Payments.Validations

  @locales Edenflowers.Locales.all()

  @doc "The number the first shop invoice gets, when there is none yet: Zervant's last number + 1."
  def first_number, do: config()[:first_number]

  @doc "The seller a new invoice freezes and prints: name, business_id, address and iban (`config :edenflowers, :seller`)."
  def seller, do: Application.fetch_env!(:edenflowers, :seller)

  @doc "The yearly late payment interest a new invoice states, as a fraction: 0.08 for 8 %."
  def late_interest_rate, do: Decimal.new(config()[:late_interest_rate])

  @doc "The payment term a new draft starts with, in days: 14 (Payment.overdue_after_days)."
  def default_payment_term_days, do: Edenflowers.Payments.Payment.overdue_after_days()

  defp config, do: Application.fetch_env!(:edenflowers, :invoices)

  @doc """
  Reads the invoice with `id` under a row lock, then loads `load` after
  acquiring the lock. Returns nil if no invoice exists. Call this inside a
  transaction so the lock lasts through the caller's writes.

  Both cancellation and payment recording take this lock and recheck the
  invoice's state. This prevents a concurrent credit note and payment from
  both being accepted for the same invoice.
  """
  def get_locked(id, load) do
    require Ash.Query

    __MODULE__
    |> Ash.Query.filter(id == ^id)
    |> Ash.Query.lock(:for_update)
    |> Ash.read_one!(authorize?: false)
    |> then(&(&1 && Ash.load!(&1, load, authorize?: false)))
  end

  attributes do
    uuid_primary_key :id

    attribute :number, :integer do
      description "The invoice number, from one gapless series shared with credit notes that continues Zervant's."
    end

    attribute :reference_number, :string do
      description "The viitenumero the customer pays with: the number followed by its Finnish 7-3-1 check digit, " <>
                    "as unspaced digits. ReferenceNumber.format/1 groups it for printing."
    end

    attribute :payment_term_days, :integer do
      description "How many days the customer has to pay, counted from the day it is issued. Sets due_date " <>
                    "on issuance, so a draft issued days after it was started still gives the whole term."

      default &__MODULE__.default_payment_term_days/0
      allow_nil? false
      constraints min: 0, max: 365
    end

    attribute :invoice_date, :date do
      description "The invoice date: the day it was issued, in Helsinki. Nil on a draft."
    end

    attribute :due_date, :date do
      description "The payment due date: invoice_date plus payment_term_days. Nil on a draft."
    end

    attribute :amount, :decimal do
      description "Due on this invoice in euros, VAT included: the gross total of its lines, set when it is " <>
                    "issued. 0 on a draft."

      default 0
      constraints min: 0, scale: 2
    end

    attribute :locale, :string do
      description "The document language."
      default "fi"
      allow_nil? false
    end

    attribute :buyer_name, :string do
      description "The customer's name, as it was when invoiced. A business customer's contact person, if any."
    end

    attribute :buyer_email, Edenflowers.Types.Email do
      description "Where it is sent: the customer's email when invoiced. A business customer may have none, " <>
                    "and then it can't be emailed."
    end

    attribute :business_customer, :boolean do
      description "Whether it was addressed to a company, with the company details below."
      allow_nil? false
      default false
    end

    attribute :company_name, :string do
      description "The buying company's name when invoiced. Nil for a consumer."
    end

    attribute :business_id, Edenflowers.Types.BusinessId do
      description "The buying company's Y-tunnus when invoiced. Nil for a consumer."
    end

    attribute :billing_address, :string do
      description "Where the company was billed when invoiced, one line per row. Nil for a consumer."
    end

    attribute :customer_reference, :string do
      description "The company's own reference (viitteenne), such as a PO number, when invoiced. Optional."
    end

    attribute :content, :map do
      description "Everything its PDF prints but the labels, frozen on issuance from its own billed lines, " <>
                    "numeric VAT snapshot, seller/buyer, dates, number, amount and bank details. Every download " <>
                    "and resend uses these immutable formatted string keys."
    end

    attribute :issued_at, :utc_datetime_usec do
      description "When Jennie issued it, which numbered and froze it. Nil on a draft: status, editable? and " <>
                    "issued? all read it."
    end

    attribute :supply_date, :date do
      description "The date of supply the VAT Act asks every invoice to state (AVL 209 e §): when the goods " <>
                    "were delivered or the service done, or for an advance, when it is paid. Issuing needs it."
    end

    attribute :supply_period_start, :date do
      description "The first day of supply when it bills several deliveries, printed as a period ending on " <>
                    "supply_date. Nil for a single date of supply."
    end

    attribute :supply_description, :string do
      description "Optional wording printed in place of the 'Date of supply' label, such as 'Wedding date'."
    end

    attribute :lines, {:array, Edenflowers.Payments.InvoiceLine} do
      description "What it bills. A draft's may be unfinished; issuing needs them complete and freezes them " <>
                    "into financial_snapshot."

      allow_nil? false
      default []
    end

    attribute :financial_snapshot, :map do
      description "Its figures as issued, numbers as strings (InvoiceFinancials.build/1): each line with its " <>
                    "gross, each VAT rate's gross, base and VAT under vat_breakdown, and the totals. The PDF and " <>
                    "the monthly report read these, never the lines again. Nil on a draft."
    end

    attribute :seller_snapshot, :map do
      description "The seller as it was when issued (Invoice.seller/0: name, business_id, address, iban) with " <>
                    "the late_interest_rate stated, so a later change of address or bank doesn't alter an issued " <>
                    "invoice. Nil on a draft."
    end

    attribute :pdf, :binary do
      description "The PDF as issued, rendered once on issuance and kept for the books: every download and " <>
                    "email sends these bytes, so later label or template changes never alter an issued " <>
                    "invoice. Only a resend after a part payment renders a fresh copy asking for the rest. " <>
                    "Not selected by default; load it."

      select_by_default? false
    end

    attribute :sent_at, :utc_datetime do
      description "When it was last emailed to the customer. Nil until it has been: Jennie may make one without " <>
                    "sending it, or its email may have failed."
    end

    timestamps()
  end

  relationships do
    has_many :invoice_orders, Edenflowers.Payments.InvoiceOrder do
      description "Its links to the orders it bills, each with the Balance it billed once issued."
    end

    many_to_many :orders, Edenflowers.Orders.Order do
      description "The orders it bills, if any. Issued and not credited, it covers their Balances and locks " <>
                    "them. None for weddings, bespoke work and private courses."

      through Edenflowers.Payments.InvoiceOrder
      join_relationship :invoice_orders
      source_attribute_on_join_resource :invoice_id
      destination_attribute_on_join_resource :order_id
      sort fulfillment_date: :asc
    end

    has_many :payments, Edenflowers.Payments.Payment do
      description "The bank transfers Jennie recorded as paying it, and any Undo or refund of them."
    end

    has_one :credit_note, Edenflowers.Payments.CreditNote do
      description "The Credit note that cancels it, if Jennie cancelled it."
    end
  end

  calculations do
    calculate :covers_order?, :boolean, expr(not is_nil(issued_at) and not exists(credit_note, true)) do
      description "Whether it counts against its order's Balance: issued and not cancelled by a Credit note."
    end

    calculate :buyer_email_key, :string, expr(string_downcase(buyer_email)) do
      description "The email in lower case, to tell one invoice customer from another whatever case it was typed in."
    end

    calculate :editable?, :boolean, expr(is_nil(issued_at)) do
      description "Whether Jennie can still change or delete it: only a draft. Changes.EditInvoiceDraft refuses " <>
                    "update_draft and destroy_draft otherwise."
    end

    calculate :issued?, :boolean, expr(not is_nil(issued_at)) do
      description "Whether it has been issued: numbered, frozen and no longer a draft, whatever became of it since."
    end

    calculate :status,
              :atom,
              expr(
                cond do
                  is_nil(issued_at) -> :draft
                  exists(credit_note, true) -> :cancelled
                  amount_paid >= amount -> :paid
                  true -> :open
                end
              ) do
      constraints one_of: [:draft, :open, :paid, :cancelled]

      description "Where it stands: :cancelled once a Credit note names it, otherwise :open until its Payments " <>
                    "cover its amount, then :paid. An Undo of one of them can open it again. Only an :open " <>
                    "invoice can take a Payment, and never more than its amount_unpaid."
    end

    # Compute cancellable?, overdue?, payable?, partly_paid?, sendable?, paid?
    # and amount_unpaid in Elixir using loaded values. This avoids repeating the
    # SQL CASE expression for invoice status and its payment total (ADR 0007).
    calculate :cancellable?,
              :boolean,
              fn records, _context ->
                Enum.map(records, &(&1.status == :open and Decimal.equal?(&1.amount_paid, 0)))
              end do
      load [:status, :amount_paid]

      description "Whether Jennie can cancel it with a Credit note: open with nothing paid on it. One with " <>
                    "Payments, even part-paid, can't be, as those Payments would count against no open invoice; " <>
                    "she consults the accountant for corrections. Validations.Cancellable refuses a Credit note otherwise."
    end

    calculate :overdue?,
              :boolean,
              fn records, _context ->
                today = Edenflowers.ShopTime.today()

                Enum.map(records, fn record ->
                  record.status == :open and not is_nil(record.due_date) and
                    Date.compare(record.due_date, today) == :lt
                end)
              end do
      load [:status, :due_date]

      description "Whether it is late: still open after its due date, counted in Helsinki days, so it turns " <>
                    "overdue the day after the due date. A paid or cancelled invoice is never overdue; one " <>
                    "paid only in part still is. Admin flags it, and sending it again makes the email a friendly " <>
                    "reminder. Nothing is sent automatically: Jennie decides whether to nudge."
    end

    calculate :due_date_if_issued, :date, expr(date_add(^arg(:issued_on), payment_term_days, :day)) do
      description "The due_date it gets if issued on issued_on: its whole payment term later. Issuing sets it " <>
                    "from the day of issue, and the editor shows it for today while Jennie sets the term."

      argument :issued_on, :date, allow_nil?: false
    end

    calculate :payable?, :boolean, fn records, _context -> Enum.map(records, &(&1.status == :open)) end do
      load [:status]

      description "Whether it can take a Payment: open, with something left to pay. An Undo also works on a " <>
                    "paid invoice, which reopens it (ledger_open?)."
    end

    calculate :ledger_open?,
              :boolean,
              fn records, _context -> Enum.map(records, &(&1.status in [:open, :paid])) end do
      load [:status]

      description "Whether its Payments can still change: issued and not cancelled by a Credit note. A " <>
                    "receipt also needs it payable?; an Undo works on a paid invoice too, and reopens it."
    end

    calculate :partly_paid?,
              :boolean,
              fn records, _context ->
                Enum.map(records, &(&1.status == :open and Decimal.positive?(&1.amount_paid)))
              end do
      load [:status, :amount_paid]
      description "Whether it is open with some of its amount already paid, so what is left differs from its total."
    end

    calculate :sendable?,
              :boolean,
              fn records, _context -> Enum.map(records, &(&1.status == :open and not is_nil(&1.buyer_email))) end do
      load [:status, :buyer_email]

      description "Whether Jennie can email it, for the first time or again: only while it is open and has an " <>
                    "email. A paid invoice needs no email and a cancelled one has its Credit note instead. " <>
                    "Validations.Sendable refuses :send otherwise."
    end

    calculate :paid?, :boolean, fn records, _context -> Enum.map(records, &(&1.status == :paid)) end do
      load [:status]
      description "Whether its Payments cover its amount."
    end

    calculate :amount_open_at,
              :decimal,
              expr(
                amount -
                  (sum(payments,
                     field: :amount,
                     query: [
                       filter:
                         expr(
                           fragment(
                             "(? AT TIME ZONE 'UTC' AT TIME ZONE ?)::date",
                             paid_at,
                             ^Edenflowers.ShopTime.timezone()
                           ) <=
                             ^arg(:date)
                         )
                     ]
                   ) || 0)
              ) do
      description "What was still to pay on it at the end of a day in euros: its amount less its Payments dated " <>
                    "that day or before in Helsinki, refunds and Undos taken off. Later Payments don't count, so " <>
                    "the monthly report shows what was owed at month end. Ignores Credit notes: open_at leaves " <>
                    "cancelled invoices out."

      argument :date, :date, allow_nil?: false
    end

    calculate :match_rank,
              :integer,
              expr(
                fragment(
                  "least(?, ?, ?, ?)",
                  match_rank(buyer_name, ^arg(:term)),
                  match_rank(company_name, ^arg(:term)),
                  match_rank(buyer_email, ^arg(:term)),
                  match_rank(type(number, :string), ^arg(:term))
                )
              ) do
      description "How closely the admin search term matches what a result row shows (see `match_rank`): " <>
                    "0 exact, 1 at the start of a word, 2 elsewhere, 3 for a match in a field the row " <>
                    "doesn't show. The search sorts by it."

      argument :term, :ci_string, allow_nil?: false
    end

    calculate :matches?,
              :boolean,
              expr(
                contains(buyer_name, ^arg(:term)) or contains(company_name, ^arg(:term)) or
                  contains(buyer_email, ^arg(:term)) or contains(reference_number, ^arg(:term))
              ) do
      description "The admin invoices search, case-insensitive: whether the term appears in the customer's or " <>
                    "company's name, the email, or the reference number. The reference starts with the invoice " <>
                    "number, so searching an invoice number finds it too, as does the reference off a bank statement."

      argument :term, :ci_string, allow_nil?: false
    end

    calculate :buyer, :string, expr(if business_customer, do: company_name, else: buyer_name) do
      description "Who it bills, for lists: the company's name for a business customer, otherwise the customer's."
    end

    calculate :amount_unpaid,
              :decimal,
              fn records, _context -> Enum.map(records, &Decimal.sub(&1.amount, &1.amount_paid)) end do
      load [:amount, :amount_paid]
      description "What is still to pay on it in euros: its amount less its Payments, which can't exceed it."
    end
  end

  aggregates do
    count :order_count, :invoice_orders do
      description "How many orders it bills."
    end

    sum :amount_paid, :payments, :amount do
      description "What has been paid on it in euros: the Payments recorded against it, refunds and Undos " <>
                    "taken off."

      default Decimal.new("0")
    end
  end

  identities do
    identity :unique_number, [:number]
  end

  actions do
    defaults [:read]

    read :admin_list do
      description "The admin Invoices table: every invoice, drafts included, newest first."
      pagination offset?: true, keyset?: true, countable: true, required?: false
      prepare build(sort: [inserted_at: :desc])
    end

    read :search do
      description "Admin search for invoices, drafts included, by customer or company name, email or reference " <>
                    "number, newest first."

      argument :term, :ci_string, allow_nil?: false

      filter expr(matches?(term: ^arg(:term)))

      prepare Edenflowers.Preparations.RankByMatch
      prepare build(sort: [inserted_at: :desc], load: [:buyer, :status, :overdue?])
    end

    read :previous_customers do
      description "Each invoice customer's latest issued invoice, newest first. A customer is one email (any " <>
                    "case) as a private customer, or that email, or no email, for one business and Y-tunnus. The term is " <>
                    "matched on that latest invoice only, so an outdated name or company finds nothing rather " <>
                    "than prefilling stale details. Without a term, the most recent customers."

      argument :term, :ci_string do
        description "Part of the name, company name or email, any case. Nil for every customer."
      end

      filter expr(
               not is_nil(issued_at) and
                 not exists(
                   Edenflowers.Payments.Invoice,
                   not is_nil(issued_at) and number > parent(number) and
                     (buyer_email_key == parent(buyer_email_key) or
                        (is_nil(buyer_email_key) and is_nil(parent(buyer_email_key)))) and
                     business_customer == parent(business_customer) and
                     (business_id == parent(business_id) or (is_nil(business_id) and is_nil(parent(business_id))))
                 ) and
                 (is_nil(^arg(:term)) or contains(buyer_name, ^arg(:term)) or contains(buyer_email, ^arg(:term)) or
                    contains(company_name, ^arg(:term)))
             )

      prepare build(sort: [number: :desc], load: [:buyer])
    end

    action :find_customers, {:array, :map} do
      description "The customer picker on an invoice draft: invoice customers (previous_customers) and shop " <>
                    "customers with a placed order, most recently billed or ordered first, at most 10. A shop " <>
                    "customer whose email already has an invoice is left out, as the invoice knows more. Each is " <>
                    "a map of id, buyer (who it bills), buyer_email, and details: the customer fields a draft " <>
                    "takes from it, every one present so picking someone else replaces them all."

      argument :term, :ci_string do
        description "Part of the name, company name or email, any case. Nil for the most recent customers."
      end

      run Edenflowers.Payments.Actions.FindInvoiceCustomers
    end

    read :open_at do
      description "The invoices still owed at the end of a day, for the receivables list in the accountant's " <>
                    "monthly report: issued by then (in Helsinki) and dated by then, not cancelled by a Credit note dated by then, and not covered " <>
                    "by the Payments dated by then (in Helsinki), refunds and Undos taken off. An invoice paid " <>
                    "or cancelled later still counts, so the list reads the same whenever the report is built. " <>
                    "Sorted by number. Load amount_open_at with the same date for what was owed on each."

      argument :date, :date do
        description "The last day counted, such as the reported month's last day."
        allow_nil? false
      end

      filter expr(
               not is_nil(issued_at) and
                 fragment("(? AT TIME ZONE 'UTC' AT TIME ZONE ?)::date", issued_at, ^Edenflowers.ShopTime.timezone()) <=
                   ^arg(:date) and
                 invoice_date <= ^arg(:date) and
                 not exists(credit_note, credit_date <= ^arg(:date)) and
                 amount_open_at(date: ^arg(:date)) > 0
             )

      prepare build(sort: [number: :asc])
    end

    create :create do
      description "Create an unnumbered standalone invoice draft."

      accept [
        :buyer_name,
        :buyer_email,
        :business_customer,
        :company_name,
        :business_id,
        :billing_address,
        :customer_reference,
        :payment_term_days,
        :locale,
        :lines,
        :supply_date,
        :supply_description
      ]

      argument :check_issue?, :boolean,
        default: false,
        description:
          "Also refuse the blank fields that would stop it being issued. The editor validates with it " <>
            "after a failed issue, to mark those fields as Jennie corrects them, but saves without it."

      validate Validations.Issuable, where: argument_equals(:check_issue?, true)
    end

    create :create_for_orders do
      description "Starts a draft invoice for invoiceable? orders, prefilled from the first: its buyer and " <>
                    "language. One order gives its lines, a Delivery or Pickup fee line, the fulfillment date as " <>
                    "the date of supply and the order number in its place. Several, all of the first's account, " <>
                    "give one line per order and VAT rate and their dates as the period of supply. A cancelled order bills its cancellation charge instead, split per VAT " <>
                    "rate. Jennie adds the company details and edits the rest before issuing it. The orders it " <>
                    "bills are fixed: to change them she deletes the draft."

      argument :order_ids, {:array, :uuid} do
        allow_nil? false
        constraints min_length: 1
      end

      change Changes.PrefillFromOrders
      change manage_relationship(:order_ids, :orders, type: :append)
    end

    update :update_draft do
      description "Saves Jennie's edits to a draft. An issued invoice is frozen and refuses them (editable?)."

      accept [
        :buyer_name,
        :buyer_email,
        :business_customer,
        :company_name,
        :business_id,
        :billing_address,
        :customer_reference,
        :payment_term_days,
        :locale,
        :lines,
        :supply_period_start,
        :supply_date,
        :supply_description
      ]

      require_atomic? false
      change Changes.EditInvoiceDraft

      argument :check_issue?, :boolean,
        default: false,
        description:
          "Also refuse the blank fields that would stop it being issued. The editor validates with it " <>
            "after a failed issue, to mark those fields as Jennie corrects them, but saves without it."

      validate Validations.Issuable, where: argument_equals(:check_issue?, true)
    end

    destroy :destroy_draft do
      description "Deletes a draft Jennie no longer needs. Only a draft: it has no number yet, so the " <>
                    "invoice series keeps no gap. An issued invoice is cancelled with a Credit note instead."

      require_atomic? false
      change Changes.EditInvoiceDraft
    end

    update :issue do
      description "Jennie issues a complete draft, once: it takes the next number in the series and its " <>
                    "reference number, is dated today in Helsinki and due its payment term later, and its " <>
                    "figures, seller, content and PDF are frozen. One for an order must bill exactly that order's " <>
                    "Balance while it is invoiceable?. Nothing is emailed: that is :send."

      accept []
      require_atomic? false
      change Changes.IssueInvoice
      change Changes.FreezeInvoiceContent
    end

    update :record_payment do
      description "Records a bank transfer received for this issued invoice, without sending an email."
      accept []

      argument :amount, Edenflowers.Types.Price,
        allow_nil?: false,
        constraints: [greater_than: 0, scale: 2],
        description: "What arrived in euros: part of what is owed or all of it, never more than amount_unpaid."

      argument :paid_on, :date,
        allow_nil?: false,
        default: &Edenflowers.ShopTime.today/0,
        description:
          "The Helsinki day the money arrived. Recorded at midday that day, as Jennie and the bank " <>
            "only know the day, and the monthly report files a payment by its Helsinki day."

      argument :bank_transaction_id, :string do
        description "Set when the bank sync records the transfer, so the same transfer is never recorded twice."
      end

      require_atomic? false
      change Changes.RecordInvoicePayment
    end

    read :awaiting_bank_payment do
      description "The open invoice a transfer booked on booked_on pays with this reference number. One " <>
                    "issued after the booking day can't be what it pays: the customer had no reference number " <>
                    "yet. This keeps a transfer whose Payment was deleted, such as a test invoice's, from " <>
                    "settling the next invoice that reuses its number."

      argument :reference_number, :string,
        allow_nil?: false,
        description: "The reference the transfer quotes, as unspaced digits."

      argument :booked_on, :date, allow_nil?: false, description: "The day the bank booked the transfer."

      filter expr(reference_number == ^arg(:reference_number) and status == :open and invoice_date <= ^arg(:booked_on))
    end

    action :settle_from_bank, :boolean do
      description "Records a booked bank transfer on the open invoice whose reference number it quotes, with " <>
                    "its amount and booking date, like Jennie entering it. A transfer already recorded, one " <>
                    "matching no open invoice, or one for more than is owed is left alone; an overpayment " <>
                    "needs Jennie. Returns whether it was recorded."

      argument :reference_number, :string,
        allow_nil?: false,
        description: "The reference the transfer quotes, spaced or not."

      argument :amount, :decimal, allow_nil?: false, description: "The transfer's amount in euros."

      argument :booked_on, :date,
        allow_nil?: false,
        description: "The day the bank booked it, which the Payment is dated."

      argument :bank_transaction_id, :string,
        allow_nil?: false,
        description: "The bank's id for the transfer, so the same one is never recorded twice."

      run Edenflowers.Payments.Actions.SettleInvoiceFromBank
    end

    update :undo_payment do
      description "Reverses a bank transfer entered by mistake, keeping its original ledger row."
      accept []

      argument :payment_id, :uuid,
        allow_nil?: false,
        description: "The Payment to take back, which must be one of this invoice's and undoable?."

      argument :paid_at, :utc_datetime,
        allow_nil?: false,
        default: &DateTime.utc_now/0,
        description: "When the Undo is dated, which decides the month the report takes it off in. Now by default."

      require_atomic? false
      change {Changes.RecordInvoicePayment, reversal?: true}
    end

    update :send do
      description "Jennie emails the invoice to its buyer's email, in its own language, with its PDF attached and " <>
                    "as she rewrote it if she did, and sent_at is stamped. Nothing else about the invoice changes. Sent " <>
                    "by hand only, and only while it is open (sendable?), as often as she likes. Sent while it " <>
                    "is overdue?, the email becomes a friendly reminder with a gentler subject and the same PDF. " <>
                    "Each send is recorded as a version, with her rewrite of the email, if any, and whether it was a reminder."

      accept []

      argument :subject, :string,
        description: "Jennie's own subject for the email, in place of the template's, if she rewrote it."

      argument :body, :string,
        description: "Jennie's own text for the email, in place of the template's, if she rewrote it."

      transaction? false
      require_atomic? false
      validate Validations.Sendable
      change Changes.SendInvoice
    end
  end

  validations do
    validate attribute_in(:locale, @locales)

    validate compare(:supply_period_start, less_than_or_equal_to: :supply_date),
      where: present([:supply_period_start, :supply_date]),
      message: "must be on or before the date of supply"
  end

  policies do
    bypass actor_attribute_equals(:system, true) do
      authorize_if action_type(:read)
      # The bank sync records the transfers that quote an invoice's reference number.
      authorize_if action([:settle_from_bank, :record_payment])
    end

    bypass actor_attribute_equals(:admin, true) do
      authorize_if action_type([:read, :create])

      authorize_if action([
                     :send,
                     :update_draft,
                     :destroy_draft,
                     :issue,
                     :record_payment,
                     :undo_payment,
                     :find_customers
                   ])
    end
  end

  # The invoice register and one invoice's page follow the same change. The
  # order pages that list it follow its own topic.
  pub_sub do
    module EdenflowersWeb.Endpoint

    publish_all :create, Events.admin_invoices()
    publish_all :update, Events.admin_invoices()
    publish_all :destroy, Events.admin_invoices()

    publish_all :create, Events.admin_invoice(:id)
    publish_all :update, Events.admin_invoice(:id)
    publish_all :destroy, Events.admin_invoice(:id)
  end

  # Each send, for the invoice history: sent_at keeps only the latest, and Jennie
  # needs to see when a reminder went out after the first email.
  paper_trail do
    change_tracking_mode :changes_only
    store_action_name? true
    ignore_attributes [:inserted_at, :updated_at]
    # Creating one is logged from the invoice itself; only sends are versioned.
    ignore_actions [:create, :create_for_orders, :destroy_draft]
    on_actions [:send]
    # sent_at is to the second, so a resend within the same second changes nothing but still went out.
    only_when_changed? false

    # Jennie's note in the email, from before she could rewrite the whole of it.
    metadata :email_message, :string
    # The subject and text she sent in place of the template's, if she rewrote it.
    metadata :email_subject, :string
    metadata :email_body, :string
    # Whether it went as an overdue reminder.
    metadata :reminder, :boolean
  end

  postgres do
    repo Edenflowers.Repo
    table "invoices"
    migration_types amount: :decimal
  end
end
