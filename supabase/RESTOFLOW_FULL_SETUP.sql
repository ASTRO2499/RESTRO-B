-- RestoFlow full database setup: run only on a fresh Supabase project.
-- Do not rerun this bundle on a project where any of these migrations were already applied.

-- >>> BEGIN 20261207150000_owner_kitchen_workflow.sql
create table public.restaurants (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(btrim(name)) between 2 and 100),
  created_at timestamptz not null default now()
);

create table public.restaurant_memberships (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('owner', 'admin', 'manager', 'waiter', 'cashier', 'kitchen', 'accountant', 'investor')),
  created_at timestamptz not null default now(),
  primary key (restaurant_id, user_id)
);

create table public.menu_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 120),
  category text not null default 'General' check (char_length(btrim(category)) between 1 and 80),
  price_minor integer not null check (price_minor > 0),
  is_available boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, id)
);

create table public.restaurant_counters (
  restaurant_id uuid primary key references public.restaurants(id) on delete cascade,
  next_order_number bigint not null default 1 check (next_order_number > 0),
  next_ticket_number bigint not null default 1 check (next_ticket_number > 0)
);

create table public.orders (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  display_number bigint not null,
  source text not null default 'owner' check (source in ('owner', 'waiter', 'qr')),
  status text not null default 'active' check (status in ('active', 'served', 'cancelled')),
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, display_number),
  unique (restaurant_id, id)
);

create table public.order_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  order_id uuid not null references public.orders(id) on delete cascade,
  menu_item_id uuid not null references public.menu_items(id),
  name_snapshot text not null,
  unit_price_minor integer not null check (unit_price_minor > 0),
  quantity integer not null check (quantity between 1 and 99),
  notes text not null default '',
  created_at timestamptz not null default now()
);

create table public.kitchen_tickets (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  order_id uuid not null references public.orders(id) on delete cascade,
  display_number bigint not null,
  status text not null default 'queued' check (status in ('queued', 'preparing', 'ready', 'served', 'cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  completed_at timestamptz,
  unique (restaurant_id, order_id),
  unique (restaurant_id, display_number)
);

create index restaurant_memberships_user_id_idx on public.restaurant_memberships (user_id);
create index menu_items_restaurant_available_idx on public.menu_items (restaurant_id, is_available, name);
create index orders_restaurant_created_idx on public.orders (restaurant_id, created_at desc);
create index kitchen_tickets_restaurant_status_idx on public.kitchen_tickets (restaurant_id, status, created_at);
create index order_items_order_id_idx on public.order_items (order_id);

create function public.is_restaurant_member(p_restaurant_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.restaurant_memberships
    where restaurant_id = p_restaurant_id
      and user_id = auth.uid()
  );
$$;

create function public.has_restaurant_role(p_restaurant_id uuid, p_roles text[])
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.restaurant_memberships
    where restaurant_id = p_restaurant_id
      and user_id = auth.uid()
      and role = any (p_roles)
  );
$$;

create function public.create_restaurant(p_name text)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication is required';
  end if;

  if p_name is null or char_length(btrim(p_name)) not between 2 and 100 then
    raise exception 'Restaurant name must be between 2 and 100 characters';
  end if;

  insert into public.restaurants (name)
  values (btrim(p_name))
  returning id into v_restaurant_id;

  insert into public.restaurant_memberships (restaurant_id, user_id, role)
  values (v_restaurant_id, auth.uid(), 'owner');

  insert into public.restaurant_counters (restaurant_id)
  values (v_restaurant_id);

  return v_restaurant_id;
end;
$$;

create function public.add_existing_member(p_restaurant_id uuid, p_email text, p_role text)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid;
begin
  if not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin']) then
    raise exception 'Only an owner or admin can add team members';
  end if;

  if p_role is null or p_role not in ('manager', 'waiter', 'cashier', 'kitchen', 'accountant', 'investor') then
    raise exception 'Role cannot be assigned through this workflow';
  end if;

  if p_email is null or char_length(btrim(p_email)) > 254 then
    raise exception 'Enter a valid account email';
  end if;

  select id
  into v_user_id
  from auth.users
  where lower(email) = lower(btrim(p_email))
    and email_confirmed_at is not null
  limit 1;

  if v_user_id is null then
    raise exception 'No confirmed account was found for that email';
  end if;

  if v_user_id = auth.uid() then
    raise exception 'You cannot change your own restaurant role';
  end if;

  if exists (
    select 1
    from public.restaurant_memberships
    where restaurant_id = p_restaurant_id
      and user_id = v_user_id
      and role = 'owner'
  ) then
    raise exception 'An owner cannot be changed through this workflow';
  end if;

  insert into public.restaurant_memberships (restaurant_id, user_id, role)
  values (p_restaurant_id, v_user_id, p_role)
  on conflict (restaurant_id, user_id)
  do update set role = excluded.role;

  return v_user_id;
end;
$$;

create function public.create_order(p_restaurant_id uuid, p_items jsonb, p_source text default 'owner')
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
  v_notes text;
begin
  if p_source is null or p_source not in ('owner', 'waiter') then
    raise exception 'Unsupported order source';
  end if;

  if (p_source = 'owner' and not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin', 'manager', 'cashier']))
    or (p_source = 'waiter' and not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin', 'manager', 'waiter'])) then
    raise exception 'You do not have permission to create this order';
  end if;

  if jsonb_typeof(p_items) is distinct from 'array' then
    raise exception 'Order items must be provided as a list';
  end if;

  if jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'An order must contain between 1 and 50 items';
  end if;

  update public.restaurant_counters
  set next_order_number = next_order_number + 1,
      next_ticket_number = next_ticket_number + 1
  where restaurant_id = p_restaurant_id
  returning next_order_number - 1, next_ticket_number - 1
  into v_display_number, v_ticket_number;

  if v_display_number is null then
    raise exception 'Restaurant order counters are unavailable';
  end if;

  insert into public.orders (restaurant_id, display_number, source, created_by)
  values (p_restaurant_id, v_display_number, p_source, auth.uid())
  returning id into v_order_id;

  for v_item in select value from jsonb_array_elements(p_items) as items(value)
  loop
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

    select name, price_minor
    into v_name, v_price_minor
    from public.menu_items
    where id = v_menu_item_id
      and restaurant_id = p_restaurant_id
      and is_available
    for share;

    if not found then
      raise exception 'A selected menu item is unavailable';
    end if;

    v_notes := left(coalesce(v_item ->> 'notes', ''), 300);

    insert into public.order_items (
      restaurant_id,
      order_id,
      menu_item_id,
      name_snapshot,
      unit_price_minor,
      quantity,
      notes
    )
    values (
      p_restaurant_id,
      v_order_id,
      v_menu_item_id,
      v_name,
      v_price_minor,
      v_quantity,
      v_notes
    );
  end loop;

  insert into public.kitchen_tickets (restaurant_id, order_id, display_number)
  values (p_restaurant_id, v_order_id, v_ticket_number);

  return v_order_id;
end;
$$;

create function public.advance_kitchen_ticket(p_ticket_id uuid, p_new_status text)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_current_status text;
begin
  select restaurant_id, status
  into v_restaurant_id, v_current_status
  from public.kitchen_tickets
  where id = p_ticket_id
  for update;

  if not found then
    raise exception 'Kitchen ticket was not found';
  end if;

  if p_new_status = 'preparing'
    and v_current_status = 'queued'
    and public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'kitchen']) then
    update public.kitchen_tickets
    set status = p_new_status, updated_at = now()
    where id = p_ticket_id;
  elsif p_new_status = 'ready'
    and v_current_status = 'preparing'
    and public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'kitchen']) then
    update public.kitchen_tickets
    set status = p_new_status, updated_at = now()
    where id = p_ticket_id;
  elsif p_new_status = 'served'
    and v_current_status = 'ready'
    and public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'waiter']) then
    update public.kitchen_tickets
    set status = p_new_status, updated_at = now(), completed_at = now()
    where id = p_ticket_id;

    update public.orders
    set status = 'served', updated_at = now()
    where id = (select order_id from public.kitchen_tickets where id = p_ticket_id);
  else
    raise exception 'This status change is not allowed';
  end if;

  return p_new_status;
