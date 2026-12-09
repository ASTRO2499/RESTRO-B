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
