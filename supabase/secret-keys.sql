-- Rotary Club of Salem Happy – Multi-Tenant Secret Access Keys (Setup B)
-- Safe to run multiple times (idempotent).
-- Master Admin (`public.officers`) manages Secret Keys & accesses default club (`app_docs`).
-- Buyers sign in with a Secret Key ONLY and access isolated club workspaces in `public.tenant_docs`.

create table if not exists public.secret_key_config (
  id integer primary key default 1 check (id = 1),
  require_key boolean not null default false,
  updated_at timestamptz not null default now(),
  updated_by text
);

insert into public.secret_key_config (id, require_key)
values (1, false)
on conflict (id) do nothing;

alter table public.secret_key_config enable row level security;
revoke all on public.secret_key_config from public, anon;
grant select, insert, update on public.secret_key_config to authenticated;

drop policy if exists officers_secret_key_config on public.secret_key_config;
create policy officers_secret_key_config
  on public.secret_key_config
  for all
  to authenticated
  using (public.is_officer())
  with check (public.is_officer());

create table if not exists public.secret_access_keys (
  id uuid primary key default gen_random_uuid(),
  label text not null,
  key_code text not null,
  workspace_id text not null default '',
  club_name text not null default '',
  allowed_email text not null default '',
  notes text not null default '',
  active boolean not null default true,
  expires_at timestamptz,
  last_used_at timestamptz,
  last_used_by text,
  created_at timestamptz not null default now(),
  created_by text
);

alter table public.secret_access_keys add column if not exists workspace_id text not null default '';
alter table public.secret_access_keys add column if not exists club_name text not null default '';

create unique index if not exists secret_access_keys_code_upper_idx
  on public.secret_access_keys (upper(trim(key_code)));

alter table public.secret_access_keys enable row level security;
revoke all on public.secret_access_keys from public, anon;
grant select, insert, update, delete on public.secret_access_keys to authenticated;

drop policy if exists officers_secret_access_keys on public.secret_access_keys;
create policy officers_secret_access_keys
  on public.secret_access_keys
  for all
  to authenticated
  using (public.is_officer())
  with check (public.is_officer());

-- Isolated multi-tenant storage for Buyer workspaces (never touches `app_docs`)
create table if not exists public.tenant_docs (
  workspace_id text not null,
  col text not null,
  id text not null,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (workspace_id, col, id)
);

alter table public.tenant_docs enable row level security;
revoke all on public.tenant_docs from public, anon;
grant select, insert, update, delete on public.tenant_docs to authenticated;

drop policy if exists officers_tenant_docs on public.tenant_docs;
create policy officers_tenant_docs
  on public.tenant_docs
  for all
  to authenticated
  using (public.is_officer())
  with check (public.is_officer());

drop function if exists public.secret_key_gate_status();
create or replace function public.secret_key_gate_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_req boolean := false;
  v_has_master boolean := false;
begin
  select coalesce(c.require_key, false) into v_req
  from public.secret_key_config c
  where c.id = 1;

  select exists(
    select 1 from public.secret_access_keys k
    where k.workspace_id = 'default'
  ) into v_has_master;

  return jsonb_build_object(
    'required', (v_req and v_has_master)
  );
end;
$$;

revoke all on function public.secret_key_gate_status() from public;
grant execute on function public.secret_key_gate_status() to anon, authenticated;