end;
$$;

alter table public.restaurants enable row level security;
alter table public.restaurant_memberships enable row level security;
alter table public.menu_items enable row level security;
alter table public.restaurant_counters enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.kitchen_tickets enable row level security;

create policy "Members can read their restaurants"
on public.restaurants for select to authenticated
using (public.is_restaurant_member(id));

create policy "Members can read their restaurant memberships"
on public.restaurant_memberships for select to authenticated
using (
  user_id = auth.uid()
  or public.has_restaurant_role(restaurant_id, array['owner', 'admin'])
);

create policy "Members can read menu items"
on public.menu_items for select to authenticated
using (public.is_restaurant_member(restaurant_id));

create policy "Managers can add menu items"
on public.menu_items for insert to authenticated
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Managers can update menu items"
on public.menu_items for update to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']))
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Managers can remove menu items"
on public.menu_items for delete to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Members can read orders"
on public.orders for select to authenticated
using (public.is_restaurant_member(restaurant_id));

create policy "Members can read order items"
on public.order_items for select to authenticated
using (public.is_restaurant_member(restaurant_id));

create policy "Members can read kitchen tickets"
on public.kitchen_tickets for select to authenticated
using (public.is_restaurant_member(restaurant_id));

grant usage on schema public to authenticated;
grant select on public.restaurants, public.restaurant_memberships, public.menu_items,
  public.orders, public.order_items, public.kitchen_tickets to authenticated;
grant insert, update, delete on public.menu_items to authenticated;

revoke all on function public.is_restaurant_member(uuid) from public, anon, authenticated;
revoke all on function public.has_restaurant_role(uuid, text[]) from public, anon, authenticated;
revoke all on function public.create_restaurant(text) from public, anon, authenticated;
revoke all on function public.add_existing_member(uuid, text, text) from public, anon, authenticated;
revoke all on function public.create_order(uuid, jsonb, text) from public, anon, authenticated;
revoke all on function public.advance_kitchen_ticket(uuid, text) from public, anon, authenticated;

