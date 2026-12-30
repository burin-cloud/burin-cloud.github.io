-- BURIN : ตั้งค่าฐานข้อมูล Supabase
-- วางทั้งไฟล์นี้ใน SQL Editor ของโปรเจกต์ แล้วกด Run รันซ้ำได้ไม่เสียหาย และไม่ลบข้อมูลที่มีอยู่
-- ไฟล์นี้ประกอบจาก 001_base.sql, 002_central.sql, 003_marks.sql, 004_show.sql, 005_plans.sql, 006_limits.sql, 007_listeners.sql, 008_consent.sql, 009_purchases.sql, 010_free.sql, 011_learner.sql, 012_change.sql, 013_pages.sql, 014_ai.sql, 015_ai_tiers.sql, 016_owner.sql, 017_money.sql, 018_usage.sql, 019_cost.sql, 020_live.sql, 021_skip.sql, 022_books.sql, 023_platform.sql, 024_dev_errors.sql, 025_dev_exits.sql, 026_seats.sql, 027_lift.sql ด้วย tools/sql_build.py ห้ามแก้ไฟล์นี้โดยตรง
-- ทุกส่วนรันในคราวเดียว ถ้าส่วนใดไม่สำเร็จ ฐานข้อมูลจะกลับเป็นเหมือนก่อนรัน

begin;

-- ======== 001_base.sql ========

-- 001_base.sql: the database as it was before version 2 (the setup.sql of the site, 17 Nov 2026), unchanged.
-- Every later file builds on this one. Do not edit it: changes go into a new numbered file.

-- BURIN : ตั้งค่าฐานข้อมูล Supabase
-- วางทั้งไฟล์นี้ใน SQL Editor ของโปรเจกต์ แล้วกด Run ครั้งเดียว รันซ้ำได้ไม่เสียหาย

-- 1) ตารางเก็บสมุด หน้า และหมึก (หนึ่งแถวต่อหนึ่งเอกสาร)
create table if not exists public.docs (
  owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
  path text not null,
  parent text not null,
  data jsonb not null,
  updated_at timestamptz not null default now(),
  primary key (owner, path)
);
create index if not exists docs_owner_parent on public.docs (owner, parent);

-- 2) ให้แต่ละบัญชีเห็นและแก้ได้เฉพาะข้อมูลของตัวเอง
alter table public.docs enable row level security;
drop policy if exists "docs: own rows" on public.docs;
create policy "docs: own rows" on public.docs
  for all to authenticated
  using (owner = auth.uid())
  with check (owner = auth.uid());
grant select, insert, update, delete on public.docs to authenticated;
revoke all on public.docs from anon;

-- 3) ส่งการเปลี่ยนแปลงแบบทันทีไปยังทุกเครื่อง
alter table public.docs replica identity full;
do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'docs') then
    alter publication supabase_realtime add table public.docs;
  end if;
end $$;

-- 4) ที่เก็บรูปและวิดีโอ (ไม่เปิดสาธารณะ ไฟล์ละไม่เกิน 25 MB)
insert into storage.buckets (id, name, public, file_size_limit)
values ('burin', 'burin', false, 26214400)
on conflict (id) do update set public = false, file_size_limit = 26214400;

drop policy if exists "burin files: read own" on storage.objects;
drop policy if exists "burin files: add own" on storage.objects;
drop policy if exists "burin files: change own" on storage.objects;
drop policy if exists "burin files: delete own" on storage.objects;
create policy "burin files: read own" on storage.objects for select to authenticated
  using (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "burin files: add own" on storage.objects for insert to authenticated
  with check (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "burin files: change own" on storage.objects for update to authenticated
  using (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "burin files: delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text);

-- 5) แชร์เลคเชอร์ให้ผู้เรียน (ใครมีลิงก์อ่านได้ เฉพาะเจ้าของแก้ได้)
create table if not exists public.shares (
  id text primary key,
  owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title text,
  data jsonb not null,
  created_at timestamptz not null default now()
);
alter table public.shares enable row level security;
drop policy if exists "shares: anyone with the link can read" on public.shares;
drop policy if exists "shares: owner writes" on public.shares;
create policy "shares: anyone with the link can read" on public.shares for select to anon, authenticated using (true);
create policy "shares: owner writes" on public.shares for all to authenticated using (owner = auth.uid()) with check (owner = auth.uid());
grant select on public.shares to anon;
grant select, insert, update, delete on public.shares to authenticated;

-- 6) งานมอบหมายและการส่งงาน
--    ผู้เรียนส่งได้โดยไม่ต้องมีบัญชี เฉพาะงานที่เปิดรับและยังไม่เลยกำหนดส่ง (หรือครูขยายเวลาให้)
--    ผู้เรียนเปิดงานได้เฉพาะงานที่มีลิงก์ ดูรายการงานของห้องได้ด้วยรหัสห้อง ไม่มีใครดึงงานของครูทุกคนออกไปได้
--    เวลาส่งใช้เวลาของเซิร์ฟเวอร์ ผู้เรียนแก้เวลาส่งหรือใส่คะแนนให้ตัวเองไม่ได้ ครูเจ้าของงานเท่านั้นที่เห็นงานที่ส่ง
create table if not exists public.assignments (
  id text primary key,
  owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title text,
  data jsonb not null,
  due timestamptz,
  open boolean not null default true,
  created_at timestamptz not null default now()
);
alter table public.assignments enable row level security;
drop policy if exists "assignments: read with the link" on public.assignments;
drop policy if exists "assignments: owner writes" on public.assignments;
create policy "assignments: owner writes" on public.assignments for all to authenticated using (owner = auth.uid()) with check (owner = auth.uid());
revoke select on public.assignments from anon;
grant select, insert, update, delete on public.assignments to authenticated;

create table if not exists public.submissions (
  id text primary key,
  assignment text not null references public.assignments (id) on delete cascade,
  name text not null,
  data jsonb not null,
  created_at timestamptz not null default now()
);
create index if not exists submissions_assignment on public.submissions (assignment);
alter table public.submissions enable row level security;

-- รับงานชิ้นนี้ได้ไหม: งานเปิดรับ ยังไม่เลยกำหนด หรือครูขยายเวลาให้ทั้งห้องหรือให้ผู้เรียนคนนี้
-- (รหัสผู้เรียนที่ได้ขยายเวลาเก็บเป็นค่าแฮช) เวลาส่งต้องเป็นเวลาจริง และผู้เรียนใส่คะแนนหรือผลตรวจเองไม่ได้
create or replace function public.hw_submit_ok(p_aid text, p_data jsonb, p_at timestamptz)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.assignments a where a.id = p_aid and (
    a.owner = auth.uid()
    or (a.open
      and p_at between now() - interval '5 minutes' and now() + interval '5 minutes'
      and not (coalesce(p_data, '{}'::jsonb) ?| array['manual', 'manualWork', 'ai'])
      and coalesce(p_data->>'by', '') <> 'teacher'
      and (a.due is null or now() <= a.due
        or now() <= nullif(a.data->'ext'->>'all', '')::timestamptz
        or (p_data->'stu' ? 'sid' and now() <= nullif(a.data->'ext'->'stu'->>left(encode(sha256(convert_to(coalesce(a.data->>'clsId', '') || '|id|' || lower(p_data->'stu'->>'sid'), 'UTF8')), 'hex'), 18), '')::timestamptz)))));
$$;
-- มีผู้เรียนคนใดที่ยังส่งงานนี้ได้อยู่ไหม (ใช้กับไฟล์แนบ ซึ่งยังไม่รู้ว่าเป็นของใคร)
create or replace function public.hw_accepts_any(aid text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.assignments a where a.id = aid and a.open and (
    a.due is null or now() <= a.due
    or now() <= nullif(a.data->'ext'->>'all', '')::timestamptz
    or exists (select 1 from jsonb_each_text(coalesce(a.data->'ext'->'stu', '{}'::jsonb)) e where now() <= nullif(e.value, '')::timestamptz)));
$$;

drop policy if exists "submissions: hand in to an open assignment" on public.submissions;
drop policy if exists "submissions: hand in on time" on public.submissions;
drop policy if exists "submissions: teacher reads" on public.submissions;
drop policy if exists "submissions: teacher marks" on public.submissions;
drop policy if exists "submissions: teacher deletes" on public.submissions;
create policy "submissions: hand in on time" on public.submissions for insert to anon, authenticated
  with check (public.hw_submit_ok(assignment, data, created_at));
create policy "submissions: teacher reads" on public.submissions for select to authenticated
  using (exists (select 1 from public.assignments a where a.id = assignment and a.owner = auth.uid()));
create policy "submissions: teacher marks" on public.submissions for update to authenticated
  using (exists (select 1 from public.assignments a where a.id = assignment and a.owner = auth.uid()));
create policy "submissions: teacher deletes" on public.submissions for delete to authenticated
  using (exists (select 1 from public.assignments a where a.id = assignment and a.owner = auth.uid()));
grant insert on public.submissions to anon;
grant select, insert, update, delete on public.submissions to authenticated;

create or replace function public.hw_is_owner(aid text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.assignments a where a.id = aid and a.owner = auth.uid());
$$;
-- เปิดงานด้วยลิงก์ และดูรายการงานของห้อง
create or replace function public.hw_get(p_id text)
returns setof public.assignments language sql stable security definer set search_path = public as $$
  select * from public.assignments where id = p_id;
$$;
create or replace function public.hw_class(p_cls text)
returns setof public.assignments language sql stable security definer set search_path = public as $$
  select * from public.assignments where p_cls is not null and length(p_cls) >= 6 and data->>'clsId' = p_cls order by created_at limit 300;
$$;
-- ผู้เรียนดูว่าตัวเองส่งงานใดไปแล้วเมื่อไร (ไม่เห็นคำตอบหรือคะแนน และไม่เห็นงานของคนอื่น)
create or replace function public.hw_mine(p_cls text, p_sid text, p_ids text[] default '{}')
returns table (a_id text, s_id text, at timestamptz) language sql stable security definer set search_path = public as $$
  select s.assignment, s.id, s.created_at from public.submissions s join public.assignments a on a.id = s.assignment
  where (p_cls is not null and p_sid is not null and length(p_sid) > 0 and a.data->>'clsId' = p_cls and lower(s.data->'stu'->>'sid') = lower(p_sid))
     or s.id = any(coalesce(p_ids, '{}'))
  order by s.created_at desc limit 500;
$$;
grant execute on function public.hw_get(text), public.hw_class(text), public.hw_mine(text, text, text[]), public.hw_accepts_any(text), public.hw_submit_ok(text, jsonb, timestamptz), public.hw_is_owner(text) to anon, authenticated;

insert into storage.buckets (id, name, public, file_size_limit)
values ('burin-sub', 'burin-sub', false, 10485760)
on conflict (id) do update set public = false, file_size_limit = 10485760;
drop policy if exists "homework files: hand in" on storage.objects;
drop policy if exists "homework files: teacher reads" on storage.objects;
drop policy if exists "homework files: teacher deletes" on storage.objects;
create policy "homework files: hand in" on storage.objects for insert to anon, authenticated
  with check (bucket_id = 'burin-sub' and (public.hw_accepts_any((storage.foldername(name))[1]) or public.hw_is_owner((storage.foldername(name))[1])));
create policy "homework files: teacher reads" on storage.objects for select to authenticated
  using (bucket_id = 'burin-sub' and exists (select 1 from public.assignments a where a.id = (storage.foldername(name))[1] and a.owner = auth.uid()));
create policy "homework files: teacher deletes" on storage.objects for delete to authenticated
  using (bucket_id = 'burin-sub' and exists (select 1 from public.assignments a where a.id = (storage.foldername(name))[1] and a.owner = auth.uid()));

-- ======== 002_central.sql ========

-- 002_central.sql: database version 2 (task 1.1)
-- Builds on 001_base.sql. Safe to run again, and safe to run over a version 1 database that holds data:
-- it adds tables, functions, triggers and rules, and replaces rules; it never drops a table or deletes a row.
--
-- What changes for people:
--   1. Shared lectures and the public keys of live rooms can no longer be listed by anyone with the publishable key.
--      They are read one at a time by their code (share_get, room_key) and the answer never holds an account id.
--   2. Homework read with a link (hw_get, hw_class) no longer shows the teacher's account id.
--   3. The live channel between the devices of one account (room-<account id>) and the change feed (docs-<account id>)
--      can be joined only by that account, once the app joins them as private channels (task 1.2).
--      Class rooms (class-<code>) stay open to learners without an account; their messages are signed by the teacher.
--   4. Space per account is counted by the database (account_usage) against a limit the user cannot change
--      (account_limits, or the default in burin_settings). A full account cannot add more, but can always delete,
--      change settings, use live rooms and mark homework.
--   5. Homework handed in without an account is limited per hand-in and per assignment.
--   6. Sign-up can be limited to invited e-mail addresses (burin_settings 'signup').
--   7. delete_my_account() removes the signed-in account and everything it owns (files are removed by the app first).
--   8. Nothing is open to people who are not signed in except what learners need.
--
-- IMPORTANT: version 1 apps (before task 1.2) read shared lectures and room keys straight from the shares table.
-- After this file runs they cannot, so do not run it on a project that a version 1 app still uses.

-- 0) the version the app asks for (a version 1 database has no such function)
create or replace function public.burin_version() returns integer language sql immutable as $$ select 2 $$;

-- 1) settings only the owner of the project changes (in the SQL Editor or Table Editor)
create table if not exists public.burin_settings (
  key text primary key,
  value text,
  note text
);
alter table public.burin_settings enable row level security;
insert into public.burin_settings (key, value, note) values
  ('quota_bytes', null, 'space per account in bytes when account_limits has no row for it; empty means no limit (central cloud: 209715200 = 200 MB)'),
  ('signup', 'open', 'open: anyone can sign up; invite: only e-mail addresses in the invites table; closed: nobody'),
  ('hw_sub_bytes', '262144', 'largest hand-in without its files, in bytes'),
  ('hw_max_subs', '2000', 'most hand-ins one assignment takes'),
  ('hw_max_files', '3000', 'most files one assignment takes'),
  ('hw_sub_files', '30', 'most files in one hand-in')
on conflict (key) do nothing;

create or replace function public.burin_setting(p_key text) returns text
language sql stable security definer set search_path = public as $$
  select value from public.burin_settings where key = p_key;
$$;
create or replace function public.burin_num(p_key text, p_default bigint) returns bigint
language sql stable security definer set search_path = public as $$
  select coalesce(case when public.burin_setting(p_key) ~ '^[0-9]{1,18}$' then public.burin_setting(p_key)::bigint end, p_default);
$$;

-- 2) shared lectures: no more reading the whole table. The owner still reads and writes its own rows.
drop policy if exists "shares: anyone with the link can read" on public.shares;
drop policy if exists "shares: owner writes" on public.shares;
create policy "shares: owner writes" on public.shares for all to authenticated using (owner = auth.uid()) with check (owner = auth.uid());

-- one lecture by its code, without the owner's account id (room keys are read with room_key)
create or replace function public.share_get(p_id text)
returns table (id text, title text, data jsonb, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select s.id, s.title, s.data, s.created_at from public.shares s
  where s.id = p_id and s.id not like 'room-%';
$$;

-- 3) live room keys: the teacher claims a room code with the public half of its key; learners read only that half
create or replace function public.room_key(p_code text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('kty', 'EC', 'crv', 'P-256', 'x', s.data->>'x', 'y', s.data->>'y')
  from public.shares s where s.id = 'room-' || p_code and s.data ? 'x' and s.data ? 'y';
$$;
-- 'ok' when the room is this account's (now or already), 'taken' when another account has it,
-- 'bad' for a code or key that is not one, 'signin' when not signed in
create or replace function public.room_claim(p_code text, p_pub jsonb) returns text
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); who uuid;
begin
  if me is null then return 'signin'; end if;
  if p_code is null or p_code !~ '^[A-Z2-9]{6}$' then return 'bad'; end if;
  if p_pub is null or jsonb_typeof(p_pub) <> 'object' or coalesce(p_pub->>'x', '') !~ '^[A-Za-z0-9_-]{20,100}$'
     or coalesce(p_pub->>'y', '') !~ '^[A-Za-z0-9_-]{20,100}$' then return 'bad'; end if;
  insert into public.shares as s (id, owner, title, data)
  values ('room-' || p_code, me, 'room ' || p_code, jsonb_build_object('kty', 'EC', 'crv', 'P-256', 'x', p_pub->>'x', 'y', p_pub->>'y'))
  on conflict (id) do update set data = excluded.data where s.owner = me
  returning s.owner into who;
  if who is null then return 'taken'; end if;
  return 'ok';
end $$;

-- 4) homework read with a link or a class code: the same rows as before, without the teacher's account id
create or replace function public.hw_get(p_id text)
returns setof public.assignments language sql stable security definer set search_path = public as $$
  select (jsonb_populate_record(null::public.assignments, to_jsonb(a) - 'owner')).* from public.assignments a where a.id = p_id;
$$;
create or replace function public.hw_class(p_cls text)
returns setof public.assignments language sql stable security definer set search_path = public as $$
  select (jsonb_populate_record(null::public.assignments, to_jsonb(a) - 'owner')).* from public.assignments a
  where p_cls is not null and length(p_cls) >= 6 and a.data->>'clsId' = p_cls order by a.created_at limit 300;
$$;

-- 5) space per account
create table if not exists public.account_limits (
  owner uuid primary key references auth.users (id) on delete cascade,
  quota_bytes bigint,
  note text
);
comment on column public.account_limits.quota_bytes is 'bytes this account may use; empty: the default in burin_settings; below 0: no limit';
alter table public.account_limits enable row level security;
drop policy if exists "account_limits: read own" on public.account_limits;
create policy "account_limits: read own" on public.account_limits for select to authenticated using (owner = auth.uid());

create table if not exists public.account_usage (
  owner uuid primary key references auth.users (id) on delete cascade,
  docs_bytes bigint not null default 0,
  file_bytes bigint not null default 0,
  hw_bytes bigint not null default 0,
  updated_at timestamptz not null default now()
);
alter table public.account_usage enable row level security;
drop policy if exists "account_usage: read own" on public.account_usage;
create policy "account_usage: read own" on public.account_usage for select to authenticated using (owner = auth.uid());

create or replace function public.quota_of(p_owner uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select case when l.owner is not null and l.quota_bytes is not null then (case when l.quota_bytes < 0 then null else l.quota_bytes end)
              else case when public.burin_setting('quota_bytes') ~ '^[0-9]{1,18}$' then public.burin_setting('quota_bytes')::bigint end end
  from (select 1) one left join public.account_limits l on l.owner = p_owner;
$$;
create or replace function public.usage_of(p_owner uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select coalesce((select docs_bytes + file_bytes + hw_bytes from public.account_usage where owner = p_owner), 0);
$$;
-- is there still room (the account is under its limit)
create or replace function public.quota_room(p_owner uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_owner is not null and (public.quota_of(p_owner) is null or public.usage_of(p_owner) < public.quota_of(p_owner));
$$;
create or replace function public.quota_ok_mine() returns boolean
language sql stable security definer set search_path = public as $$
  select public.quota_room(auth.uid());
$$;
-- what the signed-in account uses and may use (quota empty: no limit)
create or replace function public.my_usage()
returns table (used bigint, docs bigint, files bigint, homework bigint, quota bigint)
language sql stable security definer set search_path = public as $$
  select coalesce(u.docs_bytes + u.file_bytes + u.hw_bytes, 0), coalesce(u.docs_bytes, 0), coalesce(u.file_bytes, 0), coalesce(u.hw_bytes, 0), public.quota_of(m.me)
  from (select auth.uid() as me) m left join public.account_usage u on u.owner = m.me where m.me is not null;
$$;

create or replace function public.usage_add(p_owner uuid, p_docs bigint, p_files bigint, p_hw bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_owner is null or (p_docs = 0 and p_files = 0 and p_hw = 0) then return; end if;
  update public.account_usage set docs_bytes = greatest(0, docs_bytes + p_docs), file_bytes = greatest(0, file_bytes + p_files),
    hw_bytes = greatest(0, hw_bytes + p_hw), updated_at = now() where owner = p_owner;
  if not found and (p_docs > 0 or p_files > 0 or p_hw > 0) and exists (select 1 from auth.users where id = p_owner) then
    insert into public.account_usage as u (owner, docs_bytes, file_bytes, hw_bytes) values (p_owner, greatest(p_docs, 0), greatest(p_files, 0), greatest(p_hw, 0))
    on conflict (owner) do update set docs_bytes = greatest(0, u.docs_bytes + p_docs), file_bytes = greatest(0, u.file_bytes + p_files),
      hw_bytes = greatest(0, u.hw_bytes + p_hw), updated_at = now();
  end if;
end $$;

-- rows a full account may still write: live rooms, devices, settings and the bin (deleting puts a note in the bin)
create or replace function public.usage_free(p_table text, p_key text) returns boolean
language sql immutable as $$
  select case p_table when 'docs' then coalesce(p_key, '') ~ '^(live|devices|settings|trash)/'
                      when 'shares' then coalesce(p_key, '') like 'room-%' else false end;
$$;

-- docs, shares and assignments: count the size of each row for its owner.
-- argument 'grow': a full account cannot add or enlarge a row; 'insert': it cannot add one (changes stay allowed)
create or replace function public.usage_rows() returns trigger
language plpgsql security definer set search_path = public as $$
declare o bigint := 0; n bigint := 0; q bigint; k text;
begin
  if tg_op <> 'INSERT' then o := octet_length(old::text); end if;
  if tg_op <> 'DELETE' then n := octet_length(new::text); end if;
  if tg_op = 'DELETE' then perform public.usage_add(old.owner, -o, 0, 0); return null; end if;
  if tg_op = 'UPDATE' and old.owner is distinct from new.owner then perform public.usage_add(old.owner, -o, 0, 0); o := 0; end if;
  perform public.usage_add(new.owner, n - o, 0, 0);
  if (tg_argv[0] = 'grow' and n > o) or (tg_argv[0] = 'insert' and tg_op = 'INSERT') then
    k := coalesce(to_jsonb(new)->>'path', to_jsonb(new)->>'id');
    if not public.usage_free(tg_table_name, k) then
      q := public.quota_of(new.owner);
      if q is not null and public.usage_of(new.owner) > q then
        raise exception 'BURIN_QUOTA: this account has used all of its space' using errcode = 'P0001', hint = 'quota';
      end if;
    end if;
  end if;
  return null;
end $$;

drop trigger if exists burin_usage on public.docs;
create trigger burin_usage after insert or update or delete on public.docs for each row execute function public.usage_rows('grow');
drop trigger if exists burin_usage on public.shares;
create trigger burin_usage after insert or update or delete on public.shares for each row execute function public.usage_rows('grow');
drop trigger if exists burin_usage on public.assignments;
create trigger burin_usage after insert or update or delete on public.assignments for each row execute function public.usage_rows('insert');

-- hand-ins count for the teacher who owns the assignment
create or replace function public.usage_subs() returns trigger
language plpgsql security definer set search_path = public as $$
declare who uuid;
begin
  select a.owner into who from public.assignments a where a.id = coalesce(new.assignment, old.assignment);
  if who is not null then
    perform public.usage_add(who, 0, 0, coalesce(octet_length(new::text), 0) - coalesce(octet_length(old::text), 0));
  end if;
  return null;
end $$;
drop trigger if exists burin_usage on public.submissions;
create trigger burin_usage after insert or update or delete on public.submissions for each row execute function public.usage_subs();

-- deleting an assignment removes its hand-ins with it (the assignment is already gone when they go)
create or replace function public.usage_assign_gone() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.usage_add(old.owner, 0, 0, -coalesce((select sum(octet_length(s::text)) from public.submissions s where s.assignment = old.id), 0));
  return old;
end $$;
drop trigger if exists burin_usage_gone on public.assignments;
create trigger burin_usage_gone before delete on public.assignments for each row execute function public.usage_assign_gone();

-- files: the size the storage service records; 'burin' counts for the account in the first folder,
-- 'burin-sub' for the teacher who owns the assignment in the first folder
create or replace function public.file_size(p_meta jsonb) returns bigint
language sql immutable as $$
  select case when coalesce(p_meta->>'size', '') ~ '^[0-9]{1,15}$' then (p_meta->>'size')::bigint else 0 end;
$$;
create or replace function public.file_owner(p_bucket text, p_name text) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare f text := (storage.foldername(p_name))[1]; who uuid;
begin
  if p_bucket = 'burin' then
    if f ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then return f::uuid; end if;
    return null;
  elsif p_bucket = 'burin-sub' then
    select a.owner into who from public.assignments a where a.id = f;
    return who;
  end if;
  return null;
end $$;
create or replace function public.usage_files() returns trigger
language plpgsql security definer set search_path = public as $$
declare who uuid; d bigint;
begin
  if tg_op <> 'INSERT' and old.bucket_id in ('burin', 'burin-sub') then
    who := public.file_owner(old.bucket_id, old.name); d := -public.file_size(old.metadata);
    if old.bucket_id = 'burin' then perform public.usage_add(who, 0, d, 0); else perform public.usage_add(who, 0, 0, d); end if;
  end if;
  if tg_op <> 'DELETE' and new.bucket_id in ('burin', 'burin-sub') then
    who := public.file_owner(new.bucket_id, new.name); d := public.file_size(new.metadata);
    if new.bucket_id = 'burin' then perform public.usage_add(who, 0, d, 0); else perform public.usage_add(who, 0, 0, d); end if;
  end if;
  return null;
end $$;
drop trigger if exists burin_usage on storage.objects;
create trigger burin_usage after insert or update or delete on storage.objects for each row execute function public.usage_files();

-- a full account cannot add files (one file can still finish when it was started just under the limit)
drop policy if exists "burin files: add own" on storage.objects;
drop policy if exists "burin files: change own" on storage.objects;
create policy "burin files: add own" on storage.objects for insert to authenticated
  with check (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text and public.quota_ok_mine());
create policy "burin files: change own" on storage.objects for update to authenticated
  using (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text and public.quota_ok_mine());

-- 6) homework without an account: limits per hand-in and per assignment, and the teacher's space
create or replace function public.hw_sub_ok(p_aid text, p_data jsonb) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare who uuid;
begin
  select a.owner into who from public.assignments a where a.id = p_aid;
  if who is null or not public.quota_room(who) then return false; end if;
  if who = auth.uid() then return true; end if;
  if octet_length(coalesce(p_data, '{}'::jsonb)::text) > public.burin_num('hw_sub_bytes', 262144) then return false; end if;
  if (select count(*) from public.submissions s where s.assignment = p_aid) >= public.burin_num('hw_max_subs', 2000) then return false; end if;
  return true;
end $$;
drop policy if exists "submissions: hand in on time" on public.submissions;
drop policy if exists "submissions: hand in on time, within limits" on public.submissions;
create policy "submissions: hand in on time, within limits" on public.submissions for insert to anon, authenticated
  with check (public.hw_submit_ok(assignment, data, created_at) and public.hw_sub_ok(assignment, data));

create or replace function public.like_prefix(p text) returns text
language sql immutable as $$ select replace(replace(replace(p, '\', '\\'), '%', '\%'), '_', '\_') || '%' $$;
-- a file handed in goes to <assignment>/<hand-in>/<file>; the teacher may add any file to its own assignment
create or replace function public.hw_file_ok(p_name text) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare f text[] := storage.foldername(p_name); who uuid;
begin
  select a.owner into who from public.assignments a where a.id = f[1];
  if who is null or not public.quota_room(who) then return false; end if;
  if who = auth.uid() then return true; end if;
  if coalesce(array_length(f, 1), 0) < 2 or not public.hw_accepts_any(f[1]) then return false; end if;
  if (select count(*) from storage.objects o where o.bucket_id = 'burin-sub' and o.name like public.like_prefix(f[1] || '/'))
     >= public.burin_num('hw_max_files', 3000) then return false; end if;
  if (select count(*) from storage.objects o where o.bucket_id = 'burin-sub' and o.name like public.like_prefix(f[1] || '/' || f[2] || '/'))
     >= public.burin_num('hw_sub_files', 30) then return false; end if;
  return true;
end $$;
drop policy if exists "homework files: hand in" on storage.objects;
create policy "homework files: hand in" on storage.objects for insert to anon, authenticated
  with check (bucket_id = 'burin-sub' and public.hw_file_ok(name));

-- 7) live channels (Realtime Authorization, used by channels the app joins as private)
do $$ begin
  if to_regclass('realtime.messages') is not null then
    drop policy if exists "burin: own account channels, receive" on realtime.messages;
    drop policy if exists "burin: own account channels, send" on realtime.messages;
    drop policy if exists "burin: class rooms, receive" on realtime.messages;
    drop policy if exists "burin: class rooms, send" on realtime.messages;
    create policy "burin: own account channels, receive" on realtime.messages for select to authenticated
      using (realtime.topic() in ('room-' || auth.uid()::text, 'docs-' || auth.uid()::text));
    create policy "burin: own account channels, send" on realtime.messages for insert to authenticated
      with check (realtime.topic() in ('room-' || auth.uid()::text, 'docs-' || auth.uid()::text));
    create policy "burin: class rooms, receive" on realtime.messages for select to anon, authenticated
      using (realtime.topic() like 'class-%');
    create policy "burin: class rooms, send" on realtime.messages for insert to anon, authenticated
      with check (realtime.topic() like 'class-%');
  end if;
end $$;

-- 8) sign-up by invitation (burin_settings 'signup' = 'invite'); the project owner adds addresses to invites
create table if not exists public.invites (
  email text primary key,
  note text,
  created_at timestamptz not null default now()
);
alter table public.invites enable row level security;
create or replace function public.signup_gate() returns trigger
language plpgsql security definer set search_path = public as $$
declare mode text := coalesce(public.burin_setting('signup'), 'open');
begin
  if mode = 'closed' or (mode = 'invite' and not exists (select 1 from public.invites i where lower(i.email) = lower(new.email))) then
    raise exception 'BURIN_SIGNUP: sign-up is by invitation only' using errcode = 'P0001', hint = 'invite';
  end if;
  return new;
end $$;
drop trigger if exists burin_signup_gate on auth.users;
create trigger burin_signup_gate before insert on auth.users for each row execute function public.signup_gate();

-- 9) delete my account: notebooks, pages, settings, lectures, assignments, hand-ins and the counts go with it.
--    The app removes the files first through the storage service (the database cannot); while any are left
--    the account is kept and the answer says so.
create or replace function public.delete_my_account() returns text
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then return 'signin'; end if;
  if exists (select 1 from storage.objects o where o.bucket_id = 'burin' and (storage.foldername(o.name))[1] = me::text)
     or exists (select 1 from storage.objects o join public.assignments a on a.id = (storage.foldername(o.name))[1]
                where o.bucket_id = 'burin-sub' and a.owner = me) then
    return 'files';
  end if;
  delete from auth.users where id = me;
  return 'deleted';
end $$;

-- 10) count again what every account uses now (fixes any drift, and fills the counts on a version 1 database)
insert into public.account_usage as u (owner, docs_bytes, file_bytes, hw_bytes, updated_at)
select z.owner, sum(z.d), sum(z.f), sum(z.h), now() from (
  select owner, octet_length(x::text)::bigint d, 0::bigint f, 0::bigint h from public.docs x
  union all select owner, octet_length(x::text), 0, 0 from public.shares x
  union all select owner, octet_length(x::text), 0, 0 from public.assignments x
  union all select a.owner, 0, 0, octet_length(s::text) from public.submissions s join public.assignments a on a.id = s.assignment
  union all select public.file_owner(o.bucket_id, o.name), 0, public.file_size(o.metadata), 0 from storage.objects o where o.bucket_id = 'burin'
  union all select a.owner, 0, 0, public.file_size(o.metadata) from storage.objects o join public.assignments a on a.id = (storage.foldername(o.name))[1] where o.bucket_id = 'burin-sub'
  union all select id, 0, 0, 0 from auth.users
) z where z.owner is not null and exists (select 1 from auth.users w where w.id = z.owner)
group by z.owner
on conflict (owner) do update set docs_bytes = excluded.docs_bytes, file_bytes = excluded.file_bytes, hw_bytes = excluded.hw_bytes, updated_at = now();

-- 11) who may do what. Supabase gives new tables and functions to everyone by default, so take it all back
--     and give only what the app needs. Rows are still guarded by the row rules above.
revoke all on table public.docs, public.shares, public.assignments, public.submissions,
  public.burin_settings, public.account_limits, public.account_usage, public.invites from anon, authenticated;
grant select, insert, update, delete on public.docs, public.shares, public.assignments, public.submissions to authenticated;
grant insert on public.submissions to anon;
grant select on public.account_limits, public.account_usage to authenticated;

revoke all on function public.burin_setting(text), public.burin_num(text, bigint), public.quota_of(uuid), public.usage_of(uuid),
  public.quota_room(uuid), public.usage_add(uuid, bigint, bigint, bigint), public.usage_free(text, text), public.usage_rows(),
  public.usage_subs(), public.usage_assign_gone(), public.file_size(jsonb), public.file_owner(text, text), public.usage_files(),
  public.like_prefix(text), public.signup_gate() from public, anon, authenticated;
revoke all on function public.burin_version(), public.share_get(text), public.room_key(text), public.room_claim(text, jsonb),
  public.hw_get(text), public.hw_class(text), public.hw_mine(text, text, text[]), public.hw_accepts_any(text),
  public.hw_submit_ok(text, jsonb, timestamptz), public.hw_is_owner(text), public.hw_sub_ok(text, jsonb), public.hw_file_ok(text),
  public.quota_ok_mine(), public.my_usage(), public.delete_my_account() from public, anon, authenticated;
-- learners without an account: open a lecture, a room key or homework by its code, and hand homework in
grant execute on function public.burin_version(), public.share_get(text), public.room_key(text),
  public.hw_get(text), public.hw_class(text), public.hw_mine(text, text, text[]), public.hw_accepts_any(text),
  public.hw_submit_ok(text, jsonb, timestamptz), public.hw_is_owner(text), public.hw_sub_ok(text, jsonb), public.hw_file_ok(text)
  to anon, authenticated;
-- signed in
grant execute on function public.room_claim(text, jsonb), public.quota_ok_mine(), public.my_usage(), public.delete_my_account() to authenticated;

-- ======== 003_marks.sql ========

-- 003_marks.sql: a learner cannot mark its own answer (found while doing task 2.9, 23 Nov 2026)
-- Builds on 001_base.sql (works on version 1 and version 2). Safe to run again; changes one function, no table, no row.
--
-- The rule that takes a hand-in refused the teacher's marks manual, manualWork and ai, but not manualAns, the teacher's
-- "the answer is right or wrong" for a question that shows the working. A learner who sent its own hand-in straight to
-- the cloud (not through the app) could mark its own answers right. This adds manualAns to the refused marks.
-- The app never sends manualAns from a learner, so nothing a learner does in the app changes.
-- This file alone may also run on a version 1 project (it does not need 002).

create or replace function public.hw_submit_ok(p_aid text, p_data jsonb, p_at timestamptz)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.assignments a where a.id = p_aid and (
    a.owner = auth.uid()
    or (a.open
      and p_at between now() - interval '5 minutes' and now() + interval '5 minutes'
      and not (coalesce(p_data, '{}'::jsonb) ?| array['manual', 'manualWork', 'manualAns', 'ai'])
      and coalesce(p_data->>'by', '') <> 'teacher'
      and (a.due is null or now() <= a.due
        or now() <= nullif(a.data->'ext'->>'all', '')::timestamptz
        or (p_data->'stu' ? 'sid' and now() <= nullif(a.data->'ext'->'stu'->>left(encode(sha256(convert_to(coalesce(a.data->>'clsId', '') || '|id|' || lower(p_data->'stu'->>'sid'), 'UTF8')), 'hex'), 18), '')::timestamptz)))));
