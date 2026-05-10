-- ══════════════════════════════════════════════════════
--  EduChat Pro — Supabase SQL Schema (v2)
--  شغّل الكود ده كله في Supabase > SQL Editor > New Query
-- ══════════════════════════════════════════════════════

-- ── جدول المستخدمين (مرتبط بـ Supabase Auth) ──────────
create table if not exists public.users (
  id         uuid references auth.users(id) on delete cascade primary key,
  phone      text unique,
  email      text,
  name       text not null default 'مستخدم جديد',
  role       text not null default 'student' check (role in ('admin','teacher','student')),
  avatar     text default '👤',
  color      text default '#6366f1',
  bio        text default '',
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- ── جدول المجموعات ─────────────────────────────────────
create table if not exists public.groups (
  id          uuid default gen_random_uuid() primary key,
  name        text not null,
  description text default '',
  icon        text default '📚',
  color       text default '#6366f1',
  admin_only  boolean default false,
  teacher_id  uuid references public.users(id) on delete set null,
  created_by  uuid references public.users(id),
  created_at  timestamptz default now()
);

-- ── أعضاء المجموعات ────────────────────────────────────
create table if not exists public.group_members (
  group_id  uuid references public.groups(id) on delete cascade,
  user_id   uuid references public.users(id)  on delete cascade,
  joined_at timestamptz default now(),
  primary key (group_id, user_id)
);

-- ── الرسائل ────────────────────────────────────────────
create table if not exists public.messages (
  id         uuid default gen_random_uuid() primary key,
  group_id   uuid references public.groups(id) on delete cascade,
  sender_id  uuid references public.users(id)  on delete set null,
  text       text not null,
  type       text default 'general' check (type in ('general','schedule','announcement','lesson','homework','resource')),
  reactions  jsonb default '{}',
  created_at timestamptz default now()
);

-- ── Indexes ────────────────────────────────────────────
create index if not exists idx_messages_group on public.messages(group_id, created_at);
create index if not exists idx_members_user   on public.group_members(user_id);
create index if not exists idx_users_phone    on public.users(phone);

-- ── Auto-create user profile on signup ────────────────
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.users (id, phone, email, name)
  values (
    new.id,
    new.phone,
    new.email,
    coalesce(
      new.raw_user_meta_data->>'full_name',
      new.raw_user_meta_data->>'name',
      split_part(coalesce(new.email,'مستخدم@email.com'), '@', 1)
    )
  )
  on conflict (id) do update set
    email = excluded.email,
    updated_at = now();
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure public.handle_new_user();

-- ── Row Level Security ─────────────────────────────────
alter table public.users         enable row level security;
alter table public.groups        enable row level security;
alter table public.group_members enable row level security;
alter table public.messages      enable row level security;

-- Users: كل شخص يقرأ الكل، يعدّل بيانات نفسه فقط، الأدمن يعدّل الكل
drop policy if exists "users_select" on public.users;
drop policy if exists "users_update_own" on public.users;
drop policy if exists "users_insert_own" on public.users;
drop policy if exists "admin_manage_users" on public.users;

create policy "users_select"     on public.users for select using (true);
create policy "users_insert_own" on public.users for insert with check (auth.uid() = id);
create policy "users_update_own" on public.users for update using (
  auth.uid() = id or
  exists(select 1 from public.users where id = auth.uid() and role = 'admin')
);
create policy "admin_delete_users" on public.users for delete using (
  exists(select 1 from public.users where id = auth.uid() and role = 'admin')
);

-- Groups: الكل يقرأ، الأدمن والمدرسين يكتبون
drop policy if exists "groups_select" on public.groups;
drop policy if exists "groups_write" on public.groups;
create policy "groups_select" on public.groups for select using (true);
create policy "groups_write"  on public.groups for all using (
  exists(select 1 from public.users where id = auth.uid() and role in ('admin','teacher'))
);

-- Group Members: الكل يقرأ، الأدمن يدير
drop policy if exists "members_select" on public.group_members;
drop policy if exists "members_write" on public.group_members;
create policy "members_select" on public.group_members for select using (true);
create policy "members_write"  on public.group_members for all using (
  exists(select 1 from public.users where id = auth.uid() and role = 'admin')
);

-- Messages: أعضاء الجروب يقرأون ويكتبون حسب الصلاحيات
drop policy if exists "messages_select" on public.messages;
drop policy if exists "messages_insert" on public.messages;
drop policy if exists "messages_update" on public.messages;
create policy "messages_select" on public.messages for select using (
  exists(select 1 from public.group_members where group_id = messages.group_id and user_id = auth.uid())
);
create policy "messages_insert" on public.messages for insert with check (
  auth.uid() = sender_id and
  exists(select 1 from public.group_members where group_id = messages.group_id and user_id = auth.uid()) and (
    -- الأدمن والمدرسين يبعتوا في أي جروب
    exists(select 1 from public.users where id = auth.uid() and role in ('admin','teacher'))
    or
    -- في الجروبات العادية: الطالب مش بيبعت (admin_only = true يبلوكه)
    not exists(select 1 from public.groups where id = messages.group_id and admin_only = true)
  )
);
create policy "messages_update_reactions" on public.messages for update using (
  exists(select 1 from public.group_members where group_id = messages.group_id and user_id = auth.uid())
);

-- ── Enable Realtime ────────────────────────────────────
drop publication if exists supabase_realtime;
create publication supabase_realtime for table public.messages, public.users, public.groups;

-- ══════════════════════════════════════════════════════
--  بيانات أولية — مجموعات بدون أعضاء (الأعضاء يتضافوا بعد التسجيل)
-- ══════════════════════════════════════════════════════
insert into public.groups (id, name, description, icon, color, admin_only) values
  ('10000000-0000-0000-0000-000000000001', 'إعلانات المدرسة',          'الإعلانات الرسمية ومواعيد الدروس', '📢', '#6366f1', true),
  ('10000000-0000-0000-0000-000000000002', 'رياضيات — الصف الثالث',   'مجموعة مادة الرياضيات',             '📐', '#0ea5e9', false),
  ('10000000-0000-0000-0000-000000000003', 'علوم — الصف الثالث',      'مجموعة مادة العلوم',                '🔬', '#10b981', false),
  ('10000000-0000-0000-0000-000000000004', 'لغة عربية — الصف الثالث', 'مجموعة مادة اللغة العربية',         '📚', '#f59e0b', false)
on conflict do nothing;

-- ══════════════════════════════════════════════════════
--  ملاحظة: بعد أول تسجيل دخول، روح لـ:
--  Supabase > Table Editor > users
--  وغيّر الـ role بتاعك لـ "admin"
-- ══════════════════════════════════════════════════════
