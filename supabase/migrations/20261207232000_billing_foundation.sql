create table public.restaurant_billing_profiles (
  restaurant_id uuid primary key references public.restaurants(id) on delete cascade,
  legal_name text not null default '',
  trade_name text not null default '',
  gstin text,
  state_code text,
  registration_type text not null default 'unregistered'
    check (registration_type in ('regular', 'composition', 'unregistered')),
  address text not null default '',
  invoice_prefix text not null default 'RF'
    check (char_length(invoice_prefix) between 1 and 12),
  financial_year_start_month integer not null default 4
    check (financial_year_start_month between 1 and 12),
  timezone text not null default 'Asia/Kolkata',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (state_code is null or state_code ~ '^[0-9]{2}$'),
  check (gstin is null or gstin ~ '^[0-9A-Z]{15}$'),
  check (gstin is null or state_code is null or left(gstin, 2) = state_code),
  check (registration_type = 'unregistered' or (gstin is not null and state_code is not null))
);

insert into public.restaurant_billing_profiles (restaurant_id)
select id from public.restaurants
on conflict (restaurant_id) do nothing;

create function public.ensure_restaurant_billing_profile()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  insert into public.restaurant_billing_profiles (restaurant_id)
  values (new.id)
  on conflict (restaurant_id) do nothing;
  return new;
end;
$$;

create trigger restaurants_create_billing_profile
after insert on public.restaurants
for each row
execute function public.ensure_restaurant_billing_profile();

revoke all on function public.ensure_restaurant_billing_profile() from public, anon, authenticated;

create table public.menu_item_tax_rates (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  menu_item_id uuid not null,
  effective_from date not null,
  effective_to date,
  tax_rate_bps integer not null check (tax_rate_bps between 0 and 10000),
  price_includes_tax boolean not null default false,
  hsn_sac_code text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (restaurant_id, id),
  unique (restaurant_id, menu_item_id, effective_from),
  foreign key (restaurant_id, menu_item_id)
    references public.menu_items (restaurant_id, id) on delete cascade,
  check (effective_to is null or effective_to >= effective_from),
  check (hsn_sac_code is null or char_length(btrim(hsn_sac_code)) between 1 and 16)
);

create index menu_item_tax_rates_current_idx
  on public.menu_item_tax_rates (restaurant_id, menu_item_id, effective_from desc);

create table public.billing_invoice_sequences (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  financial_year_start date not null,
  next_number bigint not null check (next_number > 0),
  primary key (restaurant_id, financial_year_start)
);

create table public.bills (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  table_session_id uuid,
  invoice_number text not null,
  invoice_date date not null,
  financial_year_start date not null,
  invoice_type text not null check (invoice_type in ('tax_invoice', 'bill_of_supply')),
  status text not null default 'open' check (status in ('open', 'paid', 'void')),
  split_type text not null check (split_type in ('none', 'items', 'equal')),
  split_count integer not null default 1 check (split_count between 1 and 20),
  seller_legal_name text not null,
  seller_trade_name text not null,
  seller_gstin text,
  seller_state_code text,
  seller_address text not null,
  customer_name text not null default '',
  customer_phone text not null default '',
  customer_gstin text,
  place_of_supply_state_code text,
  item_subtotal_minor bigint not null default 0 check (item_subtotal_minor >= 0),
  taxable_subtotal_minor bigint not null default 0 check (taxable_subtotal_minor >= 0),
  cgst_minor bigint not null default 0 check (cgst_minor >= 0),
  sgst_minor bigint not null default 0 check (sgst_minor >= 0),
  igst_minor bigint not null default 0 check (igst_minor >= 0),
  total_minor bigint not null default 0 check (total_minor >= 0),
  idempotency_key uuid not null,
  request_hash bytea not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  voided_at timestamptz,
  voided_by uuid references auth.users(id) on delete set null,
  void_reason text,
  unique (restaurant_id, id),
  unique (restaurant_id, invoice_number),
  unique (restaurant_id, idempotency_key),
  foreign key (restaurant_id, table_session_id)
    references public.table_sessions (restaurant_id, id),
  check ((split_type = 'equal' and split_count between 2 and 20) or (split_type <> 'equal' and split_count = 1)),
  check ((status = 'paid' and paid_at is not null) or (status <> 'paid' and paid_at is null)),
  check (
    (status = 'void' and voided_at is not null and void_reason is not null)
    or (status <> 'void' and voided_at is null and voided_by is null and void_reason is null)
  ),
  check (customer_gstin is null or customer_gstin ~ '^[0-9A-Z]{15}$'),
  check (place_of_supply_state_code is null or place_of_supply_state_code ~ '^[0-9]{2}$')
);