$$;

-- ======== 004_show.sql ========

-- 004_show.sql: homework the teacher set to show later stays closed in the database too (owner chose 24 Nov 2026, task 1.5)
-- Builds on 002_central.sql (hw_get and hw_class without the teacher's account id) and 003_marks.sql (hw_submit_ok).
-- Safe to run again; changes functions only, no table and no row.
--
-- The app (switch hwshow) keeps data.show on an assignment: a time (ISO) or 'end' (after the teacher closes the live room,
-- when the app writes the time it closed). Until then the app hides the work, but the database still handed it out whole
-- and took hand-ins. Now, for anyone but the teacher who owns it, until data.show has passed:
--   hw_get and hw_class give the row with only data.show, data.clsId and data.kind (title, due and open stay), so the app
--   still says when it opens and can ask again then, and the questions are not out early;
--   hw_submit_ok and hw_accepts_any refuse, so no hand-in and no file is taken before it opens.
-- data.show that is missing, empty or not a time means shown, as before (old assignments are not affected).

create or replace function public.hw_shown(p_data jsonb, p_owner uuid) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare v text := coalesce(p_data->>'show', '');
begin
  if p_owner is not null and p_owner = auth.uid() then return true; end if;
  if v = '' then return true; end if;
  if v = 'end' then return false; end if;
  begin
    return v::timestamptz <= now();
  exception when others then
    return true;
  end;
end $$;

-- the row a learner may see: whole when shown, otherwise only when it opens
create or replace function public.hw_get(p_id text)
returns setof public.assignments language sql stable security definer set search_path = public as $$
  select (jsonb_populate_record(null::public.assignments,
    case when public.hw_shown(a.data, a.owner) then to_jsonb(a) - 'owner'
    else (to_jsonb(a) - 'owner') || jsonb_build_object('data', jsonb_strip_nulls(jsonb_build_object(
      'show', a.data->'show', 'clsId', a.data->'clsId', 'kind', a.data->'kind'))) end)).*
  from public.assignments a where a.id = p_id;
$$;
create or replace function public.hw_class(p_cls text)
returns setof public.assignments language sql stable security definer set search_path = public as $$
  select (jsonb_populate_record(null::public.assignments,
    case when public.hw_shown(a.data, a.owner) then to_jsonb(a) - 'owner'
    else (to_jsonb(a) - 'owner') || jsonb_build_object('data', jsonb_strip_nulls(jsonb_build_object(
      'show', a.data->'show', 'clsId', a.data->'clsId', 'kind', a.data->'kind'))) end)).*
  from public.assignments a
  where p_cls is not null and length(p_cls) >= 6 and a.data->>'clsId' = p_cls order by a.created_at limit 300;
$$;

-- 003_marks.sql's rule, and not before the work is shown
create or replace function public.hw_submit_ok(p_aid text, p_data jsonb, p_at timestamptz)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.assignments a where a.id = p_aid and (
    a.owner = auth.uid()
    or (a.open
      and public.hw_shown(a.data, a.owner)
      and p_at between now() - interval '5 minutes' and now() + interval '5 minutes'
      and not (coalesce(p_data, '{}'::jsonb) ?| array['manual', 'manualWork', 'manualAns', 'ai'])
      and coalesce(p_data->>'by', '') <> 'teacher'
      and (a.due is null or now() <= a.due
        or now() <= nullif(a.data->'ext'->>'all', '')::timestamptz
        or (p_data->'stu' ? 'sid' and now() <= nullif(a.data->'ext'->'stu'->>left(encode(sha256(convert_to(coalesce(a.data->>'clsId', '') || '|id|' || lower(p_data->'stu'->>'sid'), 'UTF8')), 'hex'), 18), '')::timestamptz)))));
$$;
-- files of a hand-in: as before, and not before the work is shown
create or replace function public.hw_accepts_any(aid text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.assignments a where a.id = aid and a.open and public.hw_shown(a.data, a.owner) and (
    a.due is null or now() <= a.due
    or now() <= nullif(a.data->'ext'->>'all', '')::timestamptz
    or exists (select 1 from jsonb_each_text(coalesce(a.data->'ext'->'stu', '{}'::jsonb)) e where now() <= nullif(e.value, '')::timestamptz)));
$$;

revoke all on function public.hw_shown(jsonb, uuid) from public, anon, authenticated;
revoke all on function public.hw_get(text), public.hw_class(text), public.hw_submit_ok(text, jsonb, timestamptz),
  public.hw_accepts_any(text) from public, anon, authenticated;
grant execute on function public.hw_get(text), public.hw_class(text), public.hw_submit_ok(text, jsonb, timestamptz),
  public.hw_accepts_any(text) to anon, authenticated;

-- ======== 005_plans.sql ========

-- Do not run this file alone on a database that already ran sql/setup.sql: later files replace plan_of and the plan check
-- (011 adds the learner plan) and this file would undo them. Run the whole sql/setup.sql again instead.
-- 005_plans.sql: the plan of each account and when it ends (task 4.1)
-- Builds on 002_central.sql (account_limits). Safe to run again; adds columns and functions, never drops or deletes.
--
-- Plans: 'free' (เริ่มต้น), 'presenter' (ผู้นำเสนอ), 'creator' (ผู้สร้างสื่อ). A higher plan has everything of a lower one.
-- The plan is kept on account_limits next to the space of the account:
--   plan        'presenter' or 'creator'; empty: the default in burin_settings ('plan_default'), else 'free'
--   plan_until  when it ends; empty: no end (a lifetime purchase, or given by the owner of the project)
--   plan_source where it came from: 'apple', 'google', 'trial', 'grant' (given by hand) ...
--   plan_ref    the purchase it came from (the original transaction of the store), for task 4.4
-- People can read their own row (002) but never write it: only the owner of the project (SQL Editor, Table Editor)
-- and the server function that checks store receipts (task 4.4, service role) change it.
-- A plan that has ended counts as 'free'; nothing is deleted and everything stays readable and exportable.
--
-- my_plan() tells the signed-in account its plan now. The app opens or closes what runs on the device by it (switch
-- "plans"); what costs the server (space, devices, rooms, open work, listeners) is checked by the database in task 4.2.
--
-- Give someone a plan by hand, for example a year of presenter:
--   insert into public.account_limits (owner, plan, plan_until, plan_source)
--   select id, 'presenter', now() + interval '1 year', 'grant' from auth.users where email = 'someone@example.com'
--   on conflict (owner) do update set plan = excluded.plan, plan_until = excluded.plan_until, plan_source = excluded.plan_source;

alter table public.account_limits add column if not exists plan text;
alter table public.account_limits add column if not exists plan_until timestamptz;
alter table public.account_limits add column if not exists plan_source text;
alter table public.account_limits add column if not exists plan_ref text;
alter table public.account_limits drop constraint if exists account_limits_plan_check;
alter table public.account_limits add constraint account_limits_plan_check check (plan is null or plan in ('free', 'presenter', 'creator'));
comment on column public.account_limits.plan is 'free, presenter or creator; empty: the default in burin_settings (plan_default), else free';
comment on column public.account_limits.plan_until is 'when the plan ends; empty: no end. After it ends the account is free';
comment on column public.account_limits.plan_source is 'where the plan came from: apple, google, trial, grant';
comment on column public.account_limits.plan_ref is 'the purchase the plan came from (original transaction id of the store)';

insert into public.burin_settings (key, value, note) values
  ('plan_default', null, 'the plan of an account that has none of its own: free, presenter or creator; empty means free')
on conflict (key) do nothing;

-- the plan an account has now (ended or unknown: free)
create or replace function public.plan_of(p_owner uuid) returns text
language sql stable security definer set search_path = public as $$
  select case
    when l.owner is not null and l.plan in ('presenter', 'creator') and (l.plan_until is null or l.plan_until > now()) then l.plan
    when coalesce(l.plan, '') = '' and public.burin_setting('plan_default') in ('presenter', 'creator') then public.burin_setting('plan_default')
    else 'free' end
  from (select 1) one left join public.account_limits l on l.owner = p_owner;
$$;

-- the plan of the signed-in account: plan now, the plan bought (also when it has ended), when it ends, where it came
-- from, and the time of the server (so a device with a wrong clock still knows whether it has ended)
create or replace function public.my_plan()
returns table (plan text, paid text, until timestamptz, source text, server_now timestamptz)
language sql stable security definer set search_path = public as $$
  select public.plan_of(m.me), coalesce(nullif(l.plan, ''), public.burin_setting('plan_default'), 'free'), l.plan_until, l.plan_source, now()
  from (select auth.uid() as me) m left join public.account_limits l on l.owner = m.me where m.me is not null;
$$;

revoke all on function public.plan_of(uuid) from public, anon, authenticated;
revoke all on function public.my_plan() from public, anon, authenticated;
grant execute on function public.my_plan() to authenticated;

-- ======== 006_limits.sql ========

-- 006_limits.sql: what a plan allows of what costs the server, checked by the database (task 4.2, part 1)
-- Builds on 002_central.sql and 005_plans.sql. Safe to run again; adds a table, settings, functions and rules,
-- replaces rules under their old names, never drops a table or deletes a row of people's work.
--
-- Every limit here is a setting in burin_settings. Empty means no limit, and that is how this file leaves them,
-- so running it changes nothing for anybody until the owner of the project fills them in (central cloud, task 4.2):
--   quota_bytes        space of a free account (002). A paid plan gets quota_presenter or quota_creator, never less
--   quota_presenter    space of a presenter account in bytes (5 GB); used only when quota_bytes has a limit
--   quota_creator      space of a creator account in bytes (20 GB)
--   devices_max        devices (sign-ins) one account uses at once, every plan (3)
--   devices_idle_days  a device not used for this many days stops counting and is signed out (60; empty: never)
--   rooms_free         classes (gradebook rooms, docs classes/...) a free account keeps (2); rooms_presenter, rooms_creator too
--   open_free          assignments a free account has taking work at once (10); open_presenter, open_creator too
-- A row of account_limits with quota_bytes still wins over all of them for that account (002).
--
-- Devices: a device is a sign-in, the session_id in the token Supabase gives it. Windows of one browser share it,
-- so the audience screen in a second window or the installed app does not count. A room screen (#show) is not
-- signed in. A device that only shows (a TV in present mode) says so (device_hello screen = true): it does not
-- count, may read and follow the live room, but may not write. The first devices_max devices, by when they signed
-- in, have a seat; a newer one waits until one is removed (device_remove signs that device out at once; its
-- notebooks on the device are not touched). A waiting device cannot read or write anything of the account.
-- Limits of a plan that ended (or was never bought) are those of free; nothing already there is deleted: a class
-- or an open assignment above the limit stays and can still be changed, only adding one more is refused.

insert into public.burin_settings (key, value, note) values
  ('quota_presenter', '5368709120', 'space of a presenter account in bytes (5 GB); used only when quota_bytes has a limit, never less than it'),
  ('quota_creator', '21474836480', 'space of a creator account in bytes (20 GB); used only when quota_bytes has a limit, never less than it'),
  ('devices_max', null, 'devices (sign-ins) one account may use at once; empty: no limit (central cloud: 3)'),
  ('devices_idle_days', '60', 'a device not used for this many days stops counting and is signed out when another device of the account opens the app; empty: never'),
  ('rooms_free', null, 'classes a free account may keep; empty: no limit (central cloud: 2). rooms_presenter and rooms_creator work the same'),
  ('open_free', null, 'assignments a free account may have taking work at once; empty: no limit (central cloud: 10). open_presenter and open_creator work the same')
on conflict (key) do nothing;

-- a limit of the plan the account has now: <what>_<plan> in burin_settings, empty: no limit
create or replace function public.plan_limit(p_owner uuid, p_what text) returns bigint
language sql stable security definer set search_path = public as $$
  select case when public.burin_setting(p_what || '_' || public.plan_of(p_owner)) ~ '^[0-9]{1,15}$'
              then public.burin_setting(p_what || '_' || public.plan_of(p_owner))::bigint end;
$$;

-- 1) space by plan (replaces 002's quota_of: a row of its own first, then the plan, then the default)
create or replace function public.quota_of(p_owner uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select case when l.owner is not null and l.quota_bytes is not null then (case when l.quota_bytes < 0 then null else l.quota_bytes end)
              when public.burin_setting('quota_bytes') ~ '^[0-9]{1,18}$' then
                greatest(public.burin_setting('quota_bytes')::bigint,
                  case p.plan when 'presenter' then public.burin_num('quota_presenter', 0) when 'creator' then public.burin_num('quota_creator', 0) else 0 end)
         end
  from (select 1) one left join public.account_limits l on l.owner = p_owner cross join (select public.plan_of(p_owner) as plan) p;
$$;

-- 2) devices
create table if not exists public.account_devices (
  session uuid primary key,
  owner uuid not null references auth.users (id) on delete cascade,
  name text,
  kind text,
  screen boolean not null default false,
  seen_at timestamptz not null default now()
);
comment on table public.account_devices is 'what each sign-in of an account calls itself (device_hello); the sign-ins themselves are auth.sessions';
create index if not exists account_devices_owner on public.account_devices (owner);
alter table public.account_devices enable row level security;

create or replace function public.ts_or_null(p text) returns timestamptz
language plpgsql immutable as $$
begin return nullif(p, '')::timestamptz; exception when others then return null; end $$;

-- the session of the request (empty: a token without one, or not signed in)
create or replace function public.my_session() returns uuid
language plpgsql stable as $$
begin return nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'session_id', '')::uuid;
exception when others then return null; end $$;

-- every sign-in of an account that has not ended: when it began, when it was last used, whether it only shows,
-- whether it is idle, and whether it has a seat. p_me is the session asking (it is in use, so never idle).
-- Optional columns of auth.sessions are read through to_jsonb, so a project on an older Supabase still works.
create or replace function public.device_seats(p_owner uuid, p_me uuid)
returns table (session uuid, made timestamptz, active timestamptz, agent text, screen boolean, idle boolean, seat boolean)
language sql stable security definer set search_path = public as $$
  with s as (
    select x.id, x.created_at as made,
      greatest(x.created_at, x.updated_at, public.ts_or_null(to_jsonb(x) ->> 'refreshed_at'),
        (select max(greatest(r.created_at, r.updated_at)) from auth.refresh_tokens r where r.session_id = x.id)) as active,
      to_jsonb(x) ->> 'user_agent' as agent
    from auth.sessions x
    where x.user_id = p_owner and (public.ts_or_null(to_jsonb(x) ->> 'not_after') is null or public.ts_or_null(to_jsonb(x) ->> 'not_after') > now())
  ), k as (
    select s.*, coalesce(d.screen, false) as screen,
      coalesce(s.id is distinct from p_me and public.burin_num('devices_idle_days', 0) > 0
        and s.active < now() - make_interval(days => public.burin_num('devices_idle_days', 0)::int), false) as idle
    from s left join public.account_devices d on d.session = s.id and d.owner = p_owner
  )
  select k.id, k.made, k.active, k.agent, k.screen, k.idle,
    not k.screen and not k.idle and public.burin_num('devices_max', 0) > 0
      and row_number() over (partition by (not k.screen and not k.idle) order by k.made, k.id) <= public.burin_num('devices_max', 0)
  from k;
$$;

-- may this request touch the account's data (p_write: add or change). No limit set, not signed in, or a token
-- without a session: yes, as before. Otherwise the session must have a seat; a screen may only read.
create or replace function public.device_ok(p_write boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); sid uuid;
begin
  if public.burin_num('devices_max', 0) <= 0 or me is null then return true; end if;
  sid := public.my_session();
  if sid is null then return true; end if;
  return exists (select 1 from public.device_seats(me, sid) d where d.session = sid and (d.seat or (d.screen and not p_write)));
end $$;

-- a device says what it is when the app opens (and again when that changes). Signs out devices of the account that
-- have been idle too long, forgets names of sign-ins that ended, and answers where this device stands:
-- state 'off' (no limit), 'ok' (has a seat), 'screen' (shows only), 'full' (waits), 'signin'; max, used (seats taken)
create or replace function public.device_hello(p_name text, p_kind text, p_screen boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); sid uuid := public.my_session(); mx bigint := public.burin_num('devices_max', 0); st text; used bigint;
begin
  if me is null then return jsonb_build_object('state', 'signin'); end if;
  if sid is not null and exists (select 1 from auth.sessions x where x.id = sid and x.user_id = me) then
    if mx > 0 then
      begin
        delete from auth.sessions x where x.user_id = me and x.id <> sid and x.id in (select d.session from public.device_seats(me, sid) d where d.idle);
      exception when others then null; -- a project that does not let this file sign sessions out: idle ones just do not count
      end;
    end if;
    delete from public.account_devices d where d.owner = me and d.session <> sid and not exists (select 1 from auth.sessions x where x.id = d.session);
    insert into public.account_devices as d (session, owner, name, kind, screen, seen_at)
    values (sid, me, left(coalesce(p_name, ''), 40), left(coalesce(p_kind, ''), 40), coalesce(p_screen, false), now())
    on conflict (session) do update set name = excluded.name, kind = excluded.kind, screen = excluded.screen, seen_at = now()
    where d.owner = me;
  end if;
  if mx <= 0 then return jsonb_build_object('state', 'off'); end if;
  select count(*) filter (where d.seat) into used from public.device_seats(me, sid) d;
  select case when sid is null then 'ok' when d.seat then 'ok' when d.screen then 'screen' else 'full' end into st
  from (select 1) one left join public.device_seats(me, sid) d on d.session = sid;
  return jsonb_build_object('state', st, 'max', mx, 'used', used);
end $$;

-- the devices of the signed-in account, this one first, then by seat and last use
create or replace function public.my_devices()
returns table (session uuid, name text, kind text, agent text, made timestamptz, active timestamptz, screen boolean, idle boolean, seat boolean, me boolean)
language sql stable security definer set search_path = public as $$
  select d.session, a.name, a.kind, d.agent, d.made, d.active, d.screen, d.idle, d.seat, d.session = public.my_session()
  from public.device_seats(auth.uid(), public.my_session()) d left join public.account_devices a on a.session = d.session
  where auth.uid() is not null
  order by (d.session = public.my_session()) desc nulls last, d.seat desc, d.active desc;
$$;

-- sign one device of this account out at once ('ok'; 'none': no such device; 'signin'). Also from a device that waits.
create or replace function public.device_remove(p_session uuid) returns text
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); n int;
begin
  if me is null then return 'signin'; end if;
  delete from auth.sessions x where x.id = p_session and x.user_id = me;
  get diagnostics n = row_count;
  delete from public.account_devices d where d.session = p_session and d.owner = me;
  return case when n > 0 then 'ok' else 'none' end;
end $$;

-- the rules of 001 and 002 again, each with the device check (same names, so running again replaces them)
drop policy if exists "docs: own rows" on public.docs;
create policy "docs: own rows" on public.docs for all to authenticated
  using (owner = auth.uid() and (select public.device_ok(false)))
  with check (owner = auth.uid() and (select public.device_ok(true)));
drop policy if exists "shares: owner writes" on public.shares;
create policy "shares: owner writes" on public.shares for all to authenticated
  using (owner = auth.uid() and (select public.device_ok(false)))
  with check (owner = auth.uid() and (select public.device_ok(true)));
drop policy if exists "assignments: owner writes" on public.assignments;
create policy "assignments: owner writes" on public.assignments for all to authenticated
  using (owner = auth.uid() and (select public.device_ok(false)))
  with check (owner = auth.uid() and (select public.device_ok(true)));
drop policy if exists "submissions: teacher reads" on public.submissions;
drop policy if exists "submissions: teacher marks" on public.submissions;
drop policy if exists "submissions: teacher deletes" on public.submissions;
create policy "submissions: teacher reads" on public.submissions for select to authenticated
  using (exists (select 1 from public.assignments a where a.id = assignment and a.owner = auth.uid()) and (select public.device_ok(false)));
create policy "submissions: teacher marks" on public.submissions for update to authenticated
  using (exists (select 1 from public.assignments a where a.id = assignment and a.owner = auth.uid()) and (select public.device_ok(true)));
create policy "submissions: teacher deletes" on public.submissions for delete to authenticated
  using (exists (select 1 from public.assignments a where a.id = assignment and a.owner = auth.uid()) and (select public.device_ok(false)));

drop policy if exists "burin files: read own" on storage.objects;
drop policy if exists "burin files: add own" on storage.objects;
drop policy if exists "burin files: change own" on storage.objects;
drop policy if exists "burin files: delete own" on storage.objects;
create policy "burin files: read own" on storage.objects for select to authenticated
  using (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text and (select public.device_ok(false)));
create policy "burin files: add own" on storage.objects for insert to authenticated
  with check (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text and public.quota_ok_mine() and (select public.device_ok(true)));
create policy "burin files: change own" on storage.objects for update to authenticated
  using (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text and (select public.device_ok(true)))
  with check (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text and public.quota_ok_mine() and (select public.device_ok(true)));
create policy "burin files: delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'burin' and (storage.foldername(name))[1] = auth.uid()::text and (select public.device_ok(false)));
drop policy if exists "homework files: teacher reads" on storage.objects;
drop policy if exists "homework files: teacher deletes" on storage.objects;
create policy "homework files: teacher reads" on storage.objects for select to authenticated
  using (bucket_id = 'burin-sub' and exists (select 1 from public.assignments a where a.id = (storage.foldername(name))[1] and a.owner = auth.uid()) and (select public.device_ok(false)));
create policy "homework files: teacher deletes" on storage.objects for delete to authenticated
  using (bucket_id = 'burin-sub' and exists (select 1 from public.assignments a where a.id = (storage.foldername(name))[1] and a.owner = auth.uid()) and (select public.device_ok(false)));

do $$ begin
  if to_regclass('realtime.messages') is not null then
    drop policy if exists "burin: own account channels, receive" on realtime.messages;
    drop policy if exists "burin: own account channels, send" on realtime.messages;
    create policy "burin: own account channels, receive" on realtime.messages for select to authenticated
      using (realtime.topic() in ('room-' || auth.uid()::text, 'docs-' || auth.uid()::text) and (select public.device_ok(false)));
    create policy "burin: own account channels, send" on realtime.messages for insert to authenticated
      with check (realtime.topic() in ('room-' || auth.uid()::text, 'docs-' || auth.uid()::text) and (select public.device_ok(false)));
  end if;
end $$;

-- a waiting device cannot claim a room for live teaching ('device'); otherwise as in 002
create or replace function public.room_claim(p_code text, p_pub jsonb) returns text
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); who uuid;
begin
  if me is null then return 'signin'; end if;
  if not public.device_ok(true) then return 'device'; end if;
  if p_code is null or p_code !~ '^[A-Z2-9]{6}$' then return 'bad'; end if;
  if p_pub is null or jsonb_typeof(p_pub) <> 'object' or coalesce(p_pub->>'x', '') !~ '^[A-Za-z0-9_-]{20,100}$'
     or coalesce(p_pub->>'y', '') !~ '^[A-Za-z0-9_-]{20,100}$' then return 'bad'; end if;
  insert into public.shares as s (id, owner, title, data)
  values ('room-' || p_code, me, 'room ' || p_code, jsonb_build_object('kty', 'EC', 'crv', 'P-256', 'x', p_pub->>'x', 'y', p_pub->>'y'))
  on conflict (id) do update set data = excluded.data where s.owner = me
  returning s.owner into who;
  if who is null then return 'taken'; end if;
  return 'ok';
end $$;

-- 3) classes (rooms of the gradebook): a new one beyond the plan is refused; changing one that is there is not
create or replace function public.rooms_gate() returns trigger
language plpgsql security definer set search_path = public as $$
declare lim bigint;
begin
  if new.path !~ '^classes/[^/]+$' then return new; end if;
  if exists (select 1 from public.docs d where d.owner = new.owner and d.path = new.path) then return new; end if;
  lim := public.plan_limit(new.owner, 'rooms');
  if lim is not null and (select count(*) from public.docs d where d.owner = new.owner and d.path ~ '^classes/[^/]+$') >= lim then
    raise exception 'BURIN_PLAN: this plan keeps % classes', lim using errcode = 'P0001', hint = 'rooms';
  end if;
  return new;
end $$;
drop trigger if exists burin_rooms on public.docs;
create trigger burin_rooms before insert on public.docs for each row execute function public.rooms_gate();

-- 4) assignments taking work: open, and its due time (or a time given to the class or to one learner) not passed
create or replace function public.hw_taking(p_open boolean, p_due timestamptz, p_data jsonb) returns boolean
language plpgsql stable as $$
begin
  return coalesce(p_open, false) and coalesce(p_due is null or now() <= p_due
    or now() <= public.ts_or_null(p_data->'ext'->>'all')
    or exists (select 1 from jsonb_each_text(case when jsonb_typeof(p_data->'ext'->'stu') = 'object' then p_data->'ext'->'stu' else '{}'::jsonb end) e
               where now() <= public.ts_or_null(e.value)), false);
end $$;
-- a new assignment that takes work, or one that starts taking work again (opened, due time moved later), is refused
-- when the plan's number is reached; changing one that already takes work is not
create or replace function public.open_gate() returns trigger
language plpgsql security definer set search_path = public as $$
declare lim bigint;
begin
  if not public.hw_taking(new.open, new.due, new.data) then return new; end if;
  if tg_op = 'UPDATE' and public.hw_taking(old.open, old.due, old.data) then return new; end if;
  lim := public.plan_limit(new.owner, 'open');
  if lim is not null and (select count(*) from public.assignments a where a.owner = new.owner and a.id <> new.id and public.hw_taking(a.open, a.due, a.data)) >= lim then
    raise exception 'BURIN_PLAN: this plan takes work in % assignments at once', lim using errcode = 'P0001', hint = 'work';
  end if;
  return new;
end $$;
drop trigger if exists burin_open on public.assignments;
create trigger burin_open before insert or update on public.assignments for each row execute function public.open_gate();

-- what the signed-in account may still add: classes and assignments taking work now and their limits (empty: none)
create or replace function public.my_limits()
returns table (rooms bigint, rooms_max bigint, open_work bigint, open_max bigint, devices_max bigint)
language sql stable security definer set search_path = public as $$
  select (select count(*) from public.docs d where d.owner = m.me and d.path ~ '^classes/[^/]+$'), public.plan_limit(m.me, 'rooms'),
    (select count(*) from public.assignments a where a.owner = m.me and public.hw_taking(a.open, a.due, a.data)), public.plan_limit(m.me, 'open'),
    nullif(public.burin_num('devices_max', 0), 0)
  from (select auth.uid() as me) m where m.me is not null;
$$;

revoke all on table public.account_devices from anon, authenticated;
revoke all on function public.plan_limit(uuid, text), public.ts_or_null(text), public.my_session(), public.device_seats(uuid, uuid),
  public.rooms_gate(), public.hw_taking(boolean, timestamptz, jsonb), public.open_gate(),
  public.quota_of(uuid) from public, anon, authenticated;
-- device_ok is part of the rules above, so whoever is signed in runs it (it only answers for its own request)
revoke all on function public.device_ok(boolean), public.device_hello(text, text, boolean), public.my_devices(), public.device_remove(uuid),
  public.my_limits(), public.room_claim(text, jsonb) from public, anon, authenticated;
grant execute on function public.device_ok(boolean), public.device_hello(text, text, boolean), public.my_devices(), public.device_remove(uuid),
  public.my_limits(), public.room_claim(text, jsonb) to authenticated;

-- ======== 007_listeners.sql ========

