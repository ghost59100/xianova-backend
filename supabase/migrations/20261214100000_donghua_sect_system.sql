-- 90-tier Donghua Sect system: schema, RLS, rankings view, and RPCs

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------------
-- sects (evolve existing table for compatibility)
-- ---------------------------------------------------------------------------
create table if not exists public.sects (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  description text,
  leader_id uuid references public.profiles(user_id) on delete set null,
  level integer not null default 1 check (level between 1 and 90),
  sect_exp bigint not null default 0 check (sect_exp >= 0),
  recruit_count integer not null default 0 check (recruit_count >= 0),
  created_at timestamptz not null default now()
);

alter table public.sects add column if not exists leader_id uuid references public.profiles(user_id) on delete set null;
alter table public.sects add column if not exists level integer not null default 1;
alter table public.sects add column if not exists sect_exp bigint not null default 0;
alter table public.sects add column if not exists recruit_count integer not null default 0;
alter table public.sects add column if not exists description text;
alter table public.sects add column if not exists created_at timestamptz not null default now();

update public.sects
set leader_id = founder_id
where leader_id is null and founder_id is not null;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'sects_level_range_check'
      and conrelid = 'public.sects'::regclass
  ) then
    alter table public.sects
      add constraint sects_level_range_check check (level between 1 and 90);
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'sects_sect_exp_nonnegative_check'
      and conrelid = 'public.sects'::regclass
  ) then
    alter table public.sects
      add constraint sects_sect_exp_nonnegative_check check (sect_exp >= 0);
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'sects_recruit_count_nonnegative_check'
      and conrelid = 'public.sects'::regclass
  ) then
    alter table public.sects
      add constraint sects_recruit_count_nonnegative_check check (recruit_count >= 0);
  end if;
end $$;

create index if not exists idx_sects_leader_id on public.sects(leader_id);
create index if not exists idx_sects_level_exp on public.sects(level desc, sect_exp desc, created_at asc);

-- Keep leader/founder aligned for legacy callers.
create or replace function public.sync_sect_leader_founder()
returns trigger
language plpgsql
as $$
begin
  if new.leader_id is null and new.founder_id is not null then
    new.leader_id := new.founder_id;
  elsif new.founder_id is null and new.leader_id is not null then
    new.founder_id := new.leader_id;
  elsif new.leader_id is not null and new.founder_id is not null and new.leader_id <> new.founder_id then
    new.founder_id := new.leader_id;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_sync_sect_leader_founder on public.sects;
create trigger trg_sync_sect_leader_founder
before insert or update on public.sects
for each row execute function public.sync_sect_leader_founder();

-- ---------------------------------------------------------------------------
-- sect_members
-- ---------------------------------------------------------------------------
create table if not exists public.sect_members (
  sect_id uuid not null references public.sects(id) on delete cascade,
  user_id uuid not null references public.profiles(user_id) on delete cascade,
  role text not null check (role in ('leader', 'grand_elder', 'elder', 'core_disciple', 'outer_disciple')),
  contributed_exp bigint not null default 0 check (contributed_exp >= 0),
  joined_at timestamptz not null default now(),
  last_cultivation_at date,
  primary key (sect_id, user_id),
  unique (user_id)
);

create index if not exists idx_sect_members_sect_role on public.sect_members(sect_id, role);

-- Backfill existing sect leaders as members.
insert into public.sect_members (sect_id, user_id, role, contributed_exp, joined_at)
select s.id, s.leader_id, 'leader', 0, coalesce(s.created_at, now())
from public.sects s
where s.leader_id is not null
on conflict (user_id) do nothing;

-- ---------------------------------------------------------------------------
-- sect_join_requests
-- ---------------------------------------------------------------------------
create table if not exists public.sect_join_requests (
  id uuid primary key default gen_random_uuid(),
  sect_id uuid not null references public.sects(id) on delete cascade,
  user_id uuid not null references public.profiles(user_id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'rejected', 'cancelled')),
  note text,
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolved_by uuid references public.profiles(user_id) on delete set null,
  constraint sect_join_requests_resolved_check
    check ((status = 'pending' and resolved_at is null) or (status <> 'pending' and resolved_at is not null))
);

create unique index if not exists idx_sect_join_requests_one_pending
  on public.sect_join_requests(sect_id, user_id)
  where status = 'pending';
