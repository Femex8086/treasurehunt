-- DIGITAL IQ 2026 — Treasure Hunt
-- Run the whole file in Supabase SQL Editor after creating your Supabase project.
-- Student progress is written only through secure RPC functions. Do not expose a service-role key in the browser.

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create table if not exists public.admin_users (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.app_settings (
  singleton boolean primary key default true check (singleton),
  game_enabled boolean not null default false,
  leaderboard_published boolean not null default true,
  updated_at timestamptz not null default now()
);
insert into public.app_settings (singleton) values (true) on conflict (singleton) do nothing;

create table if not exists public.checkpoint_templates (
  id uuid primary key default gen_random_uuid(),
  location_name text not null unique,
  clue_text text not null,
  is_start boolean not null default false,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists checkpoint_one_start_idx
  on public.checkpoint_templates ((is_start))
  where is_start = true;

create table if not exists public.teams (
  id uuid primary key default gen_random_uuid(),
  registration_id text,
  team_name text not null,
  participant_1_name text not null,
  participant_1_mobile text not null,
  participant_2_name text not null,
  participant_2_mobile text not null,
  -- Nullable legacy column retained so this schema upgrades an earlier test setup.
  -- New teams authenticate with registration_id; no extra access code is generated.
  access_code_hash text unique,
  current_level integer not null default 0,
  total_levels integer not null default 0,
  started_at timestamptz,
  completed_at timestamptz,
  is_disqualified boolean not null default false,
  created_at timestamptz not null default now()
);

-- Upgrade an earlier schema that used generated access codes.
alter table public.teams add column if not exists registration_id text;
alter table public.teams alter column access_code_hash drop not null;
create unique index if not exists teams_registration_id_unique_idx
  on public.teams (upper(trim(registration_id)))
  where registration_id is not null and length(trim(registration_id)) > 0;

-- Imported students come from the main Computer Literacy Day registration CSV.
-- Each registered student can belong to at most one two-person Treasure Hunt team.
create table if not exists public.registered_students (
  registration_id text primary key,
  full_name text not null,
  mobile text not null,
  department text not null default '',
  year text not null default '',
  team_id uuid references public.teams(id) on delete restrict,
  team_position integer,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint registered_students_team_position_check check (
    (team_id is null and team_position is null) or
    (team_id is not null and team_position in (1, 2))
  )
);
create unique index if not exists registered_students_team_position_unique_idx
  on public.registered_students (team_id, team_position)
  where team_id is not null;
create index if not exists registered_students_name_idx
  on public.registered_students (lower(full_name));

create table if not exists public.team_levels (
  id uuid primary key default gen_random_uuid(),
  team_id uuid not null references public.teams(id) on delete cascade,
  checkpoint_template_id uuid references public.checkpoint_templates(id) on delete set null,
  level_number integer not null check (level_number > 0),
  location_name text not null,
  clue_text text not null,
  answer_hash text not null,
  started_at timestamptz,
  completed_at timestamptz,
  duration_ms bigint,
  created_at timestamptz not null default now(),
  unique (team_id, level_number)
);
create index if not exists team_levels_team_order_idx on public.team_levels(team_id, level_number);
-- Keep the printable physical code for the admin-only route editor/export.
-- Students only validate against answer_hash through the team_submit_answer RPC.
alter table public.team_levels add column if not exists answer_code text;

create table if not exists public.team_sessions (
  token_hash text primary key,
  team_id uuid not null references public.teams(id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '24 hours'),
  revoked_at timestamptz
);
create index if not exists team_sessions_team_idx on public.team_sessions(team_id);

create table if not exists public.team_attempts (
  id bigint generated always as identity primary key,
  team_id uuid not null references public.teams(id) on delete cascade,
  level_number integer not null,
  is_correct boolean not null,
  submitted_at timestamptz not null default now()
);
create index if not exists team_attempts_team_idx on public.team_attempts(team_id, level_number);

-- No browser client receives direct access to any operational table.
-- All reads and writes go through the security-definer RPCs below.
alter table public.admin_users enable row level security;
alter table public.app_settings enable row level security;
alter table public.checkpoint_templates enable row level security;
alter table public.teams enable row level security;
alter table public.team_levels enable row level security;
alter table public.team_sessions enable row level security;
alter table public.team_attempts enable row level security;
alter table public.registered_students enable row level security;

drop policy if exists "Admins manage admin list" on public.admin_users;
drop policy if exists "Admins manage settings" on public.app_settings;
drop policy if exists "Admins manage checkpoint templates" on public.checkpoint_templates;
drop policy if exists "Admins manage teams" on public.teams;
drop policy if exists "Admins manage team levels" on public.team_levels;
drop policy if exists "Admins manage team sessions" on public.team_sessions;
drop policy if exists "Admins view team attempts" on public.team_attempts;

revoke all on table public.admin_users, public.app_settings, public.checkpoint_templates,
  public.teams, public.team_levels, public.team_sessions, public.team_attempts,
  public.registered_students
from anon, authenticated;

create or replace function public.is_digital_iq_admin()
returns boolean
language sql stable security definer
set search_path = public
as $$
  select exists (select 1 from public.admin_users where user_id = auth.uid());
$$;

create or replace function public.admin_get_settings()
returns jsonb
language plpgsql stable security definer
set search_path = public
as $$
declare v_result jsonb;
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  select jsonb_build_object(
    'game_enabled', game_enabled,
    'leaderboard_published', leaderboard_published
  ) into v_result from public.app_settings where singleton = true;
  return coalesce(v_result, '{}'::jsonb);
end;
$$;

create or replace function public.admin_update_settings(
  p_game_enabled boolean,
  p_leaderboard_published boolean
)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  update public.app_settings
    set game_enabled = p_game_enabled,
        leaderboard_published = p_leaderboard_published,
        updated_at = now()
  where singleton = true;
  return jsonb_build_object('ok', true, 'game_enabled', p_game_enabled, 'leaderboard_published', p_leaderboard_published);
end;
$$;

create or replace function public.admin_list_checkpoints()
returns jsonb
language plpgsql stable security definer
set search_path = public
as $$
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', id, 'location_name', location_name, 'clue_text', clue_text,
      'is_start', is_start, 'is_active', is_active
    ) order by is_start desc, created_at)
    from public.checkpoint_templates
  ), '[]'::jsonb);