create index bills_restaurant_status_created_idx
  on public.bills (restaurant_id, status, created_at desc);
create index bills_session_idx
  on public.bills (restaurant_id, table_session_id, created_at desc)
  where table_session_id is not null;

create table public.bill_orders (
  restaurant_id uuid not null,
  bill_id uuid not null,
  order_id uuid not null,
  primary key (bill_id, order_id),
  foreign key (restaurant_id, bill_id)
    references public.bills (restaurant_id, id) on delete cascade,
  foreign key (restaurant_id, order_id)
    references public.orders (restaurant_id, id)
);

create table public.bill_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null,
  bill_id uuid not null,
  order_id uuid not null,
  order_item_id uuid not null,
  quantity integer not null check (quantity between 1 and 99),
  name_snapshot text not null,
  notes_snapshot text not null default '',
  modifiers_snapshot jsonb not null default '[]'::jsonb
    check (jsonb_typeof(modifiers_snapshot) = 'array'),
  hsn_sac_code text,
  tax_rate_bps integer not null check (tax_rate_bps between 0 and 10000),
  price_includes_tax boolean not null,
  item_subtotal_minor bigint not null check (item_subtotal_minor >= 0),
  taxable_value_minor bigint not null check (taxable_value_minor >= 0),
  cgst_minor bigint not null check (cgst_minor >= 0),
  sgst_minor bigint not null check (sgst_minor >= 0),
  igst_minor bigint not null check (igst_minor >= 0),
  tax_minor bigint not null check (tax_minor >= 0),
  line_total_minor bigint not null check (line_total_minor >= 0),
  tax_rate_id uuid references public.menu_item_tax_rates (id) on delete set null,
  created_at timestamptz not null default now(),
  unique (bill_id, order_item_id),
  foreign key (restaurant_id, bill_id)
    references public.bills (restaurant_id, id) on delete cascade,
  foreign key (restaurant_id, order_id)
    references public.orders (restaurant_id, id),
  foreign key (restaurant_id, order_item_id)
    references public.order_items (restaurant_id, id)
);

create index bill_items_order_item_idx on public.bill_items (restaurant_id, order_item_id);

create table public.bill_payments (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null,
  bill_id uuid not null,
  method text not null check (method in ('cash', 'card', 'upi')),
  amount_minor bigint not null check (amount_minor > 0),
  reference text,
  share_number integer,
  idempotency_key uuid not null,
  recorded_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (bill_id, idempotency_key),
  foreign key (restaurant_id, bill_id)
    references public.bills (restaurant_id, id) on delete cascade,
  check (reference is null or char_length(reference) <= 100),
  check (share_number is null or share_number between 1 and 20)
);

create index bill_payments_bill_idx on public.bill_payments (restaurant_id, bill_id, created_at);

create table public.billing_audit_log (
  id bigint generated always as identity primary key,
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  bill_id uuid,
  action text not null check (action in ('bill_issued', 'payment_recorded', 'bill_voided')),
  details jsonb not null default '{}'::jsonb,
  performed_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (restaurant_id, bill_id)
    references public.bills (restaurant_id, id)
);

alter table public.restaurant_billing_profiles enable row level security;
alter table public.menu_item_tax_rates enable row level security;
alter table public.bills enable row level security;
alter table public.bill_orders enable row level security;
alter table public.bill_items enable row level security;
alter table public.bill_payments enable row level security;
alter table public.billing_audit_log enable row level security;
alter table public.billing_invoice_sequences enable row level security;

create policy "Billing staff can read billing profiles"
on public.restaurant_billing_profiles for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'waiter', 'accountant']));

create policy "Billing staff can read menu tax rates"
on public.menu_item_tax_rates for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'accountant']));

create policy "Billing staff can read bills"
on public.bills for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'waiter', 'accountant']));

create policy "Billing staff can read bill orders"
on public.bill_orders for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'waiter', 'accountant']));

create policy "Billing staff can read bill items"
on public.bill_items for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'waiter', 'accountant']));

create policy "Billing staff can read bill payments"
on public.bill_payments for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'waiter', 'accountant']));

create policy "Managers and accountants can read billing audit"
on public.billing_audit_log for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'accountant']));

grant select on public.restaurant_billing_profiles, public.menu_item_tax_rates to authenticated;
grant select on public.bills, public.bill_orders, public.bill_items to authenticated;
grant select on public.bill_payments, public.billing_audit_log to authenticated;
revoke all on public.billing_invoice_sequences from public, anon, authenticated;
revoke insert, update, delete on public.restaurant_billing_profiles, public.menu_item_tax_rates from public, anon, authenticated;
revoke insert, update, delete on public.bills, public.bill_orders, public.bill_items, public.bill_payments from public, anon, authenticated;
revoke insert, update, delete on public.billing_audit_log from public, anon, authenticated;

