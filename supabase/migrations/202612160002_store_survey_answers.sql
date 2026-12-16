alter table public.experiment_sessions add column if not exists survey_answers jsonb;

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
  if v_current_status = 'completed' then return false; end if;

  update public.experiment_sessions es set
    session_status = coalesce(p_payload->>'experiment_status', es.session_status),
    ad_video_id = coalesce(p_payload->>'ad_video_id', es.ad_video_id),
    ad_duration_seconds = coalesce((p_payload->>'ad_duration_seconds')::numeric, es.ad_duration_seconds),
    mandatory_watch_seconds = 10,
    total_active_watch_seconds = coalesce((p_payload->>'total_active_watch_seconds')::numeric, es.total_active_watch_seconds),
    voluntary_viewing_seconds = case when p_payload ? 'voluntary_viewing_seconds'
      then (p_payload->>'voluntary_viewing_seconds')::numeric else es.voluntary_viewing_seconds end,
    skipped = coalesce((p_payload->>'skipped')::boolean, es.skipped),
    ad_end_reason = coalesce(p_payload->>'ad_end_reason', es.ad_end_reason),
    playback_error = coalesce((p_payload->>'playback_error')::boolean, es.playback_error),
    survey_answers = coalesce(p_payload->'survey_answers', es.survey_answers),
    started_at = coalesce((p_payload->>'started_at')::timestamptz, es.started_at),
    finished_at = coalesce((p_payload->>'finished_at')::timestamptz, es.finished_at),
    updated_at = now()
  where es.session_id = p_session_id;

  insert into public.session_events(session_id, participant_id, event_type, details)
  values (p_session_id, v_participant_id, 'session_saved', coalesce(p_payload->'events','[]'::jsonb));

  return true;
end;
$$;
revoke all on function public.save_experiment_session(uuid,jsonb) from public;
grant execute on function public.save_experiment_session(uuid,jsonb) to anon, authenticated;
