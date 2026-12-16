-- BRM GR7: server-side randomized permuted blocks + immutable participant assignment
create extension if not exists pgcrypto;

create table if not exists public.assignment_blocks (
  id uuid primary key default gen_random_uuid(),
  block_size integer not null check (block_size in (8,12)),
  created_at timestamptz not null default now()
);

create table if not exists public.assignment_slots (
  id bigserial primary key,
  block_id uuid not null references public.assignment_blocks(id),
  position integer not null,
  assigned_group text not null check (assigned_group in ('G1','G2','G3','G4')),
  participant_id text unique,
  claimed_at timestamptz,
  unique(block_id, position)
);

create table if not exists public.participant_assignments (
  participant_id text primary key,
  session_id uuid not null unique default gen_random_uuid(),
  assigned_group text not null check (assigned_group in ('G1','G2','G3','G4')),
  information_gap text not null check (information_gap in ('Low','High')),
  message_appeal text not null check (message_appeal in ('Hedonic','Utilitarian')),
  assignment_at timestamptz not null default now()
);

create table if not exists public.experiment_sessions (
  session_id uuid primary key,
  participant_id text not null unique references public.participant_assignments(participant_id),
  assigned_group text not null check (assigned_group in ('G1','G2','G3','G4')),
  information_gap text not null check (information_gap in ('Low','High')),
  message_appeal text not null check (message_appeal in ('Hedonic','Utilitarian')),
  assignment_timestamp timestamptz not null,
  session_status text not null default 'assigned' check (session_status in ('assigned','in_progress','completed','incomplete','invalid')),
  ad_video_id text,
  ad_duration_seconds numeric(10,3),
  mandatory_watch_seconds numeric(6,3) not null default 10,
  total_active_watch_seconds numeric(12,3),
  voluntary_viewing_seconds numeric(12,3),
  skipped boolean,
  ad_end_reason text check (ad_end_reason in ('skipped','completed','interrupted','error')),
  playback_error boolean not null default false,
  started_at timestamptz,
  finished_at timestamptz,
  updated_at timestamptz not null default now()
);

create table if not exists public.session_events (
  id bigserial primary key,
  session_id uuid not null references public.experiment_sessions(session_id),
  participant_id text not null,
  event_type text not null,
  event_at timestamptz not null default now(),
  details jsonb not null default '{}'::jsonb
);

create index if not exists session_events_session_id_idx on public.session_events(session_id);

