create extension if not exists pgcrypto with schema extensions;

alter table public.restaurants
  add column qr_ordering_mode text not null default 'waiter_free'
    check (qr_ordering_mode in ('waiter_assisted', 'hybrid', 'waiter_free')),
  add column qr_first_order_approval boolean not null default true;

create table public.restaurant_floors (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 60),
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  unique (restaurant_id, id),
  unique (restaurant_id, name)
);

create table public.restaurant_tables (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  floor_id uuid not null,
  label text not null check (char_length(btrim(label)) between 1 and 40),
  capacity integer not null default 4 check (capacity between 1 and 30),
  status text not null default 'free'
    check (status in ('free', 'occupied', 'ordered', 'served', 'bill_requested', 'cleaning')),
  qr_enabled boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, id),
  unique (restaurant_id, floor_id, label),
  foreign key (restaurant_id, floor_id)
    references public.restaurant_floors (restaurant_id, id)
);

create table public.table_sessions (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  table_id uuid not null,
  guest_count integer not null check (guest_count between 1 and 30),
  guest_label text not null default '' check (char_length(guest_label) <= 60),
  guest_phone text,
  phone_consent boolean not null default false,
  opened_by uuid references auth.users(id) on delete set null,
  opened_from text not null check (opened_from in ('staff', 'qr')),
  opened_at timestamptz not null default now(),
  closed_at timestamptz,
  unique (restaurant_id, id),
  foreign key (restaurant_id, table_id)
    references public.restaurant_tables (restaurant_id, id),
  check (guest_phone is null or phone_consent),
  check (closed_at is null or closed_at >= opened_at)
);

create unique index table_sessions_one_open_per_table_idx
  on public.table_sessions (table_id)
  where closed_at is null;

create table public.table_qr_tokens (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  table_id uuid not null,
  token_hash bytea not null unique,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  revoked_at timestamptz,
  foreign key (restaurant_id, table_id)
    references public.restaurant_tables (restaurant_id, id) on delete cascade,
  check (expires_at > created_at),
  check (revoked_at is null or revoked_at >= created_at)
);

create unique index table_qr_tokens_one_active_per_table_idx
  on public.table_qr_tokens (table_id)
  where revoked_at is null;

create table public.guest_sessions (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  table_session_id uuid not null,
  guest_label text not null default '' check (char_length(guest_label) <= 60),
  token_hash bytea not null unique,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  last_seen_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (restaurant_id, id),
  foreign key (restaurant_id, table_session_id)
    references public.table_sessions (restaurant_id, id) on delete cascade,
  check (expires_at > created_at),
  check (revoked_at is null or revoked_at >= created_at)
);

create table public.service_requests (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  table_id uuid not null,
  table_session_id uuid not null,
  guest_session_id uuid references public.guest_sessions(id) on delete set null,
  request_type text not null check (request_type in ('waiter', 'water', 'bill')),
  status text not null default 'open' check (status in ('open', 'completed', 'cancelled')),
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolved_by uuid references auth.users(id),
  foreign key (restaurant_id, table_id)
    references public.restaurant_tables (restaurant_id, id),
  foreign key (restaurant_id, table_session_id)
    references public.table_sessions (restaurant_id, id),
  check (
    (status = 'open' and resolved_at is null and resolved_by is null)
    or (status <> 'open' and resolved_at is not null)
  )
);

alter table public.orders
  alter column created_by drop not null,
  add column table_id uuid,
  add column table_session_id uuid,
  add column guest_session_id uuid,
  add column idempotency_key uuid,
  add constraint orders_restaurant_table_fk
    foreign key (restaurant_id, table_id)
    references public.restaurant_tables (restaurant_id, id),
  add constraint orders_restaurant_table_session_fk
    foreign key (restaurant_id, table_session_id)
    references public.table_sessions (restaurant_id, id),
  add constraint orders_restaurant_guest_session_fk
    foreign key (restaurant_id, guest_session_id)
    references public.guest_sessions (restaurant_id, id),
  add constraint orders_table_session_pair_check
    check ((table_id is null) = (table_session_id is null));

create unique index orders_guest_idempotency_idx
  on public.orders (guest_session_id, idempotency_key)
  where guest_session_id is not null and idempotency_key is not null;

create table public.guest_order_submissions (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  table_session_id uuid not null,
  guest_session_id uuid not null,
  idempotency_key uuid not null,
  guest_label text not null default '' check (char_length(guest_label) <= 60),
  items jsonb not null check (jsonb_typeof(items) = 'array'),
  status text not null check (status in ('pending_approval', 'accepted', 'rejected')),
  order_id uuid,
  submitted_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolved_by uuid references auth.users(id),
  unique (guest_session_id, idempotency_key),
  foreign key (restaurant_id, table_session_id)
    references public.table_sessions (restaurant_id, id),
  foreign key (restaurant_id, guest_session_id)
    references public.guest_sessions (restaurant_id, id),
  foreign key (restaurant_id, order_id)
    references public.orders (restaurant_id, id),
  check (
    (status = 'pending_approval' and order_id is null and resolved_at is null)
    or (status = 'accepted' and order_id is not null and resolved_at is not null)
    or (status = 'rejected' and order_id is null and resolved_at is not null)
  )
);

create index restaurant_tables_floor_status_idx
  on public.restaurant_tables (restaurant_id, floor_id, status, label);
create index table_sessions_restaurant_opened_idx
  on public.table_sessions (restaurant_id, opened_at desc);
create index service_requests_open_idx
  on public.service_requests (restaurant_id, created_at desc)
  where status = 'open';
create index guest_sessions_table_session_idx
  on public.guest_sessions (restaurant_id, table_session_id, created_at desc);
create index guest_order_submissions_pending_idx
  on public.guest_order_submissions (restaurant_id, submitted_at desc)
  where status = 'pending_approval';