end;
$$;

create or replace function public.admin_add_checkpoint(
  p_location_name text,
  p_clue_text text,
  p_is_start boolean default false
)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare
  v_id uuid;
  v_is_start boolean;
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  if length(trim(coalesce(p_location_name, ''))) = 0 or length(trim(coalesce(p_clue_text, ''))) = 0 then
    raise exception 'Location and clue are required';
  end if;
  v_is_start := lower(trim(p_location_name)) = 'canteen';
  if coalesce(p_is_start, false) and not v_is_start then
    raise exception 'Canteen must remain the starting checkpoint';
  end if;
  if v_is_start then update public.checkpoint_templates set is_start = false where is_start = true; end if;
  insert into public.checkpoint_templates (location_name, clue_text, is_start, is_active)
  values (trim(p_location_name), trim(p_clue_text), v_is_start, true)
  on conflict (location_name) do update
    set clue_text = excluded.clue_text, is_start = excluded.is_start, is_active = true
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;

create or replace function public.admin_import_teams(p_teams jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare
  v_item jsonb;
  v_registration_id text;
  v_id uuid;
  v_result jsonb := '[]'::jsonb;
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  if jsonb_typeof(p_teams) <> 'array' then raise exception 'Expected an array of teams'; end if;

  for v_item in select value from jsonb_array_elements(p_teams)
  loop
    v_registration_id := upper(trim(coalesce(v_item->>'registration_id', '')));
    if length(v_registration_id) = 0 then
      raise exception 'Every team must have its existing Registration ID';
    end if;
    if nullif(trim(v_item->>'team_name'), '') is null
      or nullif(trim(v_item->>'participant_1_name'), '') is null
      or nullif(trim(v_item->>'participant_1_mobile'), '') is null
      or nullif(trim(v_item->>'participant_2_name'), '') is null
      or nullif(trim(v_item->>'participant_2_mobile'), '') is null then
      raise exception 'Every team must contain exactly two participants with names and mobile numbers';
    end if;

    -- Update an existing imported team if the same Registration ID is uploaded again.
    select id into v_id from public.teams
    where upper(trim(registration_id)) = v_registration_id
    limit 1 for update;

    -- Also adopt a matching team from the earlier access-code CSV format.
    if v_id is null then
      select id into v_id from public.teams
      where registration_id is null
        and upper(trim(team_name)) = upper(trim(v_item->>'team_name'))
        and participant_1_mobile = trim(v_item->>'participant_1_mobile')
        and participant_2_mobile = trim(v_item->>'participant_2_mobile')
      order by created_at desc
      limit 1 for update;
    end if;

    if v_id is null then
      insert into public.teams (
        registration_id, team_name, participant_1_name, participant_1_mobile,
        participant_2_name, participant_2_mobile
      ) values (
        v_registration_id, trim(v_item->>'team_name'),
        trim(v_item->>'participant_1_name'), trim(v_item->>'participant_1_mobile'),
        trim(v_item->>'participant_2_name'), trim(v_item->>'participant_2_mobile')
      ) returning id into v_id;
    else
      update public.teams set
        registration_id = v_registration_id,
        team_name = trim(v_item->>'team_name'),
        participant_1_name = trim(v_item->>'participant_1_name'),
        participant_1_mobile = trim(v_item->>'participant_1_mobile'),
        participant_2_name = trim(v_item->>'participant_2_name'),
        participant_2_mobile = trim(v_item->>'participant_2_mobile')
      where id = v_id;
    end if;

    v_result := v_result || jsonb_build_array(jsonb_build_object(
      'team_id', v_id,
      'registration_id', v_registration_id,
      'team_name', trim(v_item->>'team_name')
    ));
  end loop;
  return v_result;
end;
$$;

-- Import the student export from the main Computer Literacy Day registration portal.
create or replace function public.admin_import_students(p_students jsonb)
returns jsonb
language plpgsql security definer
set search_path = public
as $import_students$
declare
  v_item jsonb;
  v_registration_id text;
  v_count integer := 0;
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  if jsonb_typeof(p_students) <> 'array' then raise exception 'Expected an array of registered students'; end if;

  for v_item in select value from jsonb_array_elements(p_students)
  loop
    v_registration_id := upper(trim(coalesce(v_item->>'registration_id', '')));
    if length(v_registration_id) = 0 then
      raise exception 'Every student row must include a Registration ID';
    end if;
    if nullif(trim(v_item->>'full_name'), '') is null then
      raise exception 'Student % is missing full_name', v_registration_id;
    end if;
    if nullif(trim(v_item->>'mobile'), '') is null then
      raise exception 'Student % is missing mobile', v_registration_id;
    end if;

    insert into public.registered_students (
      registration_id, full_name, mobile, department, year, updated_at
    ) values (
      v_registration_id,
      trim(v_item->>'full_name'),
      trim(v_item->>'mobile'),
      coalesce(trim(v_item->>'department'), ''),
      coalesce(trim(v_item->>'year'), ''),
      now()
    )
    on conflict (registration_id) do update set
      full_name = excluded.full_name,
      mobile = excluded.mobile,
      department = excluded.department,
      year = excluded.year,
      updated_at = now();

    -- Keep a previously assigned team's copied participant details in sync on re-import.
    update public.teams t
    set participant_1_name = case when s.team_position = 1 then s.full_name else t.participant_1_name end,
        participant_1_mobile = case when s.team_position = 1 then s.mobile else t.participant_1_mobile end,
        participant_2_name = case when s.team_position = 2 then s.full_name else t.participant_2_name end,
        participant_2_mobile = case when s.team_position = 2 then s.mobile else t.participant_2_mobile end
    from public.registered_students s
    where s.registration_id = v_registration_id and s.team_id = t.id;

    v_count := v_count + 1;
  end loop;

  return jsonb_build_object('ok', true, 'imported_count', v_count);
end;
$import_students$;
create or replace function public.admin_list_students()
returns jsonb
language plpgsql stable security definer
set search_path = public
as $list_students$
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'registration_id', s.registration_id,
      'full_name', s.full_name,
      'mobile', s.mobile,
      'department', s.department,
      'year', s.year,
      'team_id', s.team_id,
      'team_position', s.team_position,
      'team_name', t.team_name
    ) order by lower(s.full_name), s.registration_id)
    from public.registered_students s
    left join public.teams t on t.id = s.team_id
  ), '[]'::jsonb);