create function public.save_restaurant_billing_profile(
  p_restaurant_id uuid,
  p_legal_name text,
  p_trade_name text,
  p_gstin text,
  p_state_code text,
  p_registration_type text,
  p_address text,
  p_invoice_prefix text,
  p_financial_year_start_month integer,
  p_timezone text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
begin
  if not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin', 'manager']) then
    raise exception 'You do not have permission to change billing settings';
  end if;

  if p_legal_name is null or char_length(btrim(p_legal_name)) not between 1 and 120
    or p_trade_name is null or char_length(btrim(p_trade_name)) > 120
    or p_address is null or char_length(btrim(p_address)) not between 1 and 300 then
    raise exception 'Billing identity fields exceed their allowed lengths';
  end if;

  if p_registration_type not in ('regular', 'composition', 'unregistered') then
    raise exception 'Unsupported GST registration type';
  end if;

  if p_invoice_prefix is null or char_length(btrim(p_invoice_prefix)) not between 1 and 12
    or p_invoice_prefix !~ '^[A-Za-z0-9-]+$' then
    raise exception 'Invoice prefix must use 1 to 12 letters, numbers, or hyphens';
  end if;

  if p_financial_year_start_month is null or p_financial_year_start_month not between 1 and 12 then
    raise exception 'Financial year start month must be between 1 and 12';
  end if;

  if p_timezone is null or not exists (
    select 1 from pg_timezone_names where name = p_timezone
  ) then
    raise exception 'Choose a valid timezone';
  end if;

  if p_state_code is not null and p_state_code !~ '^[0-9]{2}$' then
    raise exception 'State code must contain two digits';
  end if;

  if p_registration_type <> 'unregistered' and (
    p_gstin is null or p_gstin !~ '^[0-9A-Z]{15}$'
    or p_state_code is null or left(p_gstin, 2) <> p_state_code
  ) then
    raise exception 'Registered GST profiles need a valid GSTIN and matching state code';
  end if;

  if p_registration_type = 'unregistered' and p_gstin is not null then
    raise exception 'Choose a registered GST type when providing a GSTIN';
  end if;

  insert into public.restaurant_billing_profiles (
    restaurant_id, legal_name, trade_name, gstin, state_code, registration_type,
    address, invoice_prefix, financial_year_start_month, timezone, updated_at
  )
  values (
    p_restaurant_id, btrim(p_legal_name), btrim(p_trade_name), nullif(btrim(p_gstin), ''),
    p_state_code, p_registration_type, btrim(p_address), upper(btrim(p_invoice_prefix)),
    p_financial_year_start_month, p_timezone, now()
  )
  on conflict (restaurant_id) do update
  set legal_name = excluded.legal_name,
      trade_name = excluded.trade_name,
      gstin = excluded.gstin,
      state_code = excluded.state_code,
      registration_type = excluded.registration_type,
      address = excluded.address,
      invoice_prefix = excluded.invoice_prefix,
      financial_year_start_month = excluded.financial_year_start_month,
      timezone = excluded.timezone,
      updated_at = now();

  return p_restaurant_id;
end;
$$;

create function public.set_menu_item_tax_rate(
  p_menu_item_id uuid,
  p_tax_rate_bps integer,
  p_price_includes_tax boolean,
  p_hsn_sac_code text,
  p_effective_from date default current_date
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_next_effective_from date;
  v_rate_id uuid;
begin
  select restaurant_id
  into v_restaurant_id
  from public.menu_items
  where id = p_menu_item_id
  for update;

  if not found then
    raise exception 'Menu item was not found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager']) then
    raise exception 'You do not have permission to set menu tax';
  end if;

  if p_tax_rate_bps is null or p_tax_rate_bps not between 0 and 10000 then
    raise exception 'Tax rate must be between 0 and 100 percent';
  end if;

  if p_price_includes_tax is null then
    raise exception 'Choose whether the menu price includes tax';
  end if;

  if p_hsn_sac_code is not null and char_length(btrim(p_hsn_sac_code)) not between 1 and 16 then
    raise exception 'HSN/SAC code cannot exceed 16 characters';
  end if;

  if p_effective_from is null or p_effective_from < current_date then
    raise exception 'Tax rates cannot be backdated';
  end if;

  if exists (
    select 1 from public.menu_item_tax_rates
    where restaurant_id = v_restaurant_id
      and menu_item_id = p_menu_item_id
      and effective_from = p_effective_from
  ) then
    raise exception 'A tax rate already starts on this date; choose a later effective date';
  end if;

  select min(effective_from)
  into v_next_effective_from
  from public.menu_item_tax_rates
  where restaurant_id = v_restaurant_id
    and menu_item_id = p_menu_item_id
    and effective_from > p_effective_from;

  update public.menu_item_tax_rates
  set effective_to = p_effective_from - 1
  where restaurant_id = v_restaurant_id
    and menu_item_id = p_menu_item_id
    and effective_from < p_effective_from
    and (effective_to is null or effective_to >= p_effective_from);

  insert into public.menu_item_tax_rates (
    restaurant_id, menu_item_id, effective_from, effective_to, tax_rate_bps,
    price_includes_tax, hsn_sac_code, created_by
  )
  values (
    v_restaurant_id, p_menu_item_id, p_effective_from,
    case when v_next_effective_from is null then null else v_next_effective_from - 1 end,
    p_tax_rate_bps, p_price_includes_tax, nullif(btrim(p_hsn_sac_code), ''), auth.uid()
  )
  returning id into v_rate_id;

  return v_rate_id;