alter table public.restaurant_floors enable row level security;
alter table public.restaurant_tables enable row level security;
alter table public.table_sessions enable row level security;
alter table public.table_qr_tokens enable row level security;
alter table public.guest_sessions enable row level security;
alter table public.service_requests enable row level security;
alter table public.guest_order_submissions enable row level security;

create policy "Members can read restaurant floors"
on public.restaurant_floors for select to authenticated
using (public.is_restaurant_member(restaurant_id));

create policy "Managers can add restaurant floors"
on public.restaurant_floors for insert to authenticated
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Managers can update restaurant floors"
on public.restaurant_floors for update to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']))
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Managers can remove restaurant floors"
on public.restaurant_floors for delete to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Members can read restaurant tables"
on public.restaurant_tables for select to authenticated
using (public.is_restaurant_member(restaurant_id));

create policy "Managers can add restaurant tables"
on public.restaurant_tables for insert to authenticated
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Managers can update restaurant tables"
on public.restaurant_tables for update to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']))
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Managers can remove free restaurant tables"
on public.restaurant_tables for delete to authenticated
using (
  public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager'])
  and status = 'free'
);

create policy "Members can read table sessions"
on public.table_sessions for select to authenticated
using (public.is_restaurant_member(restaurant_id));

create policy "Members can read service requests"
on public.service_requests for select to authenticated
using (public.is_restaurant_member(restaurant_id));

create policy "Members can read guest order submissions"
on public.guest_order_submissions for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'waiter']));

grant select, insert, update, delete on public.restaurant_floors to authenticated;
grant select, insert, update, delete on public.restaurant_tables to authenticated;
grant select on public.table_sessions, public.service_requests, public.guest_order_submissions to authenticated;
revoke all on public.table_qr_tokens, public.guest_sessions from public, anon, authenticated;
revoke all on public.guest_order_submissions from public, anon, authenticated;
grant select on public.guest_order_submissions to authenticated;

create function public.open_table_session(
  p_restaurant_id uuid,
  p_table_id uuid,
  p_guest_count integer,
  p_guest_label text default ''
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_session_id uuid;
  v_table_status text;
begin
  if not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin', 'manager', 'waiter']) then
    raise exception 'You do not have permission to open this table';
  end if;

  if p_guest_count is null or p_guest_count not between 1 and 30 then
    raise exception 'Guest count must be between 1 and 30';
  end if;

  if p_guest_label is null or char_length(p_guest_label) > 60 then
    raise exception 'Guest label cannot exceed 60 characters';
  end if;

  select status
  into v_table_status
  from public.restaurant_tables
  where id = p_table_id and restaurant_id = p_restaurant_id
  for update;

  if not found then
    raise exception 'Table was not found for this restaurant';
  end if;

  if v_table_status = 'cleaning' then
    raise exception 'The table must be marked clean before opening a new session';
  end if;

  select id
  into v_session_id
  from public.table_sessions
  where table_id = p_table_id and closed_at is null
  for update;

  if v_session_id is not null then
    return v_session_id;
  end if;

  insert into public.table_sessions (
    restaurant_id, table_id, guest_count, guest_label, opened_by, opened_from
  )
  values (
    p_restaurant_id, p_table_id, p_guest_count, btrim(p_guest_label), auth.uid(), 'staff'
  )
  returning id into v_session_id;

  update public.restaurant_tables
  set status = 'occupied', updated_at = now()
  where id = p_table_id;

  return v_session_id;
end;
$$;

create function public.close_table_session(p_table_session_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_table_id uuid;
begin
  select restaurant_id, table_id
  into v_restaurant_id, v_table_id
  from public.table_sessions
  where id = p_table_session_id and closed_at is null
  for update;

  if not found then
    raise exception 'Open table session was not found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'waiter']) then
    raise exception 'You do not have permission to close this table session';
  end if;

  if exists (
    select 1 from public.orders
    where table_session_id = p_table_session_id and status = 'active'
  ) then
    raise exception 'The table has an unsettled order and cannot be closed';
  end if;

  if exists (
    select 1 from public.guest_order_submissions
    where table_session_id = p_table_session_id and status = 'pending_approval'
  ) then
    raise exception 'The table has a guest order awaiting approval';
  end if;

  if exists (
    select 1 from public.service_requests
    where table_session_id = p_table_session_id and status = 'open'
  ) then
    raise exception 'The table has an open guest service request';
  end if;

  update public.table_sessions
  set closed_at = now()
  where id = p_table_session_id;

  update public.restaurant_tables
  set status = 'cleaning', updated_at = now()
  where id = v_table_id;

  update public.guest_sessions
  set revoked_at = now()
  where table_session_id = p_table_session_id and revoked_at is null;

  return v_table_id;
end;
$$;

create function public.mark_table_clean(p_table_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
begin
  select restaurant_id
  into v_restaurant_id
  from public.restaurant_tables
  where id = p_table_id and status = 'cleaning'
  for update;

  if not found then
    raise exception 'Table is not awaiting cleaning';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'waiter']) then
    raise exception 'You do not have permission to mark this table clean';
  end if;

  update public.restaurant_tables
  set status = 'free', updated_at = now()
  where id = p_table_id;

  return p_table_id;
end;
$$;

create function public.set_table_qr_enabled(p_table_id uuid, p_enabled boolean)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
begin
  select restaurant_id
  into v_restaurant_id
  from public.restaurant_tables
  where id = p_table_id
  for update;

  if not found then
    raise exception 'Table was not found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager']) then
    raise exception 'You do not have permission to change QR access';
  end if;

  update public.restaurant_tables
  set qr_enabled = p_enabled, updated_at = now()
  where id = p_table_id;

  if not p_enabled then
    update public.table_qr_tokens
    set revoked_at = now()
    where table_id = p_table_id and revoked_at is null;

    update public.guest_sessions guest
    set revoked_at = now()
    from public.table_sessions table_session
    where table_session.table_id = p_table_id
      and table_session.closed_at is null
      and guest.table_session_id = table_session.id
      and guest.revoked_at is null;
  end if;

  return p_enabled;