end;
$list_students$;
create or replace function public.admin_create_team_from_students(
  p_registration_ids text[],
  p_team_name text default null
)
returns jsonb
language plpgsql security definer
set search_path = public
as $create_student_team$
declare
  v_registration_1 text;
  v_registration_2 text;
  v_student_1 public.registered_students%rowtype;
  v_student_2 public.registered_students%rowtype;
  v_team_id uuid;
  v_team_name text;
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  if coalesce(array_length(p_registration_ids, 1), 0) <> 2 then
    raise exception 'Select exactly two registered students for each team';
  end if;

  v_registration_1 := upper(trim(coalesce(p_registration_ids[1], '')));
  v_registration_2 := upper(trim(coalesce(p_registration_ids[2], '')));
  if v_registration_1 = '' or v_registration_2 = '' or v_registration_1 = v_registration_2 then
    raise exception 'Choose two different Registration IDs';
  end if;

  select * into v_student_1 from public.registered_students
  where registration_id = v_registration_1 for update;
  if not found then raise exception 'Student Registration ID % was not found in the uploaded CSV', v_registration_1; end if;

  select * into v_student_2 from public.registered_students
  where registration_id = v_registration_2 for update;
  if not found then raise exception 'Student Registration ID % was not found in the uploaded CSV', v_registration_2; end if;

  if v_student_1.team_id is not null then
    raise exception '% is already assigned to a team', v_student_1.full_name;
  end if;
  if v_student_2.team_id is not null then
    raise exception '% is already assigned to a team', v_student_2.full_name;
  end if;

  v_team_name := coalesce(
    nullif(trim(coalesce(p_team_name, '')), ''),
    v_student_1.full_name || ' + ' || v_student_2.full_name
  );

  insert into public.teams (
    registration_id, team_name,
    participant_1_name, participant_1_mobile,
    participant_2_name, participant_2_mobile
  ) values (
    null, v_team_name,
    v_student_1.full_name, v_student_1.mobile,
    v_student_2.full_name, v_student_2.mobile
  ) returning id into v_team_id;

  update public.registered_students
  set team_id = v_team_id, team_position = 1, updated_at = now()
  where registration_id = v_registration_1;

  update public.registered_students
  set team_id = v_team_id, team_position = 2, updated_at = now()
  where registration_id = v_registration_2;

  return jsonb_build_object(
    'ok', true,
    'team_id', v_team_id,
    'team_name', v_team_name,
    'participant_1_registration_id', v_registration_1,
    'participant_2_registration_id', v_registration_2
  );
end;
$create_student_team$;
create or replace function public.admin_list_route_codes()
returns jsonb
language plpgsql stable security definer
set search_path = public
as $
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', l.id,
      'team_id', t.id,
      'team_name', t.team_name,
      'level_number', l.level_number,
      'location_name', l.location_name,
      'clue_text', l.clue_text,
      'physical_code', coalesce(l.answer_code, '')
    ) order by t.created_at, t.team_name, l.level_number)
    from public.team_levels l
    join public.teams t on t.id = l.team_id
    where t.started_at is null and not t.is_disqualified
  ), '[]'::jsonb);
end;
$;

create or replace function public.admin_update_route_code(
  p_team_id uuid,
  p_level_number integer,
  p_physical_code text
)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $
declare
  v_code text := upper(trim(coalesce(p_physical_code, '')));
  v_level_id uuid;
  v_team_name text;
  v_location_name text;
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  if v_code !~ '^[A-Z0-9-]{3,32}
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare
  v_team record;
  v_point record;
  v_point_id uuid;
  v_route_ids uuid[];
  v_route_signature text;
  v_attempts integer;
  v_start public.checkpoint_templates%rowtype;
  v_level integer;
  v_code text;
  v_result jsonb := '[]'::jsonb;
  v_count integer;
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  if p_levels_per_team < 1 or p_levels_per_team > 20 then raise exception 'Tasks per team must be between 1 and 20'; end if;

  -- Canteen is the fixed physical starting point, not a riddle/code task.
  select * into v_start from public.checkpoint_templates
  where is_active = true and is_start = true limit 1;
  if not found then raise exception 'Mark Canteen as the starting checkpoint before generating routes'; end if;

  -- Require the requested number of destinations in addition to the Canteen start.
  select count(*) into v_count from public.checkpoint_templates
  where is_active = true and id <> v_start.id;
  if v_count < p_levels_per_team then
    raise exception 'Add at least % active destination checkpoints in addition to Canteen', p_levels_per_team;
  end if;

  for v_team in
    select * from public.teams
    where started_at is null and not is_disqualified
    order by created_at
  loop
    delete from public.team_levels where team_id = v_team.id;

    -- Build a shuffled route using destinations only; Canteen is always the common start.
    -- Try to give every team a different route order where enough permutations exist.
    v_attempts := 0;
    loop
      v_attempts := v_attempts + 1;
      select array_agg(candidate.id order by candidate.shuffle_key)
        into v_route_ids
      from (
        select picked.id, random() as shuffle_key
        from (
          select id
          from public.checkpoint_templates
          where is_active = true and id <> v_start.id
          order by random()
          limit p_levels_per_team
        ) picked
      ) candidate;

      v_route_signature := array_to_string(v_route_ids, ',');
      exit when v_attempts >= 300 or not exists (
        select 1
        from (
          select team_id, string_agg(checkpoint_template_id::text, ',' order by level_number) as route_signature
          from public.team_levels
          where team_id <> v_team.id
          group by team_id
        ) used_routes
        where used_routes.route_signature = v_route_signature
      );
    end loop;

    -- Level 1 is the first destination clue shown while the team is at Canteen.
    v_level := 0;
    foreach v_point_id in array v_route_ids
    loop
      select * into v_point from public.checkpoint_templates where id = v_point_id;
      v_level := v_level + 1;
      v_code := upper(encode(gen_random_bytes(4), 'hex'));
      insert into public.team_levels (team_id, checkpoint_template_id, level_number, location_name, clue_text, answer_code, answer_hash)
      values (v_team.id, v_point.id, v_level, v_point.location_name, v_point.clue_text, v_code,
        encode(digest(v_code, 'sha256'), 'hex'));
      v_result := v_result || jsonb_build_array(jsonb_build_object(
        'team_name', v_team.team_name, 'team_id', v_team.id, 'level_number', v_level,
        'location_name', v_point.location_name, 'clue_text', v_point.clue_text, 'physical_code', v_code
      ));
    end loop;

    update public.teams
    set current_level = 0, total_levels = p_levels_per_team
    where id = v_team.id;
  end loop;

  return v_result;