end;
$$;

create function public.create_bill(
  p_order_ids uuid[],
  p_allocations jsonb,
  p_idempotency_key uuid,
  p_split_type text default 'none',
  p_split_count integer default 1,
  p_customer_name text default '',
  p_customer_phone text default '',
  p_customer_gstin text default null,
  p_customer_state_code text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order record;
  v_item record;
  v_allocation jsonb;
  v_allocations jsonb;
  v_restaurant_id uuid;
  v_table_session_id uuid;
  v_has_first_order boolean := false;
  v_seen_order_ids uuid[] := array[]::uuid[];
  v_seen_item_ids uuid[] := array[]::uuid[];
  v_profile record;
  v_invoice_date date;
  v_financial_year_start date;
  v_financial_year integer;
  v_invoice_sequence bigint;
  v_invoice_number text;
  v_customer_state_code text;
  v_invoice_type text;
  v_request_hash bytea;
  v_existing_bill_id uuid;
  v_existing_hash bytea;
  v_bill_id uuid;
  v_order_id uuid;
  v_order_item_id uuid;
  v_quantity integer;
  v_already_billed integer;
  v_tax_rate_id uuid;
  v_tax_rate_bps integer;
  v_price_includes_tax boolean;
  v_hsn_sac_code text;
  v_item_subtotal bigint;
  v_taxable_value bigint;
  v_tax_amount bigint;
  v_cgst bigint;
  v_sgst bigint;
  v_igst bigint;
  v_line_total bigint;
  v_subtotal_total bigint := 0;
  v_taxable_total bigint := 0;
  v_cgst_total bigint := 0;
  v_sgst_total bigint := 0;
  v_igst_total bigint := 0;
  v_grand_total bigint := 0;
  v_item_count integer := 0;
begin
  if p_idempotency_key is null then
    raise exception 'An idempotency key is required to issue a bill';
  end if;

  if p_order_ids is null or cardinality(p_order_ids) not between 1 and 50
    or array_position(p_order_ids, null) is not null then
    raise exception 'Select between 1 and 50 valid orders';
  end if;

  if jsonb_typeof(p_allocations) is distinct from 'array' then
    raise exception 'Bill item allocations must be a list';
  end if;

  if jsonb_array_length(p_allocations) > 500 then
    raise exception 'Bill item allocations must be a list of at most 500 entries';
  end if;

  if p_split_type is null or p_split_type not in ('none', 'items', 'equal') then
    raise exception 'Unsupported bill split type';
  end if;

  if p_split_count is null then
    raise exception 'Split count is required';
  elsif p_split_type = 'equal' and p_split_count not between 2 and 20 then
    raise exception 'Equal split count must be between 2 and 20';
  elsif p_split_type <> 'equal' and p_split_count <> 1 then
    raise exception 'Only equal splits can have multiple shares';
  end if;

  if p_customer_name is null or char_length(btrim(p_customer_name)) > 120
    or p_customer_phone is null or char_length(btrim(p_customer_phone)) > 20 then
    raise exception 'Customer details exceed their allowed lengths';
  end if;

  if p_customer_gstin is not null and p_customer_gstin !~ '^[0-9A-Z]{15}$' then
    raise exception 'Customer GSTIN must contain 15 uppercase letters or digits';
  end if;

  if p_customer_state_code is not null and p_customer_state_code !~ '^[0-9]{2}$' then
    raise exception 'Customer state code must contain two digits';
  end if;

  for v_order in
    select id, restaurant_id, table_session_id, status
    from public.orders
    where id = any(p_order_ids)
    order by id
    for update
  loop
    if v_order.status = 'cancelled' then
      raise exception 'Cancelled orders cannot be billed';
    end if;

    if not v_has_first_order then
      v_restaurant_id := v_order.restaurant_id;
      v_table_session_id := v_order.table_session_id;
      v_has_first_order := true;
    elsif v_order.restaurant_id <> v_restaurant_id
      or v_order.table_session_id is distinct from v_table_session_id then
      raise exception 'A bill can include orders from only one restaurant and table session';
    end if;

    v_seen_order_ids := array_append(v_seen_order_ids, v_order.id);
  end loop;

  if cardinality(v_seen_order_ids) <> cardinality(p_order_ids)
    or cardinality(v_seen_order_ids) <> (
      select count(distinct order_id) from unnest(p_order_ids) as orders(order_id)
    ) then
    raise exception 'One or more selected orders are missing or duplicated';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'waiter']) then
    raise exception 'You do not have permission to issue bills';
  end if;

  select *
  into v_profile
  from public.restaurant_billing_profiles
  where restaurant_id = v_restaurant_id
  for update;

  if not found then
    raise exception 'Billing profile is not configured for this restaurant';
  end if;
  if char_length(btrim(v_profile.legal_name)) = 0
    or char_length(btrim(v_profile.address)) = 0 then
    raise exception 'Complete the legal name and business address in billing settings before issuing invoices';
  end if;

  v_invoice_date := timezone(v_profile.timezone, now())::date;
  v_customer_state_code := coalesce(p_customer_state_code, v_profile.state_code);
  if p_customer_gstin is not null and p_customer_state_code is not null
    and left(p_customer_gstin, 2) <> p_customer_state_code then
    raise exception 'Customer GSTIN and state code do not match';
  end if;

  if v_profile.registration_type = 'regular' then
    if v_profile.state_code is null or v_profile.gstin is null then
      raise exception 'Complete the restaurant GST profile before issuing tax invoices';
    end if;
    if v_customer_state_code is null then
      raise exception 'Choose a place-of-supply state before issuing this bill';
    end if;
  end if;

  v_invoice_type := case
    when v_profile.registration_type = 'regular' then 'tax_invoice'
    else 'bill_of_supply'
  end;
  v_financial_year := extract(year from v_invoice_date)::integer;
  if extract(month from v_invoice_date)::integer < v_profile.financial_year_start_month then
    v_financial_year := v_financial_year - 1;
  end if;
  v_financial_year_start := make_date(v_financial_year, v_profile.financial_year_start_month, 1);
  v_request_hash := extensions.digest(
    convert_to(
      array_to_string(p_order_ids, ',') || '|' || p_allocations::text || '|' ||
      p_split_type || '|' || p_split_count::text || '|' || coalesce(p_customer_name, '') || '|' ||
      coalesce(p_customer_phone, '') || '|' || coalesce(p_customer_gstin, '') || '|' ||
      coalesce(p_customer_state_code, ''),
      'UTF8'
    ),
    'sha256'
  );

  select id, request_hash
  into v_existing_bill_id, v_existing_hash
  from public.bills
  where restaurant_id = v_restaurant_id
    and idempotency_key = p_idempotency_key;

  if found then
    if v_existing_hash <> v_request_hash then
      raise exception 'This idempotency key was already used for a different bill';
    end if;
    return v_existing_bill_id;
  end if;

  if jsonb_array_length(p_allocations) = 0 then
    select coalesce(
      jsonb_agg(jsonb_build_object('order_item_id', remaining.id, 'quantity', remaining.remaining_quantity)),
      '[]'::jsonb
    )
    into v_allocations
    from (
      select item.id,
        item.quantity - coalesce(sum(
          case when bill.status <> 'void' then bill_item.quantity else 0 end
        ), 0)::integer as remaining_quantity
      from public.order_items item
      left join public.bill_items bill_item on bill_item.order_item_id = item.id
      left join public.bills bill on bill.id = bill_item.bill_id
      where item.order_id = any(p_order_ids)
        and item.kitchen_status <> 'cancelled'
      group by item.id, item.quantity
      having item.quantity > coalesce(sum(
        case when bill.status <> 'void' then bill_item.quantity else 0 end
      ), 0)
    ) remaining;
  else
    v_allocations := p_allocations;
  end if;

  if jsonb_array_length(v_allocations) = 0 then
    raise exception 'There are no unbilled order items to invoice';
  end if;

  insert into public.billing_invoice_sequences (restaurant_id, financial_year_start, next_number)
  values (v_restaurant_id, v_financial_year_start, 2)
  on conflict (restaurant_id, financial_year_start) do update
    set next_number = public.billing_invoice_sequences.next_number + 1
  returning next_number - 1 into v_invoice_sequence;

  v_invoice_number := v_profile.invoice_prefix || '/' ||
    v_financial_year::text || '-' || right((v_financial_year + 1)::text, 2) || '/' ||
    lpad(v_invoice_sequence::text, 6, '0');

  insert into public.bills (
    restaurant_id, table_session_id, invoice_number, invoice_date, financial_year_start,
    invoice_type, split_type, split_count, seller_legal_name, seller_trade_name, seller_gstin,
    seller_state_code, seller_address, customer_name, customer_phone, customer_gstin,
    place_of_supply_state_code, idempotency_key, request_hash, created_by
  )
  values (
    v_restaurant_id, v_table_session_id, v_invoice_number, v_invoice_date, v_financial_year_start,
    v_invoice_type, p_split_type, p_split_count, v_profile.legal_name, v_profile.trade_name,
    v_profile.gstin, v_profile.state_code, v_profile.address, btrim(p_customer_name),
    btrim(p_customer_phone), p_customer_gstin, v_customer_state_code,
    p_idempotency_key, v_request_hash, auth.uid()
  )
  returning id into v_bill_id;

  insert into public.bill_orders (restaurant_id, bill_id, order_id)
  select v_restaurant_id, v_bill_id, order_id
  from unnest(p_order_ids) as selected_orders(order_id);

  for v_allocation in select value from jsonb_array_elements(v_allocations) as allocations(value)
  loop
    if jsonb_typeof(v_allocation) is distinct from 'object' then
      raise exception 'Each bill allocation must be an object';
    end if;

    begin
      v_order_item_id := (v_allocation ->> 'order_item_id')::uuid;
      v_quantity := (v_allocation ->> 'quantity')::integer;
    exception
      when invalid_text_representation or numeric_value_out_of_range then
        raise exception 'Bill allocation needs a valid order item and quantity';
    end;

    if v_order_item_id is null or v_quantity is null or v_quantity not between 1 and 99 then
      raise exception 'Bill allocation quantity must be between 1 and 99';
    end if;

    if v_order_item_id = any(v_seen_item_ids) then
      raise exception 'An order item can appear only once in a bill';
    end if;
    v_seen_item_ids := array_append(v_seen_item_ids, v_order_item_id);

    select item.id, item.order_id, item.quantity, item.kitchen_status, item.name_snapshot,
      item.unit_price_minor, item.notes, item.modifiers
    into v_item
    from public.order_items item
    where item.id = v_order_item_id
      and item.order_id = any(p_order_ids)
    for update;

    if not found then
      raise exception 'An allocated item does not belong to the selected orders';
    end if;
    if v_item.kitchen_status = 'cancelled' then
      raise exception 'Cancelled order items cannot be billed';
    end if;

    select coalesce(sum(bill_item.quantity), 0)::integer
    into v_already_billed
    from public.bill_items bill_item
    join public.bills bill on bill.id = bill_item.bill_id
    where bill_item.order_item_id = v_order_item_id
      and bill.status <> 'void';

    if v_quantity > v_item.quantity - v_already_billed then
      raise exception 'The selected quantity exceeds the item quantity still due';
    end if;

    v_tax_rate_id := null;
    v_tax_rate_bps := 0;
    v_price_includes_tax := false;
    v_hsn_sac_code := null;
    if v_profile.registration_type = 'regular' then
      select rate.id, rate.tax_rate_bps, rate.price_includes_tax, rate.hsn_sac_code
      into v_tax_rate_id, v_tax_rate_bps, v_price_includes_tax, v_hsn_sac_code
      from public.menu_item_tax_rates rate
      where rate.restaurant_id = v_restaurant_id
        and rate.menu_item_id = (
          select order_item.menu_item_id
          from public.order_items order_item
          where order_item.id = v_order_item_id
        )
        and rate.effective_from <= v_invoice_date
        and (rate.effective_to is null or rate.effective_to >= v_invoice_date)
      order by rate.effective_from desc
      limit 1;

      if not found then
        raise exception 'Set an effective GST rate for every item before issuing a tax invoice';
      end if;
      if v_hsn_sac_code is null then
        raise exception 'Set an HSN/SAC code for every taxable menu item before invoicing';
      end if;
    end if;

    v_item_subtotal := v_item.unit_price_minor::bigint * v_quantity;
    if v_tax_rate_bps = 0 then
      v_tax_amount := 0;
      v_taxable_value := v_item_subtotal;
      v_line_total := v_item_subtotal;
    elsif v_price_includes_tax then
      v_tax_amount := round(
        v_item_subtotal::numeric * v_tax_rate_bps / (10000 + v_tax_rate_bps)
      )::bigint;
      v_taxable_value := v_item_subtotal - v_tax_amount;
      v_line_total := v_item_subtotal;
    else
      v_taxable_value := v_item_subtotal;
      v_tax_amount := round(v_taxable_value::numeric * v_tax_rate_bps / 10000)::bigint;
      v_line_total := v_item_subtotal + v_tax_amount;
    end if;

    v_cgst := 0;
    v_sgst := 0;
    v_igst := 0;
    if v_tax_amount > 0 then
      if v_customer_state_code = v_profile.state_code then
        v_cgst := v_tax_amount / 2;
        v_sgst := v_tax_amount - v_cgst;
      else
        v_igst := v_tax_amount;
      end if;
    end if;

    insert into public.bill_items (
      restaurant_id, bill_id, order_id, order_item_id, quantity, name_snapshot,
      notes_snapshot, modifiers_snapshot, hsn_sac_code, tax_rate_bps, price_includes_tax,
      item_subtotal_minor, taxable_value_minor, cgst_minor, sgst_minor, igst_minor,
      tax_minor, line_total_minor, tax_rate_id
    )
    values (
      v_restaurant_id, v_bill_id, v_item.order_id, v_order_item_id, v_quantity,
      v_item.name_snapshot, v_item.notes, v_item.modifiers, v_hsn_sac_code,
      v_tax_rate_bps, v_price_includes_tax, v_item_subtotal, v_taxable_value,
      v_cgst, v_sgst, v_igst, v_tax_amount, v_line_total, v_tax_rate_id
    );

    v_subtotal_total := v_subtotal_total + v_item_subtotal;
    v_taxable_total := v_taxable_total + v_taxable_value;
    v_cgst_total := v_cgst_total + v_cgst;
    v_sgst_total := v_sgst_total + v_sgst;
    v_igst_total := v_igst_total + v_igst;
    v_grand_total := v_grand_total + v_line_total;
    v_item_count := v_item_count + 1;
  end loop;

  if v_item_count = 0 then
    raise exception 'Select at least one order item to issue a bill';
  end if;

  update public.bills
  set item_subtotal_minor = v_subtotal_total,
      taxable_subtotal_minor = v_taxable_total,
      cgst_minor = v_cgst_total,
      sgst_minor = v_sgst_total,
      igst_minor = v_igst_total,
      total_minor = v_grand_total
  where id = v_bill_id;

  insert into public.billing_audit_log (restaurant_id, bill_id, action, details, performed_by)
  values (
    v_restaurant_id, v_bill_id, 'bill_issued',
    jsonb_build_object('invoice_number', v_invoice_number, 'total_minor', v_grand_total,
      'split_type', p_split_type, 'split_count', p_split_count),
    auth.uid()
  );

  return v_bill_id;
