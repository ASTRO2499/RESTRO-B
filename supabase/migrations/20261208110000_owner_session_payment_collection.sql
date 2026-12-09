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