end;
$$;

create or replace function public.team_get_state(p_session_token text)
returns jsonb
language plpgsql stable security definer
set search_path = public, extensions
as $$
declare
  v_team public.teams%rowtype;
  v_level public.team_levels%rowtype;
  v_enabled boolean;
begin
  select t.* into v_team
  from public.team_sessions s
  join public.teams t on t.id = s.team_id
  where s.token_hash = encode(digest(coalesce(p_session_token, ''), 'sha256'), 'hex')
    and s.revoked_at is null and s.expires_at > now();
  if not found then raise exception 'Your team session has expired. Sign in again with your Registration ID.'; end if;

  select game_enabled into v_enabled from public.app_settings where singleton = true;
  if v_team.current_level > 0 and v_team.current_level <= v_team.total_levels then
    select * into v_level from public.team_levels
    where team_id = v_team.id and level_number = v_team.current_level;
  end if;

  return jsonb_build_object(
    'team_id', v_team.id,
    'team_name', v_team.team_name,
    'participant_1_name', v_team.participant_1_name,
    'participant_2_name', v_team.participant_2_name,
    'is_started', v_team.started_at is not null,
    'is_completed', v_team.completed_at is not null,
    'current_level', v_team.current_level,
    'total_levels', v_team.total_levels,
    -- Never reveal the physical destination name to students; the clue must lead them there.
    'location_name', null,
    'clue_text', case when v_team.started_at is not null and v_team.completed_at is null then v_level.clue_text else null end,
    'started_at', v_team.started_at,
    'completed_at', v_team.completed_at,
    'elapsed_seconds', case when v_team.started_at is not null then floor(extract(epoch from (coalesce(v_team.completed_at, now()) - v_team.started_at))) else null end,
    'level_started_at', v_level.started_at,
    'game_enabled', coalesce(v_enabled, false)
  );
end;
$$;

drop function if exists public.team_login(text);
create function public.team_login(p_registration_id text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare
  v_team public.teams%rowtype;
  v_token text;
  v_registration_id text := upper(trim(coalesce(p_registration_id, '')));
begin
  if length(v_registration_id) = 0 then
    return jsonb_build_object('ok', false, 'message', 'Enter your Computer Literacy Day Registration ID.');
  end if;
  select t.* into v_team
  from public.teams t
  where not t.is_disqualified
    and (
      upper(trim(coalesce(t.registration_id, ''))) = v_registration_id
      or exists (
        select 1 from public.registered_students s
        where s.team_id = t.id
          and upper(trim(s.registration_id)) = v_registration_id
      )
    )
  limit 1;
  if not found then
    if exists (
      select 1 from public.registered_students s
      where upper(trim(s.registration_id)) = v_registration_id
        and s.team_id is null
    ) then
      return jsonb_build_object(
        'ok', false,
        'message', 'Registration ID found, but this student has not been assigned to a Treasure Hunt team yet. Please contact the organiser.'
      );
    end if;
    return jsonb_build_object('ok', false, 'message', 'Registration ID not found. Check your Computer Literacy Day registration ID or ask the organiser to import the student CSV.');
  end if;
  v_token := encode(gen_random_bytes(32), 'hex');
  insert into public.team_sessions (token_hash, team_id, expires_at)
  values (encode(digest(v_token, 'sha256'), 'hex'), v_team.id, now() + interval '24 hours');
  return jsonb_build_object('ok', true, 'session_token', v_token, 'state', public.team_get_state(v_token));
end;
$$;

create or replace function public.team_start(p_session_token text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare
  v_team_id uuid;
  v_team public.teams%rowtype;
  v_enabled boolean;
begin
  select team_id into v_team_id from public.team_sessions
  where token_hash = encode(digest(coalesce(p_session_token, ''), 'sha256'), 'hex')
    and revoked_at is null and expires_at > now();
  if not found then raise exception 'Invalid or expired team session'; end if;

  select game_enabled into v_enabled from public.app_settings where singleton = true;
  if not coalesce(v_enabled, false) then raise exception 'The organiser has not enabled the Treasure Hunt yet'; end if;

  select * into v_team from public.teams where id = v_team_id for update;
  if v_team.completed_at is not null then return public.team_get_state(p_session_token); end if;
  if v_team.started_at is null then
    if not exists (select 1 from public.team_levels where team_id = v_team_id and level_number = 1) then
      raise exception 'Your route has not been prepared. Please contact the event coordinator.';
    end if;
    update public.teams set started_at = now(), current_level = 1 where id = v_team_id;
    update public.team_levels set started_at = now() where team_id = v_team_id and level_number = 1;
  end if;
  return public.team_get_state(p_session_token);
end;
$$;

create or replace function public.team_submit_answer(p_session_token text, p_answer text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare
  v_team_id uuid;
  v_team public.teams%rowtype;
  v_level public.team_levels%rowtype;
  v_enabled boolean;
  v_now timestamptz := now();
begin
  select team_id into v_team_id from public.team_sessions
  where token_hash = encode(digest(coalesce(p_session_token, ''), 'sha256'), 'hex')
    and revoked_at is null and expires_at > now();
  if not found then raise exception 'Invalid or expired team session'; end if;

  select game_enabled into v_enabled from public.app_settings where singleton = true;
  if not coalesce(v_enabled, false) then raise exception 'The organiser has paused the Treasure Hunt'; end if;

  select * into v_team from public.teams where id = v_team_id for update;
  if v_team.started_at is null then raise exception 'Start the hunt before submitting a checkpoint code'; end if;
  if v_team.completed_at is not null then return jsonb_build_object('ok', false, 'message', 'Your team has already completed the hunt.'); end if;

  select * into v_level from public.team_levels
  where team_id = v_team_id and level_number = v_team.current_level
  for update;
  if not found then raise exception 'The current checkpoint is unavailable. Contact the coordinator.'; end if;

  if encode(digest(upper(trim(coalesce(p_answer, ''))), 'sha256'), 'hex') <> v_level.answer_hash then
    insert into public.team_attempts (team_id, level_number, is_correct) values (v_team_id, v_team.current_level, false);
    return jsonb_build_object('ok', false, 'message', 'Incorrect code. Recheck the physical checkpoint and try again.');
  end if;

  update public.team_levels
    set completed_at = v_now,
        duration_ms = greatest(0, floor(extract(epoch from (v_now - coalesce(started_at, v_now))) * 1000)::bigint)
  where id = v_level.id;
  insert into public.team_attempts (team_id, level_number, is_correct) values (v_team_id, v_team.current_level, true);

  if v_team.current_level >= v_team.total_levels then
    update public.teams set completed_at = v_now where id = v_team_id;
    return jsonb_build_object('ok', true, 'message', 'Final checkpoint verified. Treasure Hunt completed!', 'state', public.team_get_state(p_session_token));
  else
    update public.teams set current_level = current_level + 1 where id = v_team_id;
    update public.team_levels set started_at = v_now
      where team_id = v_team_id and level_number = v_team.current_level + 1;
    return jsonb_build_object('ok', true, 'message', 'Checkpoint verified. Your next clue is unlocked.', 'state', public.team_get_state(p_session_token));
  end if;
end;
$$;

create or replace function public.public_leaderboard()
returns jsonb
language plpgsql stable security definer
set search_path = public
as $$
declare v_published boolean;
begin
  select leaderboard_published into v_published from public.app_settings where singleton = true;
  if not coalesce(v_published, false) then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'rank', ranked.rank_number,
      'team_id', ranked.id,
      'team_name', ranked.team_name,
      'total_seconds', ranked.total_seconds,
      'completed_at', ranked.completed_at
    ) order by ranked.total_seconds asc, ranked.completed_at asc)
    from (
      select t.id, t.team_name, t.completed_at,
        floor(extract(epoch from (t.completed_at - t.started_at)))::integer as total_seconds,
        row_number() over (order by t.completed_at - t.started_at asc, t.completed_at asc) as rank_number
      from public.teams t
      where t.completed_at is not null and t.started_at is not null and not t.is_disqualified
    ) ranked
  ), '[]'::jsonb);