-- 007_listeners.sql: listeners in a live room by the plan of its teacher (task 4.2, part 2)
-- Builds on 002_central.sql (room_claim), 005_plans.sql and 006_limits.sql (plan_limit). Safe to run again;
-- adds a table, a setting and functions, never drops a table or deletes a row of people's work.
--
-- A live room is the public channel class-<code>; learners join it without an account, so the channel itself cannot
-- count them. Before joining, the app asks room_seat(code, seat) with the random id of the device (the same on every
-- visit, so coming back does not take a second seat). The room belongs to the account that claimed the code
-- (room_claim, the shares row room-<code>); its plan sets listeners_<plan> in burin_settings (empty: no limit, and
-- that is how this file leaves them; central cloud: listeners_free 40). A seat lasts 3 minutes and the app renews it
-- every minute while in the room; leaving gives it back (room_leave). A room screen (#show) does not ask.
-- Limit of this way: someone who changes the app on their own device can still join the public channel without a
-- seat. A room without an owner (a version 1 room, or a code nobody claimed) has no limit.

insert into public.burin_settings (key, value, note) values
  ('listeners_free', null, 'learners at once in a live room of a free account; empty: no limit (central cloud: 40). listeners_presenter and listeners_creator work the same')
on conflict (key) do nothing;

create table if not exists public.room_seats (
  code text not null,
  seat text not null,
  at timestamptz not null default now(),
  primary key (code, seat)
);
comment on table public.room_seats is 'learners in a live room now (room_seat); a seat not renewed for 3 minutes is free again';
create index if not exists room_seats_at on public.room_seats (at);
alter table public.room_seats enable row level security;

-- a seat in room <code> for the device <seat>: state 'ok' (in; max and used when the room has a limit), 'full'
-- (max), or 'bad' (not a room code or seat id). A device that has a seat keeps it and renews it.
create or replace function public.room_seat(p_code text, p_seat text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare who uuid; lim bigint; used bigint;
begin
  if p_code is null or p_code !~ '^[A-Z2-9]{6}$' or p_seat is null or p_seat !~ '^[A-Za-z0-9_-]{4,64}$' then
    return jsonb_build_object('state', 'bad');
  end if;
  select s.owner into who from public.shares s where s.id = 'room-' || p_code;
  lim := case when who is null then null else public.plan_limit(who, 'listeners') end;
  if lim is null then return jsonb_build_object('state', 'ok'); end if;
  perform pg_advisory_xact_lock(hashtext('burin-room-' || p_code));
  delete from public.room_seats r where r.code = p_code and r.at < now() - interval '3 minutes';
  if random() < 0.02 then delete from public.room_seats r where r.at < now() - interval '1 day'; end if;
  update public.room_seats r set at = now() where r.code = p_code and r.seat = p_seat;
  if not found then
    select count(*) into used from public.room_seats r where r.code = p_code;
    if used >= lim then return jsonb_build_object('state', 'full', 'max', lim); end if;
    insert into public.room_seats (code, seat) values (p_code, p_seat) on conflict (code, seat) do update set at = now();
  end if;
  select count(*) into used from public.room_seats r where r.code = p_code;
  return jsonb_build_object('state', 'ok', 'max', lim, 'used', used);
end $$;

-- the device leaves the room: its seat is free at once
create or replace function public.room_leave(p_code text, p_seat text) returns void
language sql security definer set search_path = public as $$
  delete from public.room_seats r where r.code = p_code and r.seat = p_seat;
$$;

revoke all on table public.room_seats from anon, authenticated;
revoke all on function public.room_seat(text, text), public.room_leave(text, text) from public, anon, authenticated;
grant execute on function public.room_seat(text, text), public.room_leave(text, text) to anon, authenticated;

-- ======== 008_consent.sql ========

-- 008_consent.sql: a record of each agreement to the terms and the privacy policy that the account cannot change
-- (task 1.10). Builds on 002_central.sql. Safe to run again; adds a table, a function and a trigger on auth.users,
-- never drops a table or deletes a row of people's work.
--
-- The app sends the agreement with the sign-up and later with updateUser, as user_metadata.consent
-- { v, at, age, guardian, by }. user_metadata can be rewritten by the account itself, so it alone is no proof of what
-- was agreed and when. Every time that consent changes (a new account, or a new version agreed), the trigger below
-- copies it here with the time of the server. The account reads its own rows (my_consents); nobody can change or
-- remove a row through the API. Deleting the account removes its rows with it (the policy promises deletion).

create table if not exists public.consents (
  id bigserial primary key,
  owner uuid not null references auth.users (id) on delete cascade,
  at timestamptz not null default now(),
  v text not null default '' check (char_length(v) <= 20),
  age text not null default '' check (char_length(age) <= 10),
  guardian text not null default '' check (char_length(guardian) <= 80),
  by text not null default '' check (char_length(by) <= 10),
  told_at text not null default '' check (char_length(told_at) <= 40)
);
comment on table public.consents is 'each agreement to the terms and privacy policy, copied from user_metadata.consent with the server time (008_consent.sql); read with my_consents()';
create index if not exists consents_owner on public.consents (owner, at);
alter table public.consents enable row level security;
revoke all on public.consents from anon, authenticated;
revoke all on sequence public.consents_id_seq from anon, authenticated;
-- no policy: rows are written by the trigger and read by my_consents() only

create or replace function public.consent_keep() returns trigger
language plpgsql security definer set search_path = public as $$
declare c jsonb; o jsonb;
begin
  c := coalesce(new.raw_user_meta_data, '{}'::jsonb) -> 'consent';
  if c is null or jsonb_typeof(c) <> 'object' then return new; end if;
  if tg_op = 'UPDATE' then
    o := coalesce(old.raw_user_meta_data, '{}'::jsonb) -> 'consent';
    if o is not distinct from c then return new; end if;
  end if;
  insert into public.consents (owner, v, age, guardian, by, told_at)
  values (new.id, left(coalesce(c ->> 'v', ''), 20), left(coalesce(c ->> 'age', ''), 10),
          left(coalesce(c ->> 'guardian', ''), 80), left(coalesce(c ->> 'by', ''), 10), left(coalesce(c ->> 'at', ''), 40));
  return new;
end $$;
revoke all on function public.consent_keep() from public, anon, authenticated;

drop trigger if exists consent_keep on auth.users;
create trigger consent_keep after insert or update of raw_user_meta_data on auth.users
  for each row execute function public.consent_keep();

-- the agreements of the signed-in account, newest first
create or replace function public.my_consents()
returns table (at timestamptz, v text, age text, guardian text, by text)
language sql stable security definer set search_path = public as $$
  select c.at, c.v, c.age, c.guardian, c.by from public.consents c where c.owner = auth.uid() order by c.at desc, c.id desc
$$;
revoke all on function public.my_consents() from public, anon;
grant execute on function public.my_consents() to authenticated;

-- an account made before this file: the agreement it already sent is copied once, with the time it was run
insert into public.consents (owner, v, age, guardian, by, told_at)
select u.id, left(coalesce(u.raw_user_meta_data -> 'consent' ->> 'v', ''), 20), left(coalesce(u.raw_user_meta_data -> 'consent' ->> 'age', ''), 10),
       left(coalesce(u.raw_user_meta_data -> 'consent' ->> 'guardian', ''), 80), left(coalesce(u.raw_user_meta_data -> 'consent' ->> 'by', ''), 10),
       left(coalesce(u.raw_user_meta_data -> 'consent' ->> 'at', ''), 40)
from auth.users u
where jsonb_typeof(u.raw_user_meta_data -> 'consent') = 'object'
  and not exists (select 1 from public.consents c where c.owner = u.id);

-- ======== 009_purchases.sql ========

-- 009_purchases.sql: purchases in the app stores write the plan of the account (task 4.4)
-- Builds on 002_central.sql, 005_plans.sql and 006_limits.sql. Safe to run again; adds tables, columns and functions,
-- never drops a table or deletes a row of people's work.
--
-- Who writes: only the server function "store" (supabase/functions/store, with the service role). It asks Apple or
-- Google itself what was bought (never trusts what the device says), then calls store_record() below. The account reads
-- its own purchases (my_purchases) and its plan (my_plan of 005) but can write neither.
--
-- What each product gives is the table store_products (the owner of the project may change it in the Table Editor):
--   kind 'plan'  a subscription: the plan while it runs (presenter or creator)
--   kind 'life'  bought once (the first-edition offer): creator with no end, and quota bytes of its own (5 GB)
--   kind 'space' a yearly subscription only for those who bought once: more bytes while it runs; when it ends the
--                limit goes back to 5 GB, nothing is deleted, only writing more waits (002's quota rules)
-- store_apply() works the plan out again from every purchase of the account, so the order the store tells things in
-- does not matter, and a refund or an ended subscription takes the plan away by itself.
-- A plan given by hand (plan_source 'grant' or empty) is kept when it is better than what was bought.
-- A purchase belongs to the account that bought it (Apple appAccountToken, Google obfuscatedAccountId). Restoring it
-- on another account is refused (BURIN_OWNED); the owner of the project can move it by changing purchases.owner.

create table if not exists public.store_products (
  product text primary key,
  kind text not null check (kind in ('plan', 'life', 'space')),
  plan text check (plan is null or plan in ('presenter', 'creator')),
  bytes bigint,
  note text
);
comment on table public.store_products is 'what each product of App Store and Google Play gives (009_purchases.sql); the same product ids in both stores';
alter table public.store_products enable row level security;
drop policy if exists "store_products: anyone reads" on public.store_products;
create policy "store_products: anyone reads" on public.store_products for select to anon, authenticated using (true);
revoke all on public.store_products from anon, authenticated;
grant select on public.store_products to anon, authenticated;
insert into public.store_products (product, kind, plan, bytes, note) values
  ('com.burinwebapp.burin.presenter.month', 'plan', 'presenter', null, 'ผู้นำเสนอ รายเดือน 99 บาท'),
  ('com.burinwebapp.burin.presenter.year', 'plan', 'presenter', null, 'ผู้นำเสนอ รายปี 890 บาท'),
  ('com.burinwebapp.burin.creator.month', 'plan', 'creator', null, 'ผู้สร้างสื่อ รายเดือน 199 บาท ทดลอง 30 วัน'),
  ('com.burinwebapp.burin.creator.year', 'plan', 'creator', null, 'ผู้สร้างสื่อ รายปี 1,790 บาท ทดลอง 30 วัน'),
  ('com.burinwebapp.burin.lifetime', 'life', 'creator', 5368709120, 'ซื้อขาดรุ่นแรก 2,990 บาท ผู้สร้างสื่อ 5 GB'),
  ('com.burinwebapp.burin.space20.year', 'space', null, 21474836480, 'พื้นที่เพิ่ม 20 GB ต่อปี 490 บาท สำหรับผู้ที่ซื้อขาด')
on conflict (product) do nothing;

insert into public.burin_settings (key, value, note) values
  ('life_max', '500', 'how many may buy the first-edition offer (bought once); empty: no limit'),
  ('life_until', null, 'the last time the first-edition offer is shown (ISO time); empty: no end date')
on conflict (key) do nothing;

create table if not exists public.purchases (
  store text not null check (store in ('apple', 'google')),
  ref text not null check (char_length(ref) between 1 and 400),
  owner uuid not null references auth.users (id) on delete cascade,
  product text not null check (char_length(product) <= 200),
  until timestamptz,
  state text not null default 'active' check (state in ('active', 'grace', 'pending', 'expired', 'revoked', 'replaced')),
  trial boolean not null default false,
  env text not null default '' check (char_length(env) <= 20), -- 'production' or 'sandbox' (a test purchase: TestFlight, App Review, Play testers)
  first_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (store, ref)
);
comment on table public.purchases is 'each purchase in App Store or Google Play as the store last told the server function (009_purchases.sql). ref: Apple original transaction id, Google purchase token';
comment on column public.purchases.until is 'when it ends (the store''s expiry); empty: bought once, no end';
create index if not exists purchases_owner on public.purchases (owner);
alter table public.purchases enable row level security;
drop policy if exists "purchases: read own" on public.purchases;
create policy "purchases: read own" on public.purchases for select to authenticated using (owner = auth.uid());
-- read through my_purchases() only
revoke all on public.purchases from anon, authenticated;

-- who set the bytes of account_limits: 'store' (this file) is taken away again when nothing bought gives bytes
alter table public.account_limits add column if not exists quota_source text;
comment on column public.account_limits.quota_source is 'store: quota_bytes comes from a purchase (009_purchases.sql); empty: set by hand';

create or replace function public.plan_rank(p text) returns int
language sql immutable as $$ select case p when 'creator' then 2 when 'presenter' then 1 else 0 end $$;

-- a purchase that counts now
create or replace function public.purchase_live(p public.purchases) returns boolean
language sql stable as $$ select p.state in ('active', 'grace') and (p.until is null or p.until > now()) $$;

-- work the plan and the bytes of an account out again from all its purchases
create or replace function public.store_apply(p_owner uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  l public.account_limits%rowtype;
  life record; sub record; space_b bigint; had boolean;
  hand boolean; new_plan text; new_until timestamptz; new_src text; new_ref text;
begin
  select * into l from public.account_limits where owner = p_owner;
  had := found;
  select p.store, p.ref, p.until, s.plan, coalesce(s.bytes, 0) as bytes into life
    from public.purchases p join public.store_products s on s.product = p.product
    where p.owner = p_owner and s.kind = 'life' and public.purchase_live(p) order by p.first_at limit 1;
  select p.store, p.ref, p.until, s.plan into sub
    from public.purchases p join public.store_products s on s.product = p.product
    where p.owner = p_owner and s.kind = 'plan' and public.purchase_live(p)
    order by public.plan_rank(s.plan) desc, p.until desc nulls first limit 1;
  select coalesce(sum(s.bytes), 0) into space_b
    from public.purchases p join public.store_products s on s.product = p.product
    where p.owner = p_owner and s.kind = 'space' and public.purchase_live(p);

  if life.store is not null then
    -- until is empty when bought for real; a test purchase of the store (sandbox) is given a few days only
    new_plan := coalesce(life.plan, 'creator'); new_until := life.until; new_src := life.store; new_ref := life.ref;
  elsif sub.store is not null then
    new_plan := sub.plan; new_until := sub.until; new_src := sub.store; new_ref := sub.ref;
  end if;

  -- a plan given by hand that still runs and is at least as good stays
  hand := had and coalesce(l.plan_source, '') not in ('apple', 'google') and l.plan in ('presenter', 'creator')
    and (l.plan_until is null or l.plan_until > now());
  if hand and (new_plan is null or public.plan_rank(l.plan) > public.plan_rank(new_plan)
      or (public.plan_rank(l.plan) = public.plan_rank(new_plan) and (l.plan_until is null or (new_until is not null and l.plan_until >= new_until)))) then
    new_plan := null; new_src := null;
  elsif new_plan is null and had and l.plan_source in ('apple', 'google') and (l.plan_until is null or l.plan_until > now()) then
    -- what was bought no longer counts (refund, ended): the plan ends now, the row stays (005: ended counts as free)
    update public.account_limits set plan_until = now() where owner = p_owner;
  end if;

  if new_src is not null then
    insert into public.account_limits (owner, plan, plan_until, plan_source, plan_ref)
    values (p_owner, new_plan, new_until, new_src, new_ref)
    on conflict (owner) do update set plan = excluded.plan, plan_until = excluded.plan_until,
      plan_source = excluded.plan_source, plan_ref = excluded.plan_ref;
  end if;

  -- bytes: bought once gives its own limit, the yearly space adds to it; taken away when nothing gives bytes
  if life.store is not null and life.bytes > 0 then
    insert into public.account_limits (owner, quota_bytes, quota_source) values (p_owner, life.bytes + space_b, 'store')
    on conflict (owner) do update set quota_bytes = excluded.quota_bytes, quota_source = 'store'
      where public.account_limits.quota_source = 'store' or public.account_limits.quota_bytes is null;
  else
    update public.account_limits set quota_bytes = null, quota_source = null where owner = p_owner and quota_source = 'store';
  end if;
end $$;

-- what the server function writes after asking the store. p: { store, ref, owner, product, until, state, trial, env,
-- replaces }. Answers { ok } or { error: 'owned' } (the purchase belongs to another account) or { error: 'product' }
create or replace function public.store_record(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_store text := p ->> 'store'; v_ref text := p ->> 'ref'; v_owner uuid; v_prod text := p ->> 'product';
  cur public.purchases%rowtype; v_state text := coalesce(nullif(p ->> 'state', ''), 'active'); old_owner uuid;
begin
  if v_store not in ('apple', 'google') or coalesce(v_ref, '') = '' then return jsonb_build_object('error', 'bad'); end if;
  if not exists (select 1 from public.store_products where product = v_prod) then return jsonb_build_object('error', 'product'); end if;
  select * into cur from public.purchases where store = v_store and ref = v_ref;
  v_owner := coalesce(cur.owner, nullif(p ->> 'owner', '')::uuid);
  if v_owner is null then return jsonb_build_object('error', 'owner'); end if;
  if cur.owner is not null and nullif(p ->> 'owner', '') is not null and (p ->> 'owner')::uuid <> cur.owner then
    return jsonb_build_object('error', 'owned');
  end if;
  insert into public.purchases (store, ref, owner, product, until, state, trial, env)
  values (v_store, v_ref, v_owner, v_prod, nullif(p ->> 'until', '')::timestamptz, v_state,
    coalesce((p ->> 'trial')::boolean, false), coalesce(p ->> 'env', ''))
  on conflict (store, ref) do update set product = excluded.product, until = excluded.until, state = excluded.state,
    trial = excluded.trial, env = excluded.env, updated_at = now();
  -- Google: an upgrade or a renewal after a lapse gives a new token that names the old one
  if coalesce(p ->> 'replaces', '') <> '' then
    update public.purchases set state = 'replaced', updated_at = now()
      where store = v_store and ref = p ->> 'replaces' and owner = v_owner returning owner into old_owner;
  end if;
  perform public.store_apply(v_owner);
  return jsonb_build_object('ok', true, 'owner', v_owner);
end $$;

-- the purchase a store notification is about (the server function asks the store again before writing)
create or replace function public.store_owner(p_store text, p_ref text) returns uuid
language sql stable security definer set search_path = public as $$
  select owner from public.purchases where store = p_store and ref = p_ref;
$$;

-- whether the first-edition offer (bought once) is still sold: how many are left and until when (the app hides it)
create or replace function public.store_offer() returns table (life_left bigint, life_until timestamptz, server_now timestamptz)
language sql stable security definer set search_path = public as $$
  select case when public.burin_setting('life_max') ~ '^[0-9]{1,9}$' then greatest(0, public.burin_setting('life_max')::bigint
           - (select count(distinct p.owner) from public.purchases p join public.store_products s on s.product = p.product
              where s.kind = 'life' and p.state <> 'revoked' and p.env <> 'sandbox')) end,
         public.ts_or_null(public.burin_setting('life_until')), now();
$$;

-- the purchases of the signed-in account (for the account sheet and "restore purchases")
create or replace function public.my_purchases()
returns table (store text, product text, kind text, plan text, until timestamptz, state text, trial boolean, live boolean)
language sql stable security definer set search_path = public as $$
  select p.store, p.product, s.kind, s.plan, p.until, p.state, p.trial, public.purchase_live(p)
  from public.purchases p left join public.store_products s on s.product = p.product
  where p.owner = auth.uid() order by p.first_at;
$$;

revoke all on function public.plan_rank(text), public.purchase_live(public.purchases), public.store_apply(uuid),
  public.store_record(jsonb), public.store_owner(text, text), public.store_offer(), public.my_purchases() from public, anon, authenticated;
grant execute on function public.store_apply(uuid), public.store_record(jsonb), public.store_owner(text, text) to service_role;
grant execute on function public.store_offer() to anon, authenticated, service_role;
grant execute on function public.my_purchases() to authenticated;
-- the rules of purchase_live run inside the functions above (security definer), nobody calls it directly

-- ======== 010_free.sql ========

-- 010_free.sql: the free plan for learning with a teacher (owner 2 Dec 2026). Builds on 006_limits.sql (and 002, 005).
-- Safe to run again; adds settings, a function and a trigger, and replaces four functions of 006 with the same ones
-- that read the number of devices by plan. Never drops a table or deletes a row of people's work.
--
-- The plan the owner chose: on the free plan a learner receives the notebooks of a teacher's live room or shared
-- lecture without limit and writes on them, makes 3 notebooks of its own (the app also adds no page of its own to a
-- teacher's notebook), and a teacher has one device (no syncing between devices), a live room of 10 learners for
-- 30 minutes at a time (the app closes it), 1 class and 3 pieces of work taking hand-ins at once.
-- Every number is a setting, empty by default, so nothing changes until the owner sets them when selling
-- (docs/cloud_setup.md part 3.1):
--   devices_<plan>    devices of an account on that plan (devices_free 1); empty: devices_max as before
--   notebooks_<plan>  notebooks of its own (notebooks_free 3); a notebook from a teacher (data.from class-... or
--                     lecture-...) is not counted; one that is there can still be changed
--   and from 006/007: listeners_free 10, rooms_free 1, open_free 3

insert into public.burin_settings (key, value, note) values
  ('devices_free', null, 'devices (sign-ins) of a free account; empty: devices_max (central cloud: 1). devices_presenter and devices_creator work the same'),
  ('notebooks_free', null, 'notebooks of its own a free account keeps, not those from a teacher; empty: no limit (central cloud: 3). notebooks_presenter and notebooks_creator work the same')
on conflict (key) do nothing;

-- the devices an account may use: its plan's own number, else the one number of every plan; 0: no limit
create or replace function public.devices_of(p_owner uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select coalesce(public.plan_limit(p_owner, 'devices'), public.burin_num('devices_max', 0));
$$;

-- the same as 006, with the number of devices of the account's plan
create or replace function public.device_seats(p_owner uuid, p_me uuid)
returns table (session uuid, made timestamptz, active timestamptz, agent text, screen boolean, idle boolean, seat boolean)
language sql stable security definer set search_path = public as $$
  with s as (
    select x.id, x.created_at as made,
      greatest(x.created_at, x.updated_at, public.ts_or_null(to_jsonb(x) ->> 'refreshed_at'),
        (select max(greatest(r.created_at, r.updated_at)) from auth.refresh_tokens r where r.session_id = x.id)) as active,
      to_jsonb(x) ->> 'user_agent' as agent
    from auth.sessions x
    where x.user_id = p_owner and (public.ts_or_null(to_jsonb(x) ->> 'not_after') is null or public.ts_or_null(to_jsonb(x) ->> 'not_after') > now())
  ), k as (
    select s.*, coalesce(d.screen, false) as screen,
      coalesce(s.id is distinct from p_me and public.burin_num('devices_idle_days', 0) > 0
        and s.active < now() - make_interval(days => public.burin_num('devices_idle_days', 0)::int), false) as idle
    from s left join public.account_devices d on d.session = s.id and d.owner = p_owner
  )
  select k.id, k.made, k.active, k.agent, k.screen, k.idle,
    not k.screen and not k.idle and public.devices_of(p_owner) > 0
      and row_number() over (partition by (not k.screen and not k.idle) order by k.made, k.id) <= public.devices_of(p_owner)
  from k;
$$;

create or replace function public.device_ok(p_write boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); sid uuid;
begin
  if me is null or public.devices_of(me) <= 0 then return true; end if;
  sid := public.my_session();
  if sid is null then return true; end if;
  return exists (select 1 from public.device_seats(me, sid) d where d.session = sid and (d.seat or (d.screen and not p_write)));
end $$;

create or replace function public.device_hello(p_name text, p_kind text, p_screen boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); sid uuid := public.my_session(); mx bigint := public.devices_of(auth.uid()); st text; used bigint;
begin
  if me is null then return jsonb_build_object('state', 'signin'); end if;
  if sid is not null and exists (select 1 from auth.sessions x where x.id = sid and x.user_id = me) then
    if mx > 0 then
      begin
        delete from auth.sessions x where x.user_id = me and x.id <> sid and x.id in (select d.session from public.device_seats(me, sid) d where d.idle);
      exception when others then null; -- a project that does not let this file sign sessions out: idle ones just do not count
      end;
    end if;
    delete from public.account_devices d where d.owner = me and d.session <> sid and not exists (select 1 from auth.sessions x where x.id = d.session);
    insert into public.account_devices as d (session, owner, name, kind, screen, seen_at)
    values (sid, me, left(coalesce(p_name, ''), 40), left(coalesce(p_kind, ''), 40), coalesce(p_screen, false), now())
    on conflict (session) do update set name = excluded.name, kind = excluded.kind, screen = excluded.screen, seen_at = now()
    where d.owner = me;
  end if;
  if mx <= 0 then return jsonb_build_object('state', 'off'); end if;
  select count(*) filter (where d.seat) into used from public.device_seats(me, sid) d;
  select case when sid is null then 'ok' when d.seat then 'ok' when d.screen then 'screen' else 'full' end into st
  from (select 1) one left join public.device_seats(me, sid) d on d.session = sid;
  return jsonb_build_object('state', st, 'max', mx, 'used', used);
end $$;

create or replace function public.my_limits()
returns table (rooms bigint, rooms_max bigint, open_work bigint, open_max bigint, devices_max bigint)
language sql stable security definer set search_path = public as $$
  select (select count(*) from public.docs d where d.owner = m.me and d.path ~ '^classes/[^/]+$'), public.plan_limit(m.me, 'rooms'),
    (select count(*) from public.assignments a where a.owner = m.me and public.hw_taking(a.open, a.due, a.data)), public.plan_limit(m.me, 'open'),
    nullif(public.devices_of(m.me), 0)
  from (select auth.uid() as me) m where m.me is not null;
$$;

-- notebooks of its own beyond the plan: a new one is refused; one that is there can be changed; a teacher's is not counted
create or replace function public.notebooks_gate() returns trigger
language plpgsql security definer set search_path = public as $$
declare lim bigint;
begin
  if new.path !~ '^notebooks/[^/]+$' or coalesce(new.data ->> 'from', '') ~ '^(class|lecture)-' then return new; end if;
  if exists (select 1 from public.docs d where d.owner = new.owner and d.path = new.path) then return new; end if;
  lim := public.plan_limit(new.owner, 'notebooks');
  if lim is not null and (select count(*) from public.docs d where d.owner = new.owner and d.path ~ '^notebooks/[^/]+$'
      and coalesce(d.data ->> 'from', '') !~ '^(class|lecture)-') >= lim then
    raise exception 'BURIN_PLAN: this plan keeps % notebooks', lim using errcode = 'P0001', hint = 'notebooks';
  end if;
  return new;
end $$;
drop trigger if exists burin_notebooks on public.docs;
create trigger burin_notebooks before insert on public.docs for each row execute function public.notebooks_gate();

revoke all on function public.devices_of(uuid), public.notebooks_gate(), public.device_seats(uuid, uuid) from public, anon, authenticated;
revoke all on function public.device_ok(boolean), public.device_hello(text, text, boolean), public.my_limits() from public, anon, authenticated;
grant execute on function public.device_ok(boolean), public.device_hello(text, text, boolean), public.my_limits() to authenticated;

-- ======== 011_learner.sql ========

-- 011_learner.sql: the learner plan (ผู้เรียน), owner 2 Dec 2026: 49 baht a month or 490 a year
-- Builds on 005, 006, 009 and 010. Safe to run again; adds and replaces functions, deletes nothing.
--
-- The plans are no longer one line: a learner has everything for learning and imagining in their own notebooks (own
-- notebooks without limit, pages in a teacher's notebook, the models, animals, storyboard and AR of creator) but the
-- tools of a teacher stay at the free level (no audience screen, a live room 30 minutes at a time, classes and work as
-- free). What the app opens for each plan is decided in the app (PLAN_NEED); the database only knows the plan and the
-- limits of burin_settings, which take <what>_learner like the other plans:
--   quota_learner      space of a learner account in bytes (2 GB); used only when quota_bytes has a limit
--   devices_learner    sign-ins (central cloud: 2)
--   notebooks_learner  own notebooks (empty: no limit)
--   rooms_learner, open_learner, listeners_learner (central cloud: 1, 3, 10 as free)
-- Order for choosing between purchases (plan_rank): creator 3, presenter 2, learner 1, free 0.

alter table public.account_limits drop constraint if exists account_limits_plan_check;
alter table public.account_limits add constraint account_limits_plan_check check (plan is null or plan in ('free', 'learner', 'presenter', 'creator'));
comment on column public.account_limits.plan is 'free, learner, presenter or creator; empty: the default in burin_settings (plan_default), else free';

alter table public.store_products drop constraint if exists store_products_plan_check;
alter table public.store_products add constraint store_products_plan_check check (plan is null or plan in ('learner', 'presenter', 'creator'));
insert into public.store_products (product, kind, plan, bytes, note) values
  ('com.burinwebapp.burin.learner.month', 'plan', 'learner', null, 'ผู้เรียน รายเดือน 49 บาท'),
  ('com.burinwebapp.burin.learner.year', 'plan', 'learner', null, 'ผู้เรียน รายปี 490 บาท')
on conflict (product) do nothing;

insert into public.burin_settings (key, value, note) values
  ('quota_learner', '2147483648', 'space of a learner account in bytes (2 GB); used only when quota_bytes has a limit, never less than it'),
  ('devices_learner', null, 'devices (sign-ins) of a learner account; empty: devices_max (central cloud: 2)'),
  ('notebooks_learner', null, 'own notebooks of a learner account; empty: no limit'),
  ('rooms_learner', null, 'classes a learner account may keep; empty: no limit (central cloud: 1, as free)'),
  ('open_learner', null, 'assignments a learner account has taking work at once; empty: no limit (central cloud: 3, as free)'),
  ('listeners_learner', null, 'learners at once in a live room of a learner account; empty: no limit (central cloud: 10, as free)')
on conflict (key) do nothing;

create or replace function public.plan_rank(p text) returns int
language sql immutable as $$ select case p when 'creator' then 3 when 'presenter' then 2 when 'learner' then 1 else 0 end $$;

-- the plan an account has now (ended or unknown: free); replaces 005's
create or replace function public.plan_of(p_owner uuid) returns text
language sql stable security definer set search_path = public as $$
  select case
    when l.owner is not null and l.plan in ('learner', 'presenter', 'creator') and (l.plan_until is null or l.plan_until > now()) then l.plan
    when coalesce(l.plan, '') = '' and public.burin_setting('plan_default') in ('learner', 'presenter', 'creator') then public.burin_setting('plan_default')
    else 'free' end
  from (select 1) one left join public.account_limits l on l.owner = p_owner;
$$;

-- space by plan; replaces 006's
create or replace function public.quota_of(p_owner uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select case when l.owner is not null and l.quota_bytes is not null then (case when l.quota_bytes < 0 then null else l.quota_bytes end)
              when public.burin_setting('quota_bytes') ~ '^[0-9]{1,18}$' then
                greatest(public.burin_setting('quota_bytes')::bigint,
                  case p.plan when 'learner' then public.burin_num('quota_learner', 0) when 'presenter' then public.burin_num('quota_presenter', 0)
                    when 'creator' then public.burin_num('quota_creator', 0) else 0 end)
         end
  from (select 1) one left join public.account_limits l on l.owner = p_owner cross join (select public.plan_of(p_owner) as plan) p;
$$;

-- 009's, with a plan given by hand of any paid plan kept (learner too)
create or replace function public.store_apply(p_owner uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  l public.account_limits%rowtype;
  life record; sub record; space_b bigint; had boolean;
  hand boolean; new_plan text; new_until timestamptz; new_src text; new_ref text;
begin
  select * into l from public.account_limits where owner = p_owner;
  had := found;
  select p.store, p.ref, p.until, s.plan, coalesce(s.bytes, 0) as bytes into life
    from public.purchases p join public.store_products s on s.product = p.product
    where p.owner = p_owner and s.kind = 'life' and public.purchase_live(p) order by p.first_at limit 1;
  select p.store, p.ref, p.until, s.plan into sub
    from public.purchases p join public.store_products s on s.product = p.product
    where p.owner = p_owner and s.kind = 'plan' and public.purchase_live(p)
    order by public.plan_rank(s.plan) desc, p.until desc nulls first limit 1;
  select coalesce(sum(s.bytes), 0) into space_b
    from public.purchases p join public.store_products s on s.product = p.product
    where p.owner = p_owner and s.kind = 'space' and public.purchase_live(p);

  if life.store is not null then
    -- until is empty when bought for real; a test purchase of the store (sandbox) is given a few days only
    new_plan := coalesce(life.plan, 'creator'); new_until := life.until; new_src := life.store; new_ref := life.ref;
  elsif sub.store is not null then
    new_plan := sub.plan; new_until := sub.until; new_src := sub.store; new_ref := sub.ref;
  end if;

  -- a plan given by hand that still runs and is at least as good stays
  hand := had and coalesce(l.plan_source, '') not in ('apple', 'google') and public.plan_rank(l.plan) > 0
    and (l.plan_until is null or l.plan_until > now());
  if hand and (new_plan is null or public.plan_rank(l.plan) > public.plan_rank(new_plan)
      or (public.plan_rank(l.plan) = public.plan_rank(new_plan) and (l.plan_until is null or (new_until is not null and l.plan_until >= new_until)))) then
    new_plan := null; new_src := null;
  elsif new_plan is null and had and l.plan_source in ('apple', 'google') and (l.plan_until is null or l.plan_until > now()) then
    -- what was bought no longer counts (refund, ended): the plan ends now, the row stays (005: ended counts as free)
    update public.account_limits set plan_until = now() where owner = p_owner;
  end if;

  if new_src is not null then
    insert into public.account_limits (owner, plan, plan_until, plan_source, plan_ref)
    values (p_owner, new_plan, new_until, new_src, new_ref)
    on conflict (owner) do update set plan = excluded.plan, plan_until = excluded.plan_until,
      plan_source = excluded.plan_source, plan_ref = excluded.plan_ref;
  end if;

  -- bytes: bought once gives its own limit, the yearly space adds to it; taken away when nothing gives bytes
  if life.store is not null and life.bytes > 0 then
    insert into public.account_limits (owner, quota_bytes, quota_source) values (p_owner, life.bytes + space_b, 'store')
    on conflict (owner) do update set quota_bytes = excluded.quota_bytes, quota_source = 'store'
      where public.account_limits.quota_source = 'store' or public.account_limits.quota_bytes is null;
  else
    update public.account_limits set quota_bytes = null, quota_source = null where owner = p_owner and quota_source = 'store';
  end if;
end $$;

-- create or replace keeps the grants each function had (store_apply: service role only)

-- ======== 012_change.sql ========

-- 012_change.sql: changing plans (owner 2 Dec 2026: every case closed). Builds on 009 and 011. Safe to run again;
-- adds two columns and replaces functions, deletes nothing.
--
-- The stores change a subscription themselves (App Store within its subscription group, Google Play when the app
-- names the subscription it replaces). What the app needs to say the truth on the plans page:
--   purchases.renews        false: cancelled, runs to its end; true: renews; empty: not known (bought once)
--   purchases.next_product  the product it becomes at the next renewal (a lower plan, yearly to monthly)
-- my_store() gives them, with the plan of that product, the store and whether it is a test purchase.
-- store_apply: the yearly space paid for after the one-time purchase was refunded is not lost; it adds to the plan.

alter table public.purchases add column if not exists renews boolean;
alter table public.purchases add column if not exists next_product text;
comment on column public.purchases.renews is 'false: cancelled, runs to until; true: renews by itself; empty: not known or bought once';
comment on column public.purchases.next_product is 'the product the subscription becomes at its next renewal (012_change.sql)';

-- 011's, with the yearly space counted without the one-time purchase
create or replace function public.store_apply(p_owner uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  l public.account_limits%rowtype;
  life record; sub record; space_b bigint; had boolean;
  hand boolean; new_plan text; new_until timestamptz; new_src text; new_ref text;
begin
  select * into l from public.account_limits where owner = p_owner;
  had := found;
  select p.store, p.ref, p.until, s.plan, coalesce(s.bytes, 0) as bytes into life
    from public.purchases p join public.store_products s on s.product = p.product
    where p.owner = p_owner and s.kind = 'life' and public.purchase_live(p) order by p.first_at limit 1;
  select p.store, p.ref, p.until, s.plan into sub
    from public.purchases p join public.store_products s on s.product = p.product
    where p.owner = p_owner and s.kind = 'plan' and public.purchase_live(p)
    order by public.plan_rank(s.plan) desc, p.until desc nulls first limit 1;
  select coalesce(sum(s.bytes), 0) into space_b
    from public.purchases p join public.store_products s on s.product = p.product
    where p.owner = p_owner and s.kind = 'space' and public.purchase_live(p);

  if life.store is not null then
    -- until is empty when bought for real; a test purchase of the store (sandbox) is given a few days only
    new_plan := coalesce(life.plan, 'creator'); new_until := life.until; new_src := life.store; new_ref := life.ref;
  elsif sub.store is not null then
    new_plan := sub.plan; new_until := sub.until; new_src := sub.store; new_ref := sub.ref;
  end if;

  -- a plan given by hand that still runs and is at least as good stays
  hand := had and coalesce(l.plan_source, '') not in ('apple', 'google') and public.plan_rank(l.plan) > 0
    and (l.plan_until is null or l.plan_until > now());
  if hand and (new_plan is null or public.plan_rank(l.plan) > public.plan_rank(new_plan)
      or (public.plan_rank(l.plan) = public.plan_rank(new_plan) and (l.plan_until is null or (new_until is not null and l.plan_until >= new_until)))) then
    new_plan := null; new_src := null;
  elsif new_plan is null and had and l.plan_source in ('apple', 'google') and (l.plan_until is null or l.plan_until > now()) then
    -- what was bought no longer counts (refund, ended): the plan ends now, the row stays (005: ended counts as free)
    update public.account_limits set plan_until = now() where owner = p_owner;
  end if;

  if new_src is not null then
    insert into public.account_limits (owner, plan, plan_until, plan_source, plan_ref)
    values (p_owner, new_plan, new_until, new_src, new_ref)
    on conflict (owner) do update set plan = excluded.plan, plan_until = excluded.plan_until,
      plan_source = excluded.plan_source, plan_ref = excluded.plan_ref;
  end if;

  -- bytes: bought once gives its own limit, the yearly space adds to it; taken away when nothing gives bytes.
  -- The yearly space still paid for after the one-time purchase was refunded adds to the space of the plan now
  -- (012: it was charged and gave nothing)
  if life.store is not null and life.bytes > 0 then
    insert into public.account_limits (owner, quota_bytes, quota_source) values (p_owner, life.bytes + space_b, 'store')
    on conflict (owner) do update set quota_bytes = excluded.quota_bytes, quota_source = 'store'
      where public.account_limits.quota_source = 'store' or public.account_limits.quota_bytes is null;
  elsif space_b > 0 and public.burin_setting('quota_bytes') ~ '^[0-9]{1,18}$' then
    insert into public.account_limits (owner, quota_bytes, quota_source)
    values (p_owner, greatest(public.burin_num('quota_bytes', 0), public.burin_num('quota_' || public.plan_of(p_owner), 0)) + space_b, 'store')
    on conflict (owner) do update set quota_bytes = excluded.quota_bytes, quota_source = 'store'
      where public.account_limits.quota_source = 'store' or public.account_limits.quota_bytes is null;
  else
    update public.account_limits set quota_bytes = null, quota_source = null where owner = p_owner and quota_source = 'store';
  end if;
end $$;


-- 009's, with renews and next
create or replace function public.store_record(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_store text := p ->> 'store'; v_ref text := p ->> 'ref'; v_owner uuid; v_prod text := p ->> 'product';
  cur public.purchases%rowtype; v_state text := coalesce(nullif(p ->> 'state', ''), 'active'); old_owner uuid;
begin
  if v_store not in ('apple', 'google') or coalesce(v_ref, '') = '' then return jsonb_build_object('error', 'bad'); end if;
  if not exists (select 1 from public.store_products where product = v_prod) then return jsonb_build_object('error', 'product'); end if;
  select * into cur from public.purchases where store = v_store and ref = v_ref;
  v_owner := coalesce(cur.owner, nullif(p ->> 'owner', '')::uuid);
  if v_owner is null then return jsonb_build_object('error', 'owner'); end if;
  if cur.owner is not null and nullif(p ->> 'owner', '') is not null and (p ->> 'owner')::uuid <> cur.owner then
    return jsonb_build_object('error', 'owned');
  end if;
  insert into public.purchases (store, ref, owner, product, until, state, trial, env, renews, next_product)
  values (v_store, v_ref, v_owner, v_prod, nullif(p ->> 'until', '')::timestamptz, v_state,
    coalesce((p ->> 'trial')::boolean, false), coalesce(p ->> 'env', ''),
    case p ->> 'renews' when 'true' then true when 'false' then false end, left(nullif(p ->> 'next', ''), 200))
  on conflict (store, ref) do update set product = excluded.product, until = excluded.until, state = excluded.state,
    trial = excluded.trial, env = excluded.env, renews = excluded.renews, next_product = excluded.next_product, updated_at = now();
  -- Google: an upgrade or a renewal after a lapse gives a new token that names the old one
  if coalesce(p ->> 'replaces', '') <> '' then
    update public.purchases set state = 'replaced', updated_at = now()
      where store = v_store and ref = p ->> 'replaces' and owner = v_owner returning owner into old_owner;
  end if;
  perform public.store_apply(v_owner);
  return jsonb_build_object('ok', true, 'owner', v_owner);
end $$;


-- the purchases of the signed-in account with what the plans page needs (my_purchases of 009 stays as it was, so
-- setup.sql runs again over it)
create or replace function public.my_store()
returns table (store text, product text, kind text, plan text, until timestamptz, state text, trial boolean, live boolean,
  renews boolean, next_product text, next_plan text, env text)
language sql stable security definer set search_path = public as $$
  select p.store, p.product, s.kind, s.plan, p.until, p.state, p.trial, public.purchase_live(p),
    p.renews, p.next_product, n.plan, p.env
  from public.purchases p left join public.store_products s on s.product = p.product
    left join public.store_products n on n.product = p.next_product
  where p.owner = auth.uid() order by p.first_at;
$$;
revoke all on function public.my_store() from public, anon, authenticated;
grant execute on function public.my_store() to authenticated;
-- create or replace keeps the grants of store_record and store_apply (service role only)

-- ======== 013_pages.sql ========

-- 013_pages.sql: pages in a notebook of the free plan (owner 2 Dec 2026: 300 pages a notebook, PDF pages counted).
-- Builds on 006 (plan_limit) and 010. Safe to run again; adds a setting and a trigger, deletes nothing.
--
--   pages_free   pages in one notebook of its own of a free account; empty: no limit (central cloud: 300).
--                pages_learner, pages_presenter, pages_creator work the same (empty: no limit)
-- A notebook (docs notebooks/<id>, its page list data.pages) may not grow past the limit of the plan of its owner.
-- One that is there keeps every page and can be changed, reordered or made shorter; only growing past it is refused.
-- A teacher's notebook received in a class or a lecture (data.from class-... or lecture-...) is not counted.

insert into public.burin_settings (key, value, note) values
  ('pages_free', null, 'pages in one notebook of its own of a free account, PDF pages too; empty: no limit (central cloud: 300). pages_learner, pages_presenter and pages_creator work the same')
on conflict (key) do nothing;

create or replace function public.pages_gate() returns trigger
language plpgsql security definer set search_path = public as $$
declare lim bigint; n int; o int := 0;
begin
  if new.path !~ '^notebooks/[^/]+$' or coalesce(new.data ->> 'from', '') ~ '^(class|lecture)-' then return new; end if;
  if jsonb_typeof(new.data -> 'pages') is distinct from 'array' then return new; end if;
  n := jsonb_array_length(new.data -> 'pages');
  -- what it had: the row as it was (an upsert fires the insert trigger first, with the row still there)
  if tg_op = 'UPDATE' then
    if jsonb_typeof(old.data -> 'pages') = 'array' then o := jsonb_array_length(old.data -> 'pages'); end if;
  else
    select coalesce(case when jsonb_typeof(d.data -> 'pages') = 'array' then jsonb_array_length(d.data -> 'pages') end, 0) into o
      from public.docs d where d.owner = new.owner and d.path = new.path;
    o := coalesce(o, 0);
  end if;
  if n <= o then return new; end if;
  lim := public.plan_limit(new.owner, 'pages');
  if lim is not null and n > lim then
    raise exception 'BURIN_PLAN: this plan keeps % pages in a notebook', lim using errcode = 'P0001', hint = 'pages';
  end if;
  return new;
end $$;
drop trigger if exists burin_pages on public.docs;
create trigger burin_pages before insert or update on public.docs for each row execute function public.pages_gate();

revoke all on function public.pages_gate() from public, anon, authenticated;

-- ======== 014_ai.sql ========

-- 014_ai.sql: AI of BURIN, light and never at a loss (owner 2 Dec 2026). Builds on 009 and 011. Safe to run again.
--
-- The plans stay without AI. "AI เสริม" is a subscription of its own (its own subscription group in the stores, like the
-- yearly space), with any plan, the free one too: products ai.month (39 baht) and ai.year (390 baht), kind 'ai'.
-- The server function "ai" (supabase/functions/ai) calls the AI for the person and counts what it really cost, from
-- the tokens the provider reports, never the number of calls, so a dearer model only means fewer calls:
--   with AI เสริม   up to ai_budget satang a month (1100 = 11 baht, about 35% of what the store pays us for it)
--   without         ai_free_month calls a month (10, owner 2 Dec 2026), only an account whose e-mail is confirmed, and all the free calls
--                   of everyone together cost no more than ai_free_pool satang a month (100000 = 1,000 baht); past it
--                   the free AI waits for next month (AI เสริม is not touched)
-- The price of the model is set here (ai_price_in, ai_price_out: satang per million tokens) so the owner changes it
-- with the model, without a new release. A person's own key and the AI of the device never come here.
-- The model suited to each task for AI เสริม (owner 3 Dec 2026): the free calls use the cheap model (secret AI_MODEL);
-- with AI เสริม the function may use another model per task (secrets AI_MODEL_READ, AI_MODEL_GEN, AI_MODEL_DRAW or
-- AI_MODEL_PAID). Such a model is used only when its price is in ai_prices ({"model id": [in, out], ...} in satang per
-- million tokens), so every call is counted at the price of the model that answered; no price: the cheap model.

alter table public.store_products drop constraint if exists store_products_kind_check;
alter table public.store_products add constraint store_products_kind_check check (kind in ('plan', 'life', 'space', 'ai'));
insert into public.store_products (product, kind, plan, bytes, note) values
  ('com.burinwebapp.burin.ai.month', 'ai', null, null, 'AI เสริม รายเดือน 39 บาท'),
  ('com.burinwebapp.burin.ai.year', 'ai', null, null, 'AI เสริม รายปี 390 บาท')
on conflict (product) do nothing;

insert into public.burin_settings (key, value, note) values
  ('ai_budget', '1100', 'AI of BURIN for one account with AI เสริม, in satang a month (1100 = 11 baht); empty: no AI of BURIN'),
  ('ai_free_month', '10', 'calls of AI of BURIN a month for an account without AI เสริม (confirmed e-mail only); empty or 0: none'),
  ('ai_free_pool', '100000', 'what the free calls of everyone may cost together in a month, in satang (100000 = 1,000 baht); empty: no free AI'),
  ('ai_price_in', null, 'price of the model in satang per million input tokens (set with the model; empty: AI of BURIN is off)'),
  ('ai_price_out', null, 'price of the model in satang per million output tokens'),
  ('ai_prices', null, 'prices of the models for AI เสริม per task, JSON {"model id": [in, out]} in satang per million tokens; a model not here is not used')
on conflict (key) do nothing;

create table if not exists public.ai_calls (
  id bigserial primary key,
  owner uuid not null references auth.users (id) on delete cascade,
  at timestamptz not null default now(),
  paid boolean not null default false,
  tok_in integer not null default 0 check (tok_in >= 0),
  tok_out integer not null default 0 check (tok_out >= 0),
  cost numeric(12, 4) not null default 0 check (cost >= 0) -- satang
);
comment on table public.ai_calls is 'each call of AI of BURIN (014_ai.sql): who, when, with AI เสริม or free, tokens and what it cost in satang; no text';
alter table public.ai_calls add column if not exists model text;
create index if not exists ai_calls_owner_at on public.ai_calls (owner, at);
create index if not exists ai_calls_free_at on public.ai_calls (at) where not paid;
alter table public.ai_calls enable row level security;
revoke all on public.ai_calls from anon, authenticated;

-- AI เสริม that runs now
create or replace function public.ai_paid(p_owner uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.purchases p join public.store_products s on s.product = p.product
    where p.owner = p_owner and s.kind = 'ai' and public.purchase_live(p));
$$;

-- what an account may still use now: { ok, paid, left (satang, with AI เสริม), used, free (free calls this month), pool (free
-- satang left for everyone), price_in, price_out, why }
create or replace function public.ai_state(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  is_paid boolean := public.ai_paid(p_owner);
  pin numeric := nullif(public.burin_setting('ai_price_in'), '')::numeric;
  pout numeric := nullif(public.burin_setting('ai_price_out'), '')::numeric;
  budget numeric := public.burin_num('ai_budget', 0);
  free_n bigint := public.burin_num('ai_free_month', 0);
  pool numeric := public.burin_num('ai_free_pool', 0);
  month0 timestamptz := date_trunc('month', now());
  used numeric; mine bigint; pool_used numeric; confirmed boolean;
begin
  if pin is null or pout is null then return jsonb_build_object('ok', false, 'why', 'off', 'paid', is_paid); end if;
  if is_paid then
    select coalesce(sum(c.cost), 0) into used from public.ai_calls c where c.owner = p_owner and c.paid and c.at >= month0;
    return jsonb_build_object('ok', used < budget, 'why', case when used < budget then null else 'budget' end, 'paid', true,
      'left', greatest(0, budget - used), 'budget', budget, 'price_in', pin, 'price_out', pout);
  end if;
  select u.email_confirmed_at is not null into confirmed from auth.users u where u.id = p_owner;
  select count(*) into mine from public.ai_calls c where c.owner = p_owner and not c.paid and c.at >= month0;
  select coalesce(sum(c.cost), 0) into pool_used from public.ai_calls c where not c.paid and c.at >= month0;
  return jsonb_build_object(
    'ok', coalesce(confirmed, false) and mine < free_n and pool_used < pool,
    'why', case when not coalesce(confirmed, false) then 'confirm' when mine >= free_n then 'month' when pool_used >= pool then 'pool' end,
    'paid', false, 'used', mine, 'free', free_n, 'price_in', pin, 'price_out', pout);
end $$;

-- the price of a model of ai_prices as [in, out]; null when it has none (or the setting is not valid JSON)
create or replace function public.ai_price(p_model text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare j jsonb; v jsonb;
begin
  if p_model is null or p_model = '' then return null; end if;
  begin j := nullif(public.burin_setting('ai_prices'), '')::jsonb; exception when others then return null; end;
  v := j -> p_model;
  if v is null or jsonb_typeof(v) <> 'array' or jsonb_array_length(v) < 2
    or jsonb_typeof(v -> 0) <> 'number' or jsonb_typeof(v -> 1) <> 'number' or (v ->> 0)::numeric < 0 or (v ->> 1)::numeric < 0 then return null; end if;
  return jsonb_build_array(v -> 0, v -> 1);
end $$;

-- one call done: its tokens and what it cost (the server function, after the provider answered), at the price of the
-- model that answered (ai_prices), else the price of the cheap model
drop function if exists public.ai_record(uuid, boolean, integer, integer);
create or replace function public.ai_record(p_owner uuid, p_paid boolean, p_in integer, p_out integer, p_model text default null) returns numeric
language plpgsql security definer set search_path = public as $$
declare c numeric; pr jsonb := public.ai_price(p_model); pin numeric; pout numeric;
begin
  pin := coalesce((pr ->> 0)::numeric, nullif(public.burin_setting('ai_price_in'), '')::numeric, 0);
  pout := coalesce((pr ->> 1)::numeric, nullif(public.burin_setting('ai_price_out'), '')::numeric, 0);
  c := round((greatest(p_in, 0) * pin + greatest(p_out, 0) * pout) / 1000000.0, 4);
  insert into public.ai_calls (owner, paid, tok_in, tok_out, cost, model) values (p_owner, p_paid, greatest(p_in, 0), greatest(p_out, 0), c, nullif(left(coalesce(p_model, ''), 120), ''));
  return c;
end $$;

-- for the app: what this account has of AI of BURIN (no prices, no pool)
create or replace function public.my_ai() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s jsonb;
begin
  if auth.uid() is null then return null; end if;
  s := public.ai_state(auth.uid());
  return jsonb_build_object('ok', s -> 'ok', 'why', s -> 'why', 'paid', s -> 'paid', 'used', s -> 'used', 'free', s -> 'free',
    'left', case when (s ->> 'budget') is not null and (s ->> 'budget')::numeric > 0 then round(100 * (s ->> 'left')::numeric / (s ->> 'budget')::numeric) end);
end $$;

revoke all on function public.ai_paid(uuid), public.ai_state(uuid), public.ai_price(text), public.ai_record(uuid, boolean, integer, integer, text), public.my_ai()
  from public, anon, authenticated;
grant execute on function public.ai_state(uuid), public.ai_price(text), public.ai_record(uuid, boolean, integer, integer, text) to service_role;
grant execute on function public.my_ai() to authenticated;

-- ======== 015_ai_tiers.sql ========

-- 015_ai_tiers.sql: AI เสริม in two tiers (owner 3 Dec 2026). Builds on 014. Safe to run again.
--
-- The strong model (secret AI_MODEL_INK or AI_MODEL_DRAW of the server function, priced in ai_prices) is used only for
-- the tasks where the cheap model is not good enough: reading handwriting, equations, chemical equations and handwritten
-- tables (task 'ink') and drawing (task 'draw'), and only while the strong calls of this month cost less than
-- ai_budget_strong satang (1200 = 12 baht). After that every task uses the cheap model until ai_budget (1800 = 18 baht,
-- about 58% of what the stores pay us for the monthly AI เสริม) is used. Free calls are not touched.

insert into public.burin_settings (key, value, note) values
  ('ai_budget_strong', '1200', 'part of ai_budget an account with AI เสริม may spend on the strong model a month, in satang (1200 = 12 baht); empty or 0: never the strong model')
on conflict (key) do nothing;
-- the budget of 014 as it came (11 baht) becomes 18 baht; a budget the owner set is kept
update public.burin_settings set value = '1800', note = 'AI of BURIN for one account with AI เสริม, in satang a month (1800 = 18 baht, strong model included); empty: no AI of BURIN'
  where key = 'ai_budget' and value = '1100';

alter table public.ai_calls add column if not exists strong boolean not null default false;

-- what an account may still use now, as in 014, and for AI เสริม also strong (the strong model may be used now) and
-- strong_left (satang of the strong tier left, never more than what is left of the whole budget)
create or replace function public.ai_state(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  is_paid boolean := public.ai_paid(p_owner);
  pin numeric := nullif(public.burin_setting('ai_price_in'), '')::numeric;
  pout numeric := nullif(public.burin_setting('ai_price_out'), '')::numeric;
  budget numeric := public.burin_num('ai_budget', 0);
  bstrong numeric := least(public.burin_num('ai_budget_strong', 0), public.burin_num('ai_budget', 0));
  free_n bigint := public.burin_num('ai_free_month', 0);
  pool numeric := public.burin_num('ai_free_pool', 0);
  month0 timestamptz := date_trunc('month', now());
  used numeric; sused numeric; sleft numeric; mine bigint; pool_used numeric; confirmed boolean;
begin
  if pin is null or pout is null then return jsonb_build_object('ok', false, 'why', 'off', 'paid', is_paid); end if;
  if is_paid then
    select coalesce(sum(c.cost), 0), coalesce(sum(c.cost) filter (where c.strong), 0) into used, sused
      from public.ai_calls c where c.owner = p_owner and c.paid and c.at >= month0;
    sleft := greatest(0, least(bstrong - sused, budget - used));
    return jsonb_build_object('ok', used < budget, 'why', case when used < budget then null else 'budget' end, 'paid', true,
      'left', greatest(0, budget - used), 'budget', budget, 'strong', sleft > 0, 'strong_left', sleft, 'strong_budget', bstrong,
      'price_in', pin, 'price_out', pout);
  end if;
  select u.email_confirmed_at is not null into confirmed from auth.users u where u.id = p_owner;
  select count(*) into mine from public.ai_calls c where c.owner = p_owner and not c.paid and c.at >= month0;
  select coalesce(sum(c.cost), 0) into pool_used from public.ai_calls c where not c.paid and c.at >= month0;
  return jsonb_build_object(
    'ok', coalesce(confirmed, false) and mine < free_n and pool_used < pool,
    'why', case when not coalesce(confirmed, false) then 'confirm' when mine >= free_n then 'month' when pool_used >= pool then 'pool' end,
    'paid', false, 'strong', false, 'used', mine, 'free', free_n, 'price_in', pin, 'price_out', pout);
end $$;

-- one call done, as in 014, and whether the strong tier answered it
drop function if exists public.ai_record(uuid, boolean, integer, integer, text);
create or replace function public.ai_record(p_owner uuid, p_paid boolean, p_in integer, p_out integer, p_model text default null, p_strong boolean default false) returns numeric
language plpgsql security definer set search_path = public as $$
declare c numeric; pr jsonb := public.ai_price(p_model); pin numeric; pout numeric;
begin
  pin := coalesce((pr ->> 0)::numeric, nullif(public.burin_setting('ai_price_in'), '')::numeric, 0);
  pout := coalesce((pr ->> 1)::numeric, nullif(public.burin_setting('ai_price_out'), '')::numeric, 0);
  c := round((greatest(p_in, 0) * pin + greatest(p_out, 0) * pout) / 1000000.0, 4);
  insert into public.ai_calls (owner, paid, tok_in, tok_out, cost, model, strong)
    values (p_owner, p_paid, greatest(p_in, 0), greatest(p_out, 0), c, nullif(left(coalesce(p_model, ''), 120), ''), coalesce(p_strong, false) and p_paid);
  return c;
end $$;

-- for the app, as in 014, and for AI เสริม also strong and strong_left (percent of the strong tier left)
create or replace function public.my_ai() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s jsonb;
begin
  if auth.uid() is null then return null; end if;
  s := public.ai_state(auth.uid());
  return jsonb_build_object('ok', s -> 'ok', 'why', s -> 'why', 'paid', s -> 'paid', 'used', s -> 'used', 'free', s -> 'free',
    'left', case when (s ->> 'budget') is not null and (s ->> 'budget')::numeric > 0 then round(100 * (s ->> 'left')::numeric / (s ->> 'budget')::numeric) end,
    'strong', s -> 'strong',
    'strong_left', case when (s ->> 'strong_budget') is not null and (s ->> 'strong_budget')::numeric > 0 then round(100 * (s ->> 'strong_left')::numeric / (s ->> 'strong_budget')::numeric) end);
end $$;

revoke all on function public.ai_state(uuid), public.ai_record(uuid, boolean, integer, integer, text, boolean), public.my_ai()
  from public, anon, authenticated;
grant execute on function public.ai_state(uuid), public.ai_record(uuid, boolean, integer, integer, text, boolean) to service_role;
grant execute on function public.my_ai() to authenticated;

-- ======== 016_owner.sql ========

-- 016_owner.sql: the owner's page on a phone (task 4.5 session 1, owner 9 Dec 2026). Builds on 002, 006, 007, 011, 014.
-- Safe to run again. Deletes nothing.
--
-- admin.html of the central cloud site signs in with an ordinary BURIN account. It reads only through the functions
-- owner_* below. Each one is security definer and first checks that auth.uid() is in public.owners; anyone else gets
-- the error BURIN_OWNER and nothing else. The page never holds the service_role key.
-- Numbers are totals. Who sent a report stays hidden: its e-mail (only when the person typed one), the picture of the
-- page and the account behind a reported room come one at a time, when the owner taps (owner_report_more).
-- The reports themselves live in problem_reports and client_errors (sql/problem_reports.sql, sql/client_errors.sql,
-- run once in the project of the site). Those two files are not part of setup.sql, so the functions here read them only
-- when they are there (to_regclass and dynamic SQL): this file runs on a project without them, and the page shows none.
--
-- To make an account the owner (SQL Editor of the project, with the e-mail of that account):
--   insert into public.owners (user_id) select id from auth.users where email = 'the e-mail' on conflict do nothing;
-- To take it away: delete from public.owners where user_id = (select id from auth.users where email = 'the e-mail');

create table if not exists public.owners (
  user_id uuid primary key references auth.users (id) on delete cascade,
  added_at timestamptz not null default now(),
  note text
);
comment on table public.owners is 'accounts that may open admin.html (016_owner.sql); added by hand in the SQL Editor';
alter table public.owners enable row level security;
revoke all on public.owners from anon, authenticated;

-- reports the owner has dealt with: src 'problem' (problem_reports) or 'error' (client_errors: 'ai report', 'problem report')
create table if not exists public.owner_handled (
  src text not null check (src in ('problem', 'error')),
  ref uuid not null,
  at timestamptz not null default now(),
  by uuid references auth.users (id) on delete set null,
  primary key (src, ref)
);
comment on table public.owner_handled is 'reports marked as dealt with on admin.html (016_owner.sql)';
alter table public.owner_handled enable row level security;
revoke all on public.owner_handled from anon, authenticated;

-- e-mails the server function "notify" sent today (a flood of reports never becomes a flood of mail)
create table if not exists public.owner_mail (
  day date primary key,
  n integer not null default 0,
  last timestamptz
);
alter table public.owner_mail enable row level security;
revoke all on public.owner_mail from anon, authenticated;

insert into public.burin_settings (key, value, note) values
  ('owner_mail_day', '30', 'e-mails about new reports a day at most (server function notify, 016_owner.sql); empty or 0: none')
on conflict (key) do nothing;

-- the day and the month of the owner's page are those of Thailand
create or replace function public.owner_day0() returns timestamptz
language sql stable as $$ select date_trunc('day', now() at time zone 'Asia/Bangkok') at time zone 'Asia/Bangkok' $$;
create or replace function public.owner_month0() returns timestamptz
language sql stable as $$ select date_trunc('month', now() at time zone 'Asia/Bangkok') at time zone 'Asia/Bangkok' $$;

-- is the one asking an owner (the page asks this first; the answer tells nothing else)
create or replace function public.owner_ok() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and exists (select 1 from public.owners o where o.user_id = auth.uid());
$$;

create or replace function public.owner_gate() returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.owner_ok() then raise exception 'BURIN_OWNER' using errcode = '42501', hint = 'owner'; end if;
end $$;

-- every report of the last p_days days, both tables, one shape. kind: bug idea other (problem_reports), content (a
-- learner reported a room, info 'report=content ...'), ai (client_errors 'ai report'), short (client_errors 'problem
-- report': the words alone, sent while problem_reports was missing). No e-mail and no picture here, only whether there is one.
create or replace function public.owner_inbox(p_days integer)
returns table (src text, id uuid, at timestamptz, kind text, message text, info text, device text, version text,
  has_shot boolean, has_contact boolean, done_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare q text := ''; since timestamptz := now() - make_interval(days => greatest(1, least(coalesce(p_days, 30), 120)));
begin
  if to_regclass('public.problem_reports') is not null then
    q := 'select ''problem''::text, p.id, p.at, case when p.info like ''report=content%'' then ''content'' else p.kind end,'
      || ' p.message, p.info, p.device, p.version, p.shot is not null, p.contact <> '''', h.at'
      || ' from public.problem_reports p left join public.owner_handled h on h.src = ''problem'' and h.ref = p.id where p.at >= $1';
  end if;
  if to_regclass('public.client_errors') is not null then
    q := q || case when q = '' then '' else ' union all ' end
      || 'select ''error''::text, e.id, e.at, case e.message when ''ai report'' then ''ai'' else ''short'' end,'
      || ' case e.message when ''ai report'' then e.place else coalesce(substring(e.place from '' m=(.*)$''), e.place) end,'
      || ' case e.message when ''ai report'' then '''' else coalesce(substring(e.place from ''^k=(\S+)''), '''') end,'
      || ' e.device, e.version, false, e.place ~ ''(^| )c=\S'', h.at'
      || ' from public.client_errors e left join public.owner_handled h on h.src = ''error'' and h.ref = e.id'
      || ' where e.at >= $1 and e.message in (''ai report'', ''problem report'')';
  end if;
  if q = '' then return; end if;
  return query execute q using since;
end $$;

-- the four numbers on top and what the page needs to know first
create or replace function public.owner_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d0 timestamptz := public.owner_day0(); m0 timestamptz := public.owner_month0(); r jsonb;
begin
  perform public.owner_gate();
  select jsonb_build_object(
    'open', (select count(*) from public.owner_inbox(30) i where i.done_at is null),
    'late', (select count(*) from public.owner_inbox(30) i where i.done_at is null and i.at < now() - interval '24 hours'),
    'users_today', (select count(*) from (
        select d.owner as u from public.docs d where d.updated_at >= d0
        union select s.user_id from auth.sessions s
          where greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) >= d0) x),
    'accounts', (select count(*) from auth.users),
    'new_today', (select count(*) from auth.users u where u.created_at >= d0),
    'ai_month', (select coalesce(sum(c.cost), 0) from public.ai_calls c where c.at >= m0),
    'ai_calls_month', (select count(*) from public.ai_calls c where c.at >= m0),
    'revenue_month', null,
    'reports_table', to_regclass('public.problem_reports') is not null,
    'errors_table', to_regclass('public.client_errors') is not null,
    'server_now', now()) into r;
  return r;
end $$;

-- the reports: p_open true gives those not dealt with, the oldest first (the 24 hours run out first there);
-- false gives all of the last 30 days, the newest first
create or replace function public.owner_reports(p_open boolean, p_limit integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  perform public.owner_gate();
  select coalesce(jsonb_agg(to_jsonb(x) order by case when p_open then extract(epoch from x.at) else -extract(epoch from x.at) end), '[]'::jsonb) into r
  from (select i.* from public.owner_inbox(30) i where not p_open or i.done_at is null
        order by case when p_open then extract(epoch from i.at) else -extract(epoch from i.at) end
        limit greatest(1, least(coalesce(p_limit, 100), 300))) x;
  return r;
end $$;

-- one thing the page keeps hidden until the owner taps: 'shot' the picture of the page, 'contact' the e-mail the person
-- typed, 'room' the account that owns a reported room (e-mail, when it was made, banned until)
create or replace function public.owner_report_more(p_src text, p_id uuid, p_what text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v text; code text; who uuid; u jsonb;
begin
  perform public.owner_gate();
  if p_src = 'problem' and to_regclass('public.problem_reports') is not null then
    if p_what = 'shot' then execute 'select shot from public.problem_reports where id = $1' into v using p_id; return to_jsonb(v); end if;
    if p_what = 'contact' then execute 'select nullif(contact, '''') from public.problem_reports where id = $1' into v using p_id; return to_jsonb(v); end if;
    if p_what = 'room' then execute 'select substring(info from ''room=([A-Za-z0-9]+)'') from public.problem_reports where id = $1' into code using p_id; end if;
  elsif p_src = 'error' and to_regclass('public.client_errors') is not null then
    if p_what = 'contact' then
      execute 'select substring(place from ''(?:^| )c=(\S+)'') from public.client_errors where id = $1 and message = ''problem report''' into v using p_id;
      return to_jsonb(v);
    end if;
    if p_what = 'shot' then return 'null'::jsonb; end if;
  end if;
  if p_what <> 'room' or code is null then return 'null'::jsonb; end if;
  select s.owner into who from public.shares s where s.id = 'room-' || code;
  if who is null then return jsonb_build_object('room', code, 'found', false); end if;
  select to_jsonb(x) into u from auth.users x where x.id = who;
  return jsonb_build_object('room', code, 'found', true, 'email', u ->> 'email', 'since', u ->> 'created_at',
    'banned_until', u ->> 'banned_until', 'plan', public.plan_of(who),
    'reports', (select count(*) from public.owner_inbox(120) i where i.kind = 'content' and i.info like '%room=' || code || '%'));
end $$;

-- dealt with (p_done true) or back to not yet
create or replace function public.owner_report_done(p_src text, p_id uuid, p_done boolean) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform public.owner_gate();
  if p_src not in ('problem', 'error') or p_id is null then return false; end if;
  if p_done then
    insert into public.owner_handled (src, ref, by) values (p_src, p_id, auth.uid()) on conflict (src, ref) do nothing;
  else
    delete from public.owner_handled h where h.src = p_src and h.ref = p_id;
  end if;
  return true;
end $$;

-- how steady the app is over the last p_days days (client_errors without the reports): the errors seen most, the
-- unclean exits by release and by what was on screen (w= of the note), and a count a day
create or replace function public.owner_errors(p_days integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare since timestamptz := now() - make_interval(days => greatest(1, least(coalesce(p_days, 7), 90))); r jsonb;
begin
  perform public.owner_gate();
  if to_regclass('public.client_errors') is null then return jsonb_build_object('table', false); end if;
  execute $q$
    with e as (select * from public.client_errors where at >= $1 and message not in ('ai report', 'problem report'))
    select jsonb_build_object('table', true, 'days', $2,
      'errors', (select count(*) from e where message <> 'unclean exit'),
      'exits', (select count(*) from e where message = 'unclean exit'),
      'top', coalesce((select jsonb_agg(t order by t.n desc, t.last desc) from (
          select left(message, 160) as message, left(min(place), 160) as place, count(*) as n, max(at) as last,
            count(distinct device) as devices, string_agg(distinct version, ' ' order by version) as versions
          from e where message <> 'unclean exit' group by left(message, 160) order by count(*) desc, max(at) desc limit 25) t), '[]'::jsonb),
      'by_version', coalesce((select jsonb_agg(t order by t.last desc) from (
          select version, count(*) filter (where message = 'unclean exit') as exits, count(*) filter (where message <> 'unclean exit') as errors,
            max(at) as last
          from e group by version order by max(at) desc limit 12) t), '[]'::jsonb),
      'exit_where', coalesce((select jsonb_agg(t order by t.n desc) from (
          select coalesce(substring(place from '(?:^| )w=(\S+)'), '?') as w, count(*) as n
          from e where message = 'unclean exit' group by 1 order by 2 desc limit 12) t), '[]'::jsonb),
      'by_day', coalesce((select jsonb_agg(t order by t.day) from (
          select to_char(at at time zone 'Asia/Bangkok', 'YYYY-MM-DD') as day,
            count(*) filter (where message <> 'unclean exit') as errors, count(*) filter (where message = 'unclean exit') as exits
          from e group by 1) t), '[]'::jsonb))
  $q$ into r using since, extract(day from now() - since)::int;
  return r;
end $$;

-- how BURIN is used: accounts, new ones a day (14 days), accounts in use (a sign-in used or a notebook written),
-- plans, live rooms, homework, space. Totals only.
create or replace function public.owner_usage() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d0 timestamptz := public.owner_day0(); r jsonb;
begin
  perform public.owner_gate();
  with act as (
    select d.owner as u, d.updated_at as t from public.docs d where d.updated_at >= d0 - interval '29 days'
    union all
    select s.user_id, greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at'))
    from auth.sessions s where greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) >= d0 - interval '29 days'
  )
  select jsonb_build_object(
    'accounts', (select count(*) from auth.users),
    'confirmed', (select count(*) from auth.users u where u.email_confirmed_at is not null),
    'new_7', (select count(*) from auth.users u where u.created_at >= d0 - interval '6 days'),
    'new_30', (select count(*) from auth.users u where u.created_at >= d0 - interval '29 days'),
    'new_by_day', (select jsonb_agg(jsonb_build_object('day', to_char(g at time zone 'Asia/Bangkok', 'YYYY-MM-DD'),
        'n', (select count(*) from auth.users u where u.created_at >= g and u.created_at < g + interval '1 day')) order by g)
      from generate_series(d0 - interval '13 days', d0, interval '1 day') g),
    'active_1', (select count(distinct a.u) from act a where a.t >= d0),
    'active_7', (select count(distinct a.u) from act a where a.t >= d0 - interval '6 days'),
    'active_30', (select count(distinct a.u) from act a),
    'plans', (select coalesce(jsonb_object_agg(p.plan, p.n), '{}'::jsonb) from (
        select public.plan_of(u.id) as plan, count(*) as n from auth.users u group by 1) p),
    'rooms_now', (select count(distinct s.code) from public.room_seats s where s.at > now() - interval '3 minutes'),
    'learners_now', (select count(*) from public.room_seats s where s.at > now() - interval '3 minutes'),
    'rooms_new_7', (select count(*) from public.shares s where s.id like 'room-%' and s.created_at >= d0 - interval '6 days'),
    'rooms_all', (select count(*) from public.shares s where s.id like 'room-%'),
    'hw_7', (select count(*) from public.assignments a where a.created_at >= d0 - interval '6 days'),
    'hw_30', (select count(*) from public.assignments a where a.created_at >= d0 - interval '29 days'),
    'hw_open', (select count(*) from public.assignments a where public.hw_taking(a.open, a.due, a.data)),
    'subs_7', (select count(*) from public.submissions s where s.created_at >= d0 - interval '6 days'),
    'teachers_hw_30', (select count(distinct a.owner) from public.assignments a where a.created_at >= d0 - interval '29 days'),
    'bytes', (select coalesce(sum(x.docs_bytes + x.file_bytes + x.hw_bytes), 0) from public.account_usage x),
    'bytes_files', (select coalesce(sum(x.file_bytes), 0) from public.account_usage x),
    'bytes_top', (select coalesce(jsonb_agg(t.b order by t.b desc), '[]'::jsonb) from (
        select x.docs_bytes + x.file_bytes + x.hw_bytes as b from public.account_usage x order by 1 desc limit 5) t),
    'near_full', (select count(*) from public.account_usage x
        where public.quota_of(x.owner) > 0 and x.docs_bytes + x.file_bytes + x.hw_bytes >= 0.9 * public.quota_of(x.owner)),
    'ai_calls_7', (select count(*) from public.ai_calls c where c.at >= d0 - interval '6 days'),
    'ai_users_7', (select count(distinct c.owner) from public.ai_calls c where c.at >= d0 - interval '6 days'),
    'server_now', now()) into r;
  return r;
end $$;

-- for the server function "notify" only (service role): may one more e-mail go today (counted when it may), and how
-- many reports wait. { ok, sent, open, late }
create or replace function public.owner_mail_next() returns jsonb
language plpgsql security definer set search_path = public as $$
declare cap bigint := public.burin_num('owner_mail_day', 0); d date := (now() at time zone 'Asia/Bangkok')::date; k integer;
begin
  insert into public.owner_mail (day, n) values (d, 0) on conflict (day) do nothing;
  select m.n into k from public.owner_mail m where m.day = d for update;
  if cap > 0 and k < cap then
    update public.owner_mail m set n = m.n + 1, last = now() where m.day = d;
    k := k + 1;
  else
    cap := 0;
  end if;
  delete from public.owner_mail m where m.day < d - 60;
  return jsonb_build_object('ok', cap > 0, 'sent', k,
    'open', (select count(*) from public.owner_inbox(30) i where i.done_at is null),
    'late', (select count(*) from public.owner_inbox(30) i where i.done_at is null and i.at < now() - interval '24 hours'));
end $$;

revoke all on function public.owner_day0(), public.owner_month0(), public.owner_ok(), public.owner_gate(), public.owner_inbox(integer),
  public.owner_summary(), public.owner_reports(boolean, integer), public.owner_report_more(text, uuid, text),
  public.owner_report_done(text, uuid, boolean), public.owner_errors(integer), public.owner_usage(), public.owner_mail_next()
  from public, anon, authenticated;
grant execute on function public.owner_ok(), public.owner_summary(), public.owner_reports(boolean, integer),
  public.owner_report_more(text, uuid, text), public.owner_report_done(text, uuid, boolean), public.owner_errors(integer),
  public.owner_usage() to authenticated;
grant execute on function public.owner_mail_next() to service_role;

-- ======== 017_money.sql ========

-- 017_money.sql: income, costs and profit on the owner's page, and a summary e-mail every morning (task 4.5 session 2,
-- owner 9 Dec 2026). Builds on 009, 011, 012, 014, 016. Safe to run again. Deletes nothing.
--
-- Income is an estimate made from what the stores told the server function "store" (public.purchases): the price of
-- each product (store_products.price, satang, the price people pay in the store) at each date a subscription renews,
-- from the day it was bought (after its free trial, store_products.trial_days) up to the day it ends, or once for a
-- product bought once. Then the 7% VAT the stores pay to Thailand (owner_vat) and the store's share (owner_store_cut,
-- 15: the Small Business Program of Apple and the subscription rate of Google) come off. Sandbox purchases (TestFlight,
-- App Review, testers), purchases waiting for payment and refunded ones count nothing. The real money after the stores
-- is session 3 (the stores' sales reports).
-- Costs: what AI of BURIN cost (ai_calls) and the fixed costs the owner types on the page (owner_costs: Supabase, the
-- domain, the developer memberships...), in baht or dollars (owner_usd_thb, satang for a dollar).
-- Everything is read through owner_* functions that answer only an account in public.owners (016).

alter table public.store_products add column if not exists price integer;       -- satang, the price in the store (Thailand)
alter table public.store_products add column if not exists months integer;      -- a subscription renews every n months; empty: bought once
alter table public.store_products add column if not exists trial_days integer;  -- free days before the first payment
comment on column public.store_products.price is 'price in the store in satang, VAT included (017_money.sql); empty: not counted as income';
update public.store_products s set price = v.price, months = v.months, trial_days = v.trial
from (values
  ('com.burinwebapp.burin.presenter.month', 9900, 1, null),
  ('com.burinwebapp.burin.presenter.year', 89000, 12, null),
  ('com.burinwebapp.burin.creator.month', 19900, 1, 30),
  ('com.burinwebapp.burin.creator.year', 179000, 12, 30),
  ('com.burinwebapp.burin.lifetime', 299000, null, null),
  ('com.burinwebapp.burin.space20.year', 49000, 12, null),
  ('com.burinwebapp.burin.learner.month', 4900, 1, null),
  ('com.burinwebapp.burin.learner.year', 49000, 12, null),
  ('com.burinwebapp.burin.ai.month', 3900, 1, null),
  ('com.burinwebapp.burin.ai.year', 39000, 12, null)
) as v(product, price, months, trial)
where s.product = v.product and s.price is null;

insert into public.burin_settings (key, value, note) values
  ('owner_store_cut', '15', 'share the stores keep, in percent, for the income estimate of admin.html (017_money.sql)'),
  ('owner_vat', '7', 'VAT the stores pay out of the price, in percent (017_money.sql)'),
  ('owner_usd_thb', '3400', 'satang for one US dollar, for fixed costs in dollars on admin.html (017_money.sql)')
on conflict (key) do nothing;

-- the fixed costs the owner types on admin.html
create table if not exists public.owner_costs (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 80),
  amount numeric(12, 2) not null check (amount >= 0 and amount < 10000000),
  cur text not null default 'THB' check (cur in ('THB', 'USD')),
  every text not null default 'month' check (every in ('month', 'year', 'once')),
  since date not null default ((now() at time zone 'Asia/Bangkok')::date),
  until date,
  created_at timestamptz not null default now()
);
comment on table public.owner_costs is 'fixed costs of BURIN the owner types on admin.html (017_money.sql): every month, every year (a twelfth a month) or once';
alter table public.owner_costs enable row level security;
revoke all on public.owner_costs from anon, authenticated;

-- mornings the summary e-mail went (the schedule may call twice; one e-mail a day)
create table if not exists public.owner_daily_sent (
  day date primary key,
  at timestamptz not null default now()
);
alter table public.owner_daily_sent enable row level security;
revoke all on public.owner_daily_sent from anon, authenticated;

create or replace function public.owner_rate(p_key text, p_default numeric) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(case when public.burin_setting(p_key) ~ '^[0-9]{1,9}(\.[0-9]{1,4})?$' then public.burin_setting(p_key)::numeric end, p_default);
$$;

-- what one satang of price leaves after VAT and the store's share
create or replace function public.owner_keep() returns numeric
language sql stable security definer set search_path = public as $$
  select (100.0 / (100 + public.owner_rate('owner_vat', 7))) * ((100 - least(100, public.owner_rate('owner_store_cut', 15))) / 100.0);
$$;

-- every payment the purchases imply up to now (an estimate, see the top of this file)
create or replace function public.owner_charges()
returns table (product text, kind text, plan text, months integer, price integer, at timestamptz, owner uuid)
language sql stable security definer set search_path = public as $$
  with p as (
    select pu.owner, pu.product, s.kind, s.plan, s.months, s.price,
      pu.first_at + make_interval(days => coalesce(s.trial_days, 0)) as anchor,
      least(coalesce(pu.until, 'infinity'::timestamptz), now(),
        case when pu.state = 'replaced' then pu.updated_at else 'infinity'::timestamptz end) as stop
    from public.purchases pu join public.store_products s on s.product = pu.product
    where pu.env <> 'sandbox' and pu.state not in ('revoked', 'pending') and s.price is not null
  )
  select p.product, p.kind, p.plan, p.months, p.price, p.anchor + make_interval(months => g * coalesce(p.months, 0)), p.owner
  from p cross join lateral generate_series(0, case when coalesce(p.months, 0) <= 0 then 0
      else greatest(0, ceil(extract(epoch from (p.stop - p.anchor)) / 86400.0 / 28 / p.months)::int) end) g
  where p.anchor + make_interval(months => g * coalesce(p.months, 0)) < p.stop;
$$;

-- the fixed costs of one month in baht (a month that starts at p_m0, Thai time)
create or replace function public.owner_fixed(p_m0 timestamptz) returns numeric
language sql stable security definer set search_path = public as $$
  with m as (select (p_m0 at time zone 'Asia/Bangkok')::date as d0, ((p_m0 at time zone 'Asia/Bangkok') + interval '1 month')::date as d1)
  select coalesce(sum(case c.every when 'month' then c.amount when 'year' then c.amount / 12
      else case when c.since >= m.d0 and c.since < m.d1 then c.amount else 0 end end
    * case when c.cur = 'USD' then public.owner_rate('owner_usd_thb', 3400) / 100 else 1 end), 0)
  from public.owner_costs c, m
  where c.since < m.d1 and (c.until is null or c.until >= m.d0);
$$;

-- income, costs and profit of the last p_months months (this month last), and what is going on now. No gate here:
-- owner_money() and owner_daily() call it.
create or replace function public.owner_money_of(p_months integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  m0 timestamptz := public.owner_month0(); n integer := greatest(1, least(coalesce(p_months, 12), 36));
  k numeric := public.owner_keep(); r jsonb;
begin
  with ch as (select * from public.owner_charges()),
  ms as (
    select (lm at time zone 'Asia/Bangkok') as a, ((lm + interval '1 month') at time zone 'Asia/Bangkok') as b, to_char(lm, 'YYYY-MM') as m
    from generate_series((m0 at time zone 'Asia/Bangkok') - make_interval(months => n - 1), (m0 at time zone 'Asia/Bangkok'), interval '1 month') lm
  ),
  rows as (
    select ms.m, ms.a,
      round(coalesce((select sum(c.price) from ch c where c.at >= ms.a and c.at < ms.b), 0) / 100.0, 2) as gross,
      round(coalesce((select sum(c.price) from ch c where c.at >= ms.a and c.at < ms.b), 0) * k / 100.0, 2) as net,
      (select count(*) from ch c where c.at >= ms.a and c.at < ms.b) as sales,
      round(coalesce((select sum(x.cost) from public.ai_calls x where x.at >= ms.a and x.at < ms.b), 0) / 100.0, 2) as ai,
      round(public.owner_fixed(ms.a), 2) as fixed
    from ms
  ),
  live as (
    select pu.*, s.kind, s.plan, s.months, s.price from public.purchases pu join public.store_products s on s.product = pu.product
    where pu.env <> 'sandbox' and public.purchase_live(pu)
  )
  select jsonb_build_object(
    'months', (select jsonb_agg(jsonb_build_object('m', x.m, 'gross', x.gross, 'net', x.net, 'sales', x.sales, 'ai', x.ai,
        'fixed', x.fixed, 'profit', x.net - x.ai - x.fixed) order by x.a) from rows x),
    'subs', coalesce((select jsonb_agg(t order by t.kind, t.plan, t.months) from (
        select l.kind, l.plan, l.months, count(*) as n, count(*) filter (where l.trial) as trials,
          count(*) filter (where l.renews is false) as ending, count(*) filter (where l.state = 'grace') as grace
        from live l where l.months is not null group by l.kind, l.plan, l.months) t), '[]'::jsonb),
    'mrr', round(coalesce((select sum(l.price::numeric / l.months) from live l where l.months is not null and not l.trial and l.price is not null), 0) * k / 100.0, 2),
    'payers', (select count(distinct l.owner) from live l where not l.trial),
    'life', (select count(*) from public.purchases pu join public.store_products s on s.product = pu.product
        where s.kind = 'life' and pu.env <> 'sandbox' and pu.state not in ('revoked', 'pending')),
    'life_max', public.burin_num('life_max', 0),
    'new_month', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.first_at >= m0),
    'trials_month', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.first_at >= m0 and pu.trial),
    'cancel_month', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.renews is false and pu.updated_at >= m0),
    'ended_month', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.state = 'expired' and pu.until >= m0 and pu.until < now()),
    'refunds_month', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.state = 'revoked' and pu.updated_at >= m0),
    'refunds_baht', round(coalesce((select sum(s.price) from public.purchases pu join public.store_products s on s.product = pu.product
        where pu.env <> 'sandbox' and pu.state = 'revoked' and pu.updated_at >= m0), 0) / 100.0, 2),
    'pending', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.state = 'pending'),
    'sandbox', (select count(*) from public.purchases pu where pu.env = 'sandbox'),
    'ai_paid', round(coalesce((select sum(x.cost) from public.ai_calls x where x.at >= m0 and x.paid), 0) / 100.0, 2),
    'ai_free', round(coalesce((select sum(x.cost) from public.ai_calls x where x.at >= m0 and not x.paid), 0) / 100.0, 2),
    'ai_calls', (select count(*) from public.ai_calls x where x.at >= m0),
    'ai_pool', round(public.burin_num('ai_free_pool', 0) / 100.0, 2),
    'costs', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'amount', c.amount, 'cur', c.cur, 'every', c.every,
        'since', c.since, 'until', c.until) order by c.since, c.name) from public.owner_costs c), '[]'::jsonb),
    'cut', public.owner_rate('owner_store_cut', 15), 'vat', public.owner_rate('owner_vat', 7),
    'usd', public.owner_rate('owner_usd_thb', 3400) / 100,
    'server_now', now()) into r;
  return r;
end $$;

create or replace function public.owner_money(p_months integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.owner_gate();
  return public.owner_money_of(p_months);
end $$;

-- add or change a fixed cost: { id (empty: new), name, amount, cur, every, since, until }; answers its id
create or replace function public.owner_cost_save(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid := nullif(p ->> 'id', '')::uuid; v_name text := btrim(coalesce(p ->> 'name', ''));
begin
  perform public.owner_gate();
  if v_name = '' then raise exception 'BURIN_COST' using errcode = '22023', hint = 'name'; end if;
  if v_id is null then
    insert into public.owner_costs (name, amount, cur, every, since, until)
    values (left(v_name, 80), (p ->> 'amount')::numeric, coalesce(nullif(p ->> 'cur', ''), 'THB'), coalesce(nullif(p ->> 'every', ''), 'month'),
      coalesce(nullif(p ->> 'since', '')::date, (now() at time zone 'Asia/Bangkok')::date), nullif(p ->> 'until', '')::date)
    returning id into v_id;
  else
    update public.owner_costs set name = left(v_name, 80), amount = (p ->> 'amount')::numeric, cur = coalesce(nullif(p ->> 'cur', ''), 'THB'),
      every = coalesce(nullif(p ->> 'every', ''), 'month'), since = coalesce(nullif(p ->> 'since', '')::date, since), until = nullif(p ->> 'until', '')::date
    where id = v_id;
    if not found then raise exception 'BURIN_COST' using errcode = '22023', hint = 'id'; end if;
  end if;
  return v_id;
end $$;

create or replace function public.owner_cost_del(p_id uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform public.owner_gate();
  delete from public.owner_costs where id = p_id;
  return found;
end $$;

-- 016's, with the income of this month (after VAT and the store's share, baht)
create or replace function public.owner_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d0 timestamptz := public.owner_day0(); m0 timestamptz := public.owner_month0(); r jsonb;
begin
  perform public.owner_gate();
  select jsonb_build_object(
    'open', (select count(*) from public.owner_inbox(30) i where i.done_at is null),
    'late', (select count(*) from public.owner_inbox(30) i where i.done_at is null and i.at < now() - interval '24 hours'),
    'users_today', (select count(*) from (
        select d.owner as u from public.docs d where d.updated_at >= d0
        union select s.user_id from auth.sessions s
          where greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) >= d0) x),
    'accounts', (select count(*) from auth.users),
    'new_today', (select count(*) from auth.users u where u.created_at >= d0),
    'ai_month', (select coalesce(sum(c.cost), 0) from public.ai_calls c where c.at >= m0),
    'ai_calls_month', (select count(*) from public.ai_calls c where c.at >= m0),
    'revenue_month', round(coalesce((select sum(c.price) from public.owner_charges() c where c.at >= m0), 0) * public.owner_keep() / 100.0, 2),
    'reports_table', to_regclass('public.problem_reports') is not null,
    'errors_table', to_regclass('public.client_errors') is not null,
    'server_now', now()) into r;
  return r;
end $$;

-- for the server function "notify" only (service role), once each morning: yesterday and this month in numbers.
-- ok false: the e-mail of today went already (the schedule called again).
create or replace function public.owner_daily() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  d0 timestamptz := public.owner_day0(); y0 timestamptz := public.owner_day0() - interval '1 day';
  v_day date := (now() at time zone 'Asia/Bangkok')::date; got date; e jsonb := '{}'::jsonb; mo jsonb; cur jsonb;
begin
  insert into public.owner_daily_sent (day) values (v_day) on conflict do nothing returning owner_daily_sent.day into got;
  delete from public.owner_daily_sent s where s.day < v_day - 60;
  if got is null then return jsonb_build_object('ok', false); end if;
  if to_regclass('public.client_errors') is not null then
    execute $q$ select jsonb_build_object(
        'errors', count(*) filter (where message not in ('ai report', 'problem report', 'unclean exit')),
        'exits', count(*) filter (where message = 'unclean exit'))
      from public.client_errors where at >= $1 and at < $2 $q$ into e using y0, d0;
  end if;
  mo := public.owner_money_of(1);
  cur := mo -> 'months' -> 0;
  return jsonb_build_object('ok', true, 'day', to_char(y0 at time zone 'Asia/Bangkok', 'YYYY-MM-DD'),
    'accounts', (select count(*) from auth.users),
    'new_accounts', (select count(*) from auth.users u where u.created_at >= y0 and u.created_at < d0),
    'active', (select count(*) from (
        select d.owner from public.docs d where d.updated_at >= y0 and d.updated_at < d0
        union select s.user_id from auth.sessions s
          where greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) >= y0
            and greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) < d0) x),
    'reports', (select count(*) from public.owner_inbox(2) i where i.at >= y0 and i.at < d0),
    'open', (select count(*) from public.owner_inbox(30) i where i.done_at is null),
    'late', (select count(*) from public.owner_inbox(30) i where i.done_at is null and i.at < now() - interval '24 hours'),
    'errors', coalesce((e ->> 'errors')::int, 0), 'exits', coalesce((e ->> 'exits')::int, 0), 'errors_table', e <> '{}'::jsonb,
    'bought', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.first_at >= y0 and pu.first_at < d0),
    'refunds', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.state = 'revoked' and pu.updated_at >= y0 and pu.updated_at < d0),
    'ai_yday', round(coalesce((select sum(x.cost) from public.ai_calls x where x.at >= y0 and x.at < d0), 0) / 100.0, 2),
    'net_month', cur -> 'net', 'ai_month', cur -> 'ai', 'fixed_month', cur -> 'fixed', 'profit_month', cur -> 'profit',
    'payers', mo -> 'payers', 'mrr', mo -> 'mrr');
end $$;

revoke all on function public.owner_rate(text, numeric), public.owner_keep(), public.owner_charges(), public.owner_fixed(timestamptz),
  public.owner_money_of(integer), public.owner_money(integer), public.owner_cost_save(jsonb), public.owner_cost_del(uuid),
  public.owner_summary(), public.owner_daily()
  from public, anon, authenticated;
grant execute on function public.owner_money(integer), public.owner_cost_save(jsonb), public.owner_cost_del(uuid), public.owner_summary() to authenticated;
grant execute on function public.owner_daily() to service_role;

-- ======== 018_usage.sql ========

-- 018_usage.sql: how people really use BURIN (task 5.2, owner asked 25 Nov and 10 Dec 2026, chose 10 Dec 2026: on unless
-- the person turns it off). Builds on 002, 016, 017. Safe to run again. Deletes nothing.
--
-- The app of a signed-in account of the site's cloud (not a learner, not a screen that only shows) counts in the device:
-- names of things and numbers only (which button, which AI task, where a plan stopped it, pen or finger, how long the app
-- took to open). Never notebook content, names, codes or text. Once a day it sends the days before today, one row per
-- account and day (usage_put). The person can turn it off in the app (usage_off deletes what was sent).
-- After 30 days of use the app asks once how likely the person is to recommend BURIN (usage_nps, a score and the words
-- the person chose to write).
-- Nobody reads these rows but the owner's page, through owner_behavior() (016's gate), in totals.

create table if not exists public.usage_days (
  owner uuid not null references auth.users (id) on delete cascade,
  day date not null,
  ev jsonb not null default '{}'::jsonb,
  meta jsonb not null default '{}'::jsonb,
  at timestamptz not null default now(),
  primary key (owner, day)
);
comment on table public.usage_days is 'what an account used on a day, names and counts only (018_usage.sql); sent by the app once a day';
create index if not exists usage_days_day on public.usage_days (day);
alter table public.usage_days enable row level security;
revoke all on public.usage_days from anon, authenticated;

create table if not exists public.usage_nps (
  owner uuid primary key references auth.users (id) on delete cascade,
  score integer not null check (score between 0 and 10),
  why text not null default '' check (char_length(why) <= 500),
  at timestamptz not null default now()
);
comment on table public.usage_nps is 'how likely an account is to recommend BURIN, asked once after 30 days (018_usage.sql)';
alter table public.usage_nps enable row level security;
revoke all on public.usage_nps from anon, authenticated;

-- what a button is called, for the owner's page (first writer keeps it; the label of the app's own button)
create table if not exists public.usage_labels (
  id text primary key check (char_length(id) <= 40),
  label text not null check (char_length(label) <= 40),
  at timestamptz not null default now()
);
alter table public.usage_labels enable row level security;
revoke all on public.usage_labels from anon, authenticated;

-- the counts of one day of the signed-in account, added to what that day already has. Names are short words of
-- letters, digits and : _ . - only; at most 300 a day; counts 0 to 100000. meta: v (release), os, plan, home, boot (ms).
create or replace function public.usage_put(p_day date, p_ev jsonb, p_meta jsonb, p_labels jsonb default '{}'::jsonb) returns boolean
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); clean jsonb := '{}'::jsonb; m jsonb := '{}'::jsonb; k text; v jsonb; n integer := 0; old jsonb;
begin
  if me is null then raise exception 'BURIN_USAGE' using errcode = '42501', hint = 'signin'; end if;
  if p_day is null or p_day > (now() at time zone 'Asia/Bangkok')::date + 1 or p_day < (now() at time zone 'Asia/Bangkok')::date - 40 then return false; end if;
  if jsonb_typeof(p_ev) <> 'object' then return false; end if;
  for k, v in select * from jsonb_each(p_ev) loop
    exit when n >= 300;
    if k ~ '^[A-Za-z0-9:_.-]{1,40}$' and jsonb_typeof(v) = 'number' and (v #>> '{}')::numeric between 0 and 100000 then
      clean := clean || jsonb_build_object(k, floor((v #>> '{}')::numeric)::int); n := n + 1;
    end if;
  end loop;
  if jsonb_typeof(p_meta) = 'object' then
    m := jsonb_strip_nulls(jsonb_build_object(
      'v', left(regexp_replace(coalesce(p_meta ->> 'v', ''), '[^A-Za-z0-9._-]', '', 'g'), 40),
      'os', left(regexp_replace(coalesce(p_meta ->> 'os', ''), '[^A-Za-z0-9 ._-]', '', 'g'), 30),
      'plan', case when p_meta ->> 'plan' in ('free', 'learner', 'presenter', 'creator') then p_meta ->> 'plan' end,
      'home', case when p_meta ->> 'home' in ('home', 'browser', 'app') then p_meta ->> 'home' end,
      'boot', case when coalesce(p_meta ->> 'boot', '') ~ '^[0-9]{1,6}$' then (p_meta ->> 'boot')::int end));
  end if;
  select u.ev into old from public.usage_days u where u.owner = me and u.day = p_day;
  if old is not null then
    select coalesce(jsonb_object_agg(key, least(100000, coalesce((old ->> key)::int, 0) + coalesce((clean ->> key)::int, 0))), '{}'::jsonb) into clean
    from (select jsonb_object_keys(old) as key union select jsonb_object_keys(clean)) ks;
  end if;
  insert into public.usage_days (owner, day, ev, meta) values (me, p_day, clean, m)
  on conflict (owner, day) do update set ev = excluded.ev, meta = public.usage_days.meta || excluded.meta, at = now();
  delete from public.usage_days where owner = me and day < (now() at time zone 'Asia/Bangkok')::date - 400; -- kept 400 days (policy)
  if jsonb_typeof(p_labels) = 'object' then
    insert into public.usage_labels (id, label)
    select l.key, left(regexp_replace(l.value #>> '{}', '\s+', ' ', 'g'), 40) from jsonb_each(p_labels) l
    where l.key ~ '^[A-Za-z][A-Za-z0-9_-]{1,39}$' and jsonb_typeof(l.value) = 'string' and char_length(btrim(l.value #>> '{}')) between 1 and 40
    limit 60
    on conflict (id) do nothing;
  end if;
  return true;
end $$;

-- the answer of the one question (a second answer replaces the first)
create or replace function public.usage_nps_put(p_score integer, p_why text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'BURIN_USAGE' using errcode = '42501', hint = 'signin'; end if;
  if p_score is null or p_score < 0 or p_score > 10 then return false; end if;
  insert into public.usage_nps (owner, score, why) values (auth.uid(), p_score, left(coalesce(p_why, ''), 500))
  on conflict (owner) do update set score = excluded.score, why = excluded.why, at = now();
  return true;
end $$;

-- for the app: how old the account is (days) and whether it answered the question
create or replace function public.usage_me() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('age', (select floor(extract(epoch from now() - u.created_at) / 86400)::int from auth.users u where u.id = auth.uid()),
    'nps', (select n.at from public.usage_nps n where n.owner = auth.uid()));
$$;

-- turned off in the app: what was sent goes away
create or replace function public.usage_off() returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return false; end if;
  delete from public.usage_days where owner = auth.uid();
  return true;
end $$;

-- the owner's page: totals of the last p_weeks weeks
create or replace function public.owner_behavior(p_weeks integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare w integer := greatest(1, least(coalesce(p_weeks, 4), 26)); d0 date := (now() at time zone 'Asia/Bangkok')::date;
  since date; r jsonb;
begin
  perform public.owner_gate();
  since := d0 - w * 7;
  with u as (select * from public.usage_days x where x.day >= since and x.day < d0),
  e as (select u.owner, u.day, k.key, (k.value #>> '{}')::int as n from u cross join lateral jsonb_each(u.ev) k),
  people as (select count(distinct owner) as n from u),
  fresh as (select x.id, x.created_at from auth.users x where x.created_at >= now() - interval '90 days')
  select jsonb_build_object(
    'weeks', w, 'from', since, 'to', d0 - 1,
    'senders', (select n from people),
    'accounts', (select count(*) from auth.users),
    'features', coalesce((select jsonb_agg(t order by t.users desc, t.n desc) from (
        select e.key, count(distinct e.owner) as users, sum(e.n) as n, max(l.label) as label
        from e left join public.usage_labels l on l.id = substring(e.key from 3)
        where e.key !~ '^(wall|perf|up):' group by e.key order by count(distinct e.owner) desc, sum(e.n) desc limit 60) t), '[]'::jsonb),
    'walls', coalesce((select jsonb_agg(t order by t.users desc) from (
        select substring(e.key from 6) as name, count(distinct e.owner) as users, sum(e.n) as n from e where e.key like 'wall:%' group by 1) t), '[]'::jsonb),
    'input', coalesce((select jsonb_object_agg(t.k, t.users) from (
        select substring(e.key from 4) as k, count(distinct e.owner) as users from e where e.key like 'up:%' group by 1) t), '{}'::jsonb),
    'weekly', coalesce((select jsonb_agg(t order by t.wk) from (
        select (u.day - ((u.day - since) % 7)) as wk, count(distinct u.owner) as users,
          count(distinct u.owner) filter (where coalesce((u.ev ->> 'up:pen')::int, 0) + coalesce((u.ev ->> 'up:touch')::int, 0) + coalesce((u.ev ->> 'up:mouse')::int, 0) >= 20) as writers
        from u group by 1) t), '[]'::jsonb),
    'plans', coalesce((select jsonb_object_agg(t.plan, t.users) from (
        select coalesce(u.meta ->> 'plan', '?') as plan, count(distinct u.owner) as users from u group by 1) t), '{}'::jsonb),
    'os', coalesce((select jsonb_agg(t order by t.users desc) from (
        select coalesce(nullif(split_part(u.meta ->> 'os', ' ', 1), ''), '?') as os, count(distinct u.owner) as users,
          percentile_disc(0.5) within group (order by (u.meta ->> 'boot')::int) as boot50,
          percentile_disc(0.9) within group (order by (u.meta ->> 'boot')::int) as boot90
        from u group by 1) t), '[]'::jsonb),
    'funnel', jsonb_build_object(
        'signed', (select count(*) from fresh),
        'notebook', (select count(*) from fresh f where exists (select 1 from public.docs d where d.owner = f.id and d.path ~ '^notebooks/[^/]+$' and coalesce(d.data ->> 'from', '') !~ '^(class|lecture)-' and coalesce(d.data ->> 'sample', '') <> '1')),
        'pages10', (select count(*) from fresh f where (select count(*) from public.docs d where d.owner = f.id and d.path ~ '^pages/[^/]+$') >= 10),
        'live', (select count(*) from fresh f where exists (select 1 from public.shares s where s.owner = f.id and s.id like 'room-%')),
        'homework', (select count(*) from fresh f where exists (select 1 from public.assignments a where a.owner = f.id)),
        'bought', (select count(*) from fresh f where exists (select 1 from public.purchases p where p.owner = f.id and p.env <> 'sandbox' and p.state not in ('pending', 'revoked')))),
    'cohorts', coalesce((select jsonb_agg(t order by t.m) from (
        select to_char(x.created_at at time zone 'Asia/Bangkok', 'YYYY-MM') as m, count(*) as n,
          count(*) filter (where exists (select 1 from public.usage_days y where y.owner = x.id)) as senders,
          count(*) filter (where exists (select 1 from public.usage_days y where y.owner = x.id and y.day between (x.created_at at time zone 'Asia/Bangkok')::date + 7 and (x.created_at at time zone 'Asia/Bangkok')::date + 30)) as m1,
          count(*) filter (where exists (select 1 from public.usage_days y where y.owner = x.id and y.day between (x.created_at at time zone 'Asia/Bangkok')::date + 31 and (x.created_at at time zone 'Asia/Bangkok')::date + 60)) as m2,
          count(*) filter (where exists (select 1 from public.usage_days y where y.owner = x.id and y.day between (x.created_at at time zone 'Asia/Bangkok')::date + 61 and (x.created_at at time zone 'Asia/Bangkok')::date + 90)) as m3,
          count(*) filter (where x.created_at < now() - interval '31 days') as e1, count(*) filter (where x.created_at < now() - interval '61 days') as e2,
          count(*) filter (where x.created_at < now() - interval '91 days') as e3
        from auth.users x where x.created_at >= date_trunc('month', now() at time zone 'Asia/Bangkok') - interval '5 months'
        group by 1) t), '[]'::jsonb),
    'nps', jsonb_build_object(
        'n', (select count(*) from public.usage_nps),
        'promoters', (select count(*) from public.usage_nps where score >= 9),
        'passives', (select count(*) from public.usage_nps where score between 7 and 8),
        'detractors', (select count(*) from public.usage_nps where score <= 6),
        'recent', coalesce((select jsonb_agg(t order by t.at desc) from (
            select n.score, n.why, n.at, public.plan_of(n.owner) as plan from public.usage_nps n where n.why <> '' order by n.at desc limit 30) t), '[]'::jsonb)),
    'server_now', now()) into r;
  return r;
end $$;

revoke all on function public.usage_put(date, jsonb, jsonb, jsonb), public.usage_nps_put(integer, text), public.usage_me(), public.usage_off(),
  public.owner_behavior(integer) from public, anon, authenticated;
grant execute on function public.usage_put(date, jsonb, jsonb, jsonb), public.usage_nps_put(integer, text), public.usage_me(), public.usage_off(),
  public.owner_behavior(integer) to authenticated;

-- ======== 019_cost.sql ========

-- 019_cost.sql: how fast the writing is on real devices and what each account costs (task 5.2 session 2, 12 Dec 2026).
-- Builds on 002, 014, 016, 018. Safe to run again. Deletes nothing. Adds one function for the owner's page.
--
-- The app (switch "uzcost") adds to the day's counts of 018, under names that start with perf: (owner_behavior leaves
-- them out of the list of what is used):
--   perf:ink16 perf:ink33 perf:ink50 perf:ink100 perf:ink200 perf:ink999  how long a pen or finger move waited for the
--       next frame on the screen, at most one sample a second while writing, counted in those buckets of milliseconds
--   perf:lv perf:lvkb    messages a teacher sent into a live room, and about how many KB
--   perf:exp perf:expkb  files exported, and their KB
-- Space comes from account_usage (002) and the cost of AI of BURIN from ai_calls (014), both already in the database.
-- owner_cost() answers totals only: no account id, e-mail or name.

create or replace function public.owner_cost(p_weeks integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare w integer := greatest(1, least(coalesce(p_weeks, 4), 26)); d0 date := (now() at time zone 'Asia/Bangkok')::date;
  since date; r jsonb;
begin
  perform public.owner_gate();
  since := d0 - w * 7;
  with u as (select * from public.usage_days x where x.day >= since and x.day < d0),
  per as (select u.owner,
      sum(coalesce((u.ev ->> 'perf:lv')::bigint, 0)) as lv, sum(coalesce((u.ev ->> 'perf:lvkb')::bigint, 0)) as lvkb,
      sum(coalesce((u.ev ->> 'perf:exp')::bigint, 0)) as ex, sum(coalesce((u.ev ->> 'perf:expkb')::bigint, 0)) as exkb
    from u group by u.owner),
  ink as (select coalesce(nullif(split_part(u.meta ->> 'os', ' ', 1), ''), '?') as os, u.owner,
      coalesce((u.ev ->> 'perf:ink16')::bigint, 0) as b16, coalesce((u.ev ->> 'perf:ink33')::bigint, 0) as b33,
      coalesce((u.ev ->> 'perf:ink50')::bigint, 0) as b50, coalesce((u.ev ->> 'perf:ink100')::bigint, 0) as b100,
      coalesce((u.ev ->> 'perf:ink200')::bigint, 0) as b200, coalesce((u.ev ->> 'perf:ink999')::bigint, 0) as b999
    from u),
  sp as (select a.owner, a.docs_bytes + a.file_bytes + a.hw_bytes as b, public.plan_of(a.owner) as plan
    from public.account_usage a where a.docs_bytes + a.file_bytes + a.hw_bytes > 0),
  ai as (select c.owner, sum(c.cost) as cost, count(*) as n from public.ai_calls c
    where c.at >= (since::timestamp at time zone 'Asia/Bangkok') and c.at < (d0::timestamp at time zone 'Asia/Bangkok') group by c.owner)
  select jsonb_build_object(
    'weeks', w, 'from', since, 'to', d0 - 1,
    'ink', coalesce((select jsonb_agg(t order by t.n desc) from (
        select i.os, count(distinct i.owner) filter (where i.b16 + i.b33 + i.b50 + i.b100 + i.b200 + i.b999 > 0) as users,
          sum(i.b16 + i.b33 + i.b50 + i.b100 + i.b200 + i.b999) as n,
          jsonb_build_array(sum(i.b16), sum(i.b33), sum(i.b50), sum(i.b100), sum(i.b200), sum(i.b999)) as b
        from ink i group by i.os having sum(i.b16 + i.b33 + i.b50 + i.b100 + i.b200 + i.b999) > 0) t), '[]'::jsonb),
    'live', (select jsonb_build_object('users', count(*), 'msgs', coalesce(sum(p.lv), 0), 'kb', coalesce(sum(p.lvkb), 0),
        'kb50', percentile_disc(0.5) within group (order by p.lvkb), 'kb90', percentile_disc(0.9) within group (order by p.lvkb), 'kbmax', max(p.lvkb))
      from per p where p.lv > 0),
    'export', (select jsonb_build_object('users', count(*), 'files', coalesce(sum(p.ex), 0), 'kb', coalesce(sum(p.exkb), 0),
        'kb90', percentile_disc(0.9) within group (order by p.exkb), 'kbmax', max(p.exkb))
      from per p where p.ex > 0),
    'space', (select jsonb_build_object('users', count(*), 'bytes', coalesce(sum(s.b), 0),
        'b50', percentile_disc(0.5) within group (order by s.b), 'b90', percentile_disc(0.9) within group (order by s.b), 'bmax', max(s.b),
        'plans', coalesce((select jsonb_object_agg(q.plan, jsonb_build_object('users', q.users, 'avg', q.avg)) from (
            select s2.plan, count(*) as users, round(avg(s2.b)) as avg from sp s2 group by s2.plan) q), '{}'::jsonb))
      from sp s),
    'ai', (select jsonb_build_object('users', count(*), 'calls', coalesce(sum(a.n), 0), 'cost', coalesce(round(sum(a.cost)), 0),
        'cost50', round(percentile_disc(0.5) within group (order by a.cost)), 'cost90', round(percentile_disc(0.9) within group (order by a.cost)),
        'costmax', round(max(a.cost)))
      from ai a),
    'server_now', now()) into r;
  return r;
end $$;

revoke all on function public.owner_cost(integer) from public, anon, authenticated;
grant execute on function public.owner_cost(integer) to authenticated;

-- ======== 020_live.sql ========

-- 020_live.sql: how many messages a live room costs (task 2.10, 12 Dec 2026). Builds on 019. Safe to run again. Deletes nothing.
--
-- The realtime service counts a message once for every screen it reaches. The app (switches "uzcost" and "livebatch")
-- adds to the day's counts of 018:
--   perf:lvr   the screens the teacher's live messages reached (learners and room displays at the time), in hundreds
-- owner_cost() of 019 is replaced by the same function that also answers live.rcv (messages received, an estimate of
-- what the realtime service counts) and live.rcv90. Totals only: no account id, e-mail or name.

create or replace function public.owner_cost(p_weeks integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare w integer := greatest(1, least(coalesce(p_weeks, 4), 26)); d0 date := (now() at time zone 'Asia/Bangkok')::date;
  since date; r jsonb;
begin
  perform public.owner_gate();
  since := d0 - w * 7;
  with u as (select * from public.usage_days x where x.day >= since and x.day < d0),
  per as (select u.owner,
      sum(coalesce((u.ev ->> 'perf:lv')::bigint, 0)) as lv, sum(coalesce((u.ev ->> 'perf:lvkb')::bigint, 0)) as lvkb,
      sum(coalesce((u.ev ->> 'perf:lvr')::bigint, 0)) * 100 as lvr,
      sum(coalesce((u.ev ->> 'perf:exp')::bigint, 0)) as ex, sum(coalesce((u.ev ->> 'perf:expkb')::bigint, 0)) as exkb
    from u group by u.owner),
  ink as (select coalesce(nullif(split_part(u.meta ->> 'os', ' ', 1), ''), '?') as os, u.owner,
      coalesce((u.ev ->> 'perf:ink16')::bigint, 0) as b16, coalesce((u.ev ->> 'perf:ink33')::bigint, 0) as b33,
      coalesce((u.ev ->> 'perf:ink50')::bigint, 0) as b50, coalesce((u.ev ->> 'perf:ink100')::bigint, 0) as b100,
      coalesce((u.ev ->> 'perf:ink200')::bigint, 0) as b200, coalesce((u.ev ->> 'perf:ink999')::bigint, 0) as b999
    from u),
  sp as (select a.owner, a.docs_bytes + a.file_bytes + a.hw_bytes as b, public.plan_of(a.owner) as plan
    from public.account_usage a where a.docs_bytes + a.file_bytes + a.hw_bytes > 0),
  ai as (select c.owner, sum(c.cost) as cost, count(*) as n from public.ai_calls c
    where c.at >= (since::timestamp at time zone 'Asia/Bangkok') and c.at < (d0::timestamp at time zone 'Asia/Bangkok') group by c.owner)
  select jsonb_build_object(
    'weeks', w, 'from', since, 'to', d0 - 1,
    'ink', coalesce((select jsonb_agg(t order by t.n desc) from (
        select i.os, count(distinct i.owner) filter (where i.b16 + i.b33 + i.b50 + i.b100 + i.b200 + i.b999 > 0) as users,
          sum(i.b16 + i.b33 + i.b50 + i.b100 + i.b200 + i.b999) as n,
          jsonb_build_array(sum(i.b16), sum(i.b33), sum(i.b50), sum(i.b100), sum(i.b200), sum(i.b999)) as b
        from ink i group by i.os having sum(i.b16 + i.b33 + i.b50 + i.b100 + i.b200 + i.b999) > 0) t), '[]'::jsonb),
    'live', (select jsonb_build_object('users', count(*), 'msgs', coalesce(sum(p.lv), 0), 'kb', coalesce(sum(p.lvkb), 0),
        'kb50', percentile_disc(0.5) within group (order by p.lvkb), 'kb90', percentile_disc(0.9) within group (order by p.lvkb), 'kbmax', max(p.lvkb),
        'rcv', coalesce(sum(p.lvr), 0), 'rcv90', percentile_disc(0.9) within group (order by p.lvr))
      from per p where p.lv > 0),
    'export', (select jsonb_build_object('users', count(*), 'files', coalesce(sum(p.ex), 0), 'kb', coalesce(sum(p.exkb), 0),
        'kb90', percentile_disc(0.9) within group (order by p.exkb), 'kbmax', max(p.exkb))
      from per p where p.ex > 0),
    'space', (select jsonb_build_object('users', count(*), 'bytes', coalesce(sum(s.b), 0),
        'b50', percentile_disc(0.5) within group (order by s.b), 'b90', percentile_disc(0.9) within group (order by s.b), 'bmax', max(s.b),
        'plans', coalesce((select jsonb_object_agg(q.plan, jsonb_build_object('users', q.users, 'avg', q.avg)) from (
            select s2.plan, count(*) as users, round(avg(s2.b)) as avg from sp s2 group by s2.plan) q), '{}'::jsonb))
      from sp s),
    'ai', (select jsonb_build_object('users', count(*), 'calls', coalesce(sum(a.n), 0), 'cost', coalesce(round(sum(a.cost)), 0),
        'cost50', round(percentile_disc(0.5) within group (order by a.cost)), 'cost90', round(percentile_disc(0.9) within group (order by a.cost)),
        'costmax', round(max(a.cost)))
      from ai a),
    'server_now', now()) into r;
  return r;
end $$;

revoke all on function public.owner_cost(integer) from public, anon, authenticated;
grant execute on function public.owner_cost(integer) to authenticated;

-- ======== 021_skip.sql ========

-- 021_skip.sql: the owner's page leaves out the owner's own accounts and test accounts (owner asked 12 Dec 2026).
-- Builds on 016, 017, 018, 020. Safe to run again. Deletes nothing: the rows stay, only what the page counts changes.
--
-- An account in public.owners (016) or in public.owner_skip (here) is left out of what tells how customers use BURIN:
-- accounts, sign-ups, accounts in use, plans, live rooms, homework, space, the behaviour of 018 (buttons, input, the way
-- new accounts go, months of sign-up, the one question) and the per-account numbers of 020 (speed, live rooms, exports,
-- space, AI per account). Money stays whole: income, the cost of AI of the month and the morning e-mail's money count
-- every account, because those are real baht. Errors and reports carry no account, so they stay too.
-- owner_summary() answers skipped: how many accounts are left out.
--
-- To leave out a test account (SQL Editor of the project, with the e-mail of that account):
--   insert into public.owner_skip (user_id, note) select id, 'test' from auth.users where email = 'the e-mail' on conflict do nothing;
-- To count it again: delete from public.owner_skip where user_id = (select id from auth.users where email = 'the e-mail');

create table if not exists public.owner_skip (
  user_id uuid primary key references auth.users (id) on delete cascade,
  added_at timestamptz not null default now(),
  note text
);
comment on table public.owner_skip is 'test accounts the owner page does not count (021_skip.sql); added by hand in the SQL Editor';
alter table public.owner_skip enable row level security;
revoke all on public.owner_skip from anon, authenticated;

-- the accounts the owner's page leaves out: the owners and the test accounts
create or replace function public.owner_skip_ids() returns setof uuid
language sql stable set search_path = public as $$
  select o.user_id from public.owners o union select s.user_id from public.owner_skip s
$$;

-- 017's, without the left-out accounts in the counts of people (income and AI stay whole)
create or replace function public.owner_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d0 timestamptz := public.owner_day0(); m0 timestamptz := public.owner_month0(); r jsonb;
begin
  perform public.owner_gate();
  select jsonb_build_object(
    'open', (select count(*) from public.owner_inbox(30) i where i.done_at is null),
    'late', (select count(*) from public.owner_inbox(30) i where i.done_at is null and i.at < now() - interval '24 hours'),
    'users_today', (select count(*) from (
        select d.owner as u from public.docs d where d.updated_at >= d0 and d.owner not in (select public.owner_skip_ids())
        union select s.user_id from auth.sessions s
          where greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) >= d0 and s.user_id not in (select public.owner_skip_ids())) x),
    'accounts', (select count(*) from auth.users u where u.id not in (select public.owner_skip_ids())),
    'new_today', (select count(*) from auth.users u where u.created_at >= d0 and u.id not in (select public.owner_skip_ids())),
    'skipped', (select count(*) from auth.users u where u.id in (select public.owner_skip_ids())),
    'ai_month', (select coalesce(sum(c.cost), 0) from public.ai_calls c where c.at >= m0),
    'ai_calls_month', (select count(*) from public.ai_calls c where c.at >= m0),
    'revenue_month', round(coalesce((select sum(c.price) from public.owner_charges() c where c.at >= m0), 0) * public.owner_keep() / 100.0, 2),
    'reports_table', to_regclass('public.problem_reports') is not null,
    'errors_table', to_regclass('public.client_errors') is not null,
    'server_now', now()) into r;
  return r;
end $$;

-- 017's, the same (money stays whole)
create or replace function public.owner_daily() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  d0 timestamptz := public.owner_day0(); y0 timestamptz := public.owner_day0() - interval '1 day';
  v_day date := (now() at time zone 'Asia/Bangkok')::date; got date; e jsonb := '{}'::jsonb; mo jsonb; cur jsonb;
begin
  insert into public.owner_daily_sent (day) values (v_day) on conflict do nothing returning owner_daily_sent.day into got;
  delete from public.owner_daily_sent s where s.day < v_day - 60;
  if got is null then return jsonb_build_object('ok', false); end if;
  if to_regclass('public.client_errors') is not null then
    execute $q$ select jsonb_build_object(
        'errors', count(*) filter (where message not in ('ai report', 'problem report', 'unclean exit')),
        'exits', count(*) filter (where message = 'unclean exit'))
      from public.client_errors where at >= $1 and at < $2 $q$ into e using y0, d0;
  end if;
  mo := public.owner_money_of(1);
  cur := mo -> 'months' -> 0;
  return jsonb_build_object('ok', true, 'day', to_char(y0 at time zone 'Asia/Bangkok', 'YYYY-MM-DD'),
    'accounts', (select count(*) from auth.users u where u.id not in (select public.owner_skip_ids())),
    'new_accounts', (select count(*) from auth.users u where u.created_at >= y0 and u.created_at < d0 and u.id not in (select public.owner_skip_ids())),
    'active', (select count(*) from (
        select d.owner from public.docs d where d.updated_at >= y0 and d.updated_at < d0 and d.owner not in (select public.owner_skip_ids())
        union select s.user_id from auth.sessions s
          where greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) >= y0
            and greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) < d0 and s.user_id not in (select public.owner_skip_ids())) x),
    'reports', (select count(*) from public.owner_inbox(2) i where i.at >= y0 and i.at < d0),
    'open', (select count(*) from public.owner_inbox(30) i where i.done_at is null),
    'late', (select count(*) from public.owner_inbox(30) i where i.done_at is null and i.at < now() - interval '24 hours'),
    'errors', coalesce((e ->> 'errors')::int, 0), 'exits', coalesce((e ->> 'exits')::int, 0), 'errors_table', e <> '{}'::jsonb,
    'bought', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.first_at >= y0 and pu.first_at < d0),
    'refunds', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.state = 'revoked' and pu.updated_at >= y0 and pu.updated_at < d0),
    'ai_yday', round(coalesce((select sum(x.cost) from public.ai_calls x where x.at >= y0 and x.at < d0), 0) / 100.0, 2),
    'net_month', cur -> 'net', 'ai_month', cur -> 'ai', 'fixed_month', cur -> 'fixed', 'profit_month', cur -> 'profit',
    'payers', mo -> 'payers', 'mrr', mo -> 'mrr');
end $$;

-- 016's, without the left-out accounts (their rooms, homework, space and AI too)
create or replace function public.owner_usage() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d0 timestamptz := public.owner_day0(); r jsonb;
begin
  perform public.owner_gate();
  with users as (select x.* from auth.users x where x.id not in (select public.owner_skip_ids())),
  act as (
    select d.owner as u, d.updated_at as t from public.docs d where d.updated_at >= d0 - interval '29 days' and d.owner not in (select public.owner_skip_ids())
    union all
    select s.user_id, greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at'))
    from auth.sessions s where greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) >= d0 - interval '29 days' and s.user_id not in (select public.owner_skip_ids())
  ),
  seats as (select st.* from public.room_seats st left join public.shares sh on sh.id = 'room-' || st.code
    where st.at > now() - interval '3 minutes' and (sh.owner is null or sh.owner not in (select public.owner_skip_ids()))),
  rooms as (select sh.* from public.shares sh where sh.id like 'room-%' and sh.owner not in (select public.owner_skip_ids())),
  hw as (select a.* from public.assignments a where a.owner not in (select public.owner_skip_ids())),
  au as (select x.* from public.account_usage x where x.owner not in (select public.owner_skip_ids())),
  calls as (select c.* from public.ai_calls c where c.owner not in (select public.owner_skip_ids()))
  select jsonb_build_object(
    'accounts', (select count(*) from users),
    'confirmed', (select count(*) from users u where u.email_confirmed_at is not null),
    'new_7', (select count(*) from users u where u.created_at >= d0 - interval '6 days'),
    'new_30', (select count(*) from users u where u.created_at >= d0 - interval '29 days'),
    'new_by_day', (select jsonb_agg(jsonb_build_object('day', to_char(g at time zone 'Asia/Bangkok', 'YYYY-MM-DD'),
        'n', (select count(*) from users u where u.created_at >= g and u.created_at < g + interval '1 day')) order by g)
      from generate_series(d0 - interval '13 days', d0, interval '1 day') g),
    'active_1', (select count(distinct a.u) from act a where a.t >= d0),
    'active_7', (select count(distinct a.u) from act a where a.t >= d0 - interval '6 days'),
    'active_30', (select count(distinct a.u) from act a),
    'plans', (select coalesce(jsonb_object_agg(p.plan, p.n), '{}'::jsonb) from (
        select public.plan_of(u.id) as plan, count(*) as n from users u group by 1) p),
    'rooms_now', (select count(distinct s.code) from seats s),
    'learners_now', (select count(*) from seats s),
    'rooms_new_7', (select count(*) from rooms s where s.created_at >= d0 - interval '6 days'),
    'rooms_all', (select count(*) from rooms s),
    'hw_7', (select count(*) from hw a where a.created_at >= d0 - interval '6 days'),
    'hw_30', (select count(*) from hw a where a.created_at >= d0 - interval '29 days'),
    'hw_open', (select count(*) from hw a where public.hw_taking(a.open, a.due, a.data)),
    'subs_7', (select count(*) from public.submissions s join hw a on a.id = s.assignment where s.created_at >= d0 - interval '6 days'),
    'teachers_hw_30', (select count(distinct a.owner) from hw a where a.created_at >= d0 - interval '29 days'),
    'bytes', (select coalesce(sum(x.docs_bytes + x.file_bytes + x.hw_bytes), 0) from au x),
    'bytes_files', (select coalesce(sum(x.file_bytes), 0) from au x),
    'bytes_top', (select coalesce(jsonb_agg(t.b order by t.b desc), '[]'::jsonb) from (
        select x.docs_bytes + x.file_bytes + x.hw_bytes as b from au x order by 1 desc limit 5) t),
    'near_full', (select count(*) from au x
        where public.quota_of(x.owner) > 0 and x.docs_bytes + x.file_bytes + x.hw_bytes >= 0.9 * public.quota_of(x.owner)),
    'ai_calls_7', (select count(*) from calls c where c.at >= d0 - interval '6 days'),
    'ai_users_7', (select count(distinct c.owner) from calls c where c.at >= d0 - interval '6 days'),
    'server_now', now()) into r;
  return r;
end $$;

-- 018's, without the left-out accounts
create or replace function public.owner_behavior(p_weeks integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare w integer := greatest(1, least(coalesce(p_weeks, 4), 26)); d0 date := (now() at time zone 'Asia/Bangkok')::date;
  since date; r jsonb;
begin
  perform public.owner_gate();
  since := d0 - w * 7;
  with u as (select * from public.usage_days x where x.day >= since and x.day < d0 and x.owner not in (select public.owner_skip_ids())),
  users as (select x.* from auth.users x where x.id not in (select public.owner_skip_ids())),
  nps as (select n.* from public.usage_nps n where n.owner not in (select public.owner_skip_ids())),
  e as (select u.owner, u.day, k.key, (k.value #>> '{}')::int as n from u cross join lateral jsonb_each(u.ev) k),
  people as (select count(distinct owner) as n from u),
  fresh as (select x.id, x.created_at from users x where x.created_at >= now() - interval '90 days')
  select jsonb_build_object(
    'weeks', w, 'from', since, 'to', d0 - 1,
    'senders', (select n from people),
    'accounts', (select count(*) from users),
    'features', coalesce((select jsonb_agg(t order by t.users desc, t.n desc) from (
        select e.key, count(distinct e.owner) as users, sum(e.n) as n, max(l.label) as label
        from e left join public.usage_labels l on l.id = substring(e.key from 3)
        where e.key !~ '^(wall|perf|up):' group by e.key order by count(distinct e.owner) desc, sum(e.n) desc limit 60) t), '[]'::jsonb),
    'walls', coalesce((select jsonb_agg(t order by t.users desc) from (
        select substring(e.key from 6) as name, count(distinct e.owner) as users, sum(e.n) as n from e where e.key like 'wall:%' group by 1) t), '[]'::jsonb),
    'input', coalesce((select jsonb_object_agg(t.k, t.users) from (
        select substring(e.key from 4) as k, count(distinct e.owner) as users from e where e.key like 'up:%' group by 1) t), '{}'::jsonb),
    'weekly', coalesce((select jsonb_agg(t order by t.wk) from (
        select (u.day - ((u.day - since) % 7)) as wk, count(distinct u.owner) as users,
          count(distinct u.owner) filter (where coalesce((u.ev ->> 'up:pen')::int, 0) + coalesce((u.ev ->> 'up:touch')::int, 0) + coalesce((u.ev ->> 'up:mouse')::int, 0) >= 20) as writers
        from u group by 1) t), '[]'::jsonb),
    'plans', coalesce((select jsonb_object_agg(t.plan, t.users) from (
        select coalesce(u.meta ->> 'plan', '?') as plan, count(distinct u.owner) as users from u group by 1) t), '{}'::jsonb),
    'os', coalesce((select jsonb_agg(t order by t.users desc) from (
        select coalesce(nullif(split_part(u.meta ->> 'os', ' ', 1), ''), '?') as os, count(distinct u.owner) as users,
          percentile_disc(0.5) within group (order by (u.meta ->> 'boot')::int) as boot50,
          percentile_disc(0.9) within group (order by (u.meta ->> 'boot')::int) as boot90
        from u group by 1) t), '[]'::jsonb),
    'funnel', jsonb_build_object(
        'signed', (select count(*) from fresh),
        'notebook', (select count(*) from fresh f where exists (select 1 from public.docs d where d.owner = f.id and d.path ~ '^notebooks/[^/]+$' and coalesce(d.data ->> 'from', '') !~ '^(class|lecture)-' and coalesce(d.data ->> 'sample', '') <> '1')),
        'pages10', (select count(*) from fresh f where (select count(*) from public.docs d where d.owner = f.id and d.path ~ '^pages/[^/]+$') >= 10),
        'live', (select count(*) from fresh f where exists (select 1 from public.shares s where s.owner = f.id and s.id like 'room-%')),
        'homework', (select count(*) from fresh f where exists (select 1 from public.assignments a where a.owner = f.id)),
        'bought', (select count(*) from fresh f where exists (select 1 from public.purchases p where p.owner = f.id and p.env <> 'sandbox' and p.state not in ('pending', 'revoked')))),
    'cohorts', coalesce((select jsonb_agg(t order by t.m) from (
        select to_char(x.created_at at time zone 'Asia/Bangkok', 'YYYY-MM') as m, count(*) as n,
          count(*) filter (where exists (select 1 from public.usage_days y where y.owner = x.id)) as senders,
          count(*) filter (where exists (select 1 from public.usage_days y where y.owner = x.id and y.day between (x.created_at at time zone 'Asia/Bangkok')::date + 7 and (x.created_at at time zone 'Asia/Bangkok')::date + 30)) as m1,
          count(*) filter (where exists (select 1 from public.usage_days y where y.owner = x.id and y.day between (x.created_at at time zone 'Asia/Bangkok')::date + 31 and (x.created_at at time zone 'Asia/Bangkok')::date + 60)) as m2,
          count(*) filter (where exists (select 1 from public.usage_days y where y.owner = x.id and y.day between (x.created_at at time zone 'Asia/Bangkok')::date + 61 and (x.created_at at time zone 'Asia/Bangkok')::date + 90)) as m3,
          count(*) filter (where x.created_at < now() - interval '31 days') as e1, count(*) filter (where x.created_at < now() - interval '61 days') as e2,
          count(*) filter (where x.created_at < now() - interval '91 days') as e3
        from users x where x.created_at >= date_trunc('month', now() at time zone 'Asia/Bangkok') - interval '5 months'
        group by 1) t), '[]'::jsonb),
    'nps', jsonb_build_object(
        'n', (select count(*) from nps),
        'promoters', (select count(*) from nps where score >= 9),
        'passives', (select count(*) from nps where score between 7 and 8),
        'detractors', (select count(*) from nps where score <= 6),
        'recent', coalesce((select jsonb_agg(t order by t.at desc) from (
            select n.score, n.why, n.at, public.plan_of(n.owner) as plan from nps n where n.why <> '' order by n.at desc limit 30) t), '[]'::jsonb)),
    'server_now', now()) into r;
  return r;
end $$;

-- 020's, without the left-out accounts
create or replace function public.owner_cost(p_weeks integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare w integer := greatest(1, least(coalesce(p_weeks, 4), 26)); d0 date := (now() at time zone 'Asia/Bangkok')::date;
  since date; r jsonb;
begin
  perform public.owner_gate();
  since := d0 - w * 7;
  with u as (select * from public.usage_days x where x.day >= since and x.day < d0 and x.owner not in (select public.owner_skip_ids())),
  per as (select u.owner,
      sum(coalesce((u.ev ->> 'perf:lv')::bigint, 0)) as lv, sum(coalesce((u.ev ->> 'perf:lvkb')::bigint, 0)) as lvkb,
      sum(coalesce((u.ev ->> 'perf:lvr')::bigint, 0)) * 100 as lvr,
      sum(coalesce((u.ev ->> 'perf:exp')::bigint, 0)) as ex, sum(coalesce((u.ev ->> 'perf:expkb')::bigint, 0)) as exkb
    from u group by u.owner),
  ink as (select coalesce(nullif(split_part(u.meta ->> 'os', ' ', 1), ''), '?') as os, u.owner,
      coalesce((u.ev ->> 'perf:ink16')::bigint, 0) as b16, coalesce((u.ev ->> 'perf:ink33')::bigint, 0) as b33,
      coalesce((u.ev ->> 'perf:ink50')::bigint, 0) as b50, coalesce((u.ev ->> 'perf:ink100')::bigint, 0) as b100,
      coalesce((u.ev ->> 'perf:ink200')::bigint, 0) as b200, coalesce((u.ev ->> 'perf:ink999')::bigint, 0) as b999
    from u),
  sp as (select a.owner, a.docs_bytes + a.file_bytes + a.hw_bytes as b, public.plan_of(a.owner) as plan
    from public.account_usage a where a.docs_bytes + a.file_bytes + a.hw_bytes > 0 and a.owner not in (select public.owner_skip_ids())),
  ai as (select c.owner, sum(c.cost) as cost, count(*) as n from public.ai_calls c
    where c.at >= (since::timestamp at time zone 'Asia/Bangkok') and c.at < (d0::timestamp at time zone 'Asia/Bangkok') and c.owner not in (select public.owner_skip_ids()) group by c.owner)
  select jsonb_build_object(
    'weeks', w, 'from', since, 'to', d0 - 1,
    'ink', coalesce((select jsonb_agg(t order by t.n desc) from (
        select i.os, count(distinct i.owner) filter (where i.b16 + i.b33 + i.b50 + i.b100 + i.b200 + i.b999 > 0) as users,
          sum(i.b16 + i.b33 + i.b50 + i.b100 + i.b200 + i.b999) as n,
          jsonb_build_array(sum(i.b16), sum(i.b33), sum(i.b50), sum(i.b100), sum(i.b200), sum(i.b999)) as b
        from ink i group by i.os having sum(i.b16 + i.b33 + i.b50 + i.b100 + i.b200 + i.b999) > 0) t), '[]'::jsonb),
    'live', (select jsonb_build_object('users', count(*), 'msgs', coalesce(sum(p.lv), 0), 'kb', coalesce(sum(p.lvkb), 0),
        'kb50', percentile_disc(0.5) within group (order by p.lvkb), 'kb90', percentile_disc(0.9) within group (order by p.lvkb), 'kbmax', max(p.lvkb),
        'rcv', coalesce(sum(p.lvr), 0), 'rcv90', percentile_disc(0.9) within group (order by p.lvr))
      from per p where p.lv > 0),
    'export', (select jsonb_build_object('users', count(*), 'files', coalesce(sum(p.ex), 0), 'kb', coalesce(sum(p.exkb), 0),
        'kb90', percentile_disc(0.9) within group (order by p.exkb), 'kbmax', max(p.exkb))
      from per p where p.ex > 0),
    'space', (select jsonb_build_object('users', count(*), 'bytes', coalesce(sum(s.b), 0),
        'b50', percentile_disc(0.5) within group (order by s.b), 'b90', percentile_disc(0.9) within group (order by s.b), 'bmax', max(s.b),
        'plans', coalesce((select jsonb_object_agg(q.plan, jsonb_build_object('users', q.users, 'avg', q.avg)) from (
            select s2.plan, count(*) as users, round(avg(s2.b)) as avg from sp s2 group by s2.plan) q), '{}'::jsonb))
      from sp s),
    'ai', (select jsonb_build_object('users', count(*), 'calls', coalesce(sum(a.n), 0), 'cost', coalesce(round(sum(a.cost)), 0),
        'cost50', round(percentile_disc(0.5) within group (order by a.cost)), 'cost90', round(percentile_disc(0.9) within group (order by a.cost)),
        'costmax', round(max(a.cost)))
      from ai a),
    'server_now', now()) into r;
  return r;
end $$;

revoke all on function public.owner_skip_ids(), public.owner_summary(), public.owner_daily(), public.owner_usage(),
  public.owner_behavior(integer), public.owner_cost(integer) from public, anon, authenticated;
grant execute on function public.owner_summary(), public.owner_usage(), public.owner_behavior(integer), public.owner_cost(integer) to authenticated;
grant execute on function public.owner_daily() to service_role;

-- ======== 022_books.sql ========

-- 022_books.sql: the money that really moved, the owner's split into buckets, the BURIN bank account, a list to tick
-- each month and alerts that ask the owner to check again (task 4.5 session 2 part two, owner 14 Dec 2026). Builds on
-- 016, 017 and 021. Safe to run again. Deletes nothing.
--
-- 017 works out the income from the purchases. This file keeps what the owner sees in the bank (owner_ledger): what a
-- store paid out for the sales of a month, other income, costs paid, money moved from the personal account into the
-- BURIN account, and money set aside into a bucket of the split (money_split: tax 15 system 25 development 15 reserve 10
-- owner 35; the bucket owner is the owner's own pay). owner_books(month) gives the page all of it with the alerts:
--   payout_missing  the sales of the month before last are not recorded as paid out, from the 12th
--   payout_diff     a payout differs from 017's estimate by more than 15% and 100 baht, until the owner accepts it
--   personal        money came into the personal account and was not moved into the BURIN account
--   split           money in the BURIN account not split yet, with the amount of each bucket
--   cost_due        a yearly or one-time cost of 017 (owner_costs) due within 14 days, not marked paid
--   checks          last month's list not done, from the 10th
--   tax             March (personal income tax of the year before) and September (half a year)
--   ai_pool         the free AI of everyone used 80% of its pool this month
--   loss            this month costs more than it brings (information only)
-- The name of the account (money_account) is a word the owner sees (default BURIN, the name the owner gave the account
-- 14 Dec 2026). No account number is in this file: setup.sql is published with the site.

insert into public.burin_settings (key, value, note) values
  ('money_split', '{"tax":15,"system":25,"dev":15,"reserve":10,"owner":35}', 'how the owner splits money that came in, percent (022_books.sql)'),
  ('money_account', 'BURIN', 'the name of the BURIN bank account on admin.html, no account number (022_books.sql)')
on conflict (key) do nothing;

create table if not exists public.owner_ledger (
  id uuid primary key default gen_random_uuid(),
  day date not null,
  kind text not null check (kind in ('payout', 'income', 'expense', 'move', 'aside')),
  amount numeric(14, 2) not null check (amount > 0 and amount < 100000000),
  account text not null default 'burin' check (account in ('burin', 'personal')),
  source text not null default '' check (source in ('', 'apple', 'google', 'other')),
  bucket text not null default '' check (bucket in ('', 'tax', 'system', 'dev', 'reserve', 'owner')),
  for_month text not null default '' check (for_month ~ '^([0-9]{4}-(0[1-9]|1[0-2]))?$'),
  cost_id uuid references public.owner_costs (id) on delete set null,
  note text not null default '' check (char_length(note) <= 300),
  created_at timestamptz not null default now(),
  by uuid references auth.users (id) on delete set null
);
comment on table public.owner_ledger is 'money that really moved, typed in on admin.html (022_books.sql)';
create index if not exists owner_ledger_day on public.owner_ledger (day);
alter table public.owner_ledger enable row level security;
revoke all on public.owner_ledger from anon, authenticated;

-- ticked items: the monthly list of month (payout statement compare split costs), a payout accepted (diff), tax filed
create table if not exists public.owner_checks (
  month text not null check (month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  item text not null check (item in ('payout', 'statement', 'compare', 'split', 'costs', 'diff', 'tax')),
  at timestamptz not null default now(),
  by uuid references auth.users (id) on delete set null,
  primary key (month, item)
);
alter table public.owner_checks enable row level security;
revoke all on public.owner_checks from anon, authenticated;

-- months 'YYYY-MM' of Thailand
create or replace function public.owner_mnow() returns text
language sql stable as $$ select to_char(now() at time zone 'Asia/Bangkok', 'YYYY-MM') $$;
create or replace function public.owner_mshift(p_month text, k integer) returns text
language sql immutable as $$ select to_char((p_month || '-01')::date + make_interval(months => k), 'YYYY-MM') $$;
create or replace function public.owner_mstart(p_month text) returns timestamptz
language sql immutable as $$ select (p_month || '-01')::timestamp at time zone 'Asia/Bangkok' $$;

-- 017's estimate of one month after VAT and the store's share, in baht
create or replace function public.owner_net_of(p_month text) returns numeric
language sql stable security definer set search_path = public as $$
  select round(coalesce(sum(c.price), 0) * public.owner_keep() / 100.0, 2) from public.owner_charges() c
  where c.at >= public.owner_mstart(p_month) and c.at < public.owner_mstart(public.owner_mshift(p_month, 1));
$$;

-- the next day a yearly or one-time cost is paid (a monthly one is left out: a card pays it by itself)
create or replace function public.owner_cost_next(c public.owner_costs) returns date
language sql stable as $$
  select case when c.every = 'once' then c.since
    when c.every = 'year' then (select (c.since + make_interval(years => g))::date from generate_series(0, 100) g
      where (c.since + make_interval(years => g))::date >= (now() at time zone 'Asia/Bangkok')::date - 7 order by g limit 1)
    end
$$;

create or replace function public.owner_alerts() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  mn text := public.owner_mnow(); dd integer := extract(day from now() at time zone 'Asia/Bangkok')::int;
  today date := (now() at time zone 'Asia/Bangkok')::date;
  a jsonb := '[]'::jsonb; m text; est numeric; got numeric; x numeric; sp jsonb; c public.owner_costs%rowtype; nx date; left_n integer; pool numeric; used numeric; pr numeric;
begin
  m := public.owner_mshift(mn, -2); est := public.owner_net_of(m);
  if dd >= 12 and est >= 1 and not exists (select 1 from public.owner_ledger l where l.kind = 'payout' and l.for_month = m) then
    a := a || jsonb_build_object('k', 'payout_missing', 'level', 'warn', 'month', m, 'est', est);
  end if;
  for m in select distinct l.for_month from public.owner_ledger l where l.kind = 'payout' and l.for_month >= public.owner_mshift(mn, -6) order by 1 loop
    est := public.owner_net_of(m);
    select sum(l.amount) into got from public.owner_ledger l where l.kind = 'payout' and l.for_month = m;
    if abs(got - est) >= 100 and abs(got - est) > 0.15 * greatest(est, 1)
       and not exists (select 1 from public.owner_checks k where k.month = m and k.item = 'diff') then
      a := a || jsonb_build_object('k', 'payout_diff', 'level', 'warn', 'month', m, 'est', est, 'got', got);
    end if;
  end loop;
  select coalesce(sum(l.amount) filter (where l.account = 'personal' and l.kind in ('payout', 'income')), 0)
       - coalesce(sum(l.amount) filter (where l.kind = 'move'), 0) into x from public.owner_ledger l;
  if x >= 1 then a := a || jsonb_build_object('k', 'personal', 'level', 'warn', 'amount', x); end if;
  select coalesce(sum(l.amount) filter (where l.account = 'burin' and l.kind in ('payout', 'income')), 0)
       + coalesce(sum(l.amount) filter (where l.kind = 'move'), 0)
       - coalesce(sum(l.amount) filter (where l.kind = 'aside'), 0) into x from public.owner_ledger l;
  if x >= 1 then
    begin sp := public.burin_setting('money_split')::jsonb; exception when others then sp := '{}'::jsonb; end;
    a := a || jsonb_build_object('k', 'split', 'level', 'warn', 'amount', x, 'parts', (select coalesce(jsonb_object_agg(e.key, round(x * (e.value #>> '{}')::numeric / 100, 2)), '{}'::jsonb)
      from jsonb_each(coalesce(sp, '{}'::jsonb)) e where jsonb_typeof(e.value) = 'number'));
  end if;
  for c in select * from public.owner_costs k where k.every in ('year', 'once') and (k.until is null or k.until >= today) loop
    nx := public.owner_cost_next(c);
    if nx is not null and nx <= today + 14 and nx >= today - 7
       and not exists (select 1 from public.owner_ledger l where l.cost_id = c.id and l.day >= nx - 30) then
      a := a || jsonb_build_object('k', 'cost_due', 'level', 'warn', 'id', c.id, 'name', c.name, 'amount', c.amount, 'cur', c.cur, 'due', nx, 'days', nx - today);
    end if;
  end loop;
  m := public.owner_mshift(mn, -1);
  select 5 - count(*) into left_n from public.owner_checks k where k.month = m and k.item in ('payout', 'statement', 'compare', 'split', 'costs');
  if dd >= 10 and left_n > 0 and (exists (select 1 from public.owner_ledger) or public.owner_net_of(m) > 0) then
    a := a || jsonb_build_object('k', 'checks', 'level', 'warn', 'month', m, 'left', left_n);
  end if;
  if extract(month from now() at time zone 'Asia/Bangkok') in (3, 9) and not exists (select 1 from public.owner_checks k where k.month = mn and k.item = 'tax') then
    a := a || jsonb_build_object('k', 'tax', 'level', 'warn', 'month', mn, 'half', extract(month from now() at time zone 'Asia/Bangkok') = 9);
  end if;
  pool := public.burin_num('ai_free_pool', 0);
  select coalesce(sum(x2.cost), 0) into used from public.ai_calls x2 where not x2.paid and x2.at >= public.owner_month0();
  if pool > 0 and used >= 0.8 * pool then a := a || jsonb_build_object('k', 'ai_pool', 'level', 'warn', 'pct', round(100 * used / pool)); end if;
  pr := public.owner_net_of(mn) - round(coalesce((select sum(x3.cost) from public.ai_calls x3 where x3.at >= public.owner_month0()), 0) / 100.0, 2) - round(public.owner_fixed(public.owner_month0()), 2);
  if pr < 0 then a := a || jsonb_build_object('k', 'loss', 'level', 'info', 'month', mn, 'profit', pr); end if;
  return a;
end $$;

-- the books of one month (empty: this month): payout recorded and the estimate, the ledger, the buckets, the list,
-- the settings and the alerts
create or replace function public.owner_books(p_month text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare mn text := public.owner_mnow(); m text := coalesce(nullif(p_month, ''), public.owner_mnow()); sp jsonb; r jsonb;
begin
  perform public.owner_gate();
  if m !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' or m > mn then m := mn; end if;
  begin sp := public.burin_setting('money_split')::jsonb; exception when others then sp := '{}'::jsonb; end;
  select jsonb_build_object('month', m, 'now', mn,
    'split', coalesce(sp, '{}'::jsonb), 'account', coalesce(public.burin_setting('money_account'), ''),
    'est', public.owner_net_of(m),
    'payout', (select sum(l.amount) from public.owner_ledger l where l.kind = 'payout' and l.for_month = m),
    'ledger', (select coalesce(jsonb_agg(to_jsonb(l) - 'by' order by l.day desc, l.created_at desc), '[]'::jsonb) from public.owner_ledger l
        where to_char(l.day, 'YYYY-MM') = m or l.for_month = m),
    'buckets', (select jsonb_build_object(
        'burin', coalesce(sum(l.amount) filter (where l.account = 'burin' and l.kind in ('payout', 'income')), 0) + coalesce(sum(l.amount) filter (where l.kind = 'move'), 0)
               - coalesce(sum(l.amount) filter (where l.account = 'burin' and l.kind = 'expense'), 0) - coalesce(sum(l.amount) filter (where l.kind = 'aside' and l.bucket = 'owner'), 0),
        'tax', coalesce(sum(l.amount) filter (where l.kind = 'aside' and l.bucket = 'tax'), 0) - coalesce(sum(l.amount) filter (where l.kind = 'expense' and l.account = 'burin' and l.bucket = 'tax'), 0),
        'system', coalesce(sum(l.amount) filter (where l.kind = 'aside' and l.bucket = 'system'), 0) - coalesce(sum(l.amount) filter (where l.kind = 'expense' and l.account = 'burin' and l.bucket in ('system', '')), 0),
        'dev', coalesce(sum(l.amount) filter (where l.kind = 'aside' and l.bucket = 'dev'), 0) - coalesce(sum(l.amount) filter (where l.kind = 'expense' and l.account = 'burin' and l.bucket = 'dev'), 0),
        'reserve', coalesce(sum(l.amount) filter (where l.kind = 'aside' and l.bucket = 'reserve'), 0) - coalesce(sum(l.amount) filter (where l.kind = 'expense' and l.account = 'burin' and l.bucket = 'reserve'), 0),
        'owner', coalesce(sum(l.amount) filter (where l.kind = 'aside' and l.bucket = 'owner'), 0)) from public.owner_ledger l),
    'checks', (select coalesce(jsonb_object_agg(k.item, k.at), '{}'::jsonb) from public.owner_checks k where k.month = m),
    'alerts', public.owner_alerts(),
    'server_now', now()) into r;
  return r;
end $$;

-- write one thing. p_what: ledger (id and drop: take a line away), pay (a cost of 017 paid: { id, amount, day, account }),
-- check ({ month, item, done }), settings ({ split, account }). Answers { ok, id } or { ok: false, why }
create or replace function public.owner_books_save(p_what text, p_row jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb := coalesce(p_row, '{}'::jsonb); i uuid; c public.owner_costs%rowtype; today date := (now() at time zone 'Asia/Bangkok')::date;
  sp jsonb; tot numeric := 0; e record; k text;
begin
  perform public.owner_gate();
  if coalesce(r ->> 'id', '') ~ '^[0-9a-f-]{36}$' then i := (r ->> 'id')::uuid; end if;
  if p_what = 'ledger' and i is not null then
    delete from public.owner_ledger where id = i and coalesce((r ->> 'drop')::boolean, false);
    if not found then return jsonb_build_object('ok', false, 'why', 'none'); end if;
  elsif p_what = 'ledger' then
    k := r ->> 'kind';
    if k is null or k not in ('payout', 'income', 'expense', 'move', 'aside') or coalesce(r ->> 'amount', '') !~ '^[0-9]{1,8}(\.[0-9]{1,2})?$' or (r ->> 'amount')::numeric <= 0 then
      return jsonb_build_object('ok', false, 'why', 'fields'); end if;
    if k = 'aside' and coalesce(r ->> 'bucket', '') not in ('tax', 'system', 'dev', 'reserve', 'owner') then return jsonb_build_object('ok', false, 'why', 'bucket'); end if;
    if k = 'payout' and coalesce(r ->> 'for_month', '') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then return jsonb_build_object('ok', false, 'why', 'month'); end if;
    if coalesce(r ->> 'account', 'burin') not in ('burin', 'personal') or coalesce(r ->> 'source', '') not in ('', 'apple', 'google', 'other')
       or coalesce(r ->> 'bucket', '') not in ('', 'tax', 'system', 'dev', 'reserve', 'owner') or coalesce(r ->> 'day', '') !~ '^([0-9]{4}-[0-9]{2}-[0-9]{2})?$' then
      return jsonb_build_object('ok', false, 'why', 'fields'); end if;
    insert into public.owner_ledger (day, kind, amount, account, source, bucket, for_month, note, by)
    values (coalesce(nullif(r ->> 'day', '')::date, today), k, (r ->> 'amount')::numeric,
      case when k in ('move', 'aside') then 'burin' else coalesce(nullif(r ->> 'account', ''), 'burin') end,
      case when k = 'payout' then coalesce(r ->> 'source', '') else '' end,
      case when k in ('aside', 'expense') then coalesce(r ->> 'bucket', '') else '' end,
      case when k = 'payout' then r ->> 'for_month' else '' end, left(coalesce(r ->> 'note', ''), 300), auth.uid()) returning id into i;
  elsif p_what = 'pay' then
    select * into c from public.owner_costs where id = i;
    if not found then return jsonb_build_object('ok', false, 'why', 'none'); end if;
    insert into public.owner_ledger (day, kind, amount, account, bucket, cost_id, note, by)
    values (today, 'expense', case when coalesce(r ->> 'amount', '') ~ '^[0-9]{1,8}(\.[0-9]{1,2})?$' and (r ->> 'amount')::numeric > 0 then (r ->> 'amount')::numeric
        else round(c.amount * case when c.cur = 'USD' then public.owner_rate('owner_usd_thb', 3400) / 100 else 1 end, 2) end,
      case when r ->> 'account' = 'personal' then 'personal' else 'burin' end, 'system', c.id, left(c.name, 300), auth.uid()) returning id into i;
  elsif p_what = 'check' then
    if coalesce(r ->> 'month', '') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' or coalesce(r ->> 'item', '') not in ('payout', 'statement', 'compare', 'split', 'costs', 'diff', 'tax') then
      return jsonb_build_object('ok', false, 'why', 'fields'); end if;
    if coalesce((r ->> 'done')::boolean, true) then
      insert into public.owner_checks (month, item, by) values (r ->> 'month', r ->> 'item', auth.uid()) on conflict (month, item) do nothing;
    else
      delete from public.owner_checks where month = r ->> 'month' and item = r ->> 'item';
    end if;
  elsif p_what = 'settings' then
    if r ? 'split' then
      sp := r -> 'split';
      if jsonb_typeof(sp) <> 'object' then return jsonb_build_object('ok', false, 'why', 'split'); end if;
      for e in select * from jsonb_each(sp) loop
        if e.key not in ('tax', 'system', 'dev', 'reserve', 'owner') or jsonb_typeof(e.value) <> 'number' or (e.value #>> '{}')::numeric < 0 then return jsonb_build_object('ok', false, 'why', 'split'); end if;
        tot := tot + (e.value #>> '{}')::numeric;
      end loop;
      if tot <> 100 then return jsonb_build_object('ok', false, 'why', 'split100'); end if;
      update public.burin_settings set value = sp::text where key = 'money_split';
    end if;
    if r ? 'account' then
      if char_length(coalesce(r ->> 'account', '')) > 80 then return jsonb_build_object('ok', false, 'why', 'account'); end if;
      update public.burin_settings set value = btrim(r ->> 'account') where key = 'money_account';
    end if;
  else
    return jsonb_build_object('ok', false, 'why', 'what');
  end if;
  return jsonb_build_object('ok', true, 'id', i);
end $$;

-- 021's summary with the alerts to check (money_alerts: those of level warn)
create or replace function public.owner_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d0 timestamptz := public.owner_day0(); m0 timestamptz := public.owner_month0(); r jsonb;
begin
  perform public.owner_gate();
  select jsonb_build_object(
    'open', (select count(*) from public.owner_inbox(30) i where i.done_at is null),
    'late', (select count(*) from public.owner_inbox(30) i where i.done_at is null and i.at < now() - interval '24 hours'),
    'users_today', (select count(*) from (
        select d.owner as u from public.docs d where d.updated_at >= d0 and d.owner not in (select public.owner_skip_ids())
        union select s.user_id from auth.sessions s
          where greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) >= d0 and s.user_id not in (select public.owner_skip_ids())) x),
    'accounts', (select count(*) from auth.users u where u.id not in (select public.owner_skip_ids())),
    'new_today', (select count(*) from auth.users u where u.created_at >= d0 and u.id not in (select public.owner_skip_ids())),
    'skipped', (select count(*) from auth.users u where u.id in (select public.owner_skip_ids())),
    'ai_month', (select coalesce(sum(c.cost), 0) from public.ai_calls c where c.at >= m0),
    'ai_calls_month', (select count(*) from public.ai_calls c where c.at >= m0),
    'revenue_month', round(coalesce((select sum(c.price) from public.owner_charges() c where c.at >= m0), 0) * public.owner_keep() / 100.0, 2),
    'money_alerts', (select count(*) from jsonb_array_elements(public.owner_alerts()) x where x ->> 'level' = 'warn'),
    'reports_table', to_regclass('public.problem_reports') is not null,
    'errors_table', to_regclass('public.client_errors') is not null,
    'server_now', now()) into r;
  return r;
end $$;

-- 021's morning e-mail with the alerts of level warn
create or replace function public.owner_daily() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  d0 timestamptz := public.owner_day0(); y0 timestamptz := public.owner_day0() - interval '1 day';
  v_day date := (now() at time zone 'Asia/Bangkok')::date; got date; e jsonb := '{}'::jsonb; mo jsonb; cur jsonb;
begin
  insert into public.owner_daily_sent (day) values (v_day) on conflict do nothing returning owner_daily_sent.day into got;
  delete from public.owner_daily_sent s where s.day < v_day - 60;
  if got is null then return jsonb_build_object('ok', false); end if;
  if to_regclass('public.client_errors') is not null then
    execute $q$ select jsonb_build_object(
        'errors', count(*) filter (where message not in ('ai report', 'problem report', 'unclean exit')),
        'exits', count(*) filter (where message = 'unclean exit'))
      from public.client_errors where at >= $1 and at < $2 $q$ into e using y0, d0;
  end if;
  mo := public.owner_money_of(1);
  cur := mo -> 'months' -> 0;
  return jsonb_build_object('ok', true, 'day', to_char(y0 at time zone 'Asia/Bangkok', 'YYYY-MM-DD'),
    'accounts', (select count(*) from auth.users u where u.id not in (select public.owner_skip_ids())),
    'new_accounts', (select count(*) from auth.users u where u.created_at >= y0 and u.created_at < d0 and u.id not in (select public.owner_skip_ids())),
    'active', (select count(*) from (
        select d.owner from public.docs d where d.updated_at >= y0 and d.updated_at < d0 and d.owner not in (select public.owner_skip_ids())
        union select s.user_id from auth.sessions s
          where greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) >= y0
            and greatest(s.created_at, s.updated_at, public.ts_or_null(to_jsonb(s) ->> 'refreshed_at')) < d0 and s.user_id not in (select public.owner_skip_ids())) x),
    'reports', (select count(*) from public.owner_inbox(2) i where i.at >= y0 and i.at < d0),
    'open', (select count(*) from public.owner_inbox(30) i where i.done_at is null),
    'late', (select count(*) from public.owner_inbox(30) i where i.done_at is null and i.at < now() - interval '24 hours'),
    'errors', coalesce((e ->> 'errors')::int, 0), 'exits', coalesce((e ->> 'exits')::int, 0), 'errors_table', e <> '{}'::jsonb,
    'bought', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.first_at >= y0 and pu.first_at < d0),
    'refunds', (select count(*) from public.purchases pu where pu.env <> 'sandbox' and pu.state = 'revoked' and pu.updated_at >= y0 and pu.updated_at < d0),
    'ai_yday', round(coalesce((select sum(x.cost) from public.ai_calls x where x.at >= y0 and x.at < d0), 0) / 100.0, 2),
    'net_month', cur -> 'net', 'ai_month', cur -> 'ai', 'fixed_month', cur -> 'fixed', 'profit_month', cur -> 'profit',
    'payers', mo -> 'payers', 'mrr', mo -> 'mrr',
    'alerts', (select coalesce(jsonb_agg(x), '[]'::jsonb) from jsonb_array_elements(public.owner_alerts()) x where x ->> 'level' = 'warn'));
end $$;

revoke all on function public.owner_mnow(), public.owner_mshift(text, integer), public.owner_mstart(text), public.owner_net_of(text),
  public.owner_cost_next(public.owner_costs), public.owner_alerts(), public.owner_books(text), public.owner_books_save(text, jsonb),
  public.owner_summary(), public.owner_daily() from public, anon, authenticated;
grant execute on function public.owner_books(text), public.owner_books_save(text, jsonb), public.owner_summary() to authenticated;
grant execute on function public.owner_daily() to service_role;

-- ======== 023_platform.sql ========

-- 023_platform.sql: iOS or Android, apart (owner asked 14 Dec 2026: "to find where a problem comes from")
-- Rerunnable, deletes nothing. Needs 016 to 022.
-- * owner_charges_s(): owner_charges() of 017 with the store of each charge (owner_charges keeps its shape: callers)
-- * owner_net_store(month, store): what one store should pay for the sales of one month
-- * owner_alerts() of 022 again: a missing or different payout is told per store (App Store, Google Play)
-- * owner_platform(days): through owner_gate, numbers only, per group ios (iPad iPhone), android, other (computers):
--   accounts that used the app and of them the installed app, the opening time, errors and exits of the app and the
--   most common error, reports, and this month's money per store. The owner's own and test accounts (021) are left
--   out of the people; money counts all, as everywhere.

-- which group a device string is in (errDevice() of the app: "iPad 18.2 Safari 18 ...", "Android 14 Chrome 131 ...")
create or replace function public.owner_os_group(p text) returns text
language sql immutable as $$
  select case when coalesce(p, '') ~* '^(ipad|iphone|ipod)' then 'ios' when coalesce(p, '') ~* '^android' then 'android' else 'other' end;
$$;

create or replace function public.owner_charges_s()
returns table (store text, product text, kind text, plan text, months integer, price integer, at timestamptz, owner uuid)
language sql stable security definer set search_path = public as $$
  with p as (
    select pu.store, pu.owner, pu.product, s.kind, s.plan, s.months, s.price,
      pu.first_at + make_interval(days => coalesce(s.trial_days, 0)) as anchor,
      least(coalesce(pu.until, 'infinity'::timestamptz), now(),
        case when pu.state = 'replaced' then pu.updated_at else 'infinity'::timestamptz end) as stop
    from public.purchases pu join public.store_products s on s.product = pu.product
    where pu.env <> 'sandbox' and pu.state not in ('revoked', 'pending') and s.price is not null
  )
  select p.store, p.product, p.kind, p.plan, p.months, p.price, p.anchor + make_interval(months => g * coalesce(p.months, 0)), p.owner
  from p cross join lateral generate_series(0, case when coalesce(p.months, 0) <= 0 then 0
      else greatest(0, ceil(extract(epoch from (p.stop - p.anchor)) / 86400.0 / 28 / p.months)::int) end) g
  where p.anchor + make_interval(months => g * coalesce(p.months, 0)) < p.stop;
$$;

create or replace function public.owner_net_store(p_month text, p_store text) returns numeric
language sql stable security definer set search_path = public as $$
  select round(coalesce(sum(c.price), 0) * public.owner_keep() / 100.0, 2) from public.owner_charges_s() c
  where c.store = p_store and c.at >= public.owner_mstart(p_month) and c.at < public.owner_mstart(public.owner_mshift(p_month, 1));
$$;

create or replace function public.owner_alerts() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  mn text := public.owner_mnow(); dd integer := extract(day from now() at time zone 'Asia/Bangkok')::int;
  today date := (now() at time zone 'Asia/Bangkok')::date;
  a jsonb := '[]'::jsonb; m text; est numeric; got numeric; x numeric; sp jsonb; c public.owner_costs%rowtype; nx date; left_n integer; pool numeric; used numeric; pr numeric; st text;
begin
  -- each store on its own (023): Apple and Google pay apart, so a missing or wrong payout says which store
  m := public.owner_mshift(mn, -2);
  foreach st in array array['apple', 'google'] loop
    est := public.owner_net_store(m, st);
    if dd >= 12 and est >= 1 and not exists (select 1 from public.owner_ledger l where l.kind = 'payout' and l.for_month = m and l.source = st) then
      a := a || jsonb_build_object('k', 'payout_missing', 'level', 'warn', 'month', m, 'est', est, 'store', st);
    end if;
  end loop;
  for m, st in select distinct l.for_month, l.source from public.owner_ledger l
      where l.kind = 'payout' and l.source in ('apple', 'google') and l.for_month >= public.owner_mshift(mn, -6) order by 1, 2 loop
    est := public.owner_net_store(m, st);
    select sum(l.amount) into got from public.owner_ledger l where l.kind = 'payout' and l.for_month = m and l.source = st;
    if abs(got - est) >= 100 and abs(got - est) > 0.15 * greatest(est, 1)
       and not exists (select 1 from public.owner_checks k where k.month = m and k.item = 'diff') then
      a := a || jsonb_build_object('k', 'payout_diff', 'level', 'warn', 'month', m, 'est', est, 'got', got, 'store', st);
    end if;
  end loop;
  select coalesce(sum(l.amount) filter (where l.account = 'personal' and l.kind in ('payout', 'income')), 0)
       - coalesce(sum(l.amount) filter (where l.kind = 'move'), 0) into x from public.owner_ledger l;
  if x >= 1 then a := a || jsonb_build_object('k', 'personal', 'level', 'warn', 'amount', x); end if;
  select coalesce(sum(l.amount) filter (where l.account = 'burin' and l.kind in ('payout', 'income')), 0)
       + coalesce(sum(l.amount) filter (where l.kind = 'move'), 0)
       - coalesce(sum(l.amount) filter (where l.kind = 'aside'), 0) into x from public.owner_ledger l;
  if x >= 1 then
    begin sp := public.burin_setting('money_split')::jsonb; exception when others then sp := '{}'::jsonb; end;
    a := a || jsonb_build_object('k', 'split', 'level', 'warn', 'amount', x, 'parts', (select coalesce(jsonb_object_agg(e.key, round(x * (e.value #>> '{}')::numeric / 100, 2)), '{}'::jsonb)
      from jsonb_each(coalesce(sp, '{}'::jsonb)) e where jsonb_typeof(e.value) = 'number'));
  end if;
  for c in select * from public.owner_costs k where k.every in ('year', 'once') and (k.until is null or k.until >= today) loop
    nx := public.owner_cost_next(c);
    if nx is not null and nx <= today + 14 and nx >= today - 7
       and not exists (select 1 from public.owner_ledger l where l.cost_id = c.id and l.day >= nx - 30) then
      a := a || jsonb_build_object('k', 'cost_due', 'level', 'warn', 'id', c.id, 'name', c.name, 'amount', c.amount, 'cur', c.cur, 'due', nx, 'days', nx - today);
    end if;
  end loop;
  m := public.owner_mshift(mn, -1);
  select 5 - count(*) into left_n from public.owner_checks k where k.month = m and k.item in ('payout', 'statement', 'compare', 'split', 'costs');
  if dd >= 10 and left_n > 0 and (exists (select 1 from public.owner_ledger) or public.owner_net_of(m) > 0) then
    a := a || jsonb_build_object('k', 'checks', 'level', 'warn', 'month', m, 'left', left_n);
  end if;
  if extract(month from now() at time zone 'Asia/Bangkok') in (3, 9) and not exists (select 1 from public.owner_checks k where k.month = mn and k.item = 'tax') then
    a := a || jsonb_build_object('k', 'tax', 'level', 'warn', 'month', mn, 'half', extract(month from now() at time zone 'Asia/Bangkok') = 9);
  end if;
  pool := public.burin_num('ai_free_pool', 0);
  select coalesce(sum(x2.cost), 0) into used from public.ai_calls x2 where not x2.paid and x2.at >= public.owner_month0();
  if pool > 0 and used >= 0.8 * pool then a := a || jsonb_build_object('k', 'ai_pool', 'level', 'warn', 'pct', round(100 * used / pool)); end if;
  pr := public.owner_net_of(mn) - round(coalesce((select sum(x3.cost) from public.ai_calls x3 where x3.at >= public.owner_month0()), 0) / 100.0, 2) - round(public.owner_fixed(public.owner_month0()), 2);
  if pr < 0 then a := a || jsonb_build_object('k', 'loss', 'level', 'info', 'month', mn, 'profit', pr); end if;
  return a;
end $$;

create or replace function public.owner_platform(p_days integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  n integer := greatest(1, least(coalesce(p_days, 7), 90));
  d0 timestamptz := now() - make_interval(days => n);
  day0 date := (now() at time zone 'Asia/Bangkok')::date - (n - 1);
  m0 timestamptz := public.owner_month0(); k numeric := public.owner_keep();
  g text; r jsonb := '{}'::jsonb; err jsonb := '{}'::jsonb; rep jsonb := '{}'::jsonb; ce boolean; pr boolean;
begin
  perform public.owner_gate();
  ce := to_regclass('public.client_errors') is not null; pr := to_regclass('public.problem_reports') is not null;
  if ce then
    execute $q$
      with e as (select public.owner_os_group(x.device) as g, x.message, x.device from public.client_errors x where x.at >= $1),
      t as (select e.g, count(*) filter (where e.message not in ('ai report', 'problem report', 'unclean exit')) as errors,
          count(*) filter (where e.message = 'unclean exit') as exits,
          count(distinct e.device) filter (where e.message not in ('ai report', 'problem report')) as devices,
          count(*) filter (where e.message in ('ai report', 'problem report')) as reports from e group by e.g),
      tops as (select distinct on (e.g) e.g, left(e.message, 160) as top, count(*) as top_n from e
          where e.message not in ('ai report', 'problem report', 'unclean exit') group by e.g, left(e.message, 160) order by e.g, count(*) desc)
      select coalesce(jsonb_object_agg(t.g, jsonb_build_object('errors', t.errors, 'exits', t.exits, 'devices', t.devices, 'top', tops.top,
          'top_n', coalesce(tops.top_n, 0), 'reports', t.reports)), '{}'::jsonb)
      from t left join tops on tops.g = t.g
    $q$ into err using d0;
  end if;
  if pr then
    execute $q$
      select coalesce(jsonb_object_agg(g, n), '{}'::jsonb) from (select public.owner_os_group(p.device) as g, count(*) as n
        from public.problem_reports p where p.at >= $1 group by 1) t
    $q$ into rep using d0;
  end if;
  foreach g in array array['ios', 'android', 'other'] loop
    r := r || jsonb_build_object(g, jsonb_build_object(
      'users', (select count(distinct u.owner) from public.usage_days u where u.day >= day0 and public.owner_os_group(u.meta ->> 'os') = g
          and u.owner not in (select public.owner_skip_ids())),
      'app_users', (select count(distinct u.owner) from public.usage_days u where u.day >= day0 and public.owner_os_group(u.meta ->> 'os') = g
          and u.meta ->> 'home' = 'app' and u.owner not in (select public.owner_skip_ids())),
      'boot50', (select percentile_disc(0.5) within group (order by (u.meta ->> 'boot')::int) from public.usage_days u
          where u.day >= day0 and public.owner_os_group(u.meta ->> 'os') = g and u.meta ->> 'boot' is not null and u.owner not in (select public.owner_skip_ids())),
      'errors', coalesce((err -> g ->> 'errors')::int, 0), 'exits', coalesce((err -> g ->> 'exits')::int, 0),
      'devices', coalesce((err -> g ->> 'devices')::int, 0), 'top', err -> g -> 'top', 'top_n', coalesce((err -> g ->> 'top_n')::int, 0),
      'reports', coalesce((rep ->> g)::int, 0) + coalesce((err -> g ->> 'reports')::int, 0)));
  end loop;
  foreach g in array array['apple', 'google'] loop
    r := jsonb_set(r, array[case g when 'apple' then 'ios' else 'android' end], (r -> case g when 'apple' then 'ios' else 'android' end) || jsonb_build_object(
      'store', g,
      'net_month', (select round(coalesce(sum(c.price), 0) * k / 100.0, 2) from public.owner_charges_s() c where c.store = g and c.at >= m0),
      'sales_month', (select count(*) from public.purchases p where p.store = g and p.env <> 'sandbox' and p.state not in ('revoked', 'pending') and p.first_at >= m0),
      'payers', (select count(distinct p.owner) from public.purchases p where p.store = g and p.env <> 'sandbox' and public.purchase_live(p)),
      'refunds_month', (select count(*) from public.purchases p where p.store = g and p.env <> 'sandbox' and p.state = 'revoked' and p.updated_at >= m0)));
  end loop;
  return jsonb_build_object('days', n, 'errors_table', ce, 'reports_table', pr, 'groups', r, 'server_now', now());
end $$;

revoke all on function public.owner_os_group(text), public.owner_charges_s(), public.owner_net_store(text, text),
  public.owner_alerts(), public.owner_platform(integer) from public, anon, authenticated;
grant execute on function public.owner_platform(integer) to authenticated;

-- ======== 024_dev_errors.sql ========

-- 024_dev_errors.sql: the weekly round that mends what the app reports (owner 22 Dec 2026)
-- Rerunnable, deletes nothing. Needs 023.
-- * dev_errors(days): totals of the error reports only, for the round that looks for what to mend: the message, the
--   place in the code, how many times, on how many kinds of device, which versions. No account, e-mail or notebook is
--   in client_errors, and reports people wrote (problem report, ai report) are left out. It reads, nothing else.
-- * It needs a key of its own in the header X-Burin-Dev-Key. The key is made in the SQL Editor with
--   select public.dev_key_new();  it is shown that one time and only its hash is kept. A new one ends the old one, and
--   select public.dev_key_off();  ends it with nothing in its place. No Secret key of the project is involved.

create table if not exists public.dev_keys (
  hash text primary key,
  made timestamptz not null default now(),
  off timestamptz
);
alter table public.dev_keys enable row level security;
revoke all on public.dev_keys from public, anon, authenticated;

create or replace function public.dev_key_off() returns text
language sql security definer set search_path = public as $$
  update public.dev_keys set off = now() where off is null;
  select 'ปิดกุญแจแล้ว'::text;
$$;

create or replace function public.dev_key_new() returns text
language plpgsql security definer set search_path = public as $$
declare k text := 'bdk_' || replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  perform public.dev_key_off();
  insert into public.dev_keys (hash) values (encode(sha256(convert_to(k, 'UTF8')), 'hex'));
  return k;
end $$;

create or replace function public.dev_errors(p_days integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare k text := coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'x-burin-dev-key', '');
  n integer := greatest(1, least(coalesce(p_days, 7), 90)); r jsonb;
begin
  if not exists (select 1 from public.dev_keys d where d.off is null and d.hash = encode(sha256(convert_to(k, 'UTF8')), 'hex')) then
    raise exception 'BURIN_DEV';
  end if;
  if to_regclass('public.client_errors') is null then return jsonb_build_object('table', false); end if;
  execute $q$
    with e as (select x.*, public.owner_os_group(x.device) as g from public.client_errors x
      where x.at >= now() - make_interval(days => $1) and x.message not in ('ai report', 'problem report'))
    select jsonb_build_object('table', true, 'days', $1, 'server_now', now(),
      'errors', (select count(*) from e where message <> 'unclean exit'),
      'exits', (select count(*) from e where message = 'unclean exit'),
      'top', coalesce((select jsonb_agg(t order by t.devices desc, t.n desc, t.message) from (
          select left(message, 200) as message, left(min(place), 200) as place, count(*) as n, count(distinct device) as devices,
            min(at) as first, max(at) as last, count(*) filter (where g = 'ios') as ios, count(*) filter (where g = 'android') as android,
            count(*) filter (where g = 'other') as other, (array_agg(distinct version))[1:12] as versions
          from e where message <> 'unclean exit' group by left(message, 200)
          order by count(distinct device) desc, count(*) desc, left(message, 200) limit 40) t), '[]'::jsonb),
      'exit_where', coalesce((select jsonb_agg(t order by t.n desc, t.w) from (
          select coalesce(substring(place from '(?:^| )w=(\S+)'), '?') as w, g, count(*) as n
          from e where message = 'unclean exit' group by 1, 2 order by 3 desc, 1 limit 20) t), '[]'::jsonb),
      'by_version', coalesce((select jsonb_agg(t order by t.last desc) from (
          select version, count(*) filter (where message <> 'unclean exit') as errors, count(*) filter (where message = 'unclean exit') as exits, max(at) as last
          from e group by version order by max(at) desc limit 12) t), '[]'::jsonb))
  $q$ into r using n;
  return r;
end $$;

revoke all on function public.dev_key_off(), public.dev_key_new(), public.dev_errors(integer) from public, anon, authenticated;
grant execute on function public.dev_errors(integer) to anon;

-- ======== 025_dev_exits.sql ========

-- 025_dev_exits.sql: what kind of unclean exits there are, for the weekly round (task 5.3)
-- Rerunnable, deletes nothing. Needs 024.
-- * dev_errors gives exits by screen only, so a page the system ended looks the same as an app the person swiped away.
--   dev_exits(days) reads the same 'unclean exit' rows and adds what tells them apart: how long until the app was
--   opened again, end= from the iPad app, app, home or browser, the device group, pdf or not, and the ranges of
--   minutes open, pages opened, canvas memory and seconds idle. It reads, nothing else.
-- * The same key as dev_errors (X-Burin-Dev-Key) and the same grants.
-- * The place column is text anyone can send. No part of it comes out: every field is read with a strict pattern
--   (a number of at most five digits, or a word of a fixed list), and so is the version. How to read the values:
--   docs/error_rounds.md

do $$ begin
  if to_regclass('public.dev_keys') is null then raise exception 'BURIN: run 024_dev_errors.sql first'; end if;
end $$;

create or replace function public.dev_exits(p_days integer) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare k text := coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'x-burin-dev-key', '');
  n integer := greatest(1, least(coalesce(p_days, 7), 90)); r jsonb; grp text;
begin
  if not exists (select 1 from public.dev_keys d where d.off is null and d.hash = encode(sha256(convert_to(k, 'UTF8')), 'hex')) then
    raise exception 'BURIN_DEV';
  end if;
  if to_regclass('public.client_errors') is null then return jsonb_build_object('table', false); end if;
  /* the device group of 023 when it is there, the same rule here when it is not */
  grp := case when to_regprocedure('public.owner_os_group(text)') is not null then 'public.owner_os_group(x.device)'
    else $g$case when coalesce(x.device, '') ~* '^(ipad|iphone|ipod)' then 'ios' when coalesce(x.device, '') ~* '^android' then 'android' else 'other' end$g$ end;
  execute format($q$
    with p as (
      select x.at, (x.at at time zone 'Asia/Bangkok')::date as day, %s as device,
        substring(x.version from '^(\d{8}-[0-9a-f]{7,8})$') as version,
        substring(x.place from '(?:^| )was=(\d{8}-[0-9a-f]{7,8})(?= |$)') as was,
        substring(x.place from '(?:^| )w=(own|student|live-student|live-teacher|class|lecture|hw|term|mywork|audience|roomscreen|loading)(?= |$)') as screen,
        substring(x.place from '(?:^| )(app|home|browser)(?= |$)') as how,
        substring(x.place from '(?:^| )end=(page\d{1,2}|active|inactive|background|closed)(?= |$)') as ended,
        substring(x.place from '(?:^| )gap=(\d{1,5})[smh](?= |$)')::bigint
          * case substring(x.place from '(?:^| )gap=\d{1,5}([smh])(?= |$)') when 's' then 1 when 'm' then 60 when 'h' then 3600 end as gap_s,
        substring(x.place from '(?:^| )pdf=(\d{1,5})(?= |$)')::integer as pdfs,
        substring(x.place from '(?:^| )up=(\d{1,5})m(?= |$)')::integer as up_m,
        substring(x.place from '(?:^| )opens=(\d{1,5})(?= |$)')::integer as opens,
        substring(x.place from '(?:^| )cv=(\d{1,5})MB(?= |$)')::integer as cv_mb,
        substring(x.place from '(?:^| )idle=(\d{1,5})s(?= |$)')::integer as idle_s
      from public.client_errors x
      where x.message = 'unclean exit' and x.at >= now() - make_interval(days => $1)
    ), v as (
      select d.dim, d.val, count(*) as n from p cross join lateral (values
        ('gap', case when gap_s is null then 'unknown' when gap_s < 30 then 'under_30s' when gap_s < 300 then 'under_5m' when gap_s < 3600 then 'under_1h' else 'longer' end),
        ('end', case when ended is null then 'none' when ended like 'page%%' then 'page' else ended end),
        ('how', coalesce(how, 'unknown')),
        ('device', device),
        ('screen', coalesce(screen, 'unknown')),
        ('pdf', case when pdfs is null then 'unknown' when pdfs > 0 then 'with' else 'without' end),
        ('up', case when up_m is null then 'unknown' when up_m < 5 then 'under_5m' when up_m < 30 then '5m_to_29m' when up_m < 120 then '30m_to_2h' else '2h_or_more' end),
        ('opens', case when opens is null then 'unknown' when opens <= 2 then '0_to_2' when opens <= 10 then '3_to_10' when opens <= 30 then '11_to_30' else 'over_30' end),
        ('cv', case when cv_mb is null then 'unknown' when cv_mb < 50 then 'under_50mb' when cv_mb < 200 then '50_to_199mb' when cv_mb < 500 then '200_to_499mb' else '500mb_or_more' end),
        ('idle', case when idle_s is null then 'unknown' when idle_s < 10 then 'under_10s' when idle_s < 60 then '10s_to_59s' when idle_s < 600 then '1m_to_9m' else '10m_or_more' end)
      ) d(dim, val) group by 1, 2
    )
    select jsonb_build_object('table', true, 'days', $1, 'server_now', now(),
      'exits', (select count(*) from p),
      'totals', coalesce((select jsonb_object_agg(dim, o) from (select dim, jsonb_object_agg(val, n) as o from v group by dim) t), '{}'::jsonb),
      'recent', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('day', day, 'version', version, 'was', was, 'device', device,
          'screen', screen, 'how', how, 'end', ended, 'gap_s', gap_s, 'pdf', pdfs > 0, 'up_m', up_m, 'opens', opens, 'cv_mb', cv_mb, 'idle_s', idle_s)) order by at desc)
        from (select * from p order by at desc limit 30) q), '[]'::jsonb))
  $q$, grp) into r using n;
  return r;
end $$;

revoke all on function public.dev_exits(integer) from public, anon, authenticated;
grant execute on function public.dev_exits(integer) to anon;

-- ======== 026_seats.sql ========

-- 026: which devices have the seats of an account (needs 006 and 010).
-- Until now the oldest sign-in kept its seat until 60 idle days, so an old browser or an app installed again held the only
-- seat of a free account and the iPad in use was the one refused. Now a device used in the last devices_fresh_days days
-- comes before one that was not; between two that are both in use the earlier sign-in still comes first, so a second device
-- does not push the first one out. The device that asks is in use by asking. One account can also be given its own number of devices (account_limits.devices).
-- Runs again safely; deletes nothing and signs nobody out.

alter table public.account_limits add column if not exists devices int;
comment on column public.account_limits.devices is 'devices this account may use at once; empty: by its plan; 0: no limit';

insert into public.burin_settings (key, value, note) values
  ('devices_fresh_days', '7', 'a device used within this many days gets a seat before one that was not; empty: the earliest sign-in first')
on conflict (key) do nothing;

create or replace function public.devices_of(p_owner uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select coalesce((select l.devices::bigint from public.account_limits l where l.owner = p_owner and l.devices >= 0),
    public.plan_limit(p_owner, 'devices'), public.burin_num('devices_max', 0));
$$;

create or replace function public.device_seats(p_owner uuid, p_me uuid)
returns table (session uuid, made timestamptz, active timestamptz, agent text, screen boolean, idle boolean, seat boolean)
language sql stable security definer set search_path = public as $$
  with s as (
    select x.id, x.created_at as made,
      greatest(x.created_at, x.updated_at, public.ts_or_null(to_jsonb(x) ->> 'refreshed_at'),
        (select max(greatest(r.created_at, r.updated_at)) from auth.refresh_tokens r where r.session_id = x.id)) as active,
      to_jsonb(x) ->> 'user_agent' as agent
    from auth.sessions x
    where x.user_id = p_owner and (public.ts_or_null(to_jsonb(x) ->> 'not_after') is null or public.ts_or_null(to_jsonb(x) ->> 'not_after') > now())
  ), k as (
    select s.*, coalesce(d.screen, false) as screen,
      coalesce(s.id is distinct from p_me and public.burin_num('devices_idle_days', 0) > 0
        and s.active < now() - make_interval(days => public.burin_num('devices_idle_days', 0)::int), false) as idle,
      coalesce(s.id is distinct from p_me and public.burin_num('devices_fresh_days', 0) > 0
        and s.active < now() - make_interval(days => public.burin_num('devices_fresh_days', 0)::int), false) as old
    from s left join public.account_devices d on d.session = s.id and d.owner = p_owner
  )
  select k.id, k.made, k.active, k.agent, k.screen, k.idle,
    not k.screen and not k.idle and public.devices_of(p_owner) > 0
      and row_number() over (partition by (not k.screen and not k.idle)
        order by k.old, case when k.old then k.active end desc, k.made, k.id) <= public.devices_of(p_owner)
  from k;
$$;

revoke all on function public.devices_of(uuid), public.device_seats(uuid, uuid) from public, anon, authenticated;

-- ======== 027_lift.sql ========

-- 027_lift.sql: the detailed 3D copy of a picture (task 1.4-ฎ, owner 29 Dec 2026). Builds on 005, 006 and 009. Safe to run
-- again. It adds one table and new functions and changes nothing that is there: plans, purchases and AI stay as they are.
--
-- The server function "lift" (supabase/functions/lift) has a picture made into a real 3D model by a paid service. Each
-- piece costs real money, so the database decides who may start one, and it is closed until the owner opens it:
--   lift_on        '1' opens it; empty: closed for everyone
--   lift_creator   pieces a month in the creator plan (3); lift_<plan> for another plan, empty: none
--   lift_trial     pieces a month while the store still gives the plan for free (0, owner 29 Dec 2026)
--   lift_cost      what one piece costs us, in satang (1400), counted when it starts
--   lift_pool      satang a month for everyone together (100000 = 1,000 baht); past it, it waits for next month
-- account_limits.lift_extra: pieces given to one account beside its plan (by hand now, a pack from the store later).
-- A piece that failed gives its right back, but what it cost still counts in the pool.

alter table public.account_limits add column if not exists lift_extra integer;
comment on column public.account_limits.lift_extra is 'detailed 3D pieces given to this account beside its plan, all time';

insert into public.burin_settings (key, value, note) values
  ('lift_on', null, 'detailed 3D pieces: 1 opens it, empty: closed'),
  ('lift_creator', '3', 'detailed 3D pieces a month in the creator plan'),
  ('lift_trial', '0', 'detailed 3D pieces a month during a free trial'),
  ('lift_cost', '1400', 'what one detailed 3D piece costs us, in satang'),
  ('lift_pool', '100000', 'satang a month for the detailed 3D pieces of everyone together')
on conflict (key) do nothing;

create table if not exists public.lift_jobs (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references auth.users (id) on delete cascade,
  at timestamptz not null default now(),
  state text not null default 'new' check (state in ('new', 'view', 'turn', 'mesh', 'done', 'failed')),
  extra boolean not null default false,
  ref text,                                    -- the request at the service that is running now
  cost numeric not null default 0,             -- satang
  why text
);
create index if not exists lift_jobs_owner on public.lift_jobs (owner, at);
create index if not exists lift_jobs_at on public.lift_jobs (at);
alter table public.lift_jobs enable row level security;
revoke all on public.lift_jobs from anon, authenticated;

create or replace function public.lift_month() returns timestamptz
language sql stable set search_path = public as $$
  select date_trunc('month', now() at time zone 'Asia/Bangkok') at time zone 'Asia/Bangkok';
$$;

-- may this account start a piece now: { ok, why, of, used, extra }
create or replace function public.lift_state(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare trial boolean := false; n_of bigint; n_used bigint; n_extra bigint; n_open bigint; spent numeric; why text;
begin
  n_of := coalesce(public.plan_limit(p_owner, 'lift'), 0);
  if n_of > 0 and exists (select 1 from public.purchases p join public.store_products s on s.product = p.product
      where p.owner = p_owner and s.kind = 'plan' and p.trial and public.purchase_live(p))
     and not exists (select 1 from public.purchases p join public.store_products s on s.product = p.product
      where p.owner = p_owner and s.kind in ('plan', 'life') and not p.trial and public.purchase_live(p)) then
    trial := true; n_of := least(n_of, public.burin_num('lift_trial', 0));
  end if;
  select count(*) into n_used from public.lift_jobs j where j.owner = p_owner and not j.extra and j.state <> 'failed' and j.at >= public.lift_month();
  select greatest(coalesce((select l.lift_extra from public.account_limits l where l.owner = p_owner), 0)
    - (select count(*) from public.lift_jobs j where j.owner = p_owner and j.extra and j.state <> 'failed'), 0) into n_extra;
  -- one at a time for a person; one left behind for an hour no longer holds the next one up
  select count(*) into n_open from public.lift_jobs j where j.owner = p_owner and j.state not in ('done', 'failed') and j.at > now() - interval '1 hour';
  select coalesce(sum(j.cost), 0) into spent from public.lift_jobs j where j.at >= public.lift_month();
  why := case
    when public.burin_setting('lift_on') is distinct from '1' then 'off'
    when n_of = 0 and n_extra = 0 then case when trial then 'trial' else 'plan' end
    when n_open > 0 then 'busy'
    when n_used >= n_of and n_extra = 0 then 'month'
    when spent + public.burin_num('lift_cost', 1400) > public.burin_num('lift_pool', 0) then 'pool'
  end;
  return jsonb_build_object('ok', why is null, 'why', why, 'of', n_of, 'used', n_used, 'extra', n_extra);
end $$;

-- starts one: takes the right and the money first, so that two devices at once cannot start one too many
create or replace function public.lift_begin(p_owner uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare st jsonb; j uuid;
begin
  perform pg_advisory_xact_lock(hashtext('burin-lift'));
  st := public.lift_state(p_owner);
  if not (st ->> 'ok')::boolean then return st; end if;
  insert into public.lift_jobs (owner, extra, cost)
    values (p_owner, (st ->> 'used')::bigint >= (st ->> 'of')::bigint, public.burin_num('lift_cost', 1400)) returning id into j;
  return public.lift_state(p_owner) || jsonb_build_object('ok', true, 'why', null, 'id', j);
end $$;

create or replace function public.lift_get(p_owner uuid, p_id uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('state', j.state, 'ref', j.ref, 'why', j.why, 'age', extract(epoch from now() - j.at)::bigint)
  from public.lift_jobs j where j.id = p_id and j.owner = p_owner;
$$;

-- one step on, only from the state the caller saw: of two devices that look at once, one goes on
create or replace function public.lift_step(p_owner uuid, p_id uuid, p_from text, p_to text, p_ref text default null, p_why text default null)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  update public.lift_jobs j set state = p_to, ref = coalesce(p_ref, j.ref), why = left(p_why, 60)
    where j.id = p_id and j.owner = p_owner and j.state = p_from and j.state not in ('done', 'failed');
  return found;
end $$;

-- what the app shows
create or replace function public.my_lift() returns jsonb
language sql stable security definer set search_path = public as $$
  select case when auth.uid() is null then null else public.lift_state(auth.uid()) end;
$$;

revoke all on function public.lift_month(), public.lift_state(uuid), public.lift_begin(uuid), public.lift_get(uuid, uuid),
  public.lift_step(uuid, uuid, text, text, text, text), public.my_lift() from public, anon, authenticated;
grant execute on function public.lift_state(uuid), public.lift_begin(uuid), public.lift_get(uuid, uuid),
  public.lift_step(uuid, uuid, text, text, text, text) to service_role;
grant execute on function public.my_lift() to authenticated;

commit;
