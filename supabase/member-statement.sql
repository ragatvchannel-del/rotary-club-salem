-- Rotary Club of Salem Happy – live members' statement & Event/Project portal RPC
-- Paste this whole file into Supabase -> SQL Editor -> New query -> Run. Safe to run again.
-- Enforces:
--   1. Only authenticated active member (Member ID + 10-digit registered mobile) can query.
--   2. Members NEVER see club-wide Subscription payments, subscription counts, or other members' fees.
--   3. Event & Project Portal data and saves are accessible ONLY while Admin's tick box is ON and before Valid Until Date/Time expires.

drop function if exists public.member_portal_window();
create or replace function public.member_portal_window(p_member_id text default null, p_member_no text default null)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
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
  select d.data into h360_data from app_docs d where d.col = 'config' and d.id = 'h360' limit 1;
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

create or replace function public.member_statement(p_id text, p_phone text)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  nid text := lower(regexp_replace(coalesce(p_id, ''), '\s', '', 'g'));
  ph  text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  m   record;
  win jsonb;
  mp_active boolean := false;
  mp_ev_id text := '';
  h360_data jsonb;
  ep jsonb := null;
  hidden_yrs int[] := '{}'::int[];
begin
  if length(nid) = 0 or length(ph) <> 10 then return null; end if;

  select d.id, d.data into m
  from app_docs d
  where d.col = 'members'
    and lower(regexp_replace(coalesce(d.data->>'no', ''), '\s', '', 'g')) = nid
    and right(regexp_replace(coalesce(d.data->>'phone', ''), '\D', '', 'g'), 10) = ph
    and coalesce(d.data->>'active', 'true') <> 'false'
  limit 1;

  if not found then
    perform pg_sleep(0.7);          -- slows down guessing
    return null;
  end if;

  select coalesce(array_agg(x::int), '{}'::int[]) into hidden_yrs
  from app_docs s,
       jsonb_array_elements_text(coalesce(s.data->'hiddenMemberYears', '[]'::jsonb)) x
  where s.col = 'config' and s.id = 'settings' and x ~ '^\d{4}$';

  win := public.member_portal_window(m.id, coalesce(m.data->>'no', ''));
  mp_active := coalesce((win->>'active')::boolean, false);
  mp_ev_id := trim(coalesce(win->>'allowedEventId', ''));
  h360_data := coalesce(win->'h360', '{}'::jsonb);

  if mp_active then
    ep := jsonb_build_object(
      'events', coalesce((
        select jsonb_agg((pj.data || jsonb_build_object('id', pj.id)) order by pj.data->>'date' desc, pj.id desc)
        from app_docs pj where pj.col = 'projects'
          and (mp_ev_id = '' or pj.id = mp_ev_id)
      ), '[]'::jsonb),
      'receipts', coalesce((
        select jsonb_agg(r_obj order by (r_obj->>'date') desc)
        from (
          select (r.data || jsonb_build_object('id', r.id, '_src', 'h360_receipts')) as r_obj
          from app_docs r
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
          from app_docs v
          where v.col = 'vouchers'
            and v.data->>'kind' = 'inc'
            and lower(coalesce(v.data->>'cat', '')) <> 'subscription'
            and lower(coalesce(v.data->>'category', '')) <> 'subscription'
            and (mp_ev_id = '' or coalesce(v.data->>'proj', '') = mp_ev_id)
        ) sub
      ), '[]'::jsonb),
      'vouchers', coalesce((
        select jsonb_agg((v.data || jsonb_build_object('id', v.id)) order by v.data->>'date' desc)
        from app_docs v
        where v.col = 'vouchers'
          and coalesce(v.data->>'kind', 'exp') <> 'inc'
          and (mp_ev_id = '' or coalesce(v.data->>'proj', '') = mp_ev_id)
      ), '[]'::jsonb),
      'sponsors', coalesce((
        select jsonb_agg((sp.data || jsonb_build_object('id', sp.id)) order by sp.data->>'name')
        from app_docs sp where sp.col = 'h360_sponsors'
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
        from app_docs mb
        where mb.col = 'members'
          and coalesce(mb.data->>'active', 'true') <> 'false'
      ), '[]'::jsonb),
      'masters', coalesce(h360_data->'masters', '{}'::jsonb),
      'h360Settings', coalesce(h360_data->'settings', '{}'::jsonb) - 'memberPortal'
    );
  end if;

  return jsonb_build_object(
    'id', m.id,
    'member', m.data - 'photo',
    'photo', case when m.data->>'photo' like 'data:image/%' then m.data->>'photo' end,
    'sigs', coalesce((
      select jsonb_object_agg(g.id, g.data->>'img')
      from app_docs g where g.col = 'sigs' and g.id in ('sec', 'pres', 'tr', 'seal')
        and g.data->>'img' like 'data:image/%'), '{}'::jsonb),
    'payments', coalesce((
      select jsonb_agg(jsonb_build_object('date', p.data->>'date', 'no', p.data->>'no',
               'mode', p.data->>'mode', 'amt', p.data->'amt', 'yr', p.data->'yr', 'at', p.data->>'at'))
      from app_docs p where p.col = 'payments' and p.data->>'mid' = m.id
        and not (coalesce(case when coalesce(p.data->>'yr','') ~ '^\d{4}$' then (p.data->>'yr')::int else 0 end, 0) = any(hidden_yrs))), '[]'::jsonb),
    'settings', coalesce((
      select jsonb_build_object('club', s.data->'club', 'clubAura', s.data->'clubAura', 'year', s.data->'year',
               'fee', s.data->'fee', 'feeAura', s.data->'feeAura', 'fees', s.data->'fees',
               'upi', s.data->'upi', 'tr', s.data->'tr', 'dues', s.data->'dues',
               'pres', s.data->'pres', 'sec', s.data->'sec',
               'zone', s.data->'zone', 'clubId', s.data->'clubId',
               'hiddenYears', to_jsonb(hidden_yrs))
      from app_docs s where s.col = 'config' and s.id = 'settings'), '{}'::jsonb),
    'projects', coalesce((
      select jsonb_agg(jsonb_build_object('name', pj.data->>'name', 'date', pj.data->>'date',
               'items', coalesce((
                  select jsonb_agg(jsonb_build_object('date', v.data->>'date', 'pur', v.data->>'pur',
                           'cat', v.data->>'cat', 'amt', v.data->'amt') order by v.data->>'date')
                  from app_docs v where v.col = 'vouchers' and v.data->>'proj' = pj.id
                    and coalesce(v.data->>'kind', 'exp') <> 'inc'), '[]'::jsonb))
             order by pj.data->>'date' desc)
      from app_docs pj where pj.col = 'projects' and pj.data->>'visible' = 'true'), '[]'::jsonb),
    'memberPortal', win - 'h360',
    'eventPortal', ep
  );
