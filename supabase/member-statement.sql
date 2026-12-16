-- Rotary Club of Salem Happy – live members' statement page
-- Paste this whole file into Supabase → SQL Editor → New query → Run. Safe to run again.
-- It lets the members' page (statement.html) show ONE member's own fees, live,
-- only when their Member ID and registered mobile number both match.

create or replace function public.member_statement(p_id text, p_phone text)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  nid text := lower(regexp_replace(coalesce(p_id, ''), '\s', '', 'g'));
  ph  text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  m   record;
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

  return jsonb_build_object(
    'id', m.id,
    'member', m.data - 'photo',
    'photo', case when m.data->>'photo' like 'data:image/%' then m.data->>'photo' end,
    -- Secretary / President / Treasurer signatures and the club seal, for the statement PDF
    'sigs', coalesce((
      select jsonb_object_agg(g.id, g.data->>'img')
      from app_docs g where g.col = 'sigs' and g.id in ('sec', 'pres', 'tr', 'seal')
        and g.data->>'img' like 'data:image/%'), '{}'::jsonb),
    'payments', coalesce((
      select jsonb_agg(jsonb_build_object('date', p.data->>'date', 'no', p.data->>'no',
               'mode', p.data->>'mode', 'amt', p.data->'amt', 'yr', p.data->'yr', 'at', p.data->>'at'))
      from app_docs p where p.col = 'payments' and p.data->>'mid' = m.id), '[]'::jsonb),
    'settings', coalesce((
      select jsonb_build_object('club', s.data->'club', 'clubAura', s.data->'clubAura', 'year', s.data->'year',
               'fee', s.data->'fee', 'feeAura', s.data->'feeAura', 'fees', s.data->'fees',
               'upi', s.data->'upi', 'tr', s.data->'tr', 'dues', s.data->'dues',
               'pres', s.data->'pres', 'sec', s.data->'sec')
      from app_docs s where s.col = 'config' and s.id = 'settings'), '{}'::jsonb),
    'projects', coalesce((
      select jsonb_agg(jsonb_build_object('name', pj.data->>'name', 'date', pj.data->>'date',
               'items', coalesce((
                  select jsonb_agg(jsonb_build_object('date', v.data->>'date', 'pur', v.data->>'pur',
                           'cat', v.data->>'cat', 'amt', v.data->'amt') order by v.data->>'date')
                  from app_docs v where v.col = 'vouchers' and v.data->>'proj' = pj.id), '[]'::jsonb))
             order by pj.data->>'date' desc)
      from app_docs pj where pj.col = 'projects' and pj.data->>'visible' = 'true'), '[]'::jsonb)
  );
end $$;

revoke all on function public.member_statement(text, text) from public;
grant execute on function public.member_statement(text, text) to anon, authenticated;