grant execute on function public.is_restaurant_member(uuid) to authenticated;
grant execute on function public.has_restaurant_role(uuid, text[]) to authenticated;
grant execute on function public.create_restaurant(text) to authenticated;
grant execute on function public.add_existing_member(uuid, text, text) to authenticated;
grant execute on function public.create_order(uuid, jsonb, text) to authenticated;
grant execute on function public.advance_kitchen_ticket(uuid, text) to authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.kitchen_tickets;
  end if;
exception
  when duplicate_object then null;
end;
$$;

-- <<< END 20261207150000_owner_kitchen_workflow.sql

-- >>> BEGIN 20261207213500_complete_kitchen_operations.sql
create table public.kitchen_stations (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 60),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (restaurant_id, id),
  unique (restaurant_id, name)
);

insert into public.kitchen_stations (restaurant_id, name)
select id, 'Main Kitchen'
from public.restaurants
on conflict (restaurant_id, name) do nothing;

alter table public.menu_items
  add column station_id uuid,
  add column target_prep_seconds integer not null default 900
    check (target_prep_seconds between 30 and 7200);

update public.menu_items item
set station_id = station.id
from public.kitchen_stations station
where station.restaurant_id = item.restaurant_id
  and station.name = 'Main Kitchen';

alter table public.menu_items
  alter column station_id set not null,
  add constraint menu_items_restaurant_station_fk
    foreign key (restaurant_id, station_id)
    references public.kitchen_stations (restaurant_id, id);

create table public.menu_modifier_groups (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  menu_item_id uuid not null,
  name text not null check (char_length(btrim(name)) between 1 and 60),
  min_select integer not null default 0 check (min_select between 0 and 20),
  max_select integer not null default 1 check (max_select between 1 and 20),
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  unique (restaurant_id, id),
  unique (restaurant_id, menu_item_id, name),
  foreign key (restaurant_id, menu_item_id)
    references public.menu_items (restaurant_id, id) on delete cascade,
  check (min_select <= max_select)
);

create table public.menu_modifier_options (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  group_id uuid not null,
  name text not null check (char_length(btrim(name)) between 1 and 80),
  price_delta_minor integer not null default 0 check (price_delta_minor >= 0),
  is_available boolean not null default true,
  created_at timestamptz not null default now(),
  unique (restaurant_id, id),
  unique (group_id, name),
  foreign key (restaurant_id, group_id)
    references public.menu_modifier_groups (restaurant_id, id) on delete cascade
);

alter table public.orders
  add column table_label text not null default 'Counter'
    check (char_length(btrim(table_label)) between 1 and 40),
  add column waiter_label text not null default ''
    check (char_length(waiter_label) <= 80);

alter table public.kitchen_tickets
  add column station_id uuid,
  add column started_at timestamptz,
  add column ready_at timestamptz;

update public.kitchen_tickets ticket
set station_id = station.id
from public.kitchen_stations station
where station.restaurant_id = ticket.restaurant_id
  and station.name = 'Main Kitchen';

alter table public.kitchen_tickets
  alter column station_id set not null,
  drop constraint kitchen_tickets_restaurant_id_order_id_key,
  drop constraint kitchen_tickets_status_check,
  add constraint kitchen_tickets_restaurant_id_id_key unique (restaurant_id, id),
  add constraint kitchen_tickets_restaurant_order_station_key
    unique (restaurant_id, order_id, station_id),
  add constraint kitchen_tickets_restaurant_station_fk
    foreign key (restaurant_id, station_id)
    references public.kitchen_stations (restaurant_id, id),
  add constraint kitchen_tickets_status_check
    check (status in ('queued', 'preparing', 'ready', 'partially_served', 'served', 'cancelled'));

alter table public.order_items
  add column station_id uuid,
  add column target_prep_seconds integer,
  add column modifiers jsonb not null default '[]'::jsonb
    check (jsonb_typeof(modifiers) = 'array'),
  add column kitchen_ticket_id uuid,
  add column kitchen_status text not null default 'queued',
  add column kitchen_started_at timestamptz,
  add column ready_at timestamptz,
  add column served_at timestamptz,
  add column cancelled_at timestamptz,
  add column cancellation_reason text;

update public.order_items item
set station_id = menu_item.station_id,
    target_prep_seconds = menu_item.target_prep_seconds,
    kitchen_ticket_id = ticket.id
from public.menu_items menu_item,
     public.kitchen_tickets ticket
where menu_item.id = item.menu_item_id
  and menu_item.restaurant_id = item.restaurant_id
  and ticket.restaurant_id = item.restaurant_id
  and ticket.order_id = item.order_id
  and ticket.station_id = menu_item.station_id;

alter table public.order_items
  alter column station_id set not null,
  alter column target_prep_seconds set not null,
  alter column kitchen_ticket_id set not null,
  add constraint order_items_kitchen_status_check
    check (kitchen_status in ('queued', 'preparing', 'ready', 'served', 'cancelled')),
  add constraint order_items_prep_time_check
    check (target_prep_seconds between 30 and 7200),
  add constraint order_items_restaurant_id_id_key unique (restaurant_id, id),
  add constraint order_items_restaurant_station_fk
    foreign key (restaurant_id, station_id)
    references public.kitchen_stations (restaurant_id, id),
  add constraint order_items_restaurant_ticket_fk
    foreign key (restaurant_id, kitchen_ticket_id)
    references public.kitchen_tickets (restaurant_id, id);

