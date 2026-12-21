-- Rotary Club of Salem Happy & Multi-Tenant Buyer Clubs – Members' Statement & Event/Project Portal RPC
-- Supports:
--   * Default / Salem Happy Club (p_ws is null or '' or 'default') -> public.app_docs
--   * Buyer Club Workspaces (p_ws = 'ws_...') -> public.tenant_docs (only while an active, non-expired Secret Key exists for that workspace!)

drop function if exists public._portal_docs(text);
create or replace function public._portal_docs(p_ws text default null)
returns table (col text, id text, data jsonb)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_ws text := nullif(trim(coalesce(p_ws, '')), '');
begin
  if v_ws is null or v_ws = 'default' then
    return query select d.col, d.id, d.data from public.app_docs d;
  else
    if not exists (
      select 1 from public.secret_access_keys k
      where k.workspace_id = v_ws
        and k.active = true
        and (k.expires_at is null or now() <= k.expires_at)
    ) then
      return;
    end if;
    return query select t.col, t.id, t.data from public.tenant_docs t where t.workspace_id = v_ws;
  end if;
end $$;

revoke all on function public._portal_docs(text) from public, anon, authenticated;

drop function if exists public.member_portal_club(text);
create or replace function public.member_portal_club(p_ws text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_ws text := nullif(trim(coalesce(p_ws, '')), '');
  v_club text := '';
  v_active boolean := true;
begin
  if v_ws is null or v_ws = 'default' then
    select coalesce(nullif(trim(d.data->>'club'), ''), 'Rotary Club of Salem Happy & Aura') into v_club
    from public.app_docs d where d.col = 'config' and d.id = 'settings' limit 1;
    return jsonb_build_object('ok', true, 'club', coalesce(nullif(v_club, ''), 'Rotary Club of Salem Happy & Aura'), 'active', true);
  end if;

  select exists (
    select 1 from public.secret_access_keys k
    where k.workspace_id = v_ws
      and k.active = true
      and (k.expires_at is null or now() <= k.expires_at)
  ) into v_active;

  if not v_active then
    return jsonb_build_object('ok', false, 'club', '', 'active', false);
  end if;

  select nullif(trim(t.data->>'club'), '') into v_club
  from public.tenant_docs t where t.workspace_id = v_ws and t.col = 'config' and t.id = 'settings' limit 1;

  if v_club is null then
    select coalesce(nullif(trim(k.club_name), ''), nullif(trim(k.label), ''), 'Club Subscription') into v_club
    from public.secret_access_keys k where k.workspace_id = v_ws order by k.created_at desc limit 1;
  end if;

  return jsonb_build_object('ok', true, 'club', coalesce(v_club, 'Club Subscription'), 'active', true);
end $$;

revoke all on function public.member_portal_club(text) from public;
grant execute on function public.member_portal_club(text) to anon, authenticated;

drop function if exists public.member_portal_window();
drop function if exists public.member_portal_window(text, text);
drop function if exists public.member_portal_window(text, text, text);
create or replace function public.member_portal_window(p_member_id text default null, p_member_no text default null, p_ws text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  h360_data jsonb;
  mp jsonb;
  en boolean := false;
  until_txt text;
  until_ts timestamptz := null;
  mp_scope text := 'all';
  norm_no text := lower(regexp_replace(coalesce(p_member_no, ''), '\s', '', 'g'));
  mp_ev_id text := '';
  mp_ev_code text := '';
  mem_ok boolean := true;
  active boolean := false;
begin
  select d.data into h360_data from public._portal_docs(p_ws) d where d.col = 'config' and d.id = 'h360' limit 1;
  mp := coalesce(h360_data->'settings'->'memberPortal', '{}'::jsonb);
  if jsonb_typeof(mp->'enabled') = 'boolean' then
    en := (mp->>'enabled')::boolean;
  end if;
  until_txt := nullif(trim(coalesce(mp->>'untilIso', '')), '');
  if until_txt is not null then
    begin
      until_ts := until_txt::timestamptz;
    exception when others then
      until_ts := null;
    end;
  end if;
  mp_scope := case when coalesce(mp->>'scope', 'all') = 'selected' then 'selected' else 'all' end;
  if mp_scope = 'selected' then
    mem_ok := (
      p_member_id is not null and exists (
        select 1 from jsonb_array_elements_text(coalesce(mp->'allowedMemberIds', '[]'::jsonb)) x where x = p_member_id
      )
    ) or (
      norm_no <> '' and exists (
        select 1 from jsonb_array_elements_text(coalesce(mp->'allowedMemberNos', '[]'::jsonb)) y where lower(regexp_replace(y, '\s', '', 'g')) = norm_no
      )
    );
  end if;
  mp_ev_id := trim(coalesce(mp->>'allowedEventId', ''));
  mp_ev_code := trim(coalesce(mp->>'allowedEventCode', ''));
  active := en and mem_ok and (until_ts is null or now() <= until_ts);
  return jsonb_build_object(
    'enabled', en,
    'scope', mp_scope,
    'permitted', mem_ok,
    'allowedEventId', mp_ev_id,
    'allowedEventCode', mp_ev_code,
    'days', coalesce((mp->>'days')::int, 1),
    'untilDate', coalesce(mp->>'untilDate', ''),
    'untilTime', coalesce(mp->>'untilTime', '23:59'),
    'untilIso', coalesce(mp->>'untilIso', ''),
    'active', active,
    'h360', coalesce(h360_data, '{}'::jsonb)
  );
end $$;

drop function if exists public.member_statement(text, text);
drop function if exists public.member_statement(text, text, text);
create or replace function public.member_statement(p_id text, p_phone text, p_ws text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_ws text := nullif(trim(coalesce(p_ws, '')), '');
  nid text := lower(regexp_replace(coalesce(p_id, ''), '\s', '', 'g'));
  ph  text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  m   record;
  win jsonb;
  mp_active boolean := false;
  mp_ev_id text := '';
  h360_data jsonb;
  ep jsonb := null;
  hidden_yrs int[] := '{}'::int[];
  fallback_club text := '';
  st_obj jsonb;
begin
  if length(nid) = 0 or length(ph) <> 10 then return null; end if;

  select d.id, d.data into m
  from public._portal_docs(v_ws) d
  where d.col = 'members'
    and lower(regexp_replace(coalesce(d.data->>'no', ''), '\s', '', 'g')) = nid
    and right(regexp_replace(coalesce(d.data->>'phone', ''), '\D', '', 'g'), 10) = ph
    and coalesce(d.data->>'active', 'true') <> 'false'
  limit 1;

  if not found then
    perform pg_sleep(0.7);
    return null;
  end if;

  select coalesce(array_agg(x::int), '{}'::int[]) into hidden_yrs
  from public._portal_docs(v_ws) s,
       jsonb_array_elements_text(coalesce(s.data->'hiddenMemberYears', '[]'::jsonb)) x
  where s.col = 'config' and s.id = 'settings' and x ~ '^\d{4}$';

  win := public.member_portal_window(m.id, coalesce(m.data->>'no', ''), v_ws);
  mp_active := coalesce((win->>'active')::boolean, false);
  mp_ev_id := trim(coalesce(win->>'allowedEventId', ''));
  h360_data := coalesce(win->'h360', '{}'::jsonb);

  if mp_active then
    ep := jsonb_build_object(
      'events', coalesce((
        select jsonb_agg((pj.data || jsonb_build_object('id', pj.id)) order by pj.data->>'date' desc, pj.id desc)
        from public._portal_docs(v_ws) pj where pj.col = 'projects'
          and (mp_ev_id = '' or pj.id = mp_ev_id)
      ), '[]'::jsonb),
      'receipts', coalesce((
        select jsonb_agg(r_obj order by (r_obj->>'date') desc)
        from (
          select (r.data || jsonb_build_object('id', r.id, '_src', 'h360_receipts')) as r_obj
          from public._portal_docs(v_ws) r
          where r.col = 'h360_receipts'
            and coalesce(r.data->>'type', '') <> 'Subscription Receipt'
            and lower(coalesce(r.data->>'category', '')) <> 'subscription'
            and (mp_ev_id = '' or coalesce(r.data->>'eventId', '') = mp_ev_id)
          union all
          select jsonb_build_object(
            'id', 'vinc:' || v.id,
            '_origId', v.id,
            '_src', 'vouchers_inc',
            '_yr', v.data->'yr',
            'no', coalesce(v.data->>'no', ''),
            'date', coalesce(v.data->>'date', ''),
            'type', coalesce(nullif(v.data->>'act', ''), 'Sponsor Receipt'),
            'eventId', coalesce(v.data->>'proj', ''),
            'category', coalesce(nullif(v.data->>'category', ''), nullif(v.data->>'cat', ''), 'Sponsorship'),
            'amount', v.data->'amt',
            'subAmount', 0,
            'paymentMode', coalesce(v.data->>'mode', 'Cash'),
            'refNo', coalesce(v.data->>'ref', ''),
            'notes', coalesce(v.data->>'pur', ''),
            'memberRef', coalesce(v.data->>'mid', ''),
            'sponsorRef', coalesce(v.data->>'sponsorRef', ''),
            'name', coalesce(nullif(v.data->>'spon', ''), nullif(v.data->>'mname', ''), ''),
            'memberId', coalesce(v.data->>'mno', ''),
            'sponsorCategory', coalesce(v.data->>'sponsorCategory', ''),
            'towards', coalesce(nullif(v.data->>'pur', ''), 'Sponsorship'),
            'club', coalesce(v.data->>'club', 'main'),
            'at', coalesce(v.data->>'at', '')
          ) as r_obj
          from public._portal_docs(v_ws) v
          where v.col = 'vouchers'
            and v.data->>'kind' = 'inc'
            and lower(coalesce(v.data->>'cat', '')) <> 'subscription'
            and lower(coalesce(v.data->>'category', '')) <> 'subscription'
            and (mp_ev_id = '' or coalesce(v.data->>'proj', '') = mp_ev_id)
        ) sub
      ), '[]'::jsonb),
      'vouchers', coalesce((
        select jsonb_agg((v.data || jsonb_build_object('id', v.id)) order by v.data->>'date' desc)
        from public._portal_docs(v_ws) v
        where v.col = 'vouchers'
          and coalesce(v.data->>'kind', 'exp') <> 'inc'
          and (mp_ev_id = '' or coalesce(v.data->>'proj', '') = mp_ev_id)
      ), '[]'::jsonb),
      'sponsors', coalesce((
        select jsonb_agg((sp.data || jsonb_build_object('id', sp.id)) order by sp.data->>'name')
        from public._portal_docs(v_ws) sp where sp.col = 'h360_sponsors'
      ), '[]'::jsonb),
      'members', coalesce((
        select jsonb_agg(jsonb_build_object(
          'id', mb.id,
          'no', mb.data->'no',
          'name', mb.data->'name',
          'club', mb.data->'club',
          'cat', mb.data->'cat',
          'designation', mb.data->'designation',
          'gen', mb.data->'gen',
          'photo', case when mb.data->>'photo' like 'data:image/%' then mb.data->>'photo' else '' end
        ) order by mb.data->>'name')
        from public._portal_docs(v_ws) mb
        where mb.col = 'members'
          and coalesce(mb.data->>'active', 'true') <> 'false'
      ), '[]'::jsonb),
      'masters', coalesce(h360_data->'masters', '{}'::jsonb),
      'h360Settings', coalesce(h360_data->'settings', '{}'::jsonb) - 'memberPortal'
    );
  end if;

  select jsonb_build_object('club', s.data->'club', 'clubAura', s.data->'clubAura', 'year', s.data->'year',
           'fee', s.data->'fee', 'feeAura', s.data->'feeAura', 'fees', s.data->'fees',
           'upi', s.data->'upi', 'tr', s.data->'tr', 'dues', s.data->'dues',
           'pres', s.data->'pres', 'sec', s.data->'sec',
           'zone', s.data->'zone', 'clubId', s.data->'clubId',
           'hiddenYears', to_jsonb(hidden_yrs))
  into st_obj
  from public._portal_docs(v_ws) s where s.col = 'config' and s.id = 'settings';

  if st_obj is null and v_ws is not null and v_ws <> 'default' then
    select coalesce(nullif(trim(k.club_name), ''), nullif(trim(k.label), ''), 'My Club') into fallback_club
    from public.secret_access_keys k where k.workspace_id = v_ws order by k.created_at desc limit 1;
    st_obj := jsonb_build_object('club', fallback_club, 'clubAura', '', 'hiddenYears', to_jsonb(hidden_yrs));
  end if;

  return jsonb_build_object(
    'id', m.id,
    'member', m.data - 'photo',
    'photo', case when m.data->>'photo' like 'data:image/%' then m.data->>'photo' end,
    'sigs', coalesce((
      select jsonb_object_agg(g.id, g.data->>'img')
      from public._portal_docs(v_ws) g where g.col = 'sigs' and g.id in ('sec', 'pres', 'tr', 'seal')
        and g.data->>'img' like 'data:image/%'), '{}'::jsonb),
    'payments', coalesce((
      select jsonb_agg(jsonb_build_object('date', p.data->>'date', 'no', p.data->>'no',
               'mode', p.data->>'mode', 'amt', p.data->'amt', 'yr', p.data->'yr', 'at', p.data->>'at'))
      from public._portal_docs(v_ws) p where p.col = 'payments' and p.data->>'mid' = m.id
        and not (coalesce(case when coalesce(p.data->>'yr','') ~ '^\d{4}$' then (p.data->>'yr')::int else 0 end, 0) = any(hidden_yrs))), '[]'::jsonb),
    'settings', coalesce(st_obj, '{}'::jsonb),
    'projects', coalesce((
      select jsonb_agg(jsonb_build_object('name', pj.data->>'name', 'date', pj.data->>'date',
               'items', coalesce((
                  select jsonb_agg(jsonb_build_object('date', v.data->>'date', 'pur', v.data->>'pur',
                           'cat', v.data->>'cat', 'amt', v.data->'amt') order by v.data->>'date')
                  from public._portal_docs(v_ws) v where v.col = 'vouchers' and v.data->>'proj' = pj.id
                    and coalesce(v.data->>'kind', 'exp') <> 'inc'), '[]'::jsonb))
             order by pj.data->>'date' desc)
      from public._portal_docs(v_ws) pj where pj.col = 'projects' and pj.data->>'visible' = 'true'), '[]'::jsonb),
    'memberPortal', win - 'h360',
    'eventPortal', ep
  );
end $$;

drop function if exists public.member_portal_save(text, text, text, text, text, jsonb);
drop function if exists public.member_portal_save(text, text, text, text, text, jsonb, text);
create or replace function public.member_portal_save(
  p_id text,
  p_phone text,
  p_op text,
  p_col text,
  p_doc_id text,
  p_data jsonb default null,
  p_ws text default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = public, pg_temp
as $$
declare
  v_ws text := nullif(trim(coalesce(p_ws, '')), '');
  nid text := lower(regexp_replace(coalesce(p_id, ''), '\s', '', 'g'));
  ph  text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  m   record;
  win jsonb;
  mp_ev_id text := '';
  op  text := lower(coalesce(p_op, ''));
  col_name text := coalesce(p_col, '');
  doc_id text := trim(coalesce(p_doc_id, ''));
begin
  if length(nid) = 0 or length(ph) <> 10 then
    raise exception 'Invalid member credentials';
  end if;

  select d.id, d.data into m
  from public._portal_docs(v_ws) d
  where d.col = 'members'
    and lower(regexp_replace(coalesce(d.data->>'no', ''), '\s', '', 'g')) = nid
    and right(regexp_replace(coalesce(d.data->>'phone', ''), '\D', '', 'g'), 10) = ph
    and coalesce(d.data->>'active', 'true') <> 'false'
  limit 1;

  if not found then
    perform pg_sleep(0.7);
    raise exception 'Member not verified';
  end if;

  win := public.member_portal_window(m.id, coalesce(m.data->>'no', ''), v_ws);
  if not coalesce((win->>'active')::boolean, false) then
    raise exception 'Member Event & Project access is currently closed or expired';
  end if;
  mp_ev_id := trim(coalesce(win->>'allowedEventId', ''));
  if mp_ev_id <> '' then
    if col_name = 'projects' and doc_id <> mp_ev_id then
      raise exception 'Access is restricted to the permitted Event only';
    elsif op = 'put' and col_name = 'h360_receipts' and coalesce(p_data->>'eventId', '') <> mp_ev_id then
      raise exception 'Receipts can only be added for the permitted Event';
    elsif op = 'put' and col_name = 'vouchers' and coalesce(p_data->>'proj', '') <> mp_ev_id then
      raise exception 'Vouchers can only be added for the permitted Event';
    end if;
  end if;

  if col_name not in ('projects', 'h360_receipts', 'vouchers', 'h360_sponsors') then
    raise exception 'Collection % is not permitted from Member Portal', col_name;
  end if;

  if length(doc_id) = 0 then
    raise exception 'Missing document ID';
  end if;

  if op = 'put' then
    if coalesce(p_data->>'type', '') = 'Subscription Receipt'
       or lower(coalesce(p_data->>'category', '')) = 'subscription'
       or lower(coalesce(p_data->>'cat', '')) = 'subscription'
       or coalesce(p_data->>'_src', '') = 'payments' then
      raise exception 'Subscription records cannot be modified from Member Portal';
    end if;

    if v_ws is null or v_ws = 'default' then
      insert into public.app_docs(col, id, data, updated_at, updated_by)
      values (col_name, doc_id, coalesce(p_data, '{}'::jsonb), now(), 'member:' || m.id)
      on conflict (col, id) do update
        set data = excluded.data, updated_at = now(), updated_by = excluded.updated_by;
    else
      insert into public.tenant_docs(workspace_id, col, id, data, updated_at)
      values (v_ws, col_name, doc_id, coalesce(p_data, '{}'::jsonb), now())
      on conflict (workspace_id, col, id) do update
        set data = excluded.data, updated_at = now();
    end if;

    return jsonb_build_object('ok', true, 'op', 'put', 'col', col_name, 'id', doc_id);
  elsif op = 'del' then
    if v_ws is null or v_ws = 'default' then
      delete from public.app_docs where col = col_name and id = doc_id
        and not (col_name = 'vouchers' and data->>'kind' = 'inc' and lower(coalesce(data->>'cat', '')) = 'subscription');
    else
      delete from public.tenant_docs where workspace_id = v_ws and col = col_name and id = doc_id
        and not (col_name = 'vouchers' and data->>'kind' = 'inc' and lower(coalesce(data->>'cat', '')) = 'subscription');
    end if;

    return jsonb_build_object('ok', true, 'op', 'del', 'col', col_name, 'id', doc_id);
  else
    raise exception 'Unsupported operation: %', op;
  end if;
end $$;

revoke all on function public.member_portal_window(text, text, text) from public;
revoke all on function public.member_statement(text, text, text) from public;
revoke all on function public.member_portal_save(text, text, text, text, text, jsonb, text) from public;

grant execute on function public.member_statement(text, text, text) to anon, authenticated;
grant execute on function public.member_portal_save(text, text, text, text, text, jsonb, text) to anon, authenticated;

-- Shared Event / Project link (mysubscription?event=CODE&eid=ID):
-- a verified member (member ID + registered mobile) who opens the link sees that one
-- event's details, planned budget, income and expenses, read-only. The event id (eid)
-- in the link is required, so only people the link was shared with can open it.
-- This does not depend on the timed Member Portal window (which controls editing).
drop function if exists public.member_event_view(text, text, text, text);
create or replace function public.member_event_view(p_id text, p_phone text, p_eid text, p_ws text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_ws text := nullif(trim(coalesce(p_ws, '')), '');
  nid text := lower(regexp_replace(coalesce(p_id, ''), '\s', '', 'g'));
  ph  text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  v_eid text := trim(coalesce(p_eid, ''));
  pj record;
  comm jsonb;
begin
  if length(nid) = 0 or length(ph) <> 10 or v_eid = '' then return null; end if;

  if not exists (
    select 1 from public._portal_docs(v_ws) d
    where d.col = 'members'
      and lower(regexp_replace(coalesce(d.data->>'no', ''), '\s', '', 'g')) = nid
      and right(regexp_replace(coalesce(d.data->>'phone', ''), '\D', '', 'g'), 10) = ph
      and coalesce(d.data->>'active', 'true') <> 'false'
  ) then
    perform pg_sleep(0.7);
    return null;
  end if;

  select d.id, d.data into pj from public._portal_docs(v_ws) d
  where d.col = 'projects' and d.id = v_eid limit 1;
  if not found then
    return jsonb_build_object('found', false);
  end if;

  -- committee: names and roles only (no mobile numbers)
  select coalesce(jsonb_agg(jsonb_build_object('name', c->>'name', 'role', c->>'role', 'committeeCat', c->>'committeeCat')), '[]'::jsonb)
  into comm
  from jsonb_array_elements(case when jsonb_typeof(pj.data->'committeeList') = 'array' then pj.data->'committeeList' else '[]'::jsonb end) c;

  return jsonb_build_object(
    'found', true,
    'event', (pj.data - array['attachments', 'convenerPhoto', 'secretaryPhoto', 'treasurerPhoto', 'mentorPhoto', 'committeeList', 'team', 'attachmentNotes'])
             || jsonb_build_object('id', pj.id, 'committeeList', comm),
    'receipts', coalesce((
      select jsonb_agg(x order by x->>'date' desc)
      from (
        select jsonb_build_object(
          'no', coalesce(r.data->>'no', ''), 'date', coalesce(r.data->>'date', ''),
          'name', coalesce(r.data->>'name', ''), 'type', coalesce(r.data->>'type', ''),
          'category', coalesce(r.data->>'category', ''), 'mode', coalesce(r.data->>'paymentMode', ''),
          'amount', coalesce(nullif(regexp_replace(coalesce(r.data->>'amount', ''), '[^0-9.]', '', 'g'), '')::numeric, 0) + coalesce(nullif(regexp_replace(coalesce(r.data->>'subAmount', ''), '[^0-9.]', '', 'g'), '')::numeric, 0)
        ) x
        from public._portal_docs(v_ws) r
        where r.col = 'h360_receipts' and coalesce(r.data->>'eventId', '') = pj.id
          and coalesce(r.data->>'type', '') <> 'Subscription Receipt'
          and lower(coalesce(r.data->>'category', '')) <> 'subscription'
        union all
        select jsonb_build_object(
          'no', coalesce(v.data->>'no', ''), 'date', coalesce(v.data->>'date', ''),
          'name', coalesce(nullif(v.data->>'spon', ''), nullif(v.data->>'mname', ''), ''),
          'type', coalesce(nullif(v.data->>'act', ''), 'Sponsor Receipt'),
          'category', coalesce(nullif(v.data->>'category', ''), nullif(v.data->>'cat', ''), 'Sponsorship'),
          'mode', coalesce(v.data->>'mode', ''),
          'amount', coalesce(nullif(regexp_replace(coalesce(v.data->>'amt', ''), '[^0-9.]', '', 'g'), '')::numeric, 0)
        ) x
        from public._portal_docs(v_ws) v
        where v.col = 'vouchers' and v.data->>'kind' = 'inc' and coalesce(v.data->>'proj', '') = pj.id
          and lower(coalesce(v.data->>'cat', '')) <> 'subscription'
          and lower(coalesce(v.data->>'category', '')) <> 'subscription'
      ) s
    ), '[]'::jsonb),
    'vouchers', coalesce((
      select jsonb_agg(jsonb_build_object(
          'no', coalesce(v.data->>'no', ''), 'date', coalesce(v.data->>'date', ''),
          'vendor', coalesce(nullif(v.data->>'vendor', ''), nullif(v.data->>'mname', ''), ''),
          'category', coalesce(nullif(v.data->>'category', ''), nullif(v.data->>'cat', ''), 'Other Expenses'),
          'particulars', coalesce(v.data->>'pur', ''), 'mode', coalesce(v.data->>'mode', ''),
          'amount', coalesce(nullif(regexp_replace(coalesce(v.data->>'amt', ''), '[^0-9.]', '', 'g'), '')::numeric, 0)
        ) order by v.data->>'date' desc)
      from public._portal_docs(v_ws) v
      where v.col = 'vouchers' and coalesce(v.data->>'kind', 'exp') <> 'inc' and coalesce(v.data->>'proj', '') = pj.id
    ), '[]'::jsonb)
  );
end $$;

revoke all on function public.member_event_view(text, text, text, text) from public;
grant execute on function public.member_event_view(text, text, text, text) to anon, authenticated;
