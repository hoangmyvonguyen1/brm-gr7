-- Isolated Preview testing + admin-only research dashboard.
create table if not exists public.admin_users (
  email text primary key check (email = lower(email))
);
insert into public.admin_users(email) values ('hoangmyvonguyen1@gmail.com')
on conflict do nothing;

create table if not exists public.test_assignment_blocks (
  id uuid primary key default gen_random_uuid(),
  block_size integer not null check (block_size in (8,12)),
  created_at timestamptz not null default now()
);
create table if not exists public.test_assignment_slots (
  id bigserial primary key,
  block_id uuid not null references public.test_assignment_blocks(id),
  position integer not null,
  assigned_group text not null check (assigned_group in ('G1','G2','G3','G4')),
  participant_id text unique,
  unique(block_id,position)
);
create table if not exists public.test_participant_assignments (
  participant_id text primary key,
  assignment_token text not null unique,
  session_id uuid not null unique default gen_random_uuid(),
  assigned_group text not null check (assigned_group in ('G1','G2','G3','G4')),
  information_gap text not null check (information_gap in ('Low','High')),
  message_appeal text not null check (message_appeal in ('Hedonic','Utilitarian')),
  assignment_at timestamptz not null default now()
);
create table if not exists public.test_experiment_sessions (
  session_id uuid primary key,
  participant_id text not null unique references public.test_participant_assignments(participant_id),
  assigned_group text not null check (assigned_group in ('G1','G2','G3','G4')),
  information_gap text not null,
  message_appeal text not null,
  assignment_timestamp timestamptz not null,
  session_status text not null default 'assigned' check (session_status in ('assigned','in_progress','completed','incomplete','invalid')),
  ad_video_id text,
  mandatory_exposure_met boolean not null default false,
  survey_answers jsonb,
  started_at timestamptz,
  finished_at timestamptz,
  updated_at timestamptz not null default now()
);

create or replace function public.assign_test_participant(p_participant_id text)
returns table(participant_id text,session_id uuid,assigned_group text,information_gap text,message_appeal text,assignment_timestamp timestamptz,session_status text)
language plpgsql security definer set search_path=public as $$
declare
  v_existing public.test_participant_assignments%rowtype;
  v_block uuid; v_size integer; v_groups text[]; v_group text;
  v_i integer; v_j integer; v_tmp text; v_slot bigint; v_status text;
  v_prefix text; v_next integer; v_code text;
begin
  if p_participant_id is null or length(trim(p_participant_id))<8 or length(trim(p_participant_id))>120 then
    raise exception 'Invalid test token';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('brm-gr7-preview-test-allocation',0));
  select * into v_existing from public.test_participant_assignments where assignment_token=trim(p_participant_id);
  if found then
    select session_status into v_status from public.test_experiment_sessions where session_id=v_existing.session_id;
    return query select v_existing.participant_id,v_existing.session_id,v_existing.assigned_group,v_existing.information_gap,v_existing.message_appeal,v_existing.assignment_at,coalesce(v_status,'assigned');
    return;
  end if;
  select b.id into v_block from public.test_assignment_blocks b
  where exists(select 1 from public.test_assignment_slots s where s.block_id=b.id and s.participant_id is null)
  order by b.created_at desc limit 1;
  if v_block is null then
    v_size:=case when random()<0.5 then 8 else 12 end;
    insert into public.test_assignment_blocks(block_size) values(v_size) returning id into v_block;
    v_groups:=array[]::text[];
    for v_i in 1..(v_size/4) loop
      v_groups:=array_append(v_groups,'G1'); v_groups:=array_append(v_groups,'G2');
      v_groups:=array_append(v_groups,'G3'); v_groups:=array_append(v_groups,'G4');
    end loop;
    for v_i in reverse array_length(v_groups,1)..2 loop
      v_j:=1+floor(random()*v_i)::integer; v_tmp:=v_groups[v_i]; v_groups[v_i]:=v_groups[v_j]; v_groups[v_j]:=v_tmp;
    end loop;
    for v_i in 1..v_size loop
      insert into public.test_assignment_slots(block_id,position,assigned_group) values(v_block,v_i,v_groups[v_i]);
    end loop;
  end if;
  select id,assigned_group into v_slot,v_group from public.test_assignment_slots
  where block_id=v_block and participant_id is null order by position limit 1 for update;
  v_prefix:=case v_group when 'G1' then 'TLD' when 'G2' then 'THD' when 'G3' then 'TLU' else 'THU' end;
  select coalesce(max(substring(participant_id from 4)::integer),0)+1 into v_next
  from public.test_participant_assignments where participant_id ~ ('^'||v_prefix||'[0-9]+$');
  v_code:=v_prefix||lpad(v_next::text,3,'0');
  insert into public.test_participant_assignments(participant_id,assignment_token,assigned_group,information_gap,message_appeal)
  values(v_code,trim(p_participant_id),v_group,case when v_group in('G1','G3') then 'Low' else 'High' end,case when v_group in('G1','G2') then 'Hedonic' else 'Utilitarian' end)
  returning * into v_existing;
  update public.test_assignment_slots set participant_id=v_code where id=v_slot;
  insert into public.test_experiment_sessions(session_id,participant_id,assigned_group,information_gap,message_appeal,assignment_timestamp)
  values(v_existing.session_id,v_code,v_existing.assigned_group,v_existing.information_gap,v_existing.message_appeal,v_existing.assignment_at);
  return query select v_existing.participant_id,v_existing.session_id,v_existing.assigned_group,v_existing.information_gap,v_existing.message_appeal,v_existing.assignment_at,'assigned'::text;