end;
$$;

create function public.record_bill_payment(
  p_bill_id uuid,
  p_amount_minor bigint,
  p_method text,
  p_idempotency_key uuid,
  p_share_number integer default null,
  p_reference text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_bill record;
  v_existing_id uuid;
  v_existing_amount bigint;
  v_existing_method text;
  v_existing_share integer;
  v_existing_reference text;
  v_total_paid bigint;
  v_share_paid bigint;
  v_share_due bigint;
  v_payment_id uuid;
begin
  if p_idempotency_key is null then
    raise exception 'An idempotency key is required for payment recording';
  end if;
  if p_amount_minor is null or p_amount_minor <= 0 then
    raise exception 'Payment amount must be greater than zero';
  end if;
  if p_method is null or p_method not in ('cash', 'card', 'upi') then
    raise exception 'Choose cash, card, or UPI for a manually recorded payment';
  end if;
  if p_reference is not null and char_length(p_reference) > 100 then
    raise exception 'Payment reference cannot exceed 100 characters';
  end if;

  select *
  into v_bill
  from public.bills
  where id = p_bill_id
  for update;

  if not found then
    raise exception 'Bill was not found';
  end if;
  if not public.has_restaurant_role(v_bill.restaurant_id, array['owner', 'admin', 'manager', 'cashier']) then
    raise exception 'You do not have permission to record bill payments';
  end if;
  if v_bill.status = 'void' then
    raise exception 'A void bill cannot accept payments';
  end if;

  select id, amount_minor, method, share_number, reference
  into v_existing_id, v_existing_amount, v_existing_method, v_existing_share, v_existing_reference
  from public.bill_payments
  where bill_id = p_bill_id and idempotency_key = p_idempotency_key;
  if found then
    if v_existing_amount <> p_amount_minor or v_existing_method <> p_method
      or v_existing_share is distinct from p_share_number
      or v_existing_reference is distinct from p_reference then
      raise exception 'This idempotency key was already used for a different payment';
    end if;
    return v_existing_id;
  end if;

  select coalesce(sum(amount_minor), 0)
  into v_total_paid
  from public.bill_payments
  where bill_id = p_bill_id;
  if p_amount_minor > v_bill.total_minor - v_total_paid then
    raise exception 'Payment exceeds the outstanding bill balance';
  end if;

  if v_bill.split_type = 'equal' then
    if p_share_number is null or p_share_number not between 1 and v_bill.split_count then
      raise exception 'Choose a valid share number for this equal split';
    end if;
    v_share_due := v_bill.total_minor / v_bill.split_count;
    if p_share_number <= v_bill.total_minor % v_bill.split_count then
      v_share_due := v_share_due + 1;
    end if;
    select coalesce(sum(amount_minor), 0)
    into v_share_paid
    from public.bill_payments
    where bill_id = p_bill_id and share_number = p_share_number;
    if p_amount_minor > v_share_due - v_share_paid then
      raise exception 'Payment exceeds the remaining amount for this share';
    end if;
  elsif p_share_number is not null then
    raise exception 'Share number is only valid for an equal-split bill';
  end if;

  insert into public.bill_payments (
    restaurant_id, bill_id, method, amount_minor, reference, share_number,
    idempotency_key, recorded_by
  )
  values (
    v_bill.restaurant_id, p_bill_id, p_method, p_amount_minor,
    nullif(btrim(p_reference), ''), p_share_number, p_idempotency_key, auth.uid()
  )
  returning id into v_payment_id;

  v_total_paid := v_total_paid + p_amount_minor;
  if v_total_paid = v_bill.total_minor then
    update public.bills
    set status = 'paid', paid_at = now()
    where id = p_bill_id;
  end if;

  insert into public.billing_audit_log (restaurant_id, bill_id, action, details, performed_by)
  values (
    v_bill.restaurant_id, p_bill_id, 'payment_recorded',
    jsonb_build_object('payment_id', v_payment_id, 'amount_minor', p_amount_minor,
      'method', p_method, 'share_number', p_share_number),
    auth.uid()
  );

  return v_payment_id;
end;
$$;

create function public.void_unpaid_bill(p_bill_id uuid, p_reason text)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_bill record;
begin
  if p_reason is null or char_length(btrim(p_reason)) not between 3 and 300 then
    raise exception 'Provide a reason between 3 and 300 characters';
  end if;

  select *
  into v_bill
  from public.bills
  where id = p_bill_id
  for update;

  if not found then
    raise exception 'Bill was not found';
  end if;
  if not public.has_restaurant_role(v_bill.restaurant_id, array['owner', 'admin', 'manager']) then
    raise exception 'Only a manager can void an unpaid bill';
  end if;
  if v_bill.status <> 'open' then
    raise exception 'Only an open bill can be voided; paid bills require a refund or credit note';
  end if;
  if exists (select 1 from public.bill_payments where bill_id = p_bill_id) then
    raise exception 'A bill with recorded payments cannot be voided';
  end if;

  update public.bills
  set status = 'void', voided_at = now(), voided_by = auth.uid(), void_reason = btrim(p_reason)
  where id = p_bill_id;

  insert into public.billing_audit_log (restaurant_id, bill_id, action, details, performed_by)
  values (
    v_bill.restaurant_id, p_bill_id, 'bill_voided',
    jsonb_build_object('invoice_number', v_bill.invoice_number, 'reason', btrim(p_reason)),
    auth.uid()
  );

  return p_bill_id;
end;
$$;

revoke all on function public.save_restaurant_billing_profile(uuid, text, text, text, text, text, text, text, integer, text)
  from public, anon, authenticated;
revoke all on function public.set_menu_item_tax_rate(uuid, integer, boolean, text, date)
  from public, anon, authenticated;
revoke all on function public.create_bill(uuid[], jsonb, uuid, text, integer, text, text, text, text)
  from public, anon, authenticated;
revoke all on function public.record_bill_payment(uuid, bigint, text, uuid, integer, text)
  from public, anon, authenticated;
revoke all on function public.void_unpaid_bill(uuid, text)
  from public, anon, authenticated;

grant execute on function public.save_restaurant_billing_profile(uuid, text, text, text, text, text, text, text, integer, text)
  to authenticated;
grant execute on function public.set_menu_item_tax_rate(uuid, integer, boolean, text, date)
  to authenticated;
grant execute on function public.create_bill(uuid[], jsonb, uuid, text, integer, text, text, text, text)
  to authenticated;
grant execute on function public.record_bill_payment(uuid, bigint, text, uuid, integer, text)
  to authenticated;
grant execute on function public.void_unpaid_bill(uuid, text)
  to authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin
      alter publication supabase_realtime add table public.bills;
    exception when duplicate_object then null;
    end;
    begin
      alter publication supabase_realtime add table public.bill_payments;
    exception when duplicate_object then null;
    end;
  end if;
end;
$$;
