defmodule Edenflowers.Orders do
  @moduledoc """
  Entry point for carts, placed orders, and subscriptions.

  `Order` holds checkout and fulfillment state; `LineItem` holds what was
  bought; `Subscription` schedules future occurrence orders.
  """

  use Ash.Domain,
    otp_app: :edenflowers,
    extensions: [AshAdmin.Domain]

  admin do
    show?(true)
  end

  resources do
    resource Edenflowers.Orders.Order do
      # Lookups
      define :get_order_by_id, action: :read, get_by: [:id]
      define :get_order_for_checkout, action: :for_checkout, get_by: [:id]
      define :get_viewable_order, action: :viewable, args: [:id, :visitor_id, :guest_order_id]
      define :get_storefront_cart, action: :for_storefront, args: [:visitor_id], not_found_error?: false
      define :get_order_for_admin, action: :admin_show, get_by: [:id]
      define :list_orders_invoiceable_with, action: :invoiceable_with, args: [:order_id]
      define :list_invoiceable_orders, action: :invoiceable
      define :search_orders, action: :search, args: [:term]
      define :get_last_order_with_customer_phone, action: :last_with_customer_phone, args: [:customer_id]
      define :list_my_orders, action: :mine
      define :list_orders_for_admin, action: :admin_list
      define :list_orders_due_soon, action: :due_soon
      define :list_route_stops, action: :route_stops, args: [:ids, :date]
      define :list_delivery_run, action: :delivery_run, args: [:date]
      define :start_delivery_run, action: :start_delivery_run, args: [:date, :order_ids]
      define :set_route_position, action: :set_route_position, args: [:route_position]
      define :list_orders_to_fulfil, action: :to_fulfil
      define :list_unsettled_orders, action: :unsettled
      define :sales_summary, action: :sales_summary, args: [:from, :to]

      # Checkout
      define :create_for_checkout, action: :create_for_checkout
      define :start_gift_voucher_sale, action: :start_gift_voucher_sale, args: [:amount]
      define :revise_gift_voucher_sale, action: :revise_gift_voucher_sale, args: [:amount]

      define :get_resumable_gift_voucher_sale,
        action: :resumable_gift_voucher_sale,
        args: [:visitor_id],
        not_found_error?: false

      define :release_gift_voucher_sale, action: :release_gift_voucher_sale, get_by: [:id], args: [:visitor_id]
      define :release_cart, action: :release_cart, get_by: [:id], args: [:visitor_id]
      define :get_order_paid_with_payment_intent, action: :paid_with_payment_intent, args: [:id, :payment_intent_id]
      define :submit_contact_details, action: :submit_contact_details
      define :submit_gift_options, action: :submit_gift_options
      define :submit_delivery, action: :submit_delivery
      define :return_to_contact_details, action: :return_to_contact_details
      define :return_to_gift_options, action: :return_to_gift_options
      define :return_to_delivery, action: :return_to_delivery
      define :finalize_checkout, action: :finalize_checkout, args: [:payment_intent_id]
      define :prepare_checkout_payment, action: :prepare_checkout_payment, args: [:order_id]
      define :add_promotion_with_code, action: :add_promotion_with_code, args: [:code]
      define :add_promotion_from_link, action: :add_promotion_from_link, args: [:code]
      define :open_cart_with_code, action: :open_cart_with_code, args: [:visitor_id, :code]
      define :clear_promotion, action: :clear_promotion
      define :add_gift_voucher_with_code, action: :add_gift_voucher_with_code, args: [:code]
      define :clear_gift_voucher, action: :clear_gift_voucher
      define :place_paid_by_voucher, action: :place_paid_by_voucher
      define :update_fulfillment_option, action: :update_fulfillment_option, args: [:fulfillment_option_id]
      define :set_gift, action: :set_gift, args: [:gift]
      define :update_locale, action: :update_locale, args: [:locale]
      define :restart_checkout, action: :restart_checkout
      define :add_card, action: :add_card, args: [:product_variant_id]
      define :remove_card, action: :remove_card
      define :remove_line_item, action: :remove_line_item, args: [:line_item_id]

      # Occurrences
      define :create_occurrence, action: :create_occurrence
      define :get_occurrence, action: :read, get_by_identity: :unique_occurrence
      define :place_unpaid_occurrence, action: :place_unpaid_occurrence
      define :place_invoiced_occurrence, action: :place_invoiced_occurrence
      define :place_past_occurrence, action: :place_past_occurrence

      # Admin
      define :mark_order_ready, action: :mark_ready
      define :undo_order_ready, action: :undo_ready
      define :mark_order_fulfilled, action: :mark_fulfilled
      define :email_fulfillment_confirmation, action: :email_fulfillment_confirmation
      define :place_custom_order, action: :place_custom
      define :sell_gift_voucher, action: :sell_gift_voucher
      define :edit_order, action: :edit
      define :quote_entered_order, action: :quote_entered, args: [:order, :params, :delivery_quote]
      define :update_florist_note, action: :update_florist_note
      define :link_pass_it_on_card, action: :link_pass_it_on_card, args: [:code]
      define :remove_pass_it_on_card, action: :remove_pass_it_on_card
      define :cancel_order, action: :cancel
      define :refresh_vat_breakdown, action: :refresh_vat_breakdown

      # Customer
      define :cancel_order_by_customer, action: :cancel_by_customer

      # Payments and links
      define :add_payment_intent_id, action: :add_payment_intent_id, args: [:payment_intent_id]
      define :mark_payment_cancelled, action: :mark_payment_cancelled, args: [:payment_intent_id]
      define :prepare_order_link_payment, action: :prepare_link_payment, args: [:token, :shown_balance]
      define :record_payment, action: :record_payment, args: [:amount, :payment_method]
      define :pay_with_gift_voucher, action: :pay_with_gift_voucher, args: [:code]
      define :undo_payment, action: :undo_payment, args: [:payment_id]
      define :add_customer_email, action: :add_customer_email, args: [:customer_email]
      define :record_link_payment, action: :record_link_payment, args: [:payment_intent_id]
      define :open_payment_link, action: :open_payment_link
      define :get_order_by_payment_link_token, action: :by_payment_link_token, args: [:token]

      # Emails
      define :send_order_details_email, action: :send_order_details_email
      define :email_receipt, action: :email_receipt
      define :email_gift_voucher, action: :email_gift_voucher
      define :send_payment_reminder, action: :send_payment_reminder

      # The charged fee for a quote not yet on an order, by the order's own rule.
      define_calculation :charged_fulfillment_fee,
        calculation: :fee_for_cart,
        args: [
          :quoted_fulfillment_fee,
          :quoted_free_delivery_fee,
          :free_delivery?,
          {:optional, :fulfillment_fee_override}
        ]
    end

    resource Edenflowers.Orders.Order.Version

    resource Edenflowers.Orders.Subscription do
      define :activate_subscription, action: :activate
      define :create_invoiced_subscription, action: :create_invoiced
      define :reactivate_subscription, action: :reactivate
      define :get_subscription, action: :read, get_by: [:id]
      define :list_my_subscriptions, action: :mine
      define :list_my_running_subscriptions, action: :mine_running
      define :search_subscriptions, action: :search, args: [:term]
      define :list_failed_subscriptions, action: :payment_failed
      define :list_projected_subscriptions, action: :projected
      define :list_subscriptions_on_closed_days, action: :delivering_on_closed_days
      define :pause_subscription, action: :pause
      define :resume_subscription, action: :resume
      define :cancel_subscription, action: :cancel
      define :change_subscription, action: :change
      define :skip_subscription_delivery, action: :skip_delivery, args: [:date]
      define :move_subscription_delivery, action: :move_delivery, args: [:date, :to]
      define :undo_subscription_delivery_change, action: :undo_delivery_change, args: [:date]
      define :replace_subscription_card, action: :replace_card, args: [:stripe_payment_method_id]
    end

    resource Edenflowers.Orders.Subscription.Version
    resource Edenflowers.Orders.DeliveryChange

    resource Edenflowers.Orders.LineItem do
      define :add_line_item, action: :add_to_cart, args: [:order_id, :product_variant_id, :quantity]
      define :increment_line_item, action: :increment_quantity
      define :decrement_line_item, action: :decrement_quantity
    end
  end
end