end;
$$;

create or replace function public.admin_list_teams()
returns jsonb
language plpgsql stable security definer
set search_path = public
as $$
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', t.id,
      'registration_id', t.registration_id,
      'team_name', t.team_name,
      'participant_1_name', t.participant_1_name,
      'participant_2_name', t.participant_2_name,
      'participant_1_registration_id', (
        select s.registration_id from public.registered_students s
        where s.team_id = t.id and s.team_position = 1
      ),
      'participant_2_registration_id', (
        select s.registration_id from public.registered_students s
        where s.team_id = t.id and s.team_position = 2
      ),
      'status', case
        when t.is_disqualified then 'disqualified'
        when t.completed_at is not null then 'completed'
        when t.started_at is not null then 'in_progress'
        else 'registered'
      end,
      'current_level', t.current_level,
      'total_levels', t.total_levels,
      'total_seconds', case when t.started_at is not null then floor(extract(epoch from (coalesce(t.completed_at, now()) - t.started_at)))::integer else null end,
      'levels', coalesce((
        select jsonb_agg(jsonb_build_object(
          'level_number', l.level_number,
          'location_name', l.location_name,
          'duration_seconds', case when l.duration_ms is not null then floor(l.duration_ms / 1000.0)::integer else null end,
          'completed_at', l.completed_at
        ) order by l.level_number)
        from public.team_levels l where l.team_id = t.id
      ), '[]'::jsonb)
    ) order by t.created_at desc)
    from public.teams t
  ), '[]'::jsonb);
end;
$$;

-- Function access: anonymous users can use only Registration-ID-based game RPCs and the public leaderboard.
revoke all on function public.is_digital_iq_admin() from public, anon, authenticated;
revoke all on function public.admin_get_settings() from public, anon;
revoke all on function public.admin_update_settings(boolean, boolean) from public, anon;
revoke all on function public.admin_list_checkpoints() from public, anon;
revoke all on function public.admin_add_checkpoint(text, text, boolean) from public, anon;
revoke all on function public.admin_import_teams(jsonb) from public, anon;
revoke all on function public.admin_import_students(jsonb) from public, anon;
revoke all on function public.admin_list_students() from public, anon;
revoke all on function public.admin_create_team_from_students(text[], text) from public, anon;
revoke all on function public.admin_list_route_codes() from public, anon;
revoke all on function public.admin_update_route_code(uuid, integer, text) from public, anon;
revoke all on function public.admin_generate_routes(integer) from public, anon;
revoke all on function public.admin_list_teams() from public, anon;
revoke all on function public.team_get_state(text) from public;
revoke all on function public.team_login(text) from public;
revoke all on function public.team_start(text) from public;
revoke all on function public.team_submit_answer(text, text) from public;
revoke all on function public.public_leaderboard() from public;

