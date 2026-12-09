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
