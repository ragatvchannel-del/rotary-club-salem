-- Rotary Club of Salem Happy – head-table app database
-- Paste this whole file into Supabase → SQL Editor → New query → Run.
-- Safe to run again.

-- 1. One table holds every record (members, payments, vouchers, projects, sigs, config)
create table if not exists public.app_docs (
  col        text        not null,               -- members / payments / vouchers / projects / sigs / config
  id         text        not null,
  data       jsonb       not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  updated_by text,
  primary key (col, id)
);
alter table public.app_docs replica identity full;

-- 2. History: a copy of every record before it is changed or deleted (undo safety net)
create table if not exists public.app_docs_history (
  hid        bigint generated always as identity primary key,
  action     text        not null,              -- UPDATE / DELETE
  col        text        not null,
  id         text        not null,
  data       jsonb,
  changed_at timestamptz not null default now(),
  changed_by text
);

create or replace function public.app_docs_touch() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    insert into app_docs_history(action, col, id, data, changed_by)
      values ('DELETE', old.col, old.id, old.data, auth.jwt() ->> 'email');
    return old;
  end if;
  if tg_op = 'UPDATE' then
    insert into app_docs_history(action, col, id, data, changed_by)
      values ('UPDATE', old.col, old.id, old.data, auth.jwt() ->> 'email');
  end if;
  new.updated_at := now();
  new.updated_by := auth.jwt() ->> 'email';
  return new;
end $$;

drop trigger if exists app_docs_touch on public.app_docs;
create trigger app_docs_touch before insert or update or delete on public.app_docs
  for each row execute function public.app_docs_touch();

-- 3. Who may use the app: only emails in this list
create table if not exists public.officers (
  email text primary key
);

create or replace function public.is_officer() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from officers where lower(email) = lower(auth.jwt() ->> 'email'));
$$;
revoke all on function public.is_officer() from public, anon;
grant execute on function public.is_officer() to authenticated;

-- 4. Security rules
alter table public.app_docs         enable row level security;
alter table public.app_docs_history enable row level security;
alter table public.officers         enable row level security;

drop policy if exists "officers read"   on public.app_docs;
drop policy if exists "officers insert" on public.app_docs;
drop policy if exists "officers update" on public.app_docs;
drop policy if exists "officers delete" on public.app_docs;
drop policy if exists "officers read history" on public.app_docs_history;

create policy "officers read"   on public.app_docs for select to authenticated using (public.is_officer());
create policy "officers insert" on public.app_docs for insert to authenticated with check (public.is_officer());
create policy "officers update" on public.app_docs for update to authenticated using (public.is_officer()) with check (public.is_officer());
create policy "officers delete" on public.app_docs for delete to authenticated using (public.is_officer());
create policy "officers read history" on public.app_docs_history for select to authenticated using (public.is_officer());

revoke all on public.app_docs, public.app_docs_history, public.officers from anon;
grant usage on schema public to authenticated;
grant select, insert, update, delete on public.app_docs to authenticated;
grant select on public.app_docs_history to authenticated;

-- 5. Live updates between President and Treasurer screens
do $$ begin
  alter publication supabase_realtime add table public.app_docs;
exception when duplicate_object then null;
end $$;

-- 6. ✏️ PUT THE REAL EMAILS HERE (the same ones you add under Authentication → Users)
insert into public.officers(email) values
  ('president-email@example.com'),
  ('treasurer-email@example.com')
on conflict do nothing;