end;
$$;

create function public.rotate_table_qr_token(p_table_id uuid)
returns table (qr_token text, expires_at timestamptz)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_token text;
  v_expires_at timestamptz;
begin
  select restaurant_id
  into v_restaurant_id
  from public.restaurant_tables
  where id = p_table_id
  for update;

  if not found then
    raise exception 'Table was not found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager']) then
    raise exception 'You do not have permission to rotate this QR token';
  end if;

  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  v_expires_at := now() + interval '90 days';

  update public.table_qr_tokens
  set revoked_at = now()
  where table_id = p_table_id and revoked_at is null;

  insert into public.table_qr_tokens (
    restaurant_id, table_id, token_hash, created_by, expires_at
  )
  values (
    v_restaurant_id,
    p_table_id,
    extensions.digest(convert_to(v_token, 'UTF8'), 'sha256'),
    auth.uid(),
    v_expires_at
  );

  return query select v_token, v_expires_at;
end;
$$;

create function public.open_guest_session(
  p_qr_token text,
  p_guest_count integer,
  p_guest_label text default '',
  p_guest_phone text default null,
  p_phone_consent boolean default false
)
returns table (
  guest_session_id uuid,
  guest_token text,
  restaurant_name text,
  table_label text,
  table_session_id uuid,
  expires_at timestamptz
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_table_id uuid;
  v_restaurant_name text;
  v_table_label text;
  v_table_status text;
  v_session_id uuid;
  v_guest_session_id uuid;
  v_guest_token text;
  v_expires_at timestamptz;
  v_phone text;
begin
  if p_qr_token is null or p_qr_token !~ '^[0-9a-f]{64}$' then
    raise exception 'QR token is invalid';
  end if;

  if p_guest_count is null or p_guest_count not between 1 and 30 then
    raise exception 'Guest count must be between 1 and 30';
  end if;

  if p_guest_label is null or char_length(p_guest_label) > 60 then
    raise exception 'Guest label cannot exceed 60 characters';
  end if;

  if p_guest_phone is not null and not coalesce(p_phone_consent, false) then
    raise exception 'Phone number requires explicit guest consent';
  end if;

  if p_guest_phone is not null and char_length(btrim(p_guest_phone)) not between 7 and 20 then
    raise exception 'Guest phone number is invalid';
  end if;

  select table_row.restaurant_id, table_row.id, restaurant.name, table_row.label, table_row.status
  into v_restaurant_id, v_table_id, v_restaurant_name, v_table_label, v_table_status
  from public.table_qr_tokens qr
  join public.restaurant_tables table_row
    on table_row.id = qr.table_id and table_row.restaurant_id = qr.restaurant_id
  join public.restaurants restaurant on restaurant.id = qr.restaurant_id
  where qr.token_hash = extensions.digest(convert_to(p_qr_token, 'UTF8'), 'sha256')
    and qr.revoked_at is null
    and qr.expires_at > now()
    and table_row.qr_enabled
  for update of table_row;

  if not found then
    raise exception 'QR token is expired, revoked, or disabled';
  end if;

  if v_table_status = 'cleaning' then
    raise exception 'The table must be marked clean before starting a guest session';
  end if;

  select id
  into v_session_id
  from public.table_sessions
  where table_id = v_table_id and closed_at is null
  for update;

  if v_session_id is null then
    insert into public.table_sessions (
      restaurant_id, table_id, guest_count, guest_label, guest_phone, phone_consent, opened_from
    )
    values (
      v_restaurant_id,
      v_table_id,
      p_guest_count,
      btrim(p_guest_label),
      case when p_phone_consent then nullif(btrim(p_guest_phone), '') else null end,
      coalesce(p_phone_consent, false),
      'qr'
    )
    returning id into v_session_id;

    update public.restaurant_tables
    set status = 'occupied', updated_at = now()
    where id = v_table_id;
  end if;

  if (
    select count(*)
    from public.guest_sessions guest
    where guest.table_session_id = v_session_id
      and guest.created_at > now() - interval '10 minutes'
  ) >= 20 then
    raise exception 'Too many guest sessions were opened recently for this table';
  end if;

  v_guest_token := encode(extensions.gen_random_bytes(32), 'hex');
  v_expires_at := now() + interval '4 hours';

  insert into public.guest_sessions (
    restaurant_id, table_session_id, guest_label, token_hash, expires_at
  )
  values (
    v_restaurant_id,
    v_session_id,
    btrim(p_guest_label),
    extensions.digest(convert_to(v_guest_token, 'UTF8'), 'sha256'),
    v_expires_at
  )
  returning id into v_guest_session_id;

  return query
  select v_guest_session_id, v_guest_token, v_restaurant_name, v_table_label, v_session_id, v_expires_at;
end;
$$;

create function public.get_guest_session_context(p_guest_token text)
returns table (
  guest_session_id uuid,
  restaurant_id uuid,
  table_id uuid,
  table_session_id uuid,
  restaurant_name text,
  table_label text,
  table_status text
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select guest.id, guest.restaurant_id, table_session.table_id, table_session.id,
         restaurant.name, restaurant_table.label, restaurant_table.status
  from public.guest_sessions guest
  join public.table_sessions table_session
    on table_session.id = guest.table_session_id
    and table_session.restaurant_id = guest.restaurant_id
  join public.restaurant_tables restaurant_table
    on restaurant_table.id = table_session.table_id
    and restaurant_table.restaurant_id = table_session.restaurant_id
  join public.restaurants restaurant on restaurant.id = guest.restaurant_id
  where guest.token_hash = extensions.digest(convert_to(p_guest_token, 'UTF8'), 'sha256')
    and guest.revoked_at is null
    and guest.expires_at > now()
    and table_session.closed_at is null;
$$;

create function public.create_order_core(
  p_restaurant_id uuid,
  p_items jsonb,
  p_source text,
  p_table_label text,
  p_waiter_label text,
  p_created_by uuid,
  p_table_id uuid default null,
  p_table_session_id uuid default null,
  p_guest_session_id uuid default null,
  p_idempotency_key uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order_id uuid;
  v_display_number bigint;
  v_ticket_number bigint;
  v_item jsonb;
  v_menu_item_id uuid;
  v_quantity integer;
  v_name text;
  v_price_minor integer;
  v_modifier_total bigint;
  v_modifier_ids uuid[];
  v_modifier_snapshot jsonb;
  v_station_id uuid;
  v_target_prep_seconds integer;
  v_notes text;
  v_ticket_id uuid;
  v_group record;
  v_selected_count integer;
  v_distinct_count integer;
begin
  if p_source is null or p_source not in ('owner', 'waiter', 'qr') then
    raise exception 'Unsupported order source';
  end if;

  if p_table_label is null or char_length(btrim(p_table_label)) not between 1 and 40 then
    raise exception 'Table or service label must be between 1 and 40 characters';
  end if;

  if p_waiter_label is null or char_length(btrim(p_waiter_label)) > 80 then
    raise exception 'Waiter label cannot exceed 80 characters';
  end if;

  if (p_table_id is null) <> (p_table_session_id is null) then
    raise exception 'Table and table session must be provided together';
  end if;

  if p_table_id is not null and not exists (
    select 1
    from public.table_sessions table_session
    where table_session.id = p_table_session_id
      and table_session.restaurant_id = p_restaurant_id
      and table_session.table_id = p_table_id
      and table_session.closed_at is null
  ) then
    raise exception 'The table session is not open';
  end if;

  if p_source = 'qr' and (
    p_table_id is null or p_table_session_id is null
    or p_guest_session_id is null or p_idempotency_key is null
  ) then
    raise exception 'Guest orders require an active guest and table session';
  end if;

  if jsonb_typeof(p_items) is distinct from 'array' then
    raise exception 'Order items must be provided as a list';
  end if;

  if jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'An order must contain between 1 and 50 items';
  end if;

  update public.restaurant_counters
  set next_order_number = next_order_number + 1
  where restaurant_id = p_restaurant_id
  returning next_order_number - 1 into v_display_number;

  if v_display_number is null then
    raise exception 'Restaurant order counters are unavailable';
  end if;

  insert into public.orders (
    restaurant_id, display_number, source, status, created_by, table_label, waiter_label,
    table_id, table_session_id, guest_session_id, idempotency_key
  )
  values (
    p_restaurant_id, v_display_number, p_source, 'active', p_created_by, btrim(p_table_label),
    btrim(p_waiter_label), p_table_id, p_table_session_id, p_guest_session_id, p_idempotency_key
  )
  returning id into v_order_id;

  for v_item in select value from jsonb_array_elements(p_items) as items(value)
  loop
    if jsonb_typeof(v_item) is distinct from 'object' then
      raise exception 'Each order item must be an object';
    end if;

    if v_item ? 'modifier_option_ids' then
      if jsonb_typeof(v_item -> 'modifier_option_ids') is distinct from 'array' then
        raise exception 'Modifier selections must be provided as a list';
      end if;
      if jsonb_array_length(v_item -> 'modifier_option_ids') > 100 then
        raise exception 'An item cannot have more than 100 modifier selections';
      end if;
    end if;

    if char_length(coalesce(v_item ->> 'notes', '')) > 300 then
      raise exception 'An order item has invalid notes or modifier selections';
    end if;

    begin
      v_menu_item_id := (v_item ->> 'menu_item_id')::uuid;
      v_quantity := (v_item ->> 'quantity')::integer;
    exception
      when invalid_text_representation or numeric_value_out_of_range then
        raise exception 'Each order item needs a valid menu item and quantity';
    end;

    if v_quantity is null or v_quantity not between 1 and 99 then
      raise exception 'Item quantity must be between 1 and 99';
    end if;

    select name, price_minor, station_id, target_prep_seconds
    into v_name, v_price_minor, v_station_id, v_target_prep_seconds
    from public.menu_items
    where id = v_menu_item_id
      and restaurant_id = p_restaurant_id
      and is_available
    for share;

    if not found then
      raise exception 'A selected menu item is unavailable';
    end if;

    if v_item ? 'modifier_option_ids'
      and jsonb_typeof(v_item -> 'modifier_option_ids') is distinct from 'array' then
      raise exception 'Modifier selections must be provided as a list';
    end if;

    begin
      select coalesce(array_agg(value::uuid), array[]::uuid[])
      into v_modifier_ids
      from jsonb_array_elements_text(coalesce(v_item -> 'modifier_option_ids', '[]'::jsonb)) as modifiers(value);
    exception
      when invalid_text_representation then
        raise exception 'A modifier selection is invalid';
    end;

    if cardinality(v_modifier_ids) > 100 then
      raise exception 'An item cannot have more than 100 modifier selections';
    end if;

    select count(distinct selected.id)
    into v_distinct_count
    from unnest(v_modifier_ids) as selected(id);

    if cardinality(v_modifier_ids) <> v_distinct_count then
      raise exception 'A modifier cannot be selected more than once';
    end if;

    if exists (
      select 1
      from unnest(v_modifier_ids) as selected(id)
      left join public.menu_modifier_options option
        on option.id = selected.id
        and option.restaurant_id = p_restaurant_id
        and option.is_available
      left join public.menu_modifier_groups modifier_group
        on modifier_group.id = option.group_id
        and modifier_group.restaurant_id = p_restaurant_id
        and modifier_group.menu_item_id = v_menu_item_id
        and modifier_group.is_active
      where option.id is null or modifier_group.id is null
    ) then
      raise exception 'A selected modifier is unavailable for this menu item';
    end if;

    for v_group in
      select id, min_select, max_select
      from public.menu_modifier_groups
      where restaurant_id = p_restaurant_id
        and menu_item_id = v_menu_item_id
        and is_active
    loop
      select count(*)
      into v_selected_count
      from unnest(v_modifier_ids) as selected(id)
      join public.menu_modifier_options option
        on option.id = selected.id
        and option.restaurant_id = p_restaurant_id
        and option.group_id = v_group.id
        and option.is_available;

      if v_selected_count not between v_group.min_select and v_group.max_select then
        raise exception 'Modifier selection count is outside the allowed range';
      end if;
    end loop;

    select
      coalesce(
        jsonb_agg(
          jsonb_build_object(
            'id', option.id,
            'group', modifier_group.name,
            'name', option.name,
            'price_delta_minor', option.price_delta_minor
          )
          order by modifier_group.sort_order, modifier_group.name, option.name
        ),
        '[]'::jsonb
      ),
      coalesce(sum(option.price_delta_minor), 0)
    into v_modifier_snapshot, v_modifier_total
    from public.menu_modifier_options option
    join public.menu_modifier_groups modifier_group
      on modifier_group.id = option.group_id
      and modifier_group.restaurant_id = option.restaurant_id
    where option.restaurant_id = p_restaurant_id
      and option.id = any(v_modifier_ids);

    if v_price_minor::bigint + v_modifier_total > 2147483647 then
      raise exception 'The selected item total exceeds the supported price range';
    end if;

    v_notes := left(coalesce(v_item ->> 'notes', ''), 300);

    select id
    into v_ticket_id
    from public.kitchen_tickets
    where restaurant_id = p_restaurant_id
      and order_id = v_order_id
      and station_id = v_station_id;

    if not found then
      update public.restaurant_counters
      set next_ticket_number = next_ticket_number + 1
      where restaurant_id = p_restaurant_id
      returning next_ticket_number - 1 into v_ticket_number;

      if v_ticket_number is null then
        raise exception 'Restaurant kitchen ticket counters are unavailable';
      end if;

      insert into public.kitchen_tickets (restaurant_id, order_id, station_id, display_number)
      values (p_restaurant_id, v_order_id, v_station_id, v_ticket_number)
      returning id into v_ticket_id;
    end if;

    insert into public.order_items (
      restaurant_id, order_id, menu_item_id, name_snapshot, unit_price_minor, quantity, notes,
      station_id, target_prep_seconds, modifiers, kitchen_ticket_id
    )
    values (
      p_restaurant_id, v_order_id, v_menu_item_id, v_name,
      (v_price_minor::bigint + v_modifier_total)::integer, v_quantity, v_notes,
      v_station_id, v_target_prep_seconds, v_modifier_snapshot, v_ticket_id
    );
  end loop;

  if p_table_id is not null then
    update public.restaurant_tables
    set status = 'ordered', updated_at = now()
    where id = p_table_id;
  end if;

  return v_order_id;
end;
$$;

create function public.sync_table_status_after_order_update()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_table_status text;
begin
  if new.table_id is null or new.table_session_id is null
    or new.status is not distinct from old.status then
    return new;
  end if;

  if exists (
    select 1
    from public.orders order_row
    where order_row.table_session_id = new.table_session_id
      and order_row.status = 'active'
  ) then
    v_table_status := 'ordered';
  elsif exists (
    select 1
    from public.service_requests request
    where request.table_session_id = new.table_session_id
      and request.request_type = 'bill'
      and request.status = 'open'
  ) then
    v_table_status := 'bill_requested';
  elsif exists (
    select 1
    from public.orders order_row
    where order_row.table_session_id = new.table_session_id
      and order_row.status = 'served'
  ) then
    v_table_status := 'served';
  else
    v_table_status := 'occupied';
  end if;

  update public.restaurant_tables
  set status = v_table_status, updated_at = now()
  where id = new.table_id;

  return new;
end;
$$;

create trigger orders_sync_table_status
after update of status on public.orders
for each row
execute function public.sync_table_status_after_order_update();

revoke all on function public.create_order_core(uuid, jsonb, text, text, text, uuid, uuid, uuid, uuid, uuid)
  from public, anon, authenticated;

create or replace function public.create_order(
  p_restaurant_id uuid,
  p_items jsonb,
  p_source text default 'owner',
  p_table_label text default 'Counter',
  p_waiter_label text default ''
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if p_source is null or p_source not in ('owner', 'waiter') then
    raise exception 'Unsupported order source';
  end if;

  if (p_source = 'owner' and not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin', 'manager', 'cashier']))
    or (p_source = 'waiter' and not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin', 'manager', 'waiter'])) then
    raise exception 'You do not have permission to create this order';
  end if;

  return public.create_order_core(
    p_restaurant_id, p_items, p_source, p_table_label, p_waiter_label, auth.uid()
  );
end;
$$;

create function public.get_guest_menu(p_guest_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_context record;
  v_mode text;
  v_menu jsonb;
begin
  select *
  into v_context
  from public.get_guest_session_context(p_guest_token);

  if not found then
    raise exception 'Guest session is expired or closed';
  end if;

  select qr_ordering_mode
  into v_mode
  from public.restaurants
  where id = v_context.restaurant_id;

  if v_mode = 'waiter_assisted' then
    return '[]'::jsonb;
  end if;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', item.id,
        'name', item.name,
        'category', item.category,
        'price_minor', item.price_minor,
        'groups', coalesce((
          select jsonb_agg(
            jsonb_build_object(
              'id', modifier_group.id,
              'name', modifier_group.name,
              'min_select', modifier_group.min_select,
              'max_select', modifier_group.max_select,
              'options', coalesce((
                select jsonb_agg(
                  jsonb_build_object(
                    'id', option.id,
                    'name', option.name,
                    'price_delta_minor', option.price_delta_minor
                  )
                  order by option.name
                )
                from public.menu_modifier_options option
                where option.restaurant_id = modifier_group.restaurant_id
                  and option.group_id = modifier_group.id
                  and option.is_available
              ), '[]'::jsonb)
            )
            order by modifier_group.sort_order, modifier_group.name
          )
          from public.menu_modifier_groups modifier_group
          where modifier_group.restaurant_id = item.restaurant_id
            and modifier_group.menu_item_id = item.id
            and modifier_group.is_active
        ), '[]'::jsonb)
      )
      order by item.category, item.name
    ),
    '[]'::jsonb
  )
  into v_menu
  from public.menu_items item
  where item.restaurant_id = v_context.restaurant_id
    and item.is_available;

  return v_menu;
end;
$$;

create function public.create_guest_order(
  p_guest_token text,
  p_items jsonb,
  p_idempotency_key uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_context record;
  v_session_id uuid;
  v_table_label text;
  v_guest_label text;
  v_mode text;
  v_existing_status text;
  v_first_order_approval boolean;
  v_has_accepted boolean;
  v_item jsonb;
  v_modifier_value jsonb;
  v_menu_item_id uuid;
  v_modifier_id uuid;
  v_modifier_ids uuid[];
  v_quantity integer;
  v_group record;
  v_selected_count integer;
  v_submission_id uuid;
  v_order_id uuid;
begin
  if p_idempotency_key is null then
    raise exception 'An idempotency key is required';
  end if;

  if jsonb_typeof(p_items) is distinct from 'array' then
    raise exception 'Order items must be provided as a list';
  end if;

  if jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'An order must contain between 1 and 50 items';
  end if;

  if octet_length(p_items::text) > 65536 then
    raise exception 'Guest order payload is too large';
  end if;

  select *
  into v_context
  from public.get_guest_session_context(p_guest_token);

  if not found then
    raise exception 'Guest session is expired or closed';
  end if;

  select id
  into v_session_id
  from public.table_sessions
  where id = v_context.table_session_id
    and restaurant_id = v_context.restaurant_id
    and closed_at is null
  for update;

  if not found then
    raise exception 'Table session is closed';
  end if;

  select qr_ordering_mode, qr_first_order_approval
  into v_mode, v_first_order_approval
  from public.restaurants
  where id = v_context.restaurant_id;

  if v_mode = 'waiter_assisted' then
    raise exception 'Please ask a waiter to place your order';
  end if;

  if exists (
    select 1
    from public.service_requests request
    where request.table_session_id = v_context.table_session_id
      and request.request_type = 'bill'
      and request.status = 'open'
  ) then
    raise exception 'A bill has been requested; ask staff before placing another order';
  end if;

  select id, status, order_id
  into v_submission_id, v_existing_status, v_order_id
  from public.guest_order_submissions
  where guest_session_id = v_context.guest_session_id
    and idempotency_key = p_idempotency_key;

  if found then
    return jsonb_build_object(
      'submission_id', v_submission_id,
      'order_id', v_order_id,
      'status', v_existing_status
    );
  end if;

  if (
    select count(*)
    from public.guest_order_submissions submission
    where submission.guest_session_id = v_context.guest_session_id
      and submission.submitted_at > now() - interval '5 minutes'
  ) >= 5 then
    raise exception 'Too many orders were submitted recently';
  end if;

  for v_item in select value from jsonb_array_elements(p_items) as items(value)
  loop
    if jsonb_typeof(v_item) is distinct from 'object' then
      raise exception 'Each order item must be an object';
    end if;

    if v_item ? 'modifier_option_ids' then
      if jsonb_typeof(v_item -> 'modifier_option_ids') is distinct from 'array' then
        raise exception 'Modifier selections must be provided as a list';
      end if;
      if jsonb_array_length(v_item -> 'modifier_option_ids') > 100 then
        raise exception 'An item cannot have more than 100 modifier selections';
      end if;
    end if;

    if char_length(coalesce(v_item ->> 'notes', '')) > 300 then
      raise exception 'Item notes cannot exceed 300 characters';
    end if;

    begin
      v_menu_item_id := (v_item ->> 'menu_item_id')::uuid;
      v_quantity := (v_item ->> 'quantity')::integer;
    exception
      when invalid_text_representation or numeric_value_out_of_range then
        raise exception 'Each order item needs a valid menu item and quantity';
    end;

    if v_quantity is null or v_quantity not between 1 and 99 then
      raise exception 'Guest item quantity must be between 1 and 99';
    end if;

    if not exists (
      select 1
      from public.menu_items item
      where item.id = v_menu_item_id
        and item.restaurant_id = v_context.restaurant_id
        and item.is_available
    ) then
      raise exception 'A selected menu item is unavailable';
    end if;

    v_modifier_ids := array[]::uuid[];
    for v_modifier_value in
      select value
      from jsonb_array_elements(coalesce(v_item -> 'modifier_option_ids', '[]'::jsonb)) as modifier_values(value)
    loop
      begin
        v_modifier_id := (v_modifier_value #>> '{}')::uuid;
      exception
        when invalid_text_representation then
          raise exception 'A modifier selection is invalid';
      end;

      if v_modifier_id is null or v_modifier_id = any(v_modifier_ids) then
        raise exception 'A modifier selection is invalid or duplicated';
      end if;

      v_modifier_ids := array_append(v_modifier_ids, v_modifier_id);

      if not exists (
        select 1
        from public.menu_modifier_options option
        join public.menu_modifier_groups modifier_group
          on modifier_group.id = option.group_id
          and modifier_group.restaurant_id = option.restaurant_id
          and modifier_group.menu_item_id = v_menu_item_id
          and modifier_group.is_active
        where option.id = v_modifier_id
          and option.restaurant_id = v_context.restaurant_id
          and option.is_available
      ) then
        raise exception 'A selected modifier is unavailable for this menu item';
      end if;
    end loop;

    for v_group in
      select id, min_select, max_select
      from public.menu_modifier_groups
      where restaurant_id = v_context.restaurant_id
        and menu_item_id = v_menu_item_id
        and is_active
    loop
      select count(*)
      into v_selected_count
      from unnest(v_modifier_ids) as selected(id)
      join public.menu_modifier_options option
        on option.id = selected.id
        and option.restaurant_id = v_context.restaurant_id
        and option.group_id = v_group.id
        and option.is_available;

      if v_selected_count not between v_group.min_select and v_group.max_select then
        raise exception 'Modifier selection count is outside the allowed range';
      end if;
    end loop;
  end loop;

  select table_row.label
  into v_table_label
  from public.restaurant_tables table_row
  where table_row.id = v_context.table_id
    and table_row.restaurant_id = v_context.restaurant_id;

  select guest_label
  into v_guest_label
  from public.guest_sessions
  where id = v_context.guest_session_id;

  select exists (
    select 1
    from public.guest_order_submissions submission
    where submission.table_session_id = v_context.table_session_id
      and submission.status = 'accepted'
  )
  into v_has_accepted;

  insert into public.guest_order_submissions (
    restaurant_id, table_session_id, guest_session_id, idempotency_key, guest_label, items, status
  )
  values (
    v_context.restaurant_id,
    v_context.table_session_id,
    v_context.guest_session_id,
    p_idempotency_key,
    coalesce(v_guest_label, ''),
    p_items,
    'pending_approval'
  )
  returning id into v_submission_id;

  if v_first_order_approval and not v_has_accepted then
    return jsonb_build_object(
      'submission_id', v_submission_id,
      'order_id', null,
      'status', 'pending_approval'
    );
  end if;

  v_order_id := public.create_order_core(
    v_context.restaurant_id,
    p_items,
    'qr',
    v_table_label,
    coalesce(v_guest_label, ''),
    null,
    v_context.table_id,
    v_context.table_session_id,
    v_context.guest_session_id,
    p_idempotency_key
  );

  update public.guest_order_submissions
  set status = 'accepted', order_id = v_order_id, resolved_at = now()
  where id = v_submission_id;

  return jsonb_build_object(
    'submission_id', v_submission_id,
    'order_id', v_order_id,
    'status', 'accepted'
  );
end;
$$;

create function public.approve_guest_order_submission(p_submission_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_table_session_id uuid;
  v_guest_session_id uuid;
  v_idempotency_key uuid;
  v_guest_label text;
  v_items jsonb;
  v_table_id uuid;
  v_table_label text;
  v_order_id uuid;
begin
  select restaurant_id, table_session_id, guest_session_id, idempotency_key, guest_label, items
  into v_restaurant_id, v_table_session_id, v_guest_session_id, v_idempotency_key, v_guest_label, v_items
  from public.guest_order_submissions
  where id = p_submission_id and status = 'pending_approval'
  for update;

  if not found then
    raise exception 'Pending guest order was not found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'waiter']) then
    raise exception 'You do not have permission to approve this guest order';
  end if;

  select table_id
  into v_table_id
  from public.table_sessions
  where id = v_table_session_id and closed_at is null;

  if not found then
    raise exception 'The table session is no longer open';
  end if;

  select label
  into v_table_label
  from public.restaurant_tables
  where id = v_table_id and restaurant_id = v_restaurant_id;

  v_order_id := public.create_order_core(
    v_restaurant_id,
    v_items,
    'qr',
    v_table_label,
    coalesce(v_guest_label, ''),
    auth.uid(),
    v_table_id,
    v_table_session_id,
    v_guest_session_id,
    v_idempotency_key
  );

  update public.guest_order_submissions
  set status = 'accepted', order_id = v_order_id, resolved_at = now(), resolved_by = auth.uid()
  where id = p_submission_id;

  return v_order_id;
end;
$$;

create function public.reject_guest_order_submission(p_submission_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
begin
  select restaurant_id
  into v_restaurant_id
  from public.guest_order_submissions
  where id = p_submission_id and status = 'pending_approval'
  for update;

  if not found then
    raise exception 'Pending guest order was not found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'waiter']) then
    raise exception 'You do not have permission to reject this guest order';
  end if;

  update public.guest_order_submissions
  set status = 'rejected', resolved_at = now(), resolved_by = auth.uid()
  where id = p_submission_id;

  return p_submission_id;
end;
$$;

create function public.get_guest_table_status(p_guest_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_context record;
  v_guest_count integer;
begin
  select *
  into v_context
  from public.get_guest_session_context(p_guest_token);

  if not found then
    raise exception 'Guest session is expired or closed';
  end if;

  update public.guest_sessions
  set last_seen_at = now()
  where id = v_context.guest_session_id;

  select guest_count
  into v_guest_count
  from public.table_sessions
  where id = v_context.table_session_id;

  return jsonb_build_object(
    'restaurant_name', v_context.restaurant_name,
    'table_label', v_context.table_label,
    'table_status', v_context.table_status,
    'guest_count', v_guest_count,
    'orders', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'submission_id', submission.id,
          'status', submission.status,
          'order_number', order_row.display_number,
          'order_status', order_row.status,
          'submitted_at', submission.submitted_at,
          'kitchen_status', case
            when order_row.status = 'served' then 'served'
            when order_row.status = 'cancelled' then 'cancelled'
            when exists (
              select 1 from public.kitchen_tickets ticket
              where ticket.order_id = order_row.id and ticket.status = 'ready'
            ) then 'ready'
            when exists (
              select 1 from public.kitchen_tickets ticket
              where ticket.order_id = order_row.id and ticket.status in ('preparing', 'partially_served')
            ) then 'preparing'
            else 'received'
          end
        )
        order by submission.submitted_at
      )
      from public.guest_order_submissions submission
      left join public.orders order_row
        on order_row.id = submission.order_id
        and order_row.restaurant_id = submission.restaurant_id
      where submission.table_session_id = v_context.table_session_id
    ), '[]'::jsonb)
  );
end;
$$;

create function public.create_guest_service_request(p_guest_token text, p_request_type text)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_context record;
  v_request_id uuid;
begin
  if p_request_type is null or p_request_type not in ('waiter', 'water', 'bill') then
    raise exception 'Unsupported service request';
  end if;

  select *
  into v_context
  from public.get_guest_session_context(p_guest_token);

  if not found then
    raise exception 'Guest session is expired or closed';
  end if;

  if (
    select count(*)
    from public.service_requests request
    where request.guest_session_id = v_context.guest_session_id
      and request.created_at > now() - interval '10 minutes'
  ) >= 5 then
    raise exception 'Too many service requests; please wait before trying again';
  end if;

  if exists (
    select 1
    from public.service_requests request
    where request.guest_session_id = v_context.guest_session_id
      and request.request_type = p_request_type
      and request.status = 'open'
  ) then
    raise exception 'This request is already open';
  end if;

  insert into public.service_requests (
    restaurant_id, table_id, table_session_id, guest_session_id, request_type
  )
  values (
    v_context.restaurant_id, v_context.table_id, v_context.table_session_id,
    v_context.guest_session_id, p_request_type
  )
  returning id into v_request_id;

  if p_request_type = 'bill' then
    update public.restaurant_tables
    set status = 'bill_requested', updated_at = now()
    where id = v_context.table_id;
  end if;

  return v_request_id;
end;
$$;

create function public.resolve_service_request(p_request_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_table_id uuid;
  v_table_session_id uuid;
  v_request_type text;
begin
  select restaurant_id, table_id, table_session_id, request_type
  into v_restaurant_id, v_table_id, v_table_session_id, v_request_type
  from public.service_requests
  where id = p_request_id and status = 'open'
  for update;

  if not found then
    raise exception 'Open service request was not found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'waiter']) then
    raise exception 'You do not have permission to resolve this service request';
  end if;

  update public.service_requests
  set status = 'completed', resolved_at = now(), resolved_by = auth.uid()
  where id = p_request_id;

  if v_request_type = 'bill' and exists (
    select 1 from public.table_sessions
    where id = v_table_session_id and closed_at is null
  ) then
    update public.restaurant_tables
    set status = case
      when exists (
        select 1 from public.orders
        where table_session_id = v_table_session_id and status = 'active'
      ) then 'ordered'
      when exists (
        select 1 from public.service_requests
        where table_session_id = v_table_session_id
          and request_type = 'bill'
          and status = 'open'
      ) then 'bill_requested'
      when exists (
        select 1 from public.orders
        where table_session_id = v_table_session_id and status = 'served'
      ) then 'served'
      else 'occupied'
    end,
    updated_at = now()
    where id = v_table_id;
  end if;

  return p_request_id;
end;
$$;

revoke all on function public.open_table_session(uuid, uuid, integer, text) from public, anon, authenticated;
revoke all on function public.close_table_session(uuid) from public, anon, authenticated;
revoke all on function public.mark_table_clean(uuid) from public, anon, authenticated;
revoke all on function public.set_table_qr_enabled(uuid, boolean) from public, anon, authenticated;
revoke all on function public.rotate_table_qr_token(uuid) from public, anon, authenticated;
revoke all on function public.open_guest_session(text, integer, text, text, boolean) from public, anon, authenticated;
revoke all on function public.get_guest_session_context(text) from public, anon, authenticated;
revoke all on function public.get_guest_menu(text) from public, anon, authenticated;
revoke all on function public.create_guest_order(text, jsonb, uuid) from public, anon, authenticated;
revoke all on function public.approve_guest_order_submission(uuid) from public, anon, authenticated;
revoke all on function public.reject_guest_order_submission(uuid) from public, anon, authenticated;
revoke all on function public.get_guest_table_status(text) from public, anon, authenticated;
revoke all on function public.create_guest_service_request(text, text) from public, anon, authenticated;
revoke all on function public.resolve_service_request(uuid) from public, anon, authenticated;
revoke all on function public.sync_table_status_after_order_update() from public, anon, authenticated;

grant execute on function public.open_table_session(uuid, uuid, integer, text) to authenticated;
grant execute on function public.close_table_session(uuid) to authenticated;
grant execute on function public.mark_table_clean(uuid) to authenticated;
grant execute on function public.set_table_qr_enabled(uuid, boolean) to authenticated;
grant execute on function public.rotate_table_qr_token(uuid) to authenticated;
grant execute on function public.open_guest_session(text, integer, text, text, boolean) to anon;
grant execute on function public.get_guest_menu(text) to anon;
grant execute on function public.create_guest_order(text, jsonb, uuid) to anon;
grant execute on function public.approve_guest_order_submission(uuid) to authenticated;
grant execute on function public.reject_guest_order_submission(uuid) to authenticated;
grant execute on function public.get_guest_table_status(text) to anon;
grant execute on function public.create_guest_service_request(text, text) to anon;
grant execute on function public.resolve_service_request(uuid) to authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin
      alter publication supabase_realtime add table public.restaurant_tables;
    exception when duplicate_object then null;
    end;
    begin
      alter publication supabase_realtime add table public.table_sessions;
    exception when duplicate_object then null;
    end;
    begin
      alter publication supabase_realtime add table public.service_requests;
    exception when duplicate_object then null;
    end;
    begin
      alter publication supabase_realtime add table public.guest_order_submissions;
    exception when duplicate_object then null;
    end;
  end if;
end;
$$;
