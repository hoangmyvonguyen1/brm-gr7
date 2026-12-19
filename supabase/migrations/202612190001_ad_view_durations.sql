-- Persist measured ad playback durations for production and isolated test sessions.
alter table public.experiment_sessions
  add column if not exists ad_total_view_duration numeric(12,3) not null default 0,
  add column if not exists ad_voluntary_view_duration numeric(12,3) not null default 0;
alter table public.test_experiment_sessions
  add column if not exists ad_total_view_duration numeric(12,3) not null default 0,
  add column if not exists ad_voluntary_view_duration numeric(12,3) not null default 0;

create or replace function public.save_experiment_session(p_session_id uuid,p_payload jsonb)
returns boolean language plpgsql security definer set search_path=public as $$
declare v_status text; v_participant_id text; v_exposure boolean;
begin
  select es.session_status,es.participant_id into v_status,v_participant_id
  from public.experiment_sessions es where es.session_id=p_session_id;
  if not found then raise exception 'Unknown session'; end if;
  if v_status='completed' then return false; end if;
  v_status:=coalesce(p_payload->>'experiment_status','incomplete');
  v_exposure:=coalesce((p_payload->>'mandatory_exposure_met')::boolean,false);
  if v_status='completed' and (not v_exposure or jsonb_typeof(p_payload->'survey_answers')<>'array'
     or jsonb_array_length(p_payload->'survey_answers')=0) then
    raise exception 'Completed session requires minimum ad exposure and survey answers';
  end if;
  update public.experiment_sessions es set
    session_status=v_status,
    ad_video_id=coalesce(p_payload->>'ad_video_id',es.ad_video_id),
    mandatory_exposure_met=es.mandatory_exposure_met or v_exposure,
    ad_total_view_duration=greatest(es.ad_total_view_duration,coalesce((p_payload->>'ad_total_view_duration')::numeric,0)),
    ad_voluntary_view_duration=greatest(es.ad_voluntary_view_duration,coalesce((p_payload->>'ad_voluntary_view_duration')::numeric,0)),
    survey_answers=coalesce(p_payload->'survey_answers',es.survey_answers),
    started_at=coalesce((p_payload->>'started_at')::timestamptz,es.started_at),
    finished_at=coalesce((p_payload->>'finished_at')::timestamptz,es.finished_at),
    updated_at=now()
  where es.session_id=p_session_id;
  insert into public.session_events(session_id,participant_id,event_type,details)
  values(p_session_id,v_participant_id,'session_saved',jsonb_build_object('status',v_status,'mandatory_exposure_met',v_exposure));
  return true;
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
  if v_status='completed' and (not v_exposure or jsonb_typeof(p_payload->'survey_answers')<>'array'
     or jsonb_array_length(p_payload->'survey_answers')=0) then
    raise exception 'Completed test session requires exposure and answers';
  end if;
  update public.test_experiment_sessions set
    session_status=v_status,ad_video_id=coalesce(p_payload->>'ad_video_id',ad_video_id),
    mandatory_exposure_met=mandatory_exposure_met or v_exposure,
    ad_total_view_duration=greatest(ad_total_view_duration,coalesce((p_payload->>'ad_total_view_duration')::numeric,0)),
    ad_voluntary_view_duration=greatest(ad_voluntary_view_duration,coalesce((p_payload->>'ad_voluntary_view_duration')::numeric,0)),
    survey_answers=coalesce(p_payload->'survey_answers',survey_answers),
    started_at=coalesce((p_payload->>'started_at')::timestamptz,started_at),
    finished_at=coalesce((p_payload->>'finished_at')::timestamptz,finished_at),updated_at=now()
  where session_id=p_session_id;
  return true;
end $$;

create or replace function public.admin_participant_rows(p_environment text default 'production')
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare result jsonb;
begin
  if not public.is_brm_admin() then raise exception 'Not authorized'; end if;
  if p_environment='test' then
    select coalesce(jsonb_agg(jsonb_build_object('participant_id',p.participant_id,'group',s.assigned_group,
      'status',s.session_status,'exposure_met',s.mandatory_exposure_met,
      'ad_total_view_duration',s.ad_total_view_duration,'ad_voluntary_view_duration',s.ad_voluntary_view_duration,
      'finished_at',s.finished_at,'answers',s.survey_answers) order by p.assignment_at desc),'[]'::jsonb)
    into result from public.test_participant_assignments p join public.test_experiment_sessions s using(session_id);
  else
    select coalesce(jsonb_agg(jsonb_build_object('participant_id',p.participant_id,'group',s.assigned_group,
      'status',s.session_status,'exposure_met',s.mandatory_exposure_met,
      'ad_total_view_duration',s.ad_total_view_duration,'ad_voluntary_view_duration',s.ad_voluntary_view_duration,
      'finished_at',s.finished_at,'answers',s.survey_answers) order by p.assignment_at desc),'[]'::jsonb)
    into result from public.participant_assignments p join public.experiment_sessions s using(session_id);
  end if;
  return result;
end $$;

revoke all on function public.save_experiment_session(uuid,jsonb) from public;
revoke all on function public.save_test_experiment_session(uuid,jsonb) from public;
revoke all on function public.admin_participant_rows(text) from public;
grant execute on function public.save_experiment_session(uuid,jsonb) to anon,authenticated;
grant execute on function public.save_test_experiment_session(uuid,jsonb) to anon,authenticated;
grant execute on function public.admin_participant_rows(text) to authenticated;