end $$;

create or replace function public.save_test_experiment_session(p_session_id uuid,p_payload jsonb)
returns boolean language plpgsql security definer set search_path=public as $$
declare v_status text; v_exposure boolean;
begin
  select session_status into v_status from public.test_experiment_sessions where session_id=p_session_id for update;
  if not found then raise exception 'Unknown test session'; end if;
  if v_status='completed' then return false; end if;
  v_status:=coalesce(p_payload->>'experiment_status','incomplete');
  v_exposure:=coalesce((p_payload->>'mandatory_exposure_met')::boolean,false);
  if v_status='completed' and (not v_exposure or jsonb_typeof(p_payload->'survey_answers')<>'array' or jsonb_array_length(p_payload->'survey_answers')=0) then
    raise exception 'Completed test session requires exposure and answers';
  end if;
  update public.test_experiment_sessions set session_status=v_status,ad_video_id=coalesce(p_payload->>'ad_video_id',ad_video_id),
    mandatory_exposure_met=mandatory_exposure_met or v_exposure,survey_answers=coalesce(p_payload->'survey_answers',survey_answers),
    started_at=coalesce((p_payload->>'started_at')::timestamptz,started_at),finished_at=coalesce((p_payload->>'finished_at')::timestamptz,finished_at),updated_at=now()
  where session_id=p_session_id;
  return true;
end $$;

create or replace function public.is_brm_admin()
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.admin_users where email=lower(coalesce(auth.jwt()->>'email','')))
$$;

create or replace function public.admin_dashboard_summary()
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare result jsonb;
begin
  if not public.is_brm_admin() then raise exception 'Not authorized'; end if;
  select jsonb_build_object(
    'target',260,
    'production',coalesce((select jsonb_agg(jsonb_build_object('group',g,'assigned',a.assigned,'completed',a.completed,'in_progress',a.in_progress) order by g)
      from (select 'G1' g union all select 'G2' union all select 'G3' union all select 'G4') groups
      cross join lateral (select count(*) assigned,count(*) filter(where session_status='completed' and mandatory_exposure_met and jsonb_typeof(survey_answers)='array' and jsonb_array_length(survey_answers)>0) completed,count(*) filter(where session_status='in_progress') in_progress
        from public.experiment_sessions where assigned_group=g) a),'[]'::jsonb),
    'test',coalesce((select jsonb_agg(jsonb_build_object('group',g,'assigned',a.assigned,'completed',a.completed,'in_progress',a.in_progress) order by g)
      from (select 'G1' g union all select 'G2' union all select 'G3' union all select 'G4') groups
      cross join lateral (select count(*) assigned,count(*) filter(where session_status='completed' and mandatory_exposure_met and jsonb_typeof(survey_answers)='array' and jsonb_array_length(survey_answers)>0) completed,count(*) filter(where session_status='in_progress') in_progress
        from public.test_experiment_sessions where assigned_group=g) a),'[]'::jsonb)
  ) into result;
  return result;
end $$;

create or replace function public.admin_participant_rows(p_environment text default 'production')
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare result jsonb;
begin
  if not public.is_brm_admin() then raise exception 'Not authorized'; end if;
  if p_environment='test' then
    select coalesce(jsonb_agg(jsonb_build_object('participant_id',p.participant_id,'group',s.assigned_group,'status',s.session_status,'exposure_met',s.mandatory_exposure_met,'finished_at',s.finished_at,'answers',s.survey_answers) order by p.assignment_at desc),'[]'::jsonb)
    into result from public.test_participant_assignments p join public.test_experiment_sessions s using(session_id);
  else
    select coalesce(jsonb_agg(jsonb_build_object('participant_id',p.participant_id,'group',s.assigned_group,'status',s.session_status,'exposure_met',s.mandatory_exposure_met,'finished_at',s.finished_at,'answers',s.survey_answers) order by p.assignment_at desc),'[]'::jsonb)
    into result from public.participant_assignments p join public.experiment_sessions s using(session_id);
  end if;
  return result;
end $$;

alter table public.admin_users enable row level security;
alter table public.test_assignment_blocks enable row level security;
alter table public.test_assignment_slots enable row level security;
alter table public.test_participant_assignments enable row level security;
alter table public.test_experiment_sessions enable row level security;
revoke all on public.admin_users,public.test_assignment_blocks,public.test_assignment_slots,public.test_participant_assignments,public.test_experiment_sessions from anon,authenticated;
revoke all on function public.assign_test_participant(text),public.save_test_experiment_session(uuid,jsonb),public.admin_dashboard_summary(),public.admin_participant_rows(text),public.is_brm_admin() from public;
grant execute on function public.assign_test_participant(text),public.save_test_experiment_session(uuid,jsonb) to anon,authenticated;
grant execute on function public.admin_dashboard_summary(),public.admin_participant_rows(text) to authenticated;