create index kitchen_stations_restaurant_active_idx
  on public.kitchen_stations (restaurant_id, is_active, name);
create index menu_modifier_groups_item_idx
  on public.menu_modifier_groups (restaurant_id, menu_item_id, is_active, sort_order);
create index menu_modifier_options_group_idx
  on public.menu_modifier_options (restaurant_id, group_id, is_available, name);
create index order_items_kitchen_ticket_idx
  on public.order_items (restaurant_id, kitchen_ticket_id, kitchen_status);

create table public.wastage_entries (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  order_item_id uuid references public.order_items(id) on delete set null,
  menu_item_id uuid not null references public.menu_items(id),
  quantity integer not null check (quantity between 1 and 99),
  reason text not null check (char_length(btrim(reason)) between 3 and 300),
  recorded_by uuid not null references auth.users(id),
  created_at timestamptz not null default now()
);

create index wastage_entries_restaurant_created_idx
  on public.wastage_entries (restaurant_id, created_at desc);

drop function public.create_order(uuid, jsonb, text);

create function public.create_order(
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
  if p_source is null or p_source not in ('owner', 'waiter') then
    raise exception 'Unsupported order source';
  end if;

  if (p_source = 'owner' and not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin', 'manager', 'cashier']))
    or (p_source = 'waiter' and not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin', 'manager', 'waiter'])) then
    raise exception 'You do not have permission to create this order';
  end if;

  if p_table_label is null or char_length(btrim(p_table_label)) not between 1 and 40 then
    raise exception 'Table or service label must be between 1 and 40 characters';
  end if;

  if p_waiter_label is null or char_length(btrim(p_waiter_label)) > 80 then
    raise exception 'Waiter label cannot exceed 80 characters';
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
    restaurant_id, display_number, source, created_by, table_label, waiter_label
  )
  values (
    p_restaurant_id, v_display_number, p_source, auth.uid(), btrim(p_table_label), btrim(p_waiter_label)
  )
  returning id into v_order_id;

  for v_item in select value from jsonb_array_elements(p_items) as items(value)
  loop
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
      restaurant_id,
      order_id,
      menu_item_id,
      name_snapshot,
      unit_price_minor,
      quantity,
      notes,
      station_id,
      target_prep_seconds,
      modifiers,
      kitchen_ticket_id
    )
    values (
      p_restaurant_id,
      v_order_id,
      v_menu_item_id,
      v_name,
      (v_price_minor::bigint + v_modifier_total)::integer,
      v_quantity,
      v_notes,
      v_station_id,
      v_target_prep_seconds,
      v_modifier_snapshot,
      v_ticket_id
    );
  end loop;

  return v_order_id;
end;
$$;

create function public.refresh_kitchen_ticket_status(p_ticket_id uuid)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_order_id uuid;
  v_active_count integer;
  v_has_served boolean;
  v_all_ready boolean;
  v_has_preparing boolean;
  v_ticket_status text;
  v_order_active_count integer;
  v_order_has_served boolean;
begin
  select restaurant_id, order_id
  into v_restaurant_id, v_order_id
  from public.kitchen_tickets
  where id = p_ticket_id;

  if not found then
    raise exception 'Kitchen ticket was not found';
  end if;

  select
    count(*) filter (where kitchen_status not in ('served', 'cancelled')),
    coalesce(bool_or(kitchen_status = 'served'), false),
    coalesce(bool_and(kitchen_status in ('ready', 'served', 'cancelled')), false),
    coalesce(bool_or(kitchen_status = 'preparing'), false)
  into v_active_count, v_has_served, v_all_ready, v_has_preparing
  from public.order_items
  where kitchen_ticket_id = p_ticket_id;

  if v_active_count = 0 then
    v_ticket_status := case when v_has_served then 'served' else 'cancelled' end;
  elsif v_has_served then
    v_ticket_status := 'partially_served';
  elsif v_all_ready then
    v_ticket_status := 'ready';
  elsif v_has_preparing then
    v_ticket_status := 'preparing';
  else
    v_ticket_status := 'queued';
  end if;

  update public.kitchen_tickets
  set status = v_ticket_status,
      ready_at = case
        when v_ticket_status in ('ready', 'partially_served', 'served')
          then coalesce(ready_at, now())
        else ready_at
      end,
      completed_at = case
        when v_ticket_status in ('served', 'cancelled') then now()
        else null
      end,
      updated_at = now()
  where id = p_ticket_id;

  select
    count(*) filter (where kitchen_status not in ('served', 'cancelled')),
    coalesce(bool_or(kitchen_status = 'served'), false)
  into v_order_active_count, v_order_has_served
  from public.order_items
  where order_id = v_order_id;

  update public.orders
  set status = case
        when v_order_active_count > 0 then 'active'
        when v_order_has_served then 'served'
        else 'cancelled'
      end,
      updated_at = now()
  where id = v_order_id;

  return v_ticket_status;
end;
$$;

create function public.start_kitchen_ticket(p_ticket_id uuid)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_status text;
begin
  select restaurant_id, status
  into v_restaurant_id, v_status
  from public.kitchen_tickets
  where id = p_ticket_id
  for update;

  if not found then
    raise exception 'Kitchen ticket was not found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'kitchen']) then
    raise exception 'You do not have permission to start this kitchen ticket';
  end if;

  if v_status <> 'queued' then
    raise exception 'Only queued tickets can be started';
  end if;

  update public.order_items
  set kitchen_status = 'preparing',
      kitchen_started_at = coalesce(kitchen_started_at, now())
  where kitchen_ticket_id = p_ticket_id
    and kitchen_status = 'queued';

  update public.kitchen_tickets
  set started_at = coalesce(started_at, now())
  where id = p_ticket_id;

  return public.refresh_kitchen_ticket_status(p_ticket_id);
end;
$$;

create function public.mark_kitchen_ticket_ready(p_ticket_id uuid)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_status text;
begin
  select restaurant_id, status
  into v_restaurant_id, v_status
  from public.kitchen_tickets
  where id = p_ticket_id
  for update;

  if not found then
    raise exception 'Kitchen ticket was not found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'kitchen']) then
    raise exception 'You do not have permission to update this kitchen ticket';
  end if;

  if v_status <> 'preparing' then
    raise exception 'Only preparing tickets can be marked ready';
  end if;

  update public.order_items
  set kitchen_status = 'ready',
      ready_at = now()
  where kitchen_ticket_id = p_ticket_id
    and kitchen_status = 'preparing';

  return public.refresh_kitchen_ticket_status(p_ticket_id);
end;
$$;

create function public.serve_kitchen_items(p_ticket_id uuid, p_order_item_ids uuid[] default null)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_status text;
  v_selected_count integer;
  v_distinct_count integer;
begin
  select restaurant_id, status
  into v_restaurant_id, v_status
  from public.kitchen_tickets
  where id = p_ticket_id
  for update;

  if not found then
    raise exception 'Kitchen ticket was not found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'waiter']) then
    raise exception 'You do not have permission to serve this kitchen ticket';
  end if;

  if v_status not in ('ready', 'partially_served') then
    raise exception 'Only ready items can be served';
  end if;

  if p_order_item_ids is not null and cardinality(p_order_item_ids) > 0 then
    select count(*), count(distinct item_id)
    into v_selected_count, v_distinct_count
    from unnest(p_order_item_ids) as selected(item_id);

    if v_selected_count <> v_distinct_count then
      raise exception 'A ticket item cannot be selected more than once';
    end if;

    if exists (
      select 1
      from unnest(p_order_item_ids) as selected(item_id)
      left join public.order_items item
        on item.id = selected.item_id
        and item.kitchen_ticket_id = p_ticket_id
        and item.kitchen_status = 'ready'
      where item.id is null
    ) then
      raise exception 'Only ready items on this ticket can be served';
    end if;

    update public.order_items
    set kitchen_status = 'served',
        served_at = now()
    where kitchen_ticket_id = p_ticket_id
      and id = any(p_order_item_ids)
      and kitchen_status = 'ready';
  else
    update public.order_items
    set kitchen_status = 'served',
        served_at = now()
    where kitchen_ticket_id = p_ticket_id
      and kitchen_status = 'ready';
  end if;

  return public.refresh_kitchen_ticket_status(p_ticket_id);
end;
$$;

create function public.cancel_kitchen_item(p_order_item_id uuid, p_reason text)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
  v_ticket_id uuid;
  v_menu_item_id uuid;
  v_quantity integer;
  v_status text;
  v_started_at timestamptz;
begin
  select restaurant_id, kitchen_ticket_id, menu_item_id, quantity, kitchen_status, kitchen_started_at
  into v_restaurant_id, v_ticket_id, v_menu_item_id, v_quantity, v_status, v_started_at
  from public.order_items
  where id = p_order_item_id
  for update;

  if not found then
    raise exception 'Kitchen item was not found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'kitchen', 'waiter']) then
    raise exception 'You do not have permission to cancel this kitchen item';
  end if;

  if v_status in ('served', 'cancelled') then
    raise exception 'This kitchen item can no longer be cancelled';
  end if;

  if p_reason is null or char_length(btrim(p_reason)) not between 3 and 300 then
    raise exception 'A cancellation reason between 3 and 300 characters is required';
  end if;

  if v_started_at is not null
    and not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager']) then
    raise exception 'A manager must approve cancellation after cooking has started';
  end if;

  if v_started_at is not null then
    insert into public.wastage_entries (
      restaurant_id, order_item_id, menu_item_id, quantity, reason, recorded_by
    )
    values (
      v_restaurant_id, p_order_item_id, v_menu_item_id, v_quantity, btrim(p_reason), auth.uid()
    );
  end if;

  update public.order_items
  set kitchen_status = 'cancelled',
      cancelled_at = now(),
      cancellation_reason = btrim(p_reason)
  where id = p_order_item_id;

  return public.refresh_kitchen_ticket_status(v_ticket_id);
end;
$$;

create function public.mark_menu_item_unavailable(p_restaurant_id uuid, p_menu_item_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin', 'manager', 'kitchen']) then
    raise exception 'You do not have permission to mark menu items unavailable';
  end if;

  update public.menu_items
  set is_available = false,
      updated_at = now()
  where id = p_menu_item_id
    and restaurant_id = p_restaurant_id;

  if not found then
    raise exception 'Menu item was not found for this restaurant';
  end if;

  return true;
end;
$$;

alter table public.kitchen_stations enable row level security;
alter table public.menu_modifier_groups enable row level security;
alter table public.menu_modifier_options enable row level security;
alter table public.wastage_entries enable row level security;

create policy "Members can read kitchen stations"
on public.kitchen_stations for select to authenticated
using (public.is_restaurant_member(restaurant_id));

create policy "Managers can add kitchen stations"
on public.kitchen_stations for insert to authenticated
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Managers can update kitchen stations"
on public.kitchen_stations for update to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']))
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Members can read menu modifier groups"
on public.menu_modifier_groups for select to authenticated
using (public.is_restaurant_member(restaurant_id));

create policy "Managers can add menu modifier groups"
on public.menu_modifier_groups for insert to authenticated
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Managers can update menu modifier groups"
on public.menu_modifier_groups for update to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']))
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Members can read menu modifier options"
on public.menu_modifier_options for select to authenticated
using (public.is_restaurant_member(restaurant_id));

create policy "Managers can add menu modifier options"
on public.menu_modifier_options for insert to authenticated
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Managers can update menu modifier options"
on public.menu_modifier_options for update to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']))
with check (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager']));

create policy "Authorized roles can read wastage"
on public.wastage_entries for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'kitchen', 'accountant']));