grant execute on function public.admin_get_settings() to authenticated;
grant execute on function public.admin_update_settings(boolean, boolean) to authenticated;
grant execute on function public.admin_list_checkpoints() to authenticated;
grant execute on function public.admin_add_checkpoint(text, text, boolean) to authenticated;
grant execute on function public.admin_import_teams(jsonb) to authenticated;
grant execute on function public.admin_import_students(jsonb) to authenticated;
grant execute on function public.admin_list_students() to authenticated;
grant execute on function public.admin_create_team_from_students(text[], text) to authenticated;
grant execute on function public.admin_list_route_codes() to authenticated;
grant execute on function public.admin_update_route_code(uuid, integer, text) to authenticated;
grant execute on function public.admin_generate_routes(integer) to authenticated;
grant execute on function public.admin_list_teams() to authenticated;
grant execute on function public.team_get_state(text) to anon, authenticated;
grant execute on function public.team_login(text) to anon, authenticated;
grant execute on function public.team_start(text) to anon, authenticated;
grant execute on function public.team_submit_answer(text, text) to anon, authenticated;
grant execute on function public.public_leaderboard() to anon, authenticated;

-- Seed Canteen as the physical start only. Add five or more destination riddles in the admin panel.
insert into public.checkpoint_templates (location_name, clue_text, is_start, is_active)
values (
  'Canteen',
  'Starting point only. Teams begin the hunt here; the first riddle leads to their first assigned campus destination. No answer code is required at Canteen.',
  true,
  true
)
on conflict (location_name) do update
set clue_text = excluded.clue_text, is_start = true, is_active = true;

-- After creating your admin user in Supabase Authentication, promote it with:
-- insert into public.admin_users (user_id)
-- select id from auth.users where email = 'your-admin-email@example.com'
-- on conflict (user_id) do nothing;
 then
    raise exception 'Access code must be 3–32 characters using only letters, numbers, or hyphens';
  end if;

  select l.id, t.team_name, l.location_name
    into v_level_id, v_team_name, v_location_name
  from public.team_levels l
  join public.teams t on t.id = l.team_id
  where t.id = p_team_id
    and l.level_number = p_level_number
    and t.started_at is null
    and not t.is_disqualified
  for update of l, t;

  if not found then
    raise exception 'This route can only be edited before the team starts the hunt';
  end if;

  if exists (
    select 1 from public.team_levels other_level
    where other_level.id <> v_level_id
      and upper(trim(coalesce(other_level.answer_code, ''))) = v_code
  ) then
    raise exception 'That access code is already assigned to another checkpoint. Choose a different code.';
  end if;

  update public.team_levels
  set answer_code = v_code,
      answer_hash = encode(digest(v_code, 'sha256'), 'hex')
  where id = v_level_id;

  return jsonb_build_object(
    'ok', true,
    'team_id', p_team_id,
    'team_name', v_team_name,
    'level_number', p_level_number,
    'location_name', v_location_name,
    'physical_code', v_code
  );
end;
$;

create or replace function public.admin_generate_routes(p_levels_per_team integer default 5)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare
  v_team record;
  v_point record;
  v_point_id uuid;
  v_route_ids uuid[];
  v_route_signature text;
  v_attempts integer;
  v_start public.checkpoint_templates%rowtype;
  v_level integer;
  v_code text;
  v_result jsonb := '[]'::jsonb;
  v_count integer;
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  if p_levels_per_team < 1 or p_levels_per_team > 20 then raise exception 'Tasks per team must be between 1 and 20'; end if;

  -- Canteen is the fixed physical starting point, not a riddle/code task.
  select * into v_start from public.checkpoint_templates
  where is_active = true and is_start = true limit 1;
  if not found then raise exception 'Mark Canteen as the starting checkpoint before generating routes'; end if;

  -- Require the requested number of destinations in addition to the Canteen start.
  select count(*) into v_count from public.checkpoint_templates
  where is_active = true and id <> v_start.id;
  if v_count < p_levels_per_team then
    raise exception 'Add at least % active destination checkpoints in addition to Canteen', p_levels_per_team;
  end if;

  for v_team in
    select * from public.teams
    where started_at is null and not is_disqualified
    order by created_at
  loop
    delete from public.team_levels where team_id = v_team.id;

    -- Build a shuffled route using destinations only; Canteen is always the common start.
    -- Try to give every team a different route order where enough permutations exist.
    v_attempts := 0;
    loop
      v_attempts := v_attempts + 1;
      select array_agg(candidate.id order by candidate.shuffle_key)
        into v_route_ids
      from (
        select picked.id, random() as shuffle_key
        from (
          select id
          from public.checkpoint_templates
          where is_active = true and id <> v_start.id
          order by random()
          limit p_levels_per_team
        ) picked
      ) candidate;

      v_route_signature := array_to_string(v_route_ids, ',');
      exit when v_attempts >= 300 or not exists (
        select 1
        from (
          select team_id, string_agg(checkpoint_template_id::text, ',' order by level_number) as route_signature
          from public.team_levels
          where team_id <> v_team.id
          group by team_id
        ) used_routes
        where used_routes.route_signature = v_route_signature
      );
    end loop;

    -- Level 1 is the first destination clue shown while the team is at Canteen.
    v_level := 0;
    foreach v_point_id in array v_route_ids
    loop
      select * into v_point from public.checkpoint_templates where id = v_point_id;
      v_level := v_level + 1;
      v_code := upper(encode(gen_random_bytes(4), 'hex'));
      insert into public.team_levels (team_id, checkpoint_template_id, level_number, location_name, clue_text, answer_hash)
      values (v_team.id, v_point.id, v_level, v_point.location_name, v_point.clue_text,
        encode(digest(v_code, 'sha256'), 'hex'));
      v_result := v_result || jsonb_build_array(jsonb_build_object(
        'team_name', v_team.team_name, 'team_id', v_team.id, 'level_number', v_level,
        'location_name', v_point.location_name, 'clue_text', v_point.clue_text, 'physical_code', v_code
      ));
    end loop;

    update public.teams
    set current_level = 0, total_levels = p_levels_per_team
    where id = v_team.id;
  end loop;

  return v_result;
end;
$$;

create or replace function public.team_get_state(p_session_token text)
returns jsonb
language plpgsql stable security definer
set search_path = public, extensions
as $$
declare
  v_team public.teams%rowtype;
  v_level public.team_levels%rowtype;
  v_enabled boolean;
