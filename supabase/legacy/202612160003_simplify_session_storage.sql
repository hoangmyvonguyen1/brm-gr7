-- ARCHIVED / SUPERSEDED: do not execute. The canonical migration is supabase/migrations/202612160003_condition_codes_and_minimum_exposure.sql.
-- BRM GR7: simplify session persistence after removing voluntary-viewing measurement.
-- The 10-second playback gate is enforced in the client; only its pass/fail flag is persisted.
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
  v_minimum_met boolean;
begin
  select es.session_status, es.participant_id
    into v_current_status, v_participant_id
  from public.experiment_sessions es
  where es.session_id = p_session_id;

  if not found then raise exception 'Unknown session'; end if;
  if v_current_status = 'completed' then return false; end if;

  v_status := coalesce(p_payload->>'experiment_status', 'incomplete');
  v_minimum_met := coalesce((p_payload->>'mandatory_exposure_met')::boolean, false);

  if v_status = 'completed' and not v_minimum_met then
    raise exception 'Cannot complete session before minimum ad exposure';
  end if;

  update public.experiment_sessions es set
    session_status = v_status,
    ad_video_id = coalesce(p_payload->>'ad_video_id', es.ad_video_id),
    survey_answers = coalesce(p_payload->'survey_answers', es.survey_answers),
    started_at = coalesce((p_payload->>'started_at')::timestamptz, es.started_at),
    finished_at = coalesce((p_payload->>'finished_at')::timestamptz, es.finished_at),
    updated_at = now()
  where es.session_id = p_session_id;

  insert into public.session_events(session_id, participant_id, event_type, details)
  values (
    p_session_id,
    v_participant_id,
    'session_saved',
    coalesce(p_payload->'events', '[]'::jsonb)
  );

  return true;
end;
$$;

revoke all on function public.save_experiment_session(uuid,jsonb) from public;
grant execute on function public.save_experiment_session(uuid,jsonb) to anon, authenticated;