grant select, insert, update on public.kitchen_stations to authenticated;
grant select, insert, update on public.menu_modifier_groups to authenticated;
grant select, insert, update on public.menu_modifier_options to authenticated;
grant select on public.wastage_entries to authenticated;

drop function public.advance_kitchen_ticket(uuid, text);
create or replace function public.create_restaurant(p_name text)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_restaurant_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication is required';
  end if;

  if p_name is null or char_length(btrim(p_name)) not between 2 and 100 then
    raise exception 'Restaurant name must be between 2 and 100 characters';
  end if;

  insert into public.restaurants (name)
  values (btrim(p_name))
  returning id into v_restaurant_id;

  insert into public.restaurant_memberships (restaurant_id, user_id, role)
  values (v_restaurant_id, auth.uid(), 'owner');

  insert into public.restaurant_counters (restaurant_id)
  values (v_restaurant_id);

  insert into public.kitchen_stations (restaurant_id, name)
  values (v_restaurant_id, 'Main Kitchen');

  return v_restaurant_id;
end;
$$;

revoke all on function public.create_order(uuid, jsonb, text, text, text) from public, anon, authenticated;
revoke all on function public.refresh_kitchen_ticket_status(uuid) from public, anon, authenticated;
revoke all on function public.start_kitchen_ticket(uuid) from public, anon, authenticated;
revoke all on function public.mark_kitchen_ticket_ready(uuid) from public, anon, authenticated;
revoke all on function public.serve_kitchen_items(uuid, uuid[]) from public, anon, authenticated;
revoke all on function public.cancel_kitchen_item(uuid, text) from public, anon, authenticated;
revoke all on function public.mark_menu_item_unavailable(uuid, uuid) from public, anon, authenticated;