begin
  select t.* into v_team
  from public.team_sessions s
  join public.teams t on t.id = s.team_id
  where s.token_hash = encode(digest(coalesce(p_session_token, ''), 'sha256'), 'hex')
    and s.revoked_at is null and s.expires_at > now();
  if not found then raise exception 'Your team session has expired. Sign in again with your Registration ID.'; end if;

  select game_enabled into v_enabled from public.app_settings where singleton = true;
  if v_team.current_level > 0 and v_team.current_level <= v_team.total_levels then
    select * into v_level from public.team_levels
    where team_id = v_team.id and level_number = v_team.current_level;
  end if;

  return jsonb_build_object(
    'team_id', v_team.id,
    'team_name', v_team.team_name,
    'participant_1_name', v_team.participant_1_name,
    'participant_2_name', v_team.participant_2_name,
    'is_started', v_team.started_at is not null,
    'is_completed', v_team.completed_at is not null,
    'current_level', v_team.current_level,
    'total_levels', v_team.total_levels,
    -- Never reveal the physical destination name to students; the clue must lead them there.
    'location_name', null,
    'clue_text', case when v_team.started_at is not null and v_team.completed_at is null then v_level.clue_text else null end,
    'started_at', v_team.started_at,
    'completed_at', v_team.completed_at,
    'elapsed_seconds', case when v_team.started_at is not null then floor(extract(epoch from (coalesce(v_team.completed_at, now()) - v_team.started_at))) else null end,
    'level_started_at', v_level.started_at,
    'game_enabled', coalesce(v_enabled, false)
  );
end;
$$;

drop function if exists public.team_login(text);
create function public.team_login(p_registration_id text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare
  v_team public.teams%rowtype;
  v_token text;
  v_registration_id text := upper(trim(coalesce(p_registration_id, '')));
begin
  if length(v_registration_id) = 0 then
    return jsonb_build_object('ok', false, 'message', 'Enter your Computer Literacy Day Registration ID.');
  end if;
  select t.* into v_team
  from public.teams t
  where not t.is_disqualified
    and (
      upper(trim(coalesce(t.registration_id, ''))) = v_registration_id
      or exists (
        select 1 from public.registered_students s
        where s.team_id = t.id
          and upper(trim(s.registration_id)) = v_registration_id
      )
    )
  limit 1;
  if not found then
    if exists (
      select 1 from public.registered_students s
      where upper(trim(s.registration_id)) = v_registration_id
        and s.team_id is null
    ) then
      return jsonb_build_object(
        'ok', false,
        'message', 'Registration ID found, but this student has not been assigned to a Treasure Hunt team yet. Please contact the organiser.'
      );
    end if;
    return jsonb_build_object('ok', false, 'message', 'Registration ID not found. Check your Computer Literacy Day registration ID or ask the organiser to import the student CSV.');
  end if;
  v_token := encode(gen_random_bytes(32), 'hex');
  insert into public.team_sessions (token_hash, team_id, expires_at)
  values (encode(digest(v_token, 'sha256'), 'hex'), v_team.id, now() + interval '24 hours');
  return jsonb_build_object('ok', true, 'session_token', v_token, 'state', public.team_get_state(v_token));
end;
$$;

create or replace function public.team_start(p_session_token text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare
  v_team_id uuid;
  v_team public.teams%rowtype;
  v_enabled boolean;
begin
  select team_id into v_team_id from public.team_sessions
  where token_hash = encode(digest(coalesce(p_session_token, ''), 'sha256'), 'hex')
    and revoked_at is null and expires_at > now();
  if not found then raise exception 'Invalid or expired team session'; end if;

  select game_enabled into v_enabled from public.app_settings where singleton = true;
  if not coalesce(v_enabled, false) then raise exception 'The organiser has not enabled the Treasure Hunt yet'; end if;

  select * into v_team from public.teams where id = v_team_id for update;
  if v_team.completed_at is not null then return public.team_get_state(p_session_token); end if;
  if v_team.started_at is null then
    if not exists (select 1 from public.team_levels where team_id = v_team_id and level_number = 1) then
      raise exception 'Your route has not been prepared. Please contact the event coordinator.';
    end if;
    update public.teams set started_at = now(), current_level = 1 where id = v_team_id;
    update public.team_levels set started_at = now() where team_id = v_team_id and level_number = 1;
  end if;
  return public.team_get_state(p_session_token);
end;
$$;

create or replace function public.team_submit_answer(p_session_token text, p_answer text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare
  v_team_id uuid;
  v_team public.teams%rowtype;
  v_level public.team_levels%rowtype;
  v_enabled boolean;
  v_now timestamptz := now();
begin
  select team_id into v_team_id from public.team_sessions
  where token_hash = encode(digest(coalesce(p_session_token, ''), 'sha256'), 'hex')
    and revoked_at is null and expires_at > now();
  if not found then raise exception 'Invalid or expired team session'; end if;

  select game_enabled into v_enabled from public.app_settings where singleton = true;
  if not coalesce(v_enabled, false) then raise exception 'The organiser has paused the Treasure Hunt'; end if;

  select * into v_team from public.teams where id = v_team_id for update;
  if v_team.started_at is null then raise exception 'Start the hunt before submitting a checkpoint code'; end if;
  if v_team.completed_at is not null then return jsonb_build_object('ok', false, 'message', 'Your team has already completed the hunt.'); end if;

  select * into v_level from public.team_levels
  where team_id = v_team_id and level_number = v_team.current_level
  for update;
  if not found then raise exception 'The current checkpoint is unavailable. Contact the coordinator.'; end if;

  if encode(digest(upper(trim(coalesce(p_answer, ''))), 'sha256'), 'hex') <> v_level.answer_hash then
    insert into public.team_attempts (team_id, level_number, is_correct) values (v_team_id, v_team.current_level, false);
    return jsonb_build_object('ok', false, 'message', 'Incorrect code. Recheck the physical checkpoint and try again.');
  end if;

  update public.team_levels
    set completed_at = v_now,
        duration_ms = greatest(0, floor(extract(epoch from (v_now - coalesce(started_at, v_now))) * 1000)::bigint)
  where id = v_level.id;
  insert into public.team_attempts (team_id, level_number, is_correct) values (v_team_id, v_team.current_level, true);

  if v_team.current_level >= v_team.total_levels then
    update public.teams set completed_at = v_now where id = v_team_id;
    return jsonb_build_object('ok', true, 'message', 'Final checkpoint verified. Treasure Hunt completed!', 'state', public.team_get_state(p_session_token));
  else
    update public.teams set current_level = current_level + 1 where id = v_team_id;
    update public.team_levels set started_at = v_now
      where team_id = v_team_id and level_number = v_team.current_level + 1;
    return jsonb_build_object('ok', true, 'message', 'Checkpoint verified. Your next clue is unlocked.', 'state', public.team_get_state(p_session_token));
  end if;
end;
$$;

create or replace function public.public_leaderboard()
returns jsonb
language plpgsql stable security definer
set search_path = public
as $$
declare v_published boolean;
begin
  select leaderboard_published into v_published from public.app_settings where singleton = true;
  if not coalesce(v_published, false) then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'rank', ranked.rank_number,
      'team_id', ranked.id,
      'team_name', ranked.team_name,
      'total_seconds', ranked.total_seconds,
      'completed_at', ranked.completed_at
    ) order by ranked.total_seconds asc, ranked.completed_at asc)
    from (
      select t.id, t.team_name, t.completed_at,
        floor(extract(epoch from (t.completed_at - t.started_at)))::integer as total_seconds,
        row_number() over (order by t.completed_at - t.started_at asc, t.completed_at asc) as rank_number
      from public.teams t
      where t.completed_at is not null and t.started_at is not null and not t.is_disqualified
    ) ranked
  ), '[]'::jsonb);