create index if not exists idx_sect_join_requests_sect_status on public.sect_join_requests(sect_id, status, created_at desc);
create index if not exists idx_sect_join_requests_user_status on public.sect_join_requests(user_id, status, created_at desc);

-- ---------------------------------------------------------------------------
-- RLS
-- ---------------------------------------------------------------------------
alter table public.sects enable row level security;
alter table public.sect_members enable row level security;
alter table public.sect_join_requests enable row level security;

drop policy if exists "Sects are viewable by everyone" on public.sects;
create policy "Sects are viewable by everyone"
  on public.sects for select
  using (true);

drop policy if exists "Authenticated users can create sect" on public.sects;
create policy "Authenticated users can create sect"
  on public.sects for insert
  to authenticated
  with check (
    auth.uid() = leader_id
    and (founder_id is null or auth.uid() = founder_id)
  );

drop policy if exists "Sect leaders can update their sect" on public.sects;
create policy "Sect leaders can update their sect"
  on public.sects for update
  to authenticated
  using (auth.uid() = leader_id)
  with check (auth.uid() = leader_id);

drop policy if exists "Sect leaders can delete their sect" on public.sects;
create policy "Sect leaders can delete their sect"
  on public.sects for delete
  to authenticated
  using (auth.uid() = leader_id);

drop policy if exists "Sect members are viewable by everyone" on public.sect_members;
create policy "Sect members are viewable by everyone"
  on public.sect_members for select
  using (true);

drop policy if exists "Leaders can manage sect members" on public.sect_members;
create policy "Leaders can manage sect members"
  on public.sect_members for insert
  to authenticated
  with check (
    exists (
      select 1 from public.sects s
      where s.id = sect_id and s.leader_id = auth.uid()
    )
  );

drop policy if exists "Leaders can update sect members" on public.sect_members;
create policy "Leaders can update sect members"
  on public.sect_members for update
  to authenticated
  using (
    exists (
      select 1 from public.sects s
      where s.id = sect_id and s.leader_id = auth.uid()
    )
  )
  with check (
    exists (
      select 1 from public.sects s
      where s.id = sect_id and s.leader_id = auth.uid()
    )
  );

drop policy if exists "Leaders or self can remove sect members" on public.sect_members;
create policy "Leaders or self can remove sect members"
  on public.sect_members for delete
  to authenticated
  using (
    user_id = auth.uid()
    or exists (
      select 1 from public.sects s
      where s.id = sect_id and s.leader_id = auth.uid()
    )
  );

drop policy if exists "Join requests visible to requester or sect leader" on public.sect_join_requests;
create policy "Join requests visible to requester or sect leader"
  on public.sect_join_requests for select
  to authenticated
  using (
    user_id = auth.uid()
    or exists (
      select 1 from public.sects s
      where s.id = sect_id and s.leader_id = auth.uid()
    )
  );

drop policy if exists "Users can create own join requests" on public.sect_join_requests;
create policy "Users can create own join requests"
  on public.sect_join_requests for insert
  to authenticated
  with check (
    user_id = auth.uid()
    and status = 'pending'
    and not exists (
      select 1 from public.sect_members sm
      where sm.user_id = auth.uid()
    )
  );

drop policy if exists "Requester or leader can update join requests" on public.sect_join_requests;
create policy "Requester or leader can update join requests"
  on public.sect_join_requests for update
  to authenticated
  using (
    user_id = auth.uid()
    or exists (
      select 1 from public.sects s
      where s.id = sect_id and s.leader_id = auth.uid()
    )
  )
  with check (
    user_id = auth.uid()
    or exists (
      select 1 from public.sects s
      where s.id = sect_id and s.leader_id = auth.uid()
    )
  );