grant execute on function public.create_order(uuid, jsonb, text, text, text) to authenticated;
grant execute on function public.start_kitchen_ticket(uuid) to authenticated;
grant execute on function public.mark_kitchen_ticket_ready(uuid) to authenticated;
grant execute on function public.serve_kitchen_items(uuid, uuid[]) to authenticated;
grant execute on function public.cancel_kitchen_item(uuid, text) to authenticated;
grant execute on function public.mark_menu_item_unavailable(uuid, uuid) to authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin
      alter publication supabase_realtime add table public.kitchen_tickets;
    exception when duplicate_object then null;
    end;
    begin
      alter publication supabase_realtime add table public.menu_items;
    exception when duplicate_object then null;
    end;
    begin
      alter publication supabase_realtime add table public.kitchen_stations;
    exception when duplicate_object then null;
    end;
  end if;
end;
$$;

-- <<< END 20261207213500_complete_kitchen_operations.sql

-- >>> BEGIN 20261207221500_floor_table_sessions.sql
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

-- <<< END 20261207221500_floor_table_sessions.sql

-- >>> BEGIN 20261207232000_billing_foundation.sql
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

-- <<< END 20261207232000_billing_foundation.sql

-- >>> BEGIN 20261208094500_waiter_table_order_flow.sql
alter table public.orders
  add column waiter_request_hash bytea;

create unique index orders_waiter_idempotency_idx
  on public.orders (table_session_id, idempotency_key)
  where source = 'waiter' and idempotency_key is not null;