end;
$$;

create or replace function public.admin_list_teams()
returns jsonb
language plpgsql stable security definer
set search_path = public
as $$
begin
  if not public.is_digital_iq_admin() then raise exception 'Administrator access required'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', t.id,
      'registration_id', t.registration_id,
      'team_name', t.team_name,
      'participant_1_name', t.participant_1_name,
      'participant_2_name', t.participant_2_name,
      'participant_1_registration_id', (
        select s.registration_id from public.registered_students s
        where s.team_id = t.id and s.team_position = 1
      ),
      'participant_2_registration_id', (
        select s.registration_id from public.registered_students s
        where s.team_id = t.id and s.team_position = 2
      ),
      'status', case
        when t.is_disqualified then 'disqualified'
        when t.completed_at is not null then 'completed'
        when t.started_at is not null then 'in_progress'
        else 'registered'
      end,
      'current_level', t.current_level,
      'total_levels', t.total_levels,
      'total_seconds', case when t.started_at is not null then floor(extract(epoch from (coalesce(t.completed_at, now()) - t.started_at)))::integer else null end,
      'levels', coalesce((
        select jsonb_agg(jsonb_build_object(
          'level_number', l.level_number,
          'location_name', l.location_name,
          'duration_seconds', case when l.duration_ms is not null then floor(l.duration_ms / 1000.0)::integer else null end,
          'completed_at', l.completed_at
        ) order by l.level_number)
        from public.team_levels l where l.team_id = t.id
      ), '[]'::jsonb)
    ) order by t.created_at desc)
    from public.teams t
  ), '[]'::jsonb);
end;
$$;

-- Function access: anonymous users can use only Registration-ID-based game RPCs and the public leaderboard.
revoke all on function public.is_digital_iq_admin() from public, anon, authenticated;
revoke all on function public.admin_get_settings() from public, anon;
revoke all on function public.admin_update_settings(boolean, boolean) from public, anon;
revoke all on function public.admin_list_checkpoints() from public, anon;
revoke all on function public.admin_add_checkpoint(text, text, boolean) from public, anon;
revoke all on function public.admin_import_teams(jsonb) from public, anon;
revoke all on function public.admin_import_students(jsonb) from public, anon;
revoke all on function public.admin_list_students() from public, anon;
revoke all on function public.admin_create_team_from_students(text[], text) from public, anon;
revoke all on function public.admin_generate_routes(integer) from public, anon;
revoke all on function public.admin_list_teams() from public, anon;
revoke all on function public.team_get_state(text) from public;
revoke all on function public.team_login(text) from public;
revoke all on function public.team_start(text) from public;
revoke all on function public.team_submit_answer(text, text) from public;
revoke all on function public.public_leaderboard() from public;

grant execute on function public.admin_get_settings() to authenticated;
grant execute on function public.admin_update_settings(boolean, boolean) to authenticated;
grant execute on function public.admin_list_checkpoints() to authenticated;
grant execute on function public.admin_add_checkpoint(text, text, boolean) to authenticated;
grant execute on function public.admin_import_teams(jsonb) to authenticated;
grant execute on function public.admin_import_students(jsonb) to authenticated;
grant execute on function public.admin_list_students() to authenticated;
grant execute on function public.admin_create_team_from_students(text[], text) to authenticated;
grant execute on function public.admin_generate_routes(integer) to authenticated;
grant execute on function public.admin_list_teams() to authenticated;
grant execute on function public.team_get_state(text) to anon, authenticated;
grant execute on function public.team_login(text) to anon, authenticated;
grant execute on function public.team_start(text) to anon, authenticated;
grant execute on function public.team_submit_answer(text, text) to anon, authenticated;
grant execute on function public.public_leaderboard() to anon, authenticated;

-- Seed Canteen as the physical start only. Add five or more destination riddles in the admin panel.
insert into public.checkpoint_templates (location_name, clue_text, is_start, is_active)
values (
  'Canteen',
  'Starting point only. Teams begin the hunt here; the first riddle leads to their first assigned campus destination. No answer code is required at Canteen.',
  true,
  true
)
on conflict (location_name) do update
set clue_text = excluded.clue_text, is_start = true, is_active = true;

-- After creating your admin user in Supabase Authentication, promote it with:
-- insert into public.admin_users (user_id)
-- select id from auth.users where email = 'your-admin-email@example.com'
-- on conflict (user_id) do nothing;
