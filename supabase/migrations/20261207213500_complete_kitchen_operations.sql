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