create function public.create_waiter_table_order(
  p_restaurant_id uuid,
  p_table_session_id uuid,
  p_items jsonb,
  p_idempotency_key uuid,
  p_waiter_label text default ''
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_table_id uuid;
  v_table_label text;
  v_existing_order_id uuid;
  v_existing_request_hash bytea;
  v_request_hash bytea;
  v_order_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in before sending a waiter order';
  end if;

  if not public.has_restaurant_role(
    p_restaurant_id,
    array['owner', 'admin', 'manager', 'waiter']
  ) then
    raise exception 'You do not have permission to send waiter orders';
  end if;

  if p_idempotency_key is null then
    raise exception 'An idempotency key is required to send an order';
  end if;

  if p_waiter_label is null or char_length(btrim(p_waiter_label)) > 80 then
    raise exception 'Waiter label cannot exceed 80 characters';
  end if;

  select restaurant_table.id, restaurant_table.label
  into v_table_id, v_table_label
  from public.table_sessions table_session
  join public.restaurant_tables restaurant_table
    on restaurant_table.id = table_session.table_id
    and restaurant_table.restaurant_id = table_session.restaurant_id
  where table_session.id = p_table_session_id
    and table_session.restaurant_id = p_restaurant_id
    and table_session.closed_at is null
  for update of table_session;

  if not found then
    raise exception 'The selected table session is closed or unavailable';
  end if;

  if jsonb_typeof(p_items) is distinct from 'array' then
    raise exception 'Order items must be provided as a list';
  end if;

  if jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'Choose between 1 and 50 menu items for the order';
  end if;

  v_request_hash := extensions.digest(
    convert_to(p_items::text || '|' || btrim(p_waiter_label), 'UTF8'),
    'sha256'
  );

  select id, waiter_request_hash
  into v_existing_order_id, v_existing_request_hash
  from public.orders
  where table_session_id = p_table_session_id
    and idempotency_key = p_idempotency_key
    and source = 'waiter';

  if found then
    if v_existing_request_hash is distinct from v_request_hash then
      raise exception 'This idempotency key was already used for a different order';
    end if;
    return v_existing_order_id;
  end if;

  v_order_id := public.create_order_core(
    p_restaurant_id,
    p_items,
    'waiter',
    v_table_label,
    btrim(p_waiter_label),
    auth.uid(),
    v_table_id,
    p_table_session_id,
    null,
    p_idempotency_key
  );

  update public.orders
  set waiter_request_hash = v_request_hash
  where id = v_order_id;

  return v_order_id;
end;
$$;

revoke all on function public.create_waiter_table_order(uuid, uuid, jsonb, uuid, text)
  from public, anon, authenticated;
grant execute on function public.create_waiter_table_order(uuid, uuid, jsonb, uuid, text)
  to authenticated;

-- <<< END 20261208094500_waiter_table_order_flow.sql

-- >>> BEGIN 20261208102000_waiter_staff_profiles.sql
create table public.restaurant_staff_profiles (
  restaurant_id uuid not null,
  user_id uuid not null,
  display_name text not null
    check (char_length(btrim(display_name)) between 1 and 80),
  phone text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (restaurant_id, user_id),
  foreign key (restaurant_id, user_id)
    references public.restaurant_memberships (restaurant_id, user_id) on delete cascade,
  check (phone is null or char_length(btrim(phone)) between 1 and 20)
);

alter table public.restaurant_staff_profiles enable row level security;

create policy "Restaurant staff can read their profiles"
on public.restaurant_staff_profiles for select to authenticated
using (
  user_id = auth.uid()
  or public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager'])
);

grant select on public.restaurant_staff_profiles to authenticated;
revoke insert, update, delete on public.restaurant_staff_profiles from public, anon, authenticated;

create function public.add_waiter_member(
  p_restaurant_id uuid,
  p_email text,
  p_display_name text,
  p_phone text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid;
begin
  if not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin']) then
    raise exception 'Only an owner or admin can add waiters';
  end if;

  if p_email is null or char_length(btrim(p_email)) not between 3 and 254
    or position('@' in btrim(p_email)) < 2 then
    raise exception 'Enter a valid account email';
  end if;

  if p_display_name is null or char_length(btrim(p_display_name)) not between 1 and 80 then
    raise exception 'Waiter name must be between 1 and 80 characters';
  end if;

  if p_phone is not null and char_length(btrim(p_phone)) > 20 then
    raise exception 'Waiter phone cannot exceed 20 characters';
  end if;

  select id
  into v_user_id
  from auth.users
  where lower(email) = lower(btrim(p_email))
    and email_confirmed_at is not null
  limit 1;

  if v_user_id is null then
    raise exception 'No confirmed account was found for that email';
  end if;

  if v_user_id = auth.uid() then
    raise exception 'You cannot assign yourself as a waiter';
  end if;

  if exists (
    select 1
    from public.restaurant_memberships
    where restaurant_id = p_restaurant_id
      and user_id = v_user_id
      and role = 'owner'
  ) then
    raise exception 'An owner cannot be changed through this workflow';
  end if;

  insert into public.restaurant_memberships (restaurant_id, user_id, role)
  values (p_restaurant_id, v_user_id, 'waiter')
  on conflict (restaurant_id, user_id)
  do update set role = excluded.role;

  insert into public.restaurant_staff_profiles (restaurant_id, user_id, display_name, phone)
  values (p_restaurant_id, v_user_id, btrim(p_display_name), nullif(btrim(p_phone), ''))
  on conflict (restaurant_id, user_id)
  do update set
    display_name = excluded.display_name,
    phone = excluded.phone,
    updated_at = now();

  return v_user_id;
end;
$$;

revoke all on function public.add_waiter_member(uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function public.add_waiter_member(uuid, text, text, text)
  to authenticated;

-- <<< END 20261208102000_waiter_staff_profiles.sql

-- >>> BEGIN 20261208110000_owner_session_payment_collection.sql
drop policy if exists "Members can read kitchen tickets" on public.kitchen_tickets;
create policy "Kitchen staff and managers can read kitchen tickets"
on public.kitchen_tickets for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'kitchen']));

