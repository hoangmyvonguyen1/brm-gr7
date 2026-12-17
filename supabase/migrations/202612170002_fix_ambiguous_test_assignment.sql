-- Fix PL/pgSQL OUT-parameter/column-name ambiguity in preview assignment.
-- Qualify every table column that overlaps a RETURNS TABLE output column.
create or replace function public.assign_test_participant(p_participant_id text)
returns table(
  participant_id text,
  session_id uuid,
  assigned_group text,
  information_gap text,
  message_appeal text,
  assignment_timestamp timestamptz,
  session_status text
)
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

  select tpa.* into v_existing
  from public.test_participant_assignments tpa
  where tpa.assignment_token=trim(p_participant_id);

  if found then
    select tes.session_status into v_status
    from public.test_experiment_sessions tes
    where tes.session_id=v_existing.session_id;
    return query select v_existing.participant_id,v_existing.session_id,v_existing.assigned_group,
      v_existing.information_gap,v_existing.message_appeal,v_existing.assignment_at,coalesce(v_status,'assigned');
    return;
  end if;

  select b.id into v_block
  from public.test_assignment_blocks b
  where exists(
    select 1 from public.test_assignment_slots tas
    where tas.block_id=b.id and tas.participant_id is null
  )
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
      insert into public.test_assignment_slots(block_id,position,assigned_group)
      values(v_block,v_i,v_groups[v_i]);
    end loop;
  end if;

  select tas.id,tas.assigned_group into v_slot,v_group
  from public.test_assignment_slots tas
  where tas.block_id=v_block and tas.participant_id is null
  order by tas.position limit 1 for update;

  v_prefix:=case v_group when 'G1' then 'TLD' when 'G2' then 'THD' when 'G3' then 'TLU' else 'THU' end;

  select coalesce(max(substring(tpa.participant_id from 4)::integer),0)+1 into v_next
  from public.test_participant_assignments tpa
  where tpa.participant_id ~ ('^'||v_prefix||'[0-9]+$');

  v_code:=v_prefix||lpad(v_next::text,3,'0');

  insert into public.test_participant_assignments(
    participant_id,assignment_token,assigned_group,information_gap,message_appeal
  )
  values(
    v_code,trim(p_participant_id),v_group,
    case when v_group in('G1','G3') then 'Low' else 'High' end,
    case when v_group in('G1','G2') then 'Hedonic' else 'Utilitarian' end
  )
  returning * into v_existing;

  update public.test_assignment_slots tas set participant_id=v_code
  where tas.id=v_slot;

  insert into public.test_experiment_sessions(
    session_id,participant_id,assigned_group,information_gap,message_appeal,assignment_timestamp
  )
  values(
    v_existing.session_id,v_code,v_existing.assigned_group,v_existing.information_gap,
    v_existing.message_appeal,v_existing.assignment_at
  );

  return query select v_existing.participant_id,v_existing.session_id,v_existing.assigned_group,
    v_existing.information_gap,v_existing.message_appeal,v_existing.assignment_at,'assigned'::text;
end $$;

revoke all on function public.assign_test_participant(text) from public;
grant execute on function public.assign_test_participant(text) to anon,authenticated;
