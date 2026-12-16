-- Participant IDs are condition-prefixed but assignment remains randomized server-side.
-- The browser sends an opaque stable token; the token never determines the condition.
alter table public.participant_assignments
  add column if not exists assignment_token text;

create unique index if not exists participant_assignments_assignment_token_uidx
  on public.participant_assignments(assignment_token)
  where assignment_token is not null;

alter table public.experiment_sessions
  add column if not exists mandatory_exposure_met boolean not null default false;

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
  v_status text;
  v_prefix text;
  v_next integer;
  v_code text;
begin
  if p_participant_id is null or length(trim(p_participant_id)) < 8 or length(trim(p_participant_id)) > 100 then
    raise exception 'Invalid anonymous assignment token';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('brm-gr7-randomized-block-allocation', 0));

  select * into v_existing
  from public.participant_assignments pa
  where pa.assignment_token = trim(p_participant_id);

  if found then
    select es.session_status into v_status
    from public.experiment_sessions es where es.session_id = v_existing.session_id;
    return query select v_existing.participant_id, v_existing.session_id, v_existing.assigned_group,
      v_existing.information_gap, v_existing.message_appeal, v_existing.assignment_at,
      coalesce(v_status, 'assigned');
    return;
  end if;

  select b.id into v_block_id
  from public.assignment_blocks b
  where exists (select 1 from public.assignment_slots s where s.block_id=b.id and s.participant_id is null)
  order by b.created_at desc limit 1;

  if v_block_id is null then
    v_block_size := case when random() < 0.5 then 8 else 12 end;
    insert into public.assignment_blocks(block_size) values(v_block_size) returning id into v_block_id;
    v_groups := array[]::text[];
    for v_i in 1..(v_block_size/4) loop
      v_groups := array_append(v_groups,'G1');
      v_groups := array_append(v_groups,'G2');
      v_groups := array_append(v_groups,'G3');
      v_groups := array_append(v_groups,'G4');
    end loop;
    for v_i in reverse array_length(v_groups,1)..2 loop
      v_j := 1 + floor(random()*v_i)::integer;
      v_tmp := v_groups[v_i]; v_groups[v_i] := v_groups[v_j]; v_groups[v_j] := v_tmp;
    end loop;
    for v_i in 1..v_block_size loop
      insert into public.assignment_slots(block_id,position,assigned_group)
      values(v_block_id,v_i,v_groups[v_i]);
    end loop;
  end if;

  select s.id,s.assigned_group into v_slot_id,v_group
  from public.assignment_slots s
  where s.block_id=v_block_id and s.participant_id is null
  order by s.position limit 1 for update;

  v_prefix := case v_group
    when 'G1' then 'LD'
    when 'G2' then 'HD'
    when 'G3' then 'LU'
    when 'G4' then 'HU'
  end;

  select coalesce(max(substring(pa.participant_id from 3)::integer),0)+1
    into v_next
  from public.participant_assignments pa
  where pa.participant_id ~ ('^'||v_prefix||'[0-9]+$');

  v_code := v_prefix || lpad(v_next::text,3,'0');

  insert into public.participant_assignments(
    participant_id,assignment_token,assigned_group,information_gap,message_appeal
  ) values (
    v_code,trim(p_participant_id),v_group,
    case when v_group in ('G1','G3') then 'Low' else 'High' end,
    case when v_group in ('G1','G2') then 'Hedonic' else 'Utilitarian' end
  ) returning * into v_existing;

  update public.assignment_slots set participant_id=v_code,claimed_at=now() where id=v_slot_id;

  insert into public.experiment_sessions(
    session_id,participant_id,assigned_group,information_gap,message_appeal,assignment_timestamp
  ) values (
    v_existing.session_id,v_code,v_existing.assigned_group,v_existing.information_gap,
    v_existing.message_appeal,v_existing.assignment_at
  );

  return query select v_existing.participant_id,v_existing.session_id,v_existing.assigned_group,
    v_existing.information_gap,v_existing.message_appeal,v_existing.assignment_at,'assigned'::text;
end;
$$;

create or replace function public.save_experiment_session(p_session_id uuid,p_payload jsonb)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_status text;
  v_participant_id text;
  v_exposure boolean;
begin
  select es.session_status,es.participant_id
    into v_status,v_participant_id
  from public.experiment_sessions es where es.session_id=p_session_id;

  if not found then raise exception 'Unknown session'; end if;
  if v_status='completed' then return false; end if;

  v_status := coalesce(p_payload->>'experiment_status','incomplete');
  v_exposure := coalesce((p_payload->>'mandatory_exposure_met')::boolean,false);

  if v_status='completed' then
    if not v_exposure or jsonb_typeof(p_payload->'survey_answers') <> 'array'
       or jsonb_array_length(p_payload->'survey_answers')=0 then
      raise exception 'Completed session requires minimum ad exposure and survey answers';
    end if;
  end if;

  update public.experiment_sessions es set
    session_status=v_status,
    ad_video_id=coalesce(p_payload->>'ad_video_id',es.ad_video_id),
    mandatory_exposure_met=(es.mandatory_exposure_met or v_exposure),
    survey_answers=coalesce(p_payload->'survey_answers',es.survey_answers),
    started_at=coalesce((p_payload->>'started_at')::timestamptz,es.started_at),
    finished_at=coalesce((p_payload->>'finished_at')::timestamptz,es.finished_at),
    updated_at=now()
  where es.session_id=p_session_id;

  insert into public.session_events(session_id,participant_id,event_type,details)
  values(p_session_id,v_participant_id,'session_saved',
    jsonb_build_object('status',v_status,'mandatory_exposure_met',v_exposure));

  return true;
end;
$$;

revoke all on function public.assign_experiment_participant(text) from public;
revoke all on function public.save_experiment_session(uuid,jsonb) from public;
grant execute on function public.assign_experiment_participant(text) to anon,authenticated;
grant execute on function public.save_experiment_session(uuid,jsonb) to anon,authenticated;
