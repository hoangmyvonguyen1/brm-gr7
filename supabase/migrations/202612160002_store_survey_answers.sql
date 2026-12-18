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
  v_status text;
  v_total numeric;
  v_voluntary numeric;
  v_reason text;
  v_skipped boolean;
  v_duration numeric;
begin
  select es.session_status, es.participant_id
    into v_current_status, v_participant_id
  from public.experiment_sessions es
  where es.session_id = p_session_id;

  if not found then raise exception 'Unknown session'; end if;
  if v_current_status = 'completed' then return false; end if;

  v_status := coalesce(p_payload->>'experiment_status', 'incomplete');
  v_total := nullif(p_payload->>'total_active_watch_seconds', '')::numeric;
  v_voluntary := nullif(p_payload->>'voluntary_viewing_seconds', '')::numeric;
  v_reason := p_payload->>'ad_end_reason';
  v_skipped := coalesce((p_payload->>'skipped')::boolean, false);
  v_duration := nullif(p_payload->>'ad_duration_seconds', '')::numeric;

  if v_total is not null and v_total < 10 then
    v_voluntary := null;
  end if;

  if v_status = 'completed' then
    if v_reason is null or v_reason not in ('skipped','completed') or coalesce((p_payload->>'playback_error')::boolean, false) or v_total is null or v_total < 10
       or v_voluntary is null or v_voluntary < 0
       or v_voluntary > greatest(v_total - 10, 0) + 0.1
       or v_duration is null or abs(v_duration - 40) > 0.25 then
      raise exception 'Completed session failed playback measurement validation';
    end if;
    if (v_reason = 'skipped') <> v_skipped then
      raise exception 'Skip flag does not match ad end reason';
    end if;
  end if;

  update public.experiment_sessions es set
    session_status = v_status,
    ad_video_id = coalesce(p_payload->>'ad_video_id', es.ad_video_id),
    ad_duration_seconds = coalesce(v_duration, es.ad_duration_seconds),
    mandatory_watch_seconds = 10,
    total_active_watch_seconds = coalesce(v_total, es.total_active_watch_seconds),
    voluntary_viewing_seconds = v_voluntary,
    skipped = coalesce((p_payload->>'skipped')::boolean, es.skipped),
    ad_end_reason = coalesce(v_reason, es.ad_end_reason),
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
