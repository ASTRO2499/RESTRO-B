export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

type Table<Row, Insert, Update> = {
  Row: Row
  Insert: Insert
  Update: Update
  Relationships: []
}

export type RestaurantRole =
  | 'owner'
  | 'admin'
  | 'manager'
  | 'waiter'
  | 'cashier'
  | 'kitchen'
  | 'accountant'
  | 'investor'

export type AssignableRestaurantRole = Exclude<RestaurantRole, 'owner' | 'admin'>

export type Database = {
  public: {
    Tables: {
      restaurants: Table<
        {
          id: string
          name: string
          created_at: string
          qr_ordering_mode: 'waiter_assisted' | 'hybrid' | 'waiter_free'
          qr_first_order_approval: boolean
        },
        {
          id?: string
          name: string
          created_at?: string
          qr_ordering_mode?: 'waiter_assisted' | 'hybrid' | 'waiter_free'
          qr_first_order_approval?: boolean
        },
        {
          name?: string
          qr_ordering_mode?: 'waiter_assisted' | 'hybrid' | 'waiter_free'
          qr_first_order_approval?: boolean
        }
      >
      restaurant_memberships: Table<
        { restaurant_id: string; user_id: string; role: RestaurantRole; created_at: string },
        { restaurant_id: string; user_id: string; role: RestaurantRole; created_at?: string },
        { role?: RestaurantRole }
      >
      menu_items: Table<
        {
          id: string
          restaurant_id: string
          name: string
          category: string
          station_id: string
          target_prep_seconds: number
          price_minor: number
          is_available: boolean
          created_at: string
          updated_at: string
        },
        {
          id?: string
          restaurant_id: string
          name: string
          category?: string
          station_id: string
          target_prep_seconds?: number
          price_minor: number
          is_available?: boolean
          created_at?: string
          updated_at?: string
        },
        {
          name?: string
          category?: string
          station_id?: string
          target_prep_seconds?: number
          price_minor?: number
          is_available?: boolean
          updated_at?: string
        }
      >
      kitchen_stations: Table<
        {
          id: string
          restaurant_id: string
          name: string
          is_active: boolean
          created_at: string
        },
        {
          id?: string
          restaurant_id: string
          name: string
          is_active?: boolean
          created_at?: string
        },
        { name?: string; is_active?: boolean }
      >
      menu_modifier_groups: Table<
        {
          id: string
          restaurant_id: string
          menu_item_id: string
          name: string
          min_select: number
          max_select: number
          is_active: boolean
          sort_order: number
          created_at: string
        },
        {
          id?: string
          restaurant_id: string
          menu_item_id: string
          name: string
          min_select?: number
          max_select?: number
          is_active?: boolean
          sort_order?: number
          created_at?: string
        },
        {
          name?: string
          min_select?: number
          max_select?: number
          is_active?: boolean
          sort_order?: number
        }
      >
      menu_modifier_options: Table<
        {
          id: string
          restaurant_id: string
          group_id: string
          name: string
          price_delta_minor: number
          is_available: boolean
          created_at: string
        },
        {
          id?: string
          restaurant_id: string
          group_id: string
          name: string
          price_delta_minor?: number
          is_available?: boolean
          created_at?: string
        },
        { name?: string; price_delta_minor?: number; is_available?: boolean }
      >
      orders: Table<
        {
          id: string
          restaurant_id: string
          display_number: number
          source: 'owner' | 'waiter' | 'qr'
          status: 'active' | 'served' | 'cancelled'
          created_by: string | null
          table_label: string
          waiter_label: string
          table_id: string | null
          table_session_id: string | null
          guest_session_id: string | null
          idempotency_key: string | null
          waiter_request_hash: string | null
          created_at: string
          updated_at: string
        },
        {
          id?: string
          restaurant_id: string
          display_number: number
          source?: 'owner' | 'waiter' | 'qr'
          status?: 'active' | 'served' | 'cancelled'
          created_by?: string | null
          table_label?: string
          waiter_label?: string
          table_id?: string | null
          table_session_id?: string | null
          guest_session_id?: string | null
          idempotency_key?: string | null
          waiter_request_hash?: string | null
          created_at?: string
          updated_at?: string
        },
        {
          status?: 'active' | 'served' | 'cancelled'
          table_id?: string | null
          table_session_id?: string | null
          guest_session_id?: string | null
          idempotency_key?: string | null
          waiter_request_hash?: string | null
          updated_at?: string
        }
      >
      order_items: Table<
        {
          id: string
          restaurant_id: string
          order_id: string
          menu_item_id: string
          station_id: string
          target_prep_seconds: number
          kitchen_ticket_id: string
          kitchen_status: 'queued' | 'preparing' | 'ready' | 'served' | 'cancelled'
          kitchen_started_at: string | null
          ready_at: string | null
          served_at: string | null
          cancelled_at: string | null
          cancellation_reason: string | null
          name_snapshot: string
          unit_price_minor: number
          quantity: number
          notes: string
          modifiers: Json
          created_at: string
        },
        {
          id?: string
          restaurant_id: string
          order_id: string
          menu_item_id: string
          station_id: string
          target_prep_seconds: number
          kitchen_ticket_id?: string
          kitchen_status?: 'queued' | 'preparing' | 'ready' | 'served' | 'cancelled'
          name_snapshot: string
          unit_price_minor: number
          quantity: number
          notes?: string
          modifiers?: Json
          created_at?: string
        },
        {
          notes?: string
          kitchen_status?: 'queued' | 'preparing' | 'ready' | 'served' | 'cancelled'
          kitchen_started_at?: string | null
          ready_at?: string | null
          served_at?: string | null
          cancelled_at?: string | null
          cancellation_reason?: string | null
        }
      >
      kitchen_tickets: Table<
        {
          id: string
          restaurant_id: string
          order_id: string
          station_id: string
          display_number: number
          status: 'queued' | 'preparing' | 'ready' | 'partially_served' | 'served' | 'cancelled'
          created_at: string
          updated_at: string
          started_at: string | null
          ready_at: string | null
          completed_at: string | null
        },
        {
          id?: string
          restaurant_id: string
          order_id: string
          station_id: string
          display_number: number
          status?: 'queued' | 'preparing' | 'ready' | 'partially_served' | 'served' | 'cancelled'
          created_at?: string
          updated_at?: string
          started_at?: string | null
          ready_at?: string | null
          completed_at?: string | null
        },
        {
          status?: 'queued' | 'preparing' | 'ready' | 'partially_served' | 'served' | 'cancelled'
          updated_at?: string
          started_at?: string | null
          ready_at?: string | null
          completed_at?: string | null
        }
      >
      wastage_entries: Table<
        {
          id: string
          restaurant_id: string
          order_item_id: string | null
          menu_item_id: string
          quantity: number
          reason: string
          recorded_by: string
          created_at: string
        },
        {
          id?: string
          restaurant_id: string
          order_item_id?: string | null
          menu_item_id: string
          quantity: number
          reason: string
          recorded_by: string
          created_at?: string
        },
        never
      >
      restaurant_floors: Table<
        {
          id: string
          restaurant_id: string
          name: string
          sort_order: number
          created_at: string
        },
        {
          id?: string
          restaurant_id: string
          name: string
          sort_order?: number
          created_at?: string
        },
        { name?: string; sort_order?: number }
      >
      restaurant_tables: Table<
        {
          id: string
          restaurant_id: string
          floor_id: string
          label: string
          capacity: number
          status: 'free' | 'occupied' | 'ordered' | 'served' | 'bill_requested' | 'cleaning'
          qr_enabled: boolean
          created_at: string
          updated_at: string
        },
        {
          id?: string
          restaurant_id: string
          floor_id: string
          label: string
          capacity?: number
          status?: 'free' | 'occupied' | 'ordered' | 'served' | 'bill_requested' | 'cleaning'
          qr_enabled?: boolean
          created_at?: string
          updated_at?: string
        },
        {
          label?: string
          capacity?: number
          status?: 'free' | 'occupied' | 'ordered' | 'served' | 'bill_requested' | 'cleaning'
          qr_enabled?: boolean
          updated_at?: string
        }
      >
      table_sessions: Table<
        {
          id: string
          restaurant_id: string
          table_id: string
          guest_count: number
          guest_label: string
          guest_phone: string | null
          phone_consent: boolean
          opened_by: string | null
          opened_from: 'staff' | 'qr'
          opened_at: string
          closed_at: string | null
        },
        {
          id?: string
          restaurant_id: string
          table_id: string
          guest_count: number
          guest_label?: string
          guest_phone?: string | null
          phone_consent?: boolean
          opened_by?: string | null
          opened_from: 'staff' | 'qr'
          opened_at?: string
          closed_at?: string | null
        },
        { guest_count?: number; guest_label?: string; guest_phone?: string | null; phone_consent?: boolean; closed_at?: string | null }
      >
      table_qr_tokens: Table<
        {
          id: string
          restaurant_id: string
          table_id: string
          token_hash: string
          created_by: string
          created_at: string
          expires_at: string
          revoked_at: string | null
        },
        never,
        never
      >
      guest_sessions: Table<
        {
          id: string
          restaurant_id: string
          table_session_id: string
          guest_label: string
          token_hash: string
          created_at: string
          expires_at: string
          last_seen_at: string
          revoked_at: string | null
        },
        never,
        never
      >
      service_requests: Table<
        {
          id: string
          restaurant_id: string
          table_id: string
          table_session_id: string
          guest_session_id: string | null
          request_type: 'waiter' | 'water' | 'bill'
          status: 'open' | 'completed' | 'cancelled'
          created_at: string
          resolved_at: string | null
          resolved_by: string | null
        },
        never,
        { status?: 'completed' | 'cancelled'; resolved_at?: string | null; resolved_by?: string | null }
      >
      guest_order_submissions: Table<
        {
          id: string
          restaurant_id: string
          table_session_id: string
          guest_session_id: string
          idempotency_key: string
          guest_label: string
          items: Json
          status: 'pending_approval' | 'accepted' | 'rejected'
          order_id: string | null
          submitted_at: string
          resolved_at: string | null
          resolved_by: string | null
        },
        never,
        never
      >
      restaurant_staff_profiles: Table<
        {
          restaurant_id: string
          user_id: string
          display_name: string
          phone: string | null
          created_at: string
          updated_at: string
        },
        never,
        never
      >
      restaurant_billing_profiles: Table<
        {
          restaurant_id: string
          legal_name: string
          trade_name: string
          gstin: string | null
          state_code: string | null
          registration_type: 'regular' | 'composition' | 'unregistered'
          address: string
          invoice_prefix: string
          financial_year_start_month: number
          timezone: string
          created_at: string
          updated_at: string
        },
        never,
        never
      >
      menu_item_tax_rates: Table<
        {
          id: string
          restaurant_id: string
          menu_item_id: string
          effective_from: string
          effective_to: string | null
          tax_rate_bps: number
          price_includes_tax: boolean
          hsn_sac_code: string | null
          created_by: string | null
          created_at: string
        },
        never,
        never
      >
      bills: Table<
        {
          id: string
          restaurant_id: string
          table_session_id: string | null
          invoice_number: string
          invoice_date: string
          financial_year_start: string
          invoice_type: 'tax_invoice' | 'bill_of_supply'
          status: 'open' | 'paid' | 'void'
          split_type: 'none' | 'items' | 'equal'
          split_count: number
          seller_legal_name: string
          seller_trade_name: string
          seller_gstin: string | null
          seller_state_code: string | null
          seller_address: string
          customer_name: string
          customer_phone: string
          customer_gstin: string | null
          place_of_supply_state_code: string | null
          item_subtotal_minor: number
          taxable_subtotal_minor: number
          cgst_minor: number
          sgst_minor: number
          igst_minor: number
          total_minor: number
          idempotency_key: string
          request_hash: string
          created_by: string | null
          created_at: string
          paid_at: string | null
          voided_at: string | null
          voided_by: string | null
          void_reason: string | null
        },
        never,
        never
      >
      bill_orders: Table<
        { restaurant_id: string; bill_id: string; order_id: string },
        never,
        never
      >
      bill_items: Table<
        {
          id: string
          restaurant_id: string
          bill_id: string
          order_id: string
          order_item_id: string
          quantity: number
          name_snapshot: string
          notes_snapshot: string
          modifiers_snapshot: Json
          hsn_sac_code: string | null
          tax_rate_bps: number
          price_includes_tax: boolean
          item_subtotal_minor: number
          taxable_value_minor: number
          cgst_minor: number
          sgst_minor: number
          igst_minor: number
          tax_minor: number
          line_total_minor: number
          tax_rate_id: string | null
          created_at: string
        },
        never,
        never
      >
      bill_payments: Table<
        {
          id: string
          restaurant_id: string
          bill_id: string
          method: 'cash' | 'card' | 'upi'
          amount_minor: number
          reference: string | null
          share_number: number | null
          idempotency_key: string
          recorded_by: string | null
          created_at: string
        },
        never,
        never
      >
      billing_audit_log: Table<
        {
          id: number
          restaurant_id: string
          bill_id: string | null
          action: 'bill_issued' | 'payment_recorded' | 'bill_voided'
          details: Json
          performed_by: string | null
          created_at: string
        },
        never,
        never
      >
    }
    Views: Record<string, never>
    Functions: {
      create_restaurant: { Args: { p_name: string }; Returns: string }
      add_existing_member: {
        Args: { p_restaurant_id: string; p_email: string; p_role: AssignableRestaurantRole }
        Returns: string
      }
      add_waiter_member: {
        Args: {
          p_restaurant_id: string
          p_email: string
          p_display_name: string
          p_phone?: string | null
        }
        Returns: string
      }
      create_order: {
        Args: {
          p_restaurant_id: string
          p_items: Json
          p_source?: 'owner' | 'waiter'
          p_table_label?: string
          p_waiter_label?: string
        }
        Returns: string
      }
      create_waiter_table_order: {
        Args: {
          p_restaurant_id: string
          p_table_session_id: string
          p_items: Json
          p_idempotency_key: string
          p_waiter_label?: string
        }
        Returns: string
      }
      get_guest_menu: { Args: { p_guest_token: string }; Returns: Json }
      create_guest_order: {
        Args: { p_guest_token: string; p_items: Json; p_idempotency_key: string }
        Returns: Json
      }
      approve_guest_order_submission: { Args: { p_submission_id: string }; Returns: string }
      reject_guest_order_submission: { Args: { p_submission_id: string }; Returns: string }
      save_restaurant_billing_profile: {
        Args: {
          p_restaurant_id: string
          p_legal_name: string
          p_trade_name: string
          p_gstin: string | null
          p_state_code: string | null
          p_registration_type: 'regular' | 'composition' | 'unregistered'
          p_address: string
          p_invoice_prefix: string
          p_financial_year_start_month: number
          p_timezone: string
        }
        Returns: string
      }
      set_menu_item_tax_rate: {
        Args: {
          p_menu_item_id: string
          p_tax_rate_bps: number
          p_price_includes_tax: boolean
          p_hsn_sac_code: string | null
          p_effective_from?: string
        }
        Returns: string
      }
      create_bill: {
        Args: {
          p_order_ids: string[]
          p_allocations: Json
          p_idempotency_key: string
          p_split_type?: 'none' | 'items' | 'equal'
          p_split_count?: number
          p_customer_name?: string
          p_customer_phone?: string
          p_customer_gstin?: string | null
          p_customer_state_code?: string | null
        }
        Returns: string
      }
      issue_bill: {
        Args: {
          p_order_ids: string[]
          p_allocations: Json
          p_idempotency_key: string
          p_split_type?: 'none' | 'items' | 'equal'
          p_split_count?: number
          p_customer_name?: string
          p_customer_phone?: string
          p_customer_gstin?: string | null
          p_customer_state_code?: string | null
        }
        Returns: string
      }
      get_payment_collection_count: {
        Args: { p_restaurant_id: string }
        Returns: number
      }
      record_bill_payment: {
        Args: {
          p_bill_id: string
          p_amount_minor: number
          p_method: 'cash' | 'card' | 'upi'
          p_idempotency_key: string
          p_share_number?: number | null
          p_reference?: string | null
        }
        Returns: string
      }
      void_unpaid_bill: { Args: { p_bill_id: string; p_reason: string }; Returns: string }
      start_kitchen_ticket: {
        Args: { p_ticket_id: string }
        Returns: string
      }
      mark_kitchen_ticket_ready: {
        Args: { p_ticket_id: string }
        Returns: string
      }
      serve_kitchen_items: {
        Args: {
          p_ticket_id: string
          p_order_item_ids?: string[] | null
        }
        Returns: string
      }
      cancel_kitchen_item: {
        Args: { p_order_item_id: string; p_reason: string }
        Returns: string
      }
      mark_menu_item_unavailable: {
        Args: { p_restaurant_id: string; p_menu_item_id: string }
        Returns: boolean
      }
      open_table_session: {
        Args: {
          p_restaurant_id: string
          p_table_id: string
          p_guest_count: number
          p_guest_label?: string
        }
        Returns: string
      }
      close_table_session: { Args: { p_table_session_id: string }; Returns: string }
      mark_table_clean: { Args: { p_table_id: string }; Returns: string }
      set_table_qr_enabled: { Args: { p_table_id: string; p_enabled: boolean }; Returns: boolean }
      rotate_table_qr_token: {
        Args: { p_table_id: string }
        Returns: Array<{ qr_token: string; expires_at: string }>
      }
      open_guest_session: {
        Args: {
          p_qr_token: string
          p_guest_count: number
          p_guest_label?: string
          p_guest_phone?: string | null
          p_phone_consent?: boolean
        }
        Returns: Array<{
          guest_session_id: string
          guest_token: string
          restaurant_name: string
          table_label: string
          table_session_id: string
          expires_at: string
        }>
      }
      get_guest_table_status: { Args: { p_guest_token: string }; Returns: Json }
      create_guest_service_request: { Args: { p_guest_token: string; p_request_type: 'waiter' | 'water' | 'bill' }; Returns: string }
      resolve_service_request: { Args: { p_request_id: string }; Returns: string }
    }
    Enums: Record<string, never>
    CompositeTypes: Record<string, never>
  }
}