-- ---------------------------------------------------------------------------
-- Rankings / perks view
-- ---------------------------------------------------------------------------
create or replace view public.sect_rankings_view as
with ranked as (
  select
    s.id as sect_id,
    s.name,
    s.description,
    s.leader_id,
    s.level,
    s.sect_exp,
    s.recruit_count,
    s.created_at,
    count(sm.user_id)::int as member_count,
    dense_rank() over (order by s.level desc, s.sect_exp desc, s.created_at asc, s.id asc) as global_rank
  from public.sects s
  left join public.sect_members sm on sm.sect_id = s.id
  group by s.id
)
select
  sect_id,
  name,
  description,
  leader_id,
  level,
  sect_exp,
  recruit_count,
  created_at,
  member_count,
  global_rank,
  ((level - 1) / 10) + 1 as grade,
  ((level - 1) % 10) + 1 as stage,
  case ((level - 1) / 10) + 1
    when 1 then 'Mortal Dust Sect'
    when 2 then 'Qi Condensation Pavilion'
    when 3 then 'Foundation Spirit Hall'
    when 4 then 'Golden Core Palace'
    when 5 then 'Nascent Soul Alliance'
    when 6 then 'Soul Douluo Sanctuary'
    when 7 then 'Dou Zun Celestial Sect'
    when 8 then 'Star Traveler Legion'
    when 9 then 'Supreme God King Dynasty'
  end as grade_name,
  case ((level - 1) / 10) + 1
    when 1 then 'Mortal Dust Sect'
    when 2 then 'Qi Condensation Pavilion'
    when 3 then 'Foundation Spirit Hall'
    when 4 then 'Golden Core Palace'
    when 5 then 'Nascent Soul Alliance'
    when 6 then 'Soul Douluo Sanctuary'
    when 7 then 'Dou Zun Celestial Sect'
    when 8 then 'Star Traveler Legion'
    when 9 then 'Supreme God King Dynasty'
  end || ' - Stage ' || (((level - 1) % 10) + 1)::text as tier_label,
  case
    when global_rank = 1 then '#1 Eternal Ancestral Sect'
    when global_rank between 2 and 10 then '#2-10 Ten Great Immortal Sects'
    when global_rank between 11 and 50 then '#11-50 Heavenly Dao Academies'
    when global_rank between 51 and 100 then '#51-100 Rising Dragon Clans'
    else 'Unranked Sect'
  end as global_rank_title,
  round(1.0 + ((level - 1)::numeric / 89) * 2.0, 2) as exp_multiplier,
  (10 + (level - 1) * 5)::int as max_members,
  case
    when level >= 61 then array['outer_disciple', 'core_disciple', 'elder', 'grand_elder']
    when level >= 31 then array['outer_disciple', 'core_disciple', 'elder']
    else array['outer_disciple']
  end::text[] as unlocked_roles,
  (level >= 31) as elder_roles_unlocked,
  (level >= 61) as grand_elder_unlocked
from ranked;

grant select on public.sect_rankings_view to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Helper: sect EXP required per level (cumulative-style threshold curve)
-- ---------------------------------------------------------------------------
create or replace function public.sect_exp_required_for_level(p_level integer)
returns bigint
language sql
immutable
strict
as $$
  select (200 + (greatest(p_level, 1) - 1) * 150)::bigint;
$$;

