-- ARCHIVED / SUPERSEDED: do not execute. The canonical migration is supabase/migrations/202612160003_condition_codes_and_minimum_exposure.sql.
-- BRM GR7: store only the minimum-exposure eligibility flag, not viewing duration metrics.
alter table public.experiment_sessions
  add column if not exists mandatory_exposure_met boolean not null default false;

create or replace function public.save_experiment_session(p_session_id uuid, p_payload jsonb)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_current_status text;
  v_participant_id text;
  v_status text;
  v_exposure_met boolean;
  v_answers jsonb;
begin
  select es.session_status, es.participant_id
    into v_current_status, v_participant_id
  from public.experiment_sessions es
  where es.session_id = p_session_id;

  if not found then raise exception 'Unknown session'; end if;
  if v_current_status = 'completed' then return false; end if;

  v_status := coalesce(p_payload->>'experiment_status', 'incomplete');
  v_exposure_met := coalesce((p_payload->>'mandatory_exposure_met')::boolean, false);
  v_answers := p_payload->'survey_answers';

  if v_status not in ('in_progress','completed','incomplete','invalid') then
    raise exception 'Invalid experiment status';
  end if;

  if v_status = 'completed' then
    if not v_exposure_met then
      raise exception 'Mandatory 10-second ad exposure was not completed';
    end if;
    if v_answers is null or jsonb_typeof(v_answers) <> 'array' or jsonb_array_length(v_answers) = 0 then
      raise exception 'Survey answers are required to complete a session';
    end if;
  end if;

  update public.experiment_sessions es set
    session_status = v_status,
    ad_video_id = coalesce(p_payload->>'ad_video_id', es.ad_video_id),
    mandatory_exposure_met = v_exposure_met,
    survey_answers = coalesce(v_answers, es.survey_answers),
    started_at = coalesce((p_payload->>'started_at')::timestamptz, es.started_at),
    finished_at = coalesce((p_payload->>'finished_at')::timestamptz, es.finished_at),
    updated_at = now()
  where es.session_id = p_session_id;

  insert into public.session_events(session_id, participant_id, event_type, details)
  values (
    p_session_id,
    v_participant_id,
    'session_saved',
    jsonb_build_object('mandatory_exposure_met', v_exposure_met, 'status', v_status)
  );

  return true;
end;
$$;

revoke all on function public.save_experiment_session(uuid,jsonb) from public;
grant execute on function public.save_experiment_session(uuid,jsonb) to anon, authenticated;