drop policy if exists "Billing staff can read billing profiles" on public.restaurant_billing_profiles;
create policy "Billing staff can read billing profiles"
on public.restaurant_billing_profiles for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'accountant']));

drop policy if exists "Billing staff can read bills" on public.bills;
create policy "Billing staff can read bills"
on public.bills for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'accountant']));

drop policy if exists "Billing staff can read bill orders" on public.bill_orders;
create policy "Billing staff can read bill orders"
on public.bill_orders for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'accountant']));

drop policy if exists "Billing staff can read bill items" on public.bill_items;
create policy "Billing staff can read bill items"
on public.bill_items for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'accountant']));

drop policy if exists "Billing staff can read bill payments" on public.bill_payments;
create policy "Billing staff can read bill payments"
on public.bill_payments for select to authenticated
using (public.has_restaurant_role(restaurant_id, array['owner', 'admin', 'manager', 'cashier', 'accountant']));

revoke all on function public.create_bill(uuid[], jsonb, uuid, text, integer, text, text, text, text)
  from public, anon, authenticated;

create function public.issue_bill(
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
  v_restaurant_id uuid;
begin
  select restaurant_id
  into v_restaurant_id
  from public.orders
  where id = any(p_order_ids)
  order by id
  limit 1;

  if v_restaurant_id is null then
    raise exception 'No billable orders were found';
  end if;

  if not public.has_restaurant_role(v_restaurant_id, array['owner', 'admin', 'manager', 'cashier']) then
    raise exception 'You do not have permission to issue bills';
  end if;

  return public.create_bill(
    p_order_ids,
    p_allocations,
    p_idempotency_key,
    p_split_type,
    p_split_count,
    p_customer_name,
    p_customer_phone,
    p_customer_gstin,
    p_customer_state_code
  );
end;
$$;

revoke all on function public.issue_bill(uuid[], jsonb, uuid, text, integer, text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.issue_bill(uuid[], jsonb, uuid, text, integer, text, text, text, text)
  to authenticated;

create function public.get_payment_collection_count(p_restaurant_id uuid)
returns integer
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_count integer;
begin
  if not public.has_restaurant_role(p_restaurant_id, array['owner', 'admin', 'manager', 'cashier']) then
    raise exception 'You do not have permission to view payment collection status';
  end if;

  with billed_quantities as (
    select bill_item.order_item_id, sum(bill_item.quantity)::integer as quantity
    from public.bill_items bill_item
    join public.bills bill
      on bill.id = bill_item.bill_id
      and bill.restaurant_id = bill_item.restaurant_id
    where bill.restaurant_id = p_restaurant_id
      and bill.status <> 'void'
    group by bill_item.order_item_id
  ),
  paid_amounts as (
    select payment.bill_id, sum(payment.amount_minor)::bigint as amount_minor
    from public.bill_payments payment
    where payment.restaurant_id = p_restaurant_id
    group by payment.bill_id
  ),
  unbilled_by_session as (
    select table_session.id as session_id,
      sum(greatest(order_item.quantity - coalesce(billed.quantity, 0), 0)::bigint
        * order_item.unit_price_minor)::bigint as amount_minor
    from public.table_sessions table_session
    join public.orders order_row
      on order_row.table_session_id = table_session.id
      and order_row.restaurant_id = table_session.restaurant_id
      and order_row.status <> 'cancelled'
    join public.order_items order_item
      on order_item.order_id = order_row.id
      and order_item.restaurant_id = order_row.restaurant_id
      and order_item.kitchen_status <> 'cancelled'
    left join billed_quantities billed on billed.order_item_id = order_item.id
    where table_session.restaurant_id = p_restaurant_id
      and table_session.closed_at is not null
    group by table_session.id
  ),
  unpaid_by_session as (
    select bill.table_session_id as session_id,
      sum(greatest(bill.total_minor - coalesce(paid.amount_minor, 0), 0))::bigint as amount_minor
    from public.bills bill
    left join paid_amounts paid on paid.bill_id = bill.id
    where bill.restaurant_id = p_restaurant_id
      and bill.table_session_id is not null
      and bill.status = 'open'
    group by bill.table_session_id
  )
  select count(*)::integer
  into v_count
  from public.table_sessions table_session
  where table_session.restaurant_id = p_restaurant_id
    and table_session.closed_at is not null
    and (
      coalesce((
        select unbilled.amount_minor
        from unbilled_by_session unbilled
        where unbilled.session_id = table_session.id
      ), 0) > 0
      or coalesce((
        select unpaid.amount_minor
        from unpaid_by_session unpaid
        where unpaid.session_id = table_session.id
      ), 0) > 0
    );

  return coalesce(v_count, 0);
end;
$$;

revoke all on function public.get_payment_collection_count(uuid) from public, anon, authenticated;
grant execute on function public.get_payment_collection_count(uuid) to authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin
      alter publication supabase_realtime add table public.orders;
    exception when duplicate_object then null;
    end;
    begin
      alter publication supabase_realtime add table public.order_items;
    exception when duplicate_object then null;
    end;
  end if;
end;
$$;

-- <<< END 20261208110000_owner_session_payment_collection.sql