-- ---------------------------------------------------------------------------
-- RPC: accept_sect_recruit
-- ---------------------------------------------------------------------------
create or replace function public.accept_sect_recruit(p_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor uuid := auth.uid();
  v_req record;
  v_sect record;
  v_member_count integer;
  v_cost bigint;
  v_actor_exp bigint;
  v_new_member_id uuid;
begin
  if v_actor is null then
    raise exception 'Authentication required';
  end if;

  select r.id, r.sect_id, r.user_id, r.status
    into v_req
  from public.sect_join_requests r
  where r.id = p_request_id
  for update;

  if not found then
    raise exception 'Join request not found';
  end if;

  if v_req.status <> 'pending' then
    raise exception 'Join request is not pending';
  end if;

  select s.id, s.leader_id, s.level, s.recruit_count
    into v_sect
  from public.sects s
  where s.id = v_req.sect_id
  for update;

  if not found then
    raise exception 'Sect not found';
  end if;

  if v_sect.leader_id <> v_actor then
    raise exception 'Only the sect leader can accept recruits';
  end if;

  if exists (select 1 from public.sect_members sm where sm.user_id = v_req.user_id) then
    update public.sect_join_requests
    set status = 'rejected', resolved_at = now(), resolved_by = v_actor
    where id = v_req.id;
    raise exception 'Cultivator is already in a sect';
  end if;

  select count(*)::int into v_member_count
  from public.sect_members sm
  where sm.sect_id = v_sect.id;

  if v_member_count >= (10 + (v_sect.level - 1) * 5) then
    raise exception 'Sect is at max member capacity';
  end if;

  if v_sect.recruit_count = 0 then
    v_cost := 30;
  else
    v_cost := round(100 + ((v_sect.level - 1)::numeric / 89) * 100)::bigint; -- 100..200
  end if;

  select p.exp into v_actor_exp
  from public.profiles p
  where p.user_id = v_actor
  for update;

  if v_actor_exp is null then
    raise exception 'Leader profile not found';
  end if;

  if v_actor_exp < v_cost then
    raise exception 'Insufficient EXP to recruit (cost: %)', v_cost;
  end if;

  update public.profiles
  set exp = exp - v_cost,
      sect_id = v_sect.id,
      sect_affiliation = (select name from public.sects where id = v_sect.id),
      updated_at = now()
  where user_id = v_actor;

  insert into public.sect_members (sect_id, user_id, role, contributed_exp, joined_at)
  values (v_sect.id, v_req.user_id, 'outer_disciple', 0, now())
  returning user_id into v_new_member_id;

  update public.profiles
  set sect_id = v_sect.id,
      sect_affiliation = (select name from public.sects where id = v_sect.id),
      updated_at = now()
  where user_id = v_req.user_id;

  update public.sects
  set recruit_count = recruit_count + 1
  where id = v_sect.id;

  update public.sect_join_requests
  set status = 'accepted', resolved_at = now(), resolved_by = v_actor
  where id = v_req.id;

  update public.sect_join_requests
  set status = 'rejected', resolved_at = now(), resolved_by = v_actor
  where user_id = v_req.user_id
    and status = 'pending'
    and id <> v_req.id;

  return jsonb_build_object(
    'sect_id', v_sect.id,
    'member_user_id', v_new_member_id,
    'role', 'outer_disciple',
    'recruit_cost_exp', v_cost,
    'recruit_count', v_sect.recruit_count + 1
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- RPC: promote_sect_member
-- ---------------------------------------------------------------------------
create or replace function public.promote_sect_member(
  p_sect_id uuid,
  p_target_user_id uuid,
  p_new_role text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor uuid := auth.uid();
  v_sect record;
  v_target record;
  v_allowed text[];
begin
  if v_actor is null then
    raise exception 'Authentication required';
  end if;

  if p_new_role not in ('grand_elder', 'elder', 'core_disciple', 'outer_disciple') then
    raise exception 'Invalid role: %', p_new_role;
  end if;

  select s.id, s.leader_id, s.level
    into v_sect
  from public.sects s
  where s.id = p_sect_id
  for update;

  if not found then
    raise exception 'Sect not found';
  end if;

  if v_sect.leader_id <> v_actor then
    raise exception 'Only the sect leader can promote members';
  end if;

  if p_target_user_id = v_sect.leader_id then
    raise exception 'Leader role cannot be changed';
  end if;

  select sm.sect_id, sm.user_id, sm.role
    into v_target
  from public.sect_members sm
  where sm.sect_id = p_sect_id and sm.user_id = p_target_user_id
  for update;

  if not found then
    raise exception 'Target is not a member of this sect';
  end if;

  v_allowed := case
    when v_sect.level >= 61 then array['outer_disciple', 'core_disciple', 'elder', 'grand_elder']
    when v_sect.level >= 31 then array['outer_disciple', 'core_disciple', 'elder']
    else array['outer_disciple']
  end;

  if not (p_new_role = any(v_allowed)) then
    raise exception 'Role % is not unlocked at sect level %', p_new_role, v_sect.level;
  end if;

  update public.sect_members
  set role = p_new_role
  where sect_id = p_sect_id and user_id = p_target_user_id;

  return jsonb_build_object(
    'sect_id', p_sect_id,
    'user_id', p_target_user_id,
    'old_role', v_target.role,
    'new_role', p_new_role,
    'unlocked_roles', v_allowed
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- RPC: claim_sect_daily_cultivation
-- Grants multiplied EXP to the member and contributes 10% to sect_exp.
-- Auto-levels the sect up to level 90 based on sect_exp thresholds.
-- ---------------------------------------------------------------------------
create or replace function public.claim_sect_daily_cultivation(p_sect_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_actor uuid := auth.uid();
  v_sect record;
  v_member record;
  v_now date := (now() at time zone 'utc')::date;
  v_base_exp bigint := 100;
  v_multiplier numeric(4,2);
  v_granted_exp bigint;
  v_contribution bigint;
  v_new_sect_exp bigint;
  v_new_level integer;
  v_required bigint;
  v_levels_gained integer := 0;
begin
  if v_actor is null then
    raise exception 'Authentication required';
  end if;

  select s.id, s.level, s.sect_exp, s.name
    into v_sect
  from public.sects s
  where s.id = p_sect_id
  for update;

  if not found then
    raise exception 'Sect not found';
  end if;

  select sm.sect_id, sm.user_id, sm.role, sm.contributed_exp, sm.last_cultivation_at
    into v_member
  from public.sect_members sm
  where sm.sect_id = p_sect_id and sm.user_id = v_actor
  for update;

  if not found then
    raise exception 'You are not a member of this sect';
  end if;

  if v_member.last_cultivation_at = v_now then
    raise exception 'Daily cultivation already claimed for this sect today';
  end if;

  v_multiplier := round(1.0 + ((v_sect.level - 1)::numeric / 89) * 2.0, 2);
  v_granted_exp := floor(v_base_exp * v_multiplier)::bigint;
  v_contribution := greatest(1, floor(v_granted_exp * 0.10)::bigint);

  -- Grant EXP to member.
  update public.profiles
  set exp = coalesce(exp, 0) + v_granted_exp,
      updated_at = now()
  where user_id = v_actor;

  -- Update member contribution + daily marker.
  update public.sect_members
  set contributed_exp = contributed_exp + v_contribution,
      last_cultivation_at = v_now
  where sect_id = p_sect_id and user_id = v_actor;

  -- Apply sect contribution and auto-level.
  v_new_sect_exp := v_sect.sect_exp + v_contribution;
  v_new_level := v_sect.level;

  while v_new_level < 90 loop
    v_required := public.sect_exp_required_for_level(v_new_level);
    exit when v_new_sect_exp < v_required;
    v_new_sect_exp := v_new_sect_exp - v_required;
    v_new_level := v_new_level + 1;
    v_levels_gained := v_levels_gained + 1;
  end loop;

  -- At max level, keep accumulating exp (no overflow loss).
  if v_new_level >= 90 then
    v_new_level := 90;
  end if;

  update public.sects
  set sect_exp = v_new_sect_exp,
      level = v_new_level
  where id = p_sect_id;

  return jsonb_build_object(
    'sect_id', p_sect_id,
    'user_id', v_actor,
    'base_exp', v_base_exp,
    'exp_multiplier', v_multiplier,
    'granted_exp', v_granted_exp,
    'sect_contribution_exp', v_contribution,
    'sect_level_before', v_sect.level,
    'sect_level_after', v_new_level,
    'levels_gained', v_levels_gained,
    'sect_exp_remaining', v_new_sect_exp,
    'next_level_exp_required', case when v_new_level < 90 then public.sect_exp_required_for_level(v_new_level) else null end
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------
revoke all on function public.accept_sect_recruit(uuid) from public;
revoke all on function public.promote_sect_member(uuid, uuid, text) from public;
revoke all on function public.claim_sect_daily_cultivation(uuid) from public;
revoke all on function public.sect_exp_required_for_level(integer) from public;

grant execute on function public.accept_sect_recruit(uuid) to authenticated;
grant execute on function public.promote_sect_member(uuid, uuid, text) to authenticated;
grant execute on function public.claim_sect_daily_cultivation(uuid) to authenticated;
grant execute on function public.sect_exp_required_for_level(integer) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Auto-enroll sect leader as member on sect creation and sync profile.sect_id
-- ---------------------------------------------------------------------------
create or replace function public.handle_new_sect()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.leader_id is null then
    raise exception 'Sect leader_id is required';
  end if;

  if exists (
    select 1 from public.sect_members sm
    where sm.user_id = new.leader_id and sm.sect_id <> new.id
  ) then
    raise exception 'Leader is already a member of another sect';
  end if;

  insert into public.sect_members (sect_id, user_id, role, contributed_exp, joined_at)
  values (new.id, new.leader_id, 'leader', 0, coalesce(new.created_at, now()))
  on conflict (user_id) do nothing;

  update public.profiles
  set sect_id = new.id,
      sect_affiliation = new.name,
      updated_at = now()
  where user_id = new.leader_id;

  return new;
end;
$$;

drop trigger if exists trg_handle_new_sect on public.sects;
create trigger trg_handle_new_sect
after insert on public.sects
for each row execute function public.handle_new_sect();