drop function if exists public.verify_secret_key(text);
create or replace function public.verify_secret_key(p_key text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_email text := lower(trim(coalesce(auth.jwt() ->> 'email', '')));
  v_req boolean := false;
  v_has_master boolean := false;
  v_norm text := upper(trim(coalesce(p_key, '')));
  v_row public.secret_access_keys%rowtype;
begin
  if not public.is_officer() then
    return jsonb_build_object('ok', false, 'reason', 'not_officer');
  end if;

  select coalesce(c.require_key, false) into v_req
  from public.secret_key_config c
  where c.id = 1;

  select exists(select 1 from public.secret_access_keys k where k.workspace_id = 'default') into v_has_master;

  if not (v_req and v_has_master) then
    return jsonb_build_object('ok', true, 'gate', false);
  end if;

  if v_norm = '' then
    return jsonb_build_object('ok', false, 'gate', true, 'reason', 'missing');
  end if;

  select * into v_row
  from public.secret_access_keys k
  where upper(trim(k.key_code)) = v_norm
  limit 1;

  if not found then
    return jsonb_build_object('ok', false, 'gate', true, 'reason', 'invalid');
  end if;

  if not v_row.active then
    return jsonb_build_object('ok', false, 'gate', true, 'reason', 'revoked');
  end if;

  if v_row.expires_at is not null and now() > v_row.expires_at then
    return jsonb_build_object('ok', false, 'gate', true, 'reason', 'expired');
  end if;

  if nullif(trim(v_row.allowed_email), '') is not null
     and lower(trim(v_row.allowed_email)) <> v_email then
    return jsonb_build_object('ok', false, 'gate', true, 'reason', 'email_mismatch');
  end if;

  update public.secret_access_keys
  set last_used_at = now(), last_used_by = v_email
  where id = v_row.id;

  return jsonb_build_object(
    'ok', true,
    'gate', true,
    'id', v_row.id,
    'label', v_row.label,
    'expires_at', v_row.expires_at
  );
end;
$$;

revoke all on function public.verify_secret_key(text) from public, anon;
grant execute on function public.verify_secret_key(text) to authenticated;

-- Secret key validator for both Buyer workspaces (ws_...) and Main Club ('default')
drop function if exists public._resolve_buyer_key(text);
create or replace function public._resolve_buyer_key(p_key text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_norm text := upper(trim(coalesce(p_key, '')));
  v_row public.secret_access_keys%rowtype;
  v_ws text;
begin
  if v_norm = '' then
    return jsonb_build_object('ok', false, 'reason', 'missing');
  end if;

  select * into v_row
  from public.secret_access_keys k
  where upper(trim(k.key_code)) = v_norm
  limit 1;

  if not found then
    return jsonb_build_object('ok', false, 'reason', 'invalid');
  end if;

  if not v_row.active then
    return jsonb_build_object('ok', false, 'reason', 'revoked');
  end if;

  if v_row.expires_at is not null and now() > v_row.expires_at then
    return jsonb_build_object('ok', false, 'reason', 'expired');
  end if;

  v_ws := nullif(trim(coalesce(v_row.workspace_id, '')), '');
  if v_ws is null then
    return jsonb_build_object('ok', false, 'reason', 'invalid');
  end if;

  return jsonb_build_object(
    'ok', true,
    'id', v_row.id,
    'workspace_id', v_ws,
    'label', v_row.label,
    'club_name', case when v_ws = 'default' then coalesce(nullif(trim(v_row.club_name), ''), 'Rotary Club of Salem Happy') else v_row.club_name end,
    'expires_at', v_row.expires_at
  );
end;
$$;

revoke all on function public._resolve_buyer_key(text) from public, anon, authenticated;

-- Buyer Secret-Key-Only Login
drop function if exists public.buyer_key_login(text);
create or replace function public.buyer_key_login(p_key text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_res jsonb;
begin
  v_res := public._resolve_buyer_key(p_key);
  if coalesce((v_res->>'ok')::boolean, false) then
    update public.secret_access_keys
    set last_used_at = now(), last_used_by = 'secret-key-login'
    where id = (v_res->>'id')::uuid;
  end if;
  return v_res;
end;
$$;

revoke all on function public.buyer_key_login(text) from public;
grant execute on function public.buyer_key_login(text) to anon, authenticated;

-- Buyer collection load (isolated to key's workspace_id)
drop function if exists public.buyer_load_col(text, text);
create or replace function public.buyer_load_col(p_key text, p_col text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_res jsonb;
  v_ws text;
  v_rows jsonb;
begin
  v_res := public._resolve_buyer_key(p_key);
  if not coalesce((v_res->>'ok')::boolean, false) then
    return v_res;
  end if;
  v_ws := v_res->>'workspace_id';

  if v_ws = 'default' then
    select coalesce(
      jsonb_agg(jsonb_build_object('id', d.id, 'data', d.data) order by d.id),
      '[]'::jsonb
    ) into v_rows
    from public.app_docs d
    where d.col = p_col;
  else
    select coalesce(
      jsonb_agg(jsonb_build_object('id', d.id, 'data', d.data) order by d.id),
      '[]'::jsonb
    ) into v_rows
    from public.tenant_docs d
    where d.workspace_id = v_ws and d.col = p_col;
  end if;

  return jsonb_build_object('ok', true, 'rows', v_rows);
end;
$$;

revoke all on function public.buyer_load_col(text, text) from public;
grant execute on function public.buyer_load_col(text, text) to anon, authenticated;

-- Buyer document upsert
drop function if exists public.buyer_set_doc(text, text, text, jsonb);
create or replace function public.buyer_set_doc(p_key text, p_col text, p_id text, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_res jsonb;
  v_ws text;
begin
  v_res := public._resolve_buyer_key(p_key);
  if not coalesce((v_res->>'ok')::boolean, false) then
    return v_res;
  end if;
  v_ws := v_res->>'workspace_id';

  if v_ws = 'default' then
    insert into public.app_docs (col, id, data, updated_at, updated_by)
    values (p_col, p_id, coalesce(p_data, '{}'::jsonb), now(), 'key:' || coalesce(nullif(trim(v_res->>'label'), ''), 'main'))
    on conflict (col, id) do update
      set data = excluded.data, updated_at = now(), updated_by = excluded.updated_by;
  else
    insert into public.tenant_docs (workspace_id, col, id, data, updated_at)
    values (v_ws, p_col, p_id, coalesce(p_data, '{}'::jsonb), now())
    on conflict (workspace_id, col, id) do update
      set data = excluded.data, updated_at = now();
  end if;

  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.buyer_set_doc(text, text, text, jsonb) from public;
grant execute on function public.buyer_set_doc(text, text, text, jsonb) to anon, authenticated;

-- Buyer document delete
drop function if exists public.buyer_del_doc(text, text, text);
create or replace function public.buyer_del_doc(p_key text, p_col text, p_id text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_res jsonb;
  v_ws text;
begin
  v_res := public._resolve_buyer_key(p_key);
  if not coalesce((v_res->>'ok')::boolean, false) then
    return v_res;
  end if;
  v_ws := v_res->>'workspace_id';

  if v_ws = 'default' then
    delete from public.app_docs
    where col = p_col and id = p_id;
  else
    delete from public.tenant_docs
    where workspace_id = v_ws and col = p_col and id = p_id;
  end if;

  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.buyer_del_doc(text, text, text) from public;
grant execute on function public.buyer_del_doc(text, text, text) to anon, authenticated;

-- Buyer bulk upsert
drop function if exists public.buyer_bulk_docs(text, jsonb);
create or replace function public.buyer_bulk_docs(p_key text, p_rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_res jsonb;
  v_ws text;
  v_item jsonb;
begin
  v_res := public._resolve_buyer_key(p_key);
  if not coalesce((v_res->>'ok')::boolean, false) then
    return v_res;
  end if;
  v_ws := v_res->>'workspace_id';

  for v_item in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb))
  loop
    if v_ws = 'default' then
      insert into public.app_docs (col, id, data, updated_at, updated_by)
      values (v_item->>'col', v_item->>'id', coalesce(v_item->'data', '{}'::jsonb), now(), 'key:' || coalesce(nullif(trim(v_res->>'label'), ''), 'main'))
      on conflict (col, id) do update
        set data = excluded.data, updated_at = now(), updated_by = excluded.updated_by;
    else
      insert into public.tenant_docs (workspace_id, col, id, data, updated_at)
      values (v_ws, v_item->>'col', v_item->>'id', coalesce(v_item->'data', '{}'::jsonb), now())
      on conflict (workspace_id, col, id) do update
        set data = excluded.data, updated_at = now();
    end if;
  end loop;

  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.buyer_bulk_docs(text, jsonb) from public;
grant execute on function public.buyer_bulk_docs(text, jsonb) to anon, authenticated;
