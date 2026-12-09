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
