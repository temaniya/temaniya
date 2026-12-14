-- התימניה · ניהול משלוחים — סכמת מסד נתונים ל-Supabase
-- להריץ פעם אחת: Supabase → SQL Editor → New query → הדבקה → Run

create extension if not exists pgcrypto;

create table if not exists public.docs (
  path text primary key,
  coll text not null,
  id text not null,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create index if not exists docs_coll_idx on public.docs (coll);

alter table public.docs replica identity full;
alter table public.docs enable row level security;

-- ---------- עזרי הרשאות ----------
create or replace function public.my_type() returns text
language sql stable security definer set search_path = public as $$
  select data->>'type' from public.docs
  where path = 'users/' || auth.uid()::text
    and coalesce(data->>'active','true') <> 'false'
$$;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_type() = 'אדמין', false)
$$;

create or replace function public.is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_type() in ('אדמין','משרד'), false)
$$;

create or replace function public.is_member() returns boolean
language sql stable security definer set search_path = public as $$
  select public.my_type() is not null
$$;

-- ---------- מדיניות גישה ----------
drop policy if exists docs_read on public.docs;
create policy docs_read on public.docs for select to authenticated
  using (public.is_member());

-- הזמנות, משתמשים, רכבים והגדרות: אדמין (והזמנות גם משרד)
drop policy if exists docs_write_admin on public.docs;
create policy docs_write_admin on public.docs for all to authenticated
  using (
    public.is_admin() and coll in ('users','vehicles','orders','config')
    or public.is_staff() and coll = 'orders'
  )
  with check (
    public.is_admin() and coll in ('users','vehicles','orders','config')
    or public.is_staff() and coll = 'orders'
  );

-- מעקב, קווי חלוקה והתראות: כל משתמש פעיל
drop policy if exists docs_write_all on public.docs;
create policy docs_write_all on public.docs for all to authenticated
  using (public.is_member() and coll in ('track','routes','notifs'))
  with check (public.is_member() and coll in ('track','routes','notifs'));

-- נהג/מטבח מעדכנים הזמנה? לא — רק מעקב. (שיבוץ נהג נעשה ע"י משרד/אדמין)

-- ---------- עדכון חלקי של מסמך (כמו update ב-Firestore) ----------
create or replace function public.doc_update(p_path text, p_patch jsonb)
returns void language plpgsql security invoker set search_path = public as $$
begin
  update public.docs
     set data = data || p_patch, updated_at = now()
   where path = p_path;
  if not found then
    raise exception 'document not found: %', p_path using errcode = 'P0002';
  end if;
end $$;

-- ---------- התחברות בשם מלא ----------
-- מחזיר את כתובת ההתחברות הפנימית של משתמש לפי שם מלא (ללא סיסמה)
create or replace function public.auth_email(p_name text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
           'email', data->>'authEmail',
           'active', coalesce(data->>'active','true') <> 'false')
    from public.docs
   where coll = 'users'
     and regexp_replace(trim(coalesce(data->>'first','') || ' ' || coalesce(data->>'last','')), '\s+', ' ', 'g')
         = regexp_replace(trim(p_name), '\s+', ' ', 'g')
   limit 1
$$;
grant execute on function public.auth_email(text) to anon, authenticated;

-- ---------- שינוי קוד של משתמש ע"י אדמין ----------
create or replace function public.admin_set_pin(p_uid uuid, p_password text)
returns void language plpgsql security definer set search_path = public, auth as $$
begin
  if not public.is_admin() then
    raise exception 'admin only' using errcode = '42501';
  end if;
  update auth.users
     set encrypted_password = crypt(p_password, gen_salt('bf')),
         updated_at = now()
   where id = p_uid;
end $$;
revoke all on function public.admin_set_pin(uuid, text) from public, anon;
grant execute on function public.admin_set_pin(uuid, text) to authenticated;

-- ---------- יצירת האדמין הראשון ----------
-- 1. Authentication → Users → Add user: אימייל admin@temaniya.app וסיסמה tmn + הקוד (למשל tmn1234 לקוד 1234), סמנו Auto Confirm
-- 2. להריץ:  select public.bootstrap_admin('שם פרטי','שם משפחה','admin@temaniya.app');
create or replace function public.bootstrap_admin(p_first text, p_last text, p_email text)
returns text language plpgsql security definer set search_path = public, auth as $$
declare v_uid uuid;
begin
  if exists (select 1 from public.docs where coll = 'users' and data->>'type' = 'אדמין') then
    raise exception 'כבר קיים אדמין';
  end if;
  select id into v_uid from auth.users where email = p_email;
  if v_uid is null then raise exception 'לא נמצא משתמש עם האימייל הזה ב-Authentication'; end if;
  insert into public.docs(path, coll, id, data)
  values ('users/' || v_uid, 'users', v_uid::text,
          jsonb_build_object('first', p_first, 'last', p_last, 'type', 'אדמין',
                             'authEmail', p_email, 'active', true, 'pinHash', 'set',
                             'createdAt', (extract(epoch from now())*1000)::bigint));
  return 'נוצר אדמין: ' || p_first || ' ' || p_last;
end $$;
revoke all on function public.bootstrap_admin(text, text, text) from public, anon, authenticated;


-- ---------- הרשאות ל-API (נדרש כשלא מסומן Grant API access automatically) ----------
grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on public.docs to authenticated;
grant execute on function public.my_type() to authenticated;
grant execute on function public.is_admin() to authenticated;
grant execute on function public.is_staff() to authenticated;
grant execute on function public.is_member() to authenticated;
grant execute on function public.doc_update(text, jsonb) to authenticated;

-- ---------- Realtime ----------
do $$ begin
  alter publication supabase_realtime add table public.docs;
exception when duplicate_object then null; end $$;

-- ---------- אחסון תמונות וסרטונים ----------
insert into storage.buckets (id, name, public)
values ('media', 'media', true)
on conflict (id) do nothing;

drop policy if exists media_upload on storage.objects;
create policy media_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'media' and public.is_member());

drop policy if exists media_read on storage.objects;
create policy media_read on storage.objects for select to anon, authenticated
  using (bucket_id = 'media');

-- הגדרת admin_create_user כפי שהיא במסד החי (14/12/26). להוספה לסוף supabase/schema.sql במאגר.
CREATE OR REPLACE FUNCTION public.admin_create_user(p_password text)
 RETURNS TABLE(uid uuid, email text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'extensions'
AS $function$
declare
  v_uid uuid := gen_random_uuid();
  v_email text := 'u' || replace(v_uid::text,'-','') || '@temaniya.app';
begin
  if not public.is_admin() then
    raise exception 'admin only' using errcode = '42501';
  end if;
  insert into auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, created_at, updated_at,
    raw_app_meta_data, raw_user_meta_data, is_super_admin,
    confirmation_token, email_change, email_change_token_new, recovery_token
  ) values (
    '00000000-0000-0000-0000-000000000000', v_uid, 'authenticated', 'authenticated', v_email,
    extensions.crypt(p_password, extensions.gen_salt('bf')),
    now(), now(), now(),
    '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, false,
    '', '', '', ''
  );
  insert into auth.identities (
    id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at
  ) values (
    gen_random_uuid(), v_uid, v_uid::text,
    jsonb_build_object('sub', v_uid::text, 'email', v_email),
    'email', now(), now(), now()
  );
  return query select v_uid, v_email;
end $function$;