create or replace function public.assign_experiment_participant(p_participant_id text)
returns table (
  participant_id text,
  session_id uuid,
  assigned_group text,
  information_gap text,
  message_appeal text,
  assignment_timestamp timestamptz,
  session_status text
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_existing public.participant_assignments%rowtype;
  v_block_id uuid;
  v_block_size integer;
  v_groups text[];
  v_group text;
  v_i integer;
  v_j integer;
  v_tmp text;
  v_slot_id bigint;
  v_session_status text;
begin
  if p_participant_id is null or length(trim(p_participant_id)) < 3 or length(trim(p_participant_id)) > 80 then
    raise exception 'Participant ID must contain 3 to 80 characters';
  end if;

  -- Serialize allocation globally so concurrent new participants cannot claim the same sequence position.
  perform pg_advisory_xact_lock(hashtextextended('brm-gr7-randomized-block-allocation', 0));

  select * into v_existing
  from public.participant_assignments pa
  where pa.participant_id = trim(p_participant_id);

  if found then
    select es.session_status into v_session_status
    from public.experiment_sessions es where es.session_id = v_existing.session_id;

    return query select v_existing.participant_id, v_existing.session_id, v_existing.assigned_group,
      v_existing.information_gap, v_existing.message_appeal, v_existing.assignment_at,
      coalesce(v_session_status, 'assigned');
    return;
  end if;

  select b.id into v_block_id
  from public.assignment_blocks b
  where exists (
    select 1 from public.assignment_slots s
    where s.block_id = b.id and s.participant_id is null
  )
  order by b.created_at desc
  limit 1;

  if v_block_id is null then
    v_block_size := case when random() < 0.5 then 8 else 12 end;
    insert into public.assignment_blocks(block_size) values (v_block_size) returning id into v_block_id;

    v_groups := array[]::text[];
    for v_i in 1..(v_block_size / 4) loop
      v_groups := array_append(v_groups, 'G1');
      v_groups := array_append(v_groups, 'G2');
      v_groups := array_append(v_groups, 'G3');
      v_groups := array_append(v_groups, 'G4');
    end loop;

    -- Fisher-Yates shuffle: randomized order, exact equal representation in each block.
    for v_i in reverse array_length(v_groups, 1)..2 loop
      v_j := 1 + floor(random() * v_i)::integer;
      v_tmp := v_groups[v_i];
      v_groups[v_i] := v_groups[v_j];
      v_groups[v_j] := v_tmp;
    end loop;

    for v_i in 1..v_block_size loop
      insert into public.assignment_slots(block_id, position, assigned_group)
      values (v_block_id, v_i, v_groups[v_i]);
    end loop;
  end if;

  select s.id, s.assigned_group into v_slot_id, v_group
  from public.assignment_slots s
  where s.block_id = v_block_id and s.participant_id is null
  order by s.position
  limit 1
  for update;

  insert into public.participant_assignments(
    participant_id, assigned_group, information_gap, message_appeal
  ) values (
    trim(p_participant_id),
    v_group,
    case when v_group in ('G1','G3') then 'Low' else 'High' end,
    case when v_group in ('G1','G2') then 'Hedonic' else 'Utilitarian' end
  ) returning * into v_existing;

  update public.assignment_slots
  set participant_id = trim(p_participant_id), claimed_at = now()
  where id = v_slot_id;

  insert into public.experiment_sessions(
    session_id, participant_id, assigned_group, information_gap, message_appeal, assignment_timestamp
  ) values (
    v_existing.session_id, v_existing.participant_id, v_existing.assigned_group,
    v_existing.information_gap, v_existing.message_appeal, v_existing.assignment_at
  );

  return query select v_existing.participant_id, v_existing.session_id, v_existing.assigned_group,
    v_existing.information_gap, v_existing.message_appeal, v_existing.assignment_at, 'assigned'::text;
end;
$$;

create or replace function public.save_experiment_session(p_session_id uuid, p_payload jsonb)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_current_status text;
  v_participant_id text;
begin
  select es.session_status, es.participant_id
    into v_current_status, v_participant_id
  from public.experiment_sessions es
  where es.session_id = p_session_id;

  if not found then raise exception 'Unknown session'; end if;

  -- Never overwrite an already completed valid record.
  if v_current_status = 'completed' then return false; end if;

  update public.experiment_sessions es set
    session_status = coalesce(p_payload->>'experiment_status', es.session_status),
    ad_video_id = coalesce(p_payload->>'ad_video_id', es.ad_video_id),
    ad_duration_seconds = coalesce((p_payload->>'ad_duration_seconds')::numeric, es.ad_duration_seconds),
    mandatory_watch_seconds = 10,
    total_active_watch_seconds = coalesce((p_payload->>'total_active_watch_seconds')::numeric, es.total_active_watch_seconds),
    voluntary_viewing_seconds = case
      when p_payload ? 'voluntary_viewing_seconds' then (p_payload->>'voluntary_viewing_seconds')::numeric
      else es.voluntary_viewing_seconds end,
    skipped = coalesce((p_payload->>'skipped')::boolean, es.skipped),
    ad_end_reason = coalesce(p_payload->>'ad_end_reason', es.ad_end_reason),
    playback_error = coalesce((p_payload->>'playback_error')::boolean, es.playback_error),
    started_at = coalesce((p_payload->>'started_at')::timestamptz, es.started_at),
    finished_at = coalesce((p_payload->>'finished_at')::timestamptz, es.finished_at),
    updated_at = now()
  where es.session_id = p_session_id;

  insert into public.session_events(session_id, participant_id, event_type, details)
  values (p_session_id, v_participant_id, 'session_saved', coalesce(p_payload->'events','[]'::jsonb));

  return true;
end;
$$;

alter table public.assignment_blocks enable row level security;
alter table public.assignment_slots enable row level security;
alter table public.participant_assignments enable row level security;
alter table public.experiment_sessions enable row level security;
alter table public.session_events enable row level security;

revoke all on public.assignment_blocks, public.assignment_slots, public.participant_assignments,
  public.experiment_sessions, public.session_events from anon, authenticated;
revoke all on function public.assign_experiment_participant(text) from public;
revoke all on function public.save_experiment_session(uuid,jsonb) from public;
grant execute on function public.assign_experiment_participant(text) to anon, authenticated;
grant execute on function public.save_experiment_session(uuid,jsonb) to anon, authenticated;