end $$;

create or replace function public.member_portal_save(
  p_id text,
  p_phone text,
  p_op text,
  p_col text,
  p_doc_id text,
  p_data jsonb default null
)
returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare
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
  from app_docs d
  where d.col = 'members'
    and lower(regexp_replace(coalesce(d.data->>'no', ''), '\s', '', 'g')) = nid
    and right(regexp_replace(coalesce(d.data->>'phone', ''), '\D', '', 'g'), 10) = ph
    and coalesce(d.data->>'active', 'true') <> 'false'
  limit 1;

  if not found then
    perform pg_sleep(0.7);
    raise exception 'Member not verified';
  end if;

  win := public.member_portal_window(m.id, coalesce(m.data->>'no', ''));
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

    insert into app_docs(col, id, data, updated_at, updated_by)
    values (col_name, doc_id, coalesce(p_data, '{}'::jsonb), now(), 'member:' || m.id)
    on conflict (col, id) do update
      set data = excluded.data,
          updated_at = now(),
          updated_by = excluded.updated_by;

    return jsonb_build_object('ok', true, 'op', 'put', 'col', col_name, 'id', doc_id);
  elsif op = 'del' then
    delete from app_docs where col = col_name and id = doc_id
      and not (col_name = 'vouchers' and data->>'kind' = 'inc' and lower(coalesce(data->>'cat', '')) = 'subscription');

    return jsonb_build_object('ok', true, 'op', 'del', 'col', col_name, 'id', doc_id);
  else
    raise exception 'Unsupported operation: %', op;
  end if;
end $$;

revoke all on function public.member_portal_window(text, text) from public;
revoke all on function public.member_statement(text, text) from public;
revoke all on function public.member_portal_save(text, text, text, text, text, jsonb) from public;

grant execute on function public.member_statement(text, text) to anon, authenticated;
grant execute on function public.member_portal_save(text, text, text, text, text, jsonb) to anon, authenticated;
