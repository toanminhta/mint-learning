-- Cài đặt MinT Learning trên một dự án Supabase mới.
-- Chạy cả tệp trong SQL Editor. Tệp được tạo từ supabase/migrations.
-- Cập nhật bằng npm run db:bootstrap.

begin;

do $bootstrap$
begin
  if pg_catalog.to_regnamespace('mint') is not null then
    raise exception 'Schema mint đã tồn tại. Hãy kiểm tra lịch sử migration trước khi cài đặt.';
  end if;
end;
$bootstrap$;

-- 202612050001_identity.sql
create schema mint;
revoke all on schema mint from public, anon, authenticated;
alter default privileges in schema mint revoke execute on functions from public;
alter default privileges in schema mint revoke all on tables from public, anon, authenticated;

create table mint.grades (
  id smallint primary key check (id between 6 and 9)
);
insert into mint.grades values (6), (7), (8), (9);

create table mint.profiles (
  id uuid primary key references auth.users on delete cascade,
  email text not null unique,
  full_name text not null default '' check (char_length(full_name) <= 100),
  role text not null default 'student' check (role in ('student', 'teacher', 'super_admin')),
  status text not null default 'pending' check (status in ('pending', 'active', 'locked', 'inactive')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table mint.classes (
  id uuid primary key default gen_random_uuid(),
  teacher_id uuid not null references mint.profiles,
  grade smallint not null references mint.grades,
  name text not null check (char_length(name) between 1 and 48),
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (teacher_id, grade, name)
);
create table mint.class_invites (
  class_id uuid primary key references mint.classes,
  code text not null unique default upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 14)),
  updated_at timestamptz not null default now()
);
create table mint.class_memberships (
  student_id uuid primary key references mint.profiles,
  class_id uuid not null references mint.classes,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index class_memberships_class on mint.class_memberships (class_id);
create table mint.enrollment_requests (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references mint.profiles,
  class_id uuid not null references mint.classes,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index enrollment_one_pending on mint.enrollment_requests(student_id) where status = 'pending';
create index enrollment_by_class on mint.enrollment_requests(class_id, status);
create table mint.enrollment_limits (
  student_id uuid primary key references mint.profiles,
  window_start timestamptz not null default now(),
  tries int not null default 1
);
create table mint.audit_logs (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid references mint.profiles,
  action text not null,
  resource_id uuid,
  details jsonb not null default '{}',
  created_at timestamptz not null default now()
);
create table mint.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references mint.profiles,
  title text not null,
  body text not null default '',
  link text,
  event_key text,
  read_at timestamptz,
  created_at timestamptz not null default now(),
  unique (user_id, event_key)
);
create index notification_user on mint.notifications(user_id, created_at desc);

do $$
declare t text;
begin
  foreach t in array array['grades','profiles','classes','class_invites','class_memberships',
    'enrollment_requests','enrollment_limits','audit_logs','notifications']
  loop
    execute format('alter table mint.%I enable row level security', t);
  end loop;
end $$;

-- A user's editable user_metadata is never a source of email verification or roles.
create function mint.google_email(p_user uuid) returns text
language sql stable security definer set search_path = '' as $$
  select lower(u.email)
    from auth.users u
    join auth.identities i on i.user_id = u.id and i.provider = 'google'
    where u.id = p_user and u.email_confirmed_at is not null
      and lower(u.email) ~ '^[a-z0-9._+%-]+@gmail[.]com$'
      and lower(i.identity_data->>'email') = lower(u.email)
      and i.identity_data->>'email_verified' = 'true'
    limit 1
$$;

create function mint.actor(p_role text default null) returns mint.profiles
language plpgsql stable security definer set search_path = '' as $$
declare p mint.profiles;
begin
  select * into p from mint.profiles where id = auth.uid();
  if p.id is null or p.status <> 'active' or mint.google_email(p.id) is distinct from p.email
    or (p_role is not null and p.role <> p_role) then
    raise exception 'Tài khoản hiện không có quyền thực hiện thao tác này.' using errcode = '42501';
  end if;
  return p;
end $$;

create function mint.owns_class(p_class uuid, p_teacher uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from mint.classes where id = p_class and teacher_id = p_teacher and archived_at is null)
$$;

create function mint.student_class(p_student uuid) returns mint.classes
language sql stable security definer set search_path = '' as $$
  select c.* from mint.class_memberships m join mint.classes c on c.id = m.class_id
  where m.student_id = p_student and c.archived_at is null
$$;

create function mint.audit(p_actor uuid,p_action text,p_id uuid,p_data jsonb default '{}') returns void
language sql set search_path = '' as $$
  insert into mint.audit_logs(actor_id,action,resource_id,details) values(p_actor,p_action,p_id,p_data)
$$;

create function public.mint_session() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare p mint.profiles; c mint.classes; email_address text; request_state text;
begin
  email_address := mint.google_email(auth.uid());
  if email_address is null then return jsonb_build_object('verified',false); end if;
  insert into mint.profiles(id,email) values(auth.uid(),email_address) on conflict(id) do nothing;
  select * into p from mint.profiles where id = auth.uid();
  if p.email is distinct from email_address then
    return jsonb_build_object('verified',false);
  end if;
  c := mint.student_class(p.id);
  select status into request_state from mint.enrollment_requests
    where student_id=p.id order by created_at desc limit 1;
  return to_jsonb(p) || jsonb_build_object('verified',true,'class_id',c.id,'class_name',c.name,
    'grade',c.grade,'enrollment_status',request_state);
end $$;

create function public.mint_enroll(p_full_name text, p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare p mint.profiles; c uuid; tries int; profile_data jsonb;
begin
  profile_data := public.mint_session();
  select * into p from mint.profiles where id=auth.uid() for update;
  if not coalesce((profile_data->>'verified')::boolean,false) or p.role is distinct from 'student'
    or p.status is distinct from 'pending' then
    raise exception 'Tài khoản không thể đăng ký vào lớp.' using errcode='42501';
  end if;
  if exists(select 1 from mint.enrollment_requests where student_id=p.id and status='pending') then
    raise exception 'Bạn đã có yêu cầu đang chờ duyệt.';
  end if;
  if coalesce(char_length(trim(p_full_name)),0) not between 2 and 100
    or trim(p_full_name) ~ '[[:cntrl:]]' then raise exception 'Họ tên cần từ 2 đến 100 ký tự.'; end if;
  insert into mint.enrollment_limits as e(student_id) values(p.id)
    on conflict(student_id) do update set
    tries = case when e.window_start < now()-interval '30 minutes' then 1 else e.tries+1 end,
    window_start = case when e.window_start < now()-interval '30 minutes' then now() else e.window_start end
    returning e.tries into tries;
  if tries > 10 then return jsonb_build_object('error','Bạn đã thử quá nhiều lần. Hãy thử lại sau 30 phút.'); end if;
  select i.class_id into c from mint.class_invites i join mint.classes t on t.id=i.class_id
    join mint.profiles owner on owner.id=t.teacher_id and owner.status='active'
    where i.code=upper(trim(p_code)) and t.archived_at is null;
  if c is null then return jsonb_build_object('error','Mã tham gia không hợp lệ hoặc lớp đã đóng.'); end if;
  update mint.profiles set full_name=trim(p_full_name),updated_at=now() where id=p.id;
  insert into mint.enrollment_requests(student_id,class_id) values(p.id,c);
  return jsonb_build_object('ok',true);
end $$;

create function public.mint_classes() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  return coalesce((select jsonb_agg(to_jsonb(c) || jsonb_build_object('code',i.code,
    'students',(select count(*) from mint.class_memberships m join mint.profiles s on s.id=m.student_id
       where m.class_id=c.id and s.status='active')) order by c.grade,c.name)
    from mint.classes c left join mint.class_invites i on i.class_id=c.id
    where c.teacher_id=p.id), '[]');
end $$;

create function public.mint_save_class(p_name text, p_grade smallint, p_id uuid default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare p mint.profiles := mint.actor('teacher'); c uuid;
begin
  if coalesce(char_length(trim(p_name)),0) not between 1 and 48 or p_name ~ '[[:cntrl:]]'
    or p_grade is null or p_grade not between 6 and 9 then raise exception 'Tên lớp hoặc khối không hợp lệ.'; end if;
  if p_id is null then
    insert into mint.classes(teacher_id,grade,name) values(p.id,p_grade,trim(p_name)) returning id into c;
    insert into mint.class_invites(class_id) values(c);
  else
    update mint.classes set name=trim(p_name),updated_at=now()
      where id=p_id and teacher_id=p.id and grade=p_grade and archived_at is null returning id into c;
    if c is null then raise exception 'Không thể đổi khối của lớp đã tạo.'; end if;
  end if;
  perform mint.audit(p.id,'save_class',c);
  return c;
end $$;

create function public.mint_manage_class(p_id uuid,p_action text) returns void
language plpgsql security definer set search_path = '' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  perform 1 from mint.classes where id=p_id and teacher_id=p.id and archived_at is null for update;
  if not found then raise exception 'Bạn không quản lý lớp này.' using errcode='42501'; end if;
  case p_action
    when 'rotate' then update mint.class_invites set code=upper(substr(replace(gen_random_uuid()::text,'-',''),1,14)),updated_at=now() where class_id=p_id;
    when 'archive' then
      if exists(select 1 from mint.class_memberships where class_id=p_id) or
        exists(select 1 from mint.enrollment_requests where class_id=p_id and status='pending') then
        raise exception 'Hãy chuyển học sinh và xử lý các yêu cầu chờ duyệt trước khi lưu trữ lớp.';
      end if;
      update mint.classes set archived_at=now(),updated_at=now() where id=p_id;
    else raise exception 'Thao tác không hợp lệ.';
  end case;
  perform mint.audit(p.id,p_action||'_class',p_id);
end $$;

create function public.mint_roster() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  return jsonb_build_object(
    'members',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'full_name',s.full_name,
      'email',s.email,'status',s.status,'class_id',c.id,'class_name',c.name,'grade',c.grade) order by c.name,s.full_name)
      from mint.class_memberships m join mint.profiles s on s.id=m.student_id join mint.classes c on c.id=m.class_id
      where c.teacher_id=p.id),'[]'),
    'requests',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'student_id',s.id,'full_name',s.full_name,
      'email',s.email,'class_id',c.id,'class_name',c.name,'created_at',r.created_at) order by r.created_at)
      from mint.enrollment_requests r join mint.profiles s on s.id=r.student_id join mint.classes c on c.id=r.class_id
      where c.teacher_id=p.id and c.archived_at is null and r.status='pending'),'[]'));
end $$;

create function public.mint_review_enrollment(p_id uuid,p_approve boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare p mint.profiles := mint.actor('teacher'); r mint.enrollment_requests; s mint.profiles;
begin
  select * into r from mint.enrollment_requests where id=p_id;
  if r.id is null or not mint.owns_class(r.class_id,p.id) then raise exception 'Yêu cầu nằm ngoài lớp của bạn.' using errcode='42501'; end if;
  select * into s from mint.profiles where id=r.student_id for update;
  select * into r from mint.enrollment_requests where id=p_id for update;
  perform 1 from mint.classes where id=r.class_id and teacher_id=p.id and archived_at is null for update;
  if not found or p_approve is null or r.status<>'pending' or s.status<>'pending' then
    raise exception 'Yêu cầu đã được xử lý hoặc lớp không còn hoạt động.';
  end if;
  if p_approve then
    insert into mint.class_memberships(student_id,class_id) values(s.id,r.class_id);
    update mint.profiles set status='active',updated_at=now() where id=s.id and role='student';
  end if;
  update mint.enrollment_requests set status=case when p_approve then 'approved' else 'rejected' end,updated_at=now() where id=r.id;
  perform mint.audit(p.id,case when p_approve then 'approve_enrollment' else 'reject_enrollment' end,r.id);
end $$;

create function public.mint_manage_student(p_student uuid,p_action text,p_class uuid default null) returns void
language plpgsql security definer set search_path = '' as $$
declare p mint.profiles := mint.actor('teacher'); s mint.profiles; current_class uuid;
begin
  select * into s from mint.profiles where id=p_student and role='student' for update;
  select class_id into current_class from mint.class_memberships where student_id=p_student for update;
  if s.id is null or not mint.owns_class(current_class,p.id) then raise exception 'Học sinh nằm ngoài lớp của bạn.' using errcode='42501'; end if;
  case p_action
    when 'lock' then update mint.profiles set status='locked',updated_at=now() where id=s.id and status='active';
    when 'unlock' then update mint.profiles set status='active',updated_at=now() where id=s.id and status='locked';
    when 'revoke' then update mint.profiles set status='inactive',updated_at=now() where id=s.id;
    when 'reactivate' then update mint.profiles set status='active',updated_at=now() where id=s.id and status='inactive';
    when 'move' then
      perform 1 from mint.classes where id=p_class and teacher_id=p.id and archived_at is null for update;
      if not found then raise exception 'Lớp đích không hợp lệ.'; end if;
      update mint.class_memberships set class_id=p_class,updated_at=now() where student_id=s.id;
    else raise exception 'Thao tác không hợp lệ.';
  end case;
  perform mint.audit(p.id,p_action||'_student',s.id,jsonb_build_object('class_id',p_class));
end $$;

create function public.mint_notifications() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare p mint.profiles := mint.actor();
begin
  return coalesce((select jsonb_agg(to_jsonb(n) - 'user_id' - 'event_key' order by n.created_at desc)
    from (select * from mint.notifications where user_id=p.id order by created_at desc limit 150) n),'[]');
end $$;

create function public.mint_read_notification(p_id uuid default null) returns void
language plpgsql security definer set search_path = '' as $$
declare p mint.profiles := mint.actor();
begin
  update mint.notifications set read_at=now() where user_id=p.id and read_at is null and (p_id is null or id=p_id);
end $$;

create function public.mint_class_announcement(p_class uuid,p_title text,p_body text) returns void
language plpgsql security definer set search_path = '' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  if not mint.owns_class(p_class,p.id) then raise exception 'Bạn không quản lý lớp này.' using errcode='42501'; end if;
  if coalesce(char_length(trim(p_title)),0) not between 1 and 120 or coalesce(char_length(trim(p_body)),0) not between 1 and 2000 then
    raise exception 'Tiêu đề hoặc nội dung thông báo không hợp lệ.';
  end if;
  insert into mint.notifications(user_id,title,body)
    select m.student_id,trim(p_title),trim(p_body) from mint.class_memberships m
    join mint.profiles s on s.id=m.student_id and s.status='active' where m.class_id=p_class;
  perform mint.audit(p.id,'class_announcement',p_class);
end $$;

create function public.mint_admin_teachers() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform mint.actor('super_admin');
  return coalesce((select jsonb_agg(to_jsonb(p) order by p.created_at) from mint.profiles p where p.role='teacher'),'[]');
end $$;

create function public.mint_admin_teacher(p_email text,p_name text,p_active boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare admin mint.profiles := mint.actor('super_admin'); target uuid; existing_role text;
begin
  if p_active is null or coalesce(char_length(trim(p_name)),0) not between 2 and 100 or p_name ~ '[[:cntrl:]]' then
    raise exception 'Họ tên giáo viên không hợp lệ.';
  end if;
  select id into target from auth.users where lower(email)=lower(trim(p_email)) and mint.google_email(id) is not null;
  if target is null then raise exception 'Giáo viên cần đăng nhập Google lần đầu.'; end if;
  select role into existing_role from mint.profiles where id=target for update;
  if existing_role='super_admin' or exists(select 1 from mint.class_memberships where student_id=target)
    or exists(select 1 from mint.enrollment_requests where student_id=target and status='pending') then
    raise exception 'Tài khoản đã có vai trò hoặc yêu cầu học sinh.';
  end if;
  insert into mint.profiles(id,email,full_name,role,status) values(target,lower(trim(p_email)),trim(p_name),'teacher',case when p_active then 'active' else 'locked' end)
    on conflict(id) do update set full_name=excluded.full_name,role='teacher',status=excluded.status,updated_at=now()
    where mint.profiles.role<>'super_admin';
  perform mint.audit(admin.id,'manage_teacher',target);
  return target;
end $$;

revoke all on function public.mint_session(), public.mint_enroll(text,text), public.mint_classes(),
  public.mint_save_class(text,smallint,uuid), public.mint_manage_class(uuid,text), public.mint_roster(),
  public.mint_review_enrollment(uuid,boolean), public.mint_manage_student(uuid,text,uuid),
  public.mint_notifications(), public.mint_read_notification(uuid),
  public.mint_class_announcement(uuid,text,text), public.mint_admin_teachers(),
  public.mint_admin_teacher(text,text,boolean) from public, anon, authenticated;
grant execute on function public.mint_session(), public.mint_enroll(text,text), public.mint_classes(),
  public.mint_save_class(text,smallint,uuid), public.mint_manage_class(uuid,text), public.mint_roster(),
  public.mint_review_enrollment(uuid,boolean), public.mint_manage_student(uuid,text,uuid),
  public.mint_notifications(), public.mint_read_notification(uuid),
  public.mint_class_announcement(uuid,text,text), public.mint_admin_teachers(),
  public.mint_admin_teacher(text,text,boolean) to authenticated;

-- 202612050002_import.sql
create table mint.source_files (
  id uuid primary key default gen_random_uuid(),
  teacher_id uuid not null references mint.profiles,
  grade smallint not null references mint.grades,
  subject text not null check (subject in ('physics','chemistry','biology','science')),
  topic text not null check (char_length(topic) between 1 and 100),
  title text not null check (char_length(title) between 1 and 140),
  purpose text not null check (purpose in ('practice','exam','assignment','bank')),
  difficulty text not null check (difficulty in ('recognition','understanding','application','advanced')),
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index source_files_teacher on mint.source_files(teacher_id,grade,created_at desc);
create table mint.file_access_scopes (
  source_file_id uuid not null references mint.source_files,
  class_id uuid not null references mint.classes,
  primary key(source_file_id,class_id)
);
create table mint.file_versions (
  id uuid primary key default gen_random_uuid(),
  source_file_id uuid not null references mint.source_files,
  version int not null check(version>0),
  original_name text not null check(char_length(original_name) between 1 and 255),
  format text not null check(format in ('docx','pdf','xlsx','csv','txt','json')),
  size_bytes int not null check(size_bytes between 1 and 10485760),
  storage_path text not null unique,
  status text not null default 'uploading' check(status in ('uploading','review','approved','failed')),
  warnings jsonb not null default '[]',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(source_file_id,version),
  unique(id,source_file_id)
);
create table mint.question_import_items (
  id uuid primary key default gen_random_uuid(),
  file_version_id uuid not null references mint.file_versions,
  ordinal int not null check(ordinal between 1 and 100000),
  source_label text not null,
  draft jsonb not null,
  reviewed_at timestamptz,
  disposition text check(disposition in ('approved','skipped')),
  created_at timestamptz not null default now(),
  unique(file_version_id,ordinal)
);
create table mint.questions (
  id uuid primary key default gen_random_uuid(),
  source_file_id uuid not null references mint.source_files,
  file_version_id uuid not null,
  import_item_id uuid not null unique references mint.question_import_items,
  ordinal int not null,
  current_version int not null default 1,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key(file_version_id,source_file_id) references mint.file_versions(id,source_file_id)
);
create index questions_version_idx on mint.questions(file_version_id,ordinal);
create table mint.question_versions (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references mint.questions,
  revision int not null check(revision>0),
  prompt text not null,
  kind text not null check(kind in ('single','multi','boolean','statements','number','text','blank','match','essay','essay_image')),
  difficulty text not null check(difficulty in ('recognition','understanding','application','advanced')),
  points numeric(8,2) not null check(points between 0.01 and 1000),
  options jsonb not null default '[]',
  right_options jsonb not null default '[]',
  assets text[] not null default '{}',
  unit text not null default '',
  created_at timestamptz not null default now(),
  unique(question_id,revision)
);
create table mint.question_answer_keys (
  question_version_id uuid primary key references mint.question_versions,
  answer jsonb,
  tolerance numeric not null default 0 check(tolerance between 0 and 1000000000),
  explanation text not null default '',
  rubric text not null default ''
);

do $$
declare t text;
begin
  foreach t in array array['source_files','file_access_scopes','file_versions','question_import_items',
    'questions','question_versions','question_answer_keys']
  loop execute format('alter table mint.%I enable row level security',t); end loop;
end $$;

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values
  ('mint-source','mint-source',false,10485760,array['application/octet-stream']),
  ('mint-assets','mint-assets',false,2097152,array['image/png','image/jpeg']),
  ('mint-answers','mint-answers',false,2097152,array['image/png','image/jpeg']),
  ('mint-support','mint-support',false,2097152,array['image/png','image/jpeg']);

-- Storage calls this function without exposing the business tables.
create function public.mint_storage_file(p_bucket text,p_name text,p_write boolean) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(
    select 1 from mint.file_versions v join mint.source_files f on f.id=v.source_file_id
      join mint.profiles p on p.id=f.teacher_id and p.id=auth.uid()
    where p.role='teacher' and p.status='active' and mint.google_email(p.id)=p.email
      and (
        (p_bucket='mint-source' and v.storage_path=p_name and (not p_write or (v.status='uploading' and f.archived_at is null)))
        or
        (p_bucket='mint-assets' and split_part(p_name,'/',1)=v.id::text
          and p_name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}[.](png|jpg)$'
          and (not p_write or (v.status in ('uploading','review','approved') and f.archived_at is null)))
      )
  )
$$;
revoke all on function public.mint_storage_file(text,text,boolean) from public,anon,authenticated;
grant execute on function public.mint_storage_file(text,text,boolean) to authenticated;
create policy mint_teacher_read_source on storage.objects for select to authenticated
using (bucket_id in ('mint-source','mint-assets') and public.mint_storage_file(bucket_id,name,false));
create policy mint_teacher_upload_source on storage.objects for insert to authenticated
with check (bucket_id in ('mint-source','mint-assets') and public.mint_storage_file(bucket_id,name,true));

create function public.mint_register_file(
  p_name text,p_title text,p_grade smallint,p_subject text,p_topic text,p_purpose text,
  p_difficulty text,p_size int,p_classes uuid[],p_replace uuid default null
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); f mint.source_files; vid uuid:=gen_random_uuid();
  extension text; version_no int; path text;
begin
  if coalesce(char_length(trim(p_name)),0) not between 1 and 255 or p_name ~ '[[:cntrl:]]'
    or position('/' in p_name)>0 or position(chr(92) in p_name)>0
    or p_size is null or p_size not between 1 and 10485760 then raise exception 'Tên hoặc dung lượng tệp không hợp lệ.'; end if;
  extension:=lower(regexp_replace(p_name,'^.*[.]',''));
  if extension not in ('docx','pdf','xlsx','csv','txt','json') then raise exception 'Định dạng tệp chưa được hỗ trợ.'; end if;
  if p_replace is null then
    if coalesce(cardinality(p_classes),0) not between 1 and 100 or exists(
      select 1 from unnest(p_classes) x
      where not exists(select 1 from mint.classes c where c.id=x and c.teacher_id=p.id and c.grade=p_grade and c.archived_at is null)
    ) then raise exception 'Chọn ít nhất một lớp đang hoạt động thuộc đúng khối.'; end if;
    insert into mint.source_files(teacher_id,grade,subject,topic,title,purpose,difficulty)
      values(p.id,p_grade,p_subject,trim(p_topic),trim(p_title),p_purpose,p_difficulty) returning * into f;
    insert into mint.file_access_scopes select f.id,x from (select distinct unnest(p_classes) as x) scopes;
  else
    select * into f from mint.source_files where id=p_replace and teacher_id=p.id and archived_at is null for update;
    if f.id is null then raise exception 'Bạn không có quyền thay thế tệp này.' using errcode='42501'; end if;
  end if;
  select coalesce(max(version),0)+1 into version_no from mint.file_versions where source_file_id=f.id;
  path:=p.id::text||'/'||vid::text||'.'||extension;
  insert into mint.file_versions(id,source_file_id,version,original_name,format,size_bytes,storage_path)
    values(vid,f.id,version_no,trim(p_name),extension,p_size,path);
  perform mint.audit(p.id,'register_file',f.id,jsonb_build_object('version_id',vid));
  return jsonb_build_object('id',vid,'source_id',f.id,'path',path,'version',version_no);
end $$;

create function mint.normal_text(value text) returns text
language sql immutable set search_path='' as $$
  select normalize(lower(trim(regexp_replace(value,'[[:space:]]+',' ','g'))),NFC)
$$;

create function public.mint_stage_file(p_version uuid,p_items jsonb,p_warnings jsonb default '[]') returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); v mint.file_versions; f mint.source_files;
  already_count int; object_size text; item jsonb; issues jsonb;
begin
  select v0.* into v from mint.file_versions v0 join mint.source_files f0 on f0.id=v0.source_file_id
    where v0.id=p_version and f0.teacher_id=p.id and f0.archived_at is null for update of v0;
  if v.id is null then raise exception 'Tệp nằm ngoài phạm vi truy cập.' using errcode='42501'; end if;
  if v.status in ('review','approved','failed') then
    return;
  end if;
  select * into f from mint.source_files where id=v.source_file_id;
  select metadata->>'size' into object_size from storage.objects where bucket_id='mint-source' and name=v.storage_path;
  if object_size is distinct from v.size_bytes::text then raise exception 'Tệp nguồn chưa được tải đầy đủ.'; end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_typeof(p_warnings) is distinct from 'array'
    or pg_column_size(p_items)>3500000 or pg_column_size(p_warnings)>35000 then raise exception 'Bản trích xuất không hợp lệ.'; end if;
  already_count:=jsonb_array_length(p_items);
  if already_count>500 then raise exception 'Mỗi tệp được nhập tối đa 500 câu. Hãy chia thành nhiều tệp.'; end if;
  for item in select value from jsonb_array_elements(p_items) loop
    if jsonb_typeof(item) is distinct from 'object' or coalesce(length(item->>'source'),0) not between 1 and 220
      or coalesce(item->>'ordinal','') !~ '^[1-9][0-9]{0,4}$'
      or jsonb_typeof(item->'data') is distinct from 'object' then raise exception 'Mục trích xuất không hợp lệ.'; end if;
    issues:=case when jsonb_typeof(item->'data'->'issues')='array' then item->'data'->'issues' else '[]'::jsonb end;
    if coalesce(trim(item->'data'->>'prompt'),'')<>'' and exists(
      select 1 from mint.questions q join mint.source_files old on old.id=q.source_file_id and old.teacher_id=p.id and old.grade=f.grade
      join mint.question_versions rev on rev.question_id=q.id and rev.revision=q.current_version
      where q.archived_at is null and mint.normal_text(rev.prompt)=mint.normal_text(item->'data'->>'prompt')
    ) then issues:=issues||jsonb_build_array('Nội dung trùng với một câu đã có trong ngân hàng của khối.'); end if;
    insert into mint.question_import_items(file_version_id,ordinal,source_label,draft)
      values(v.id,(item->>'ordinal')::int,item->>'source',item->'data'||jsonb_build_object('issues',issues));
  end loop;
  update mint.file_versions set status=case when already_count=0 then 'failed' else 'review' end,
    warnings=p_warnings,updated_at=now() where id=v.id;
end $$;

create function public.mint_files() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  return coalesce((select jsonb_agg((to_jsonb(f)-'teacher_id')||jsonb_build_object(
    'classes',(select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name) order by c.name),'[]')
      from mint.file_access_scopes s join mint.classes c on c.id=s.class_id where s.source_file_id=f.id),
    'versions',(select coalesce(jsonb_agg(to_jsonb(v)||jsonb_build_object(
        'detected',(select count(*) from mint.question_import_items i where i.file_version_id=v.id),
        'approved',(select count(*) from mint.questions q where q.file_version_id=v.id and q.archived_at is null),
        'needs_review',(select count(*) from mint.question_import_items i where i.file_version_id=v.id and i.disposition is null)) order by v.version desc),'[]')
      from mint.file_versions v where v.source_file_id=f.id)) order by f.created_at desc)
    from mint.source_files f where f.teacher_id=p.id),'[]');
end $$;

create function public.mint_review_file(p_version uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); v mint.file_versions; f mint.source_files;
begin
  select v0.* into v from mint.file_versions v0 join mint.source_files f0 on f0.id=v0.source_file_id where v0.id=p_version and f0.teacher_id=p.id;
  if v.id is null then raise exception 'Tệp nằm ngoài phạm vi truy cập.' using errcode='42501'; end if;
  select * into f from mint.source_files where id=v.source_file_id;
  return jsonb_build_object('file',to_jsonb(v),'source',to_jsonb(f)-'teacher_id',
    'items',(select coalesce(jsonb_agg(to_jsonb(i) order by i.ordinal),'[]') from mint.question_import_items i where i.file_version_id=v.id));
end $$;

create function mint.string_list(v jsonb,min_items int,max_items int,max_length int) returns boolean
language plpgsql immutable set search_path='' as $$
begin
  if jsonb_typeof(v) is distinct from 'array' then return false; end if;
  return jsonb_array_length(v) between min_items and max_items and not exists(
    select 1 from jsonb_array_elements(v) x where jsonb_typeof(x)<>'string' or char_length(trim(x#>>'{}')) not between 1 and max_length);
end $$;

create function mint.decimal(p_value text) returns numeric
language sql immutable set search_path='' as $$
  select case when trim(p_value) ~ '^[+-]?([0-9]{1,18}([.,][0-9]{1,12})?|[.,][0-9]{1,12})$'
    then replace(trim(p_value),',','.')::numeric end
$$;

create function mint.write_question_version(p_question uuid,p_revision int,p_file_version uuid,d jsonb) returns uuid
language plpgsql set search_path='' as $$
declare k text:=d->>'kind'; pr text:=trim(d->>'prompt'); a jsonb:=d->'answer';
  opts jsonb:=coalesce(d->'options','[]'); rights jsonb:=coalesce(d->'right','[]');
  pts numeric:=mint.decimal(d->>'points'); tol numeric:=coalesce(mint.decimal(d->>'tolerance'),0);
  dist text:=d->>'difficulty'; u text:=coalesce(trim(d->>'unit'),''); asset_list jsonb:=coalesce(d->'assets','[]');
  v uuid; n int; e text; check_answer boolean:=false;
begin
  if coalesce(length(pr),0) not between 1 and 10000 or dist is null
    or dist not in ('recognition','understanding','application','advanced')
    or pts is null or pts not between 0.01 and 1000 or tol not between 0 and 1000000000
    or (nullif(d->>'tolerance','') is not null and mint.decimal(d->>'tolerance') is null)
    or length(u)>30 or length(coalesce(d->>'explanation',''))>10000 or length(coalesce(d->>'rubric',''))>4000 then
    raise exception 'Nội dung, độ khó, điểm, đơn vị hoặc sai số chưa hợp lệ.';
  end if;
  if not mint.string_list(opts,0,16,3000) or not mint.string_list(rights,0,16,3000) or not mint.string_list(asset_list,0,4,100) then
    raise exception 'Phương án hoặc hình minh họa không đúng định dạng.';
  end if;
  for e in select value from jsonb_array_elements_text(asset_list) loop
    if split_part(e,'/',1)<>p_file_version::text or not exists(select 1 from storage.objects where bucket_id='mint-assets' and name=e) then
      raise exception 'Hình minh họa không thuộc phiên bản nguồn.';
    end if;
  end loop;
  n:=jsonb_array_length(opts);
  case k
    when 'single' then
      check_answer:=n=4 and jsonb_typeof(a)='string' and exists(select 1 from generate_series(0,n-1) i where a#>>'{}'=i::text);
    when 'multi' then
      if mint.string_list(a,1,n,2) then
        check_answer:=(select count(distinct x)=jsonb_array_length(a) and bool_and(exists(select 1 from generate_series(0,n-1) i where i::text=x))
          from jsonb_array_elements_text(a) x) and n>=2;
      end if;
    when 'boolean' then
      check_answer:=jsonb_typeof(a)='string' and a#>>'{}' in ('true','false');
    when 'statements' then
      if n>=2 and mint.string_list(a,n,n,5) then
        check_answer:=not exists(select 1 from jsonb_array_elements_text(a) x where x not in ('true','false'));
      end if;
    when 'number' then
      check_answer:=jsonb_typeof(a)='string' and mint.decimal(a#>>'{}') is not null;
    when 'text','blank' then
      check_answer:=mint.string_list(a,1,20,1000);
    when 'match' then
      if n>=2 and jsonb_array_length(rights)=n and mint.string_list(a,n,n,2) then
        check_answer:=(select count(distinct x)=n and bool_and(exists(select 1 from generate_series(0,n-1) i where i::text=x))
          from jsonb_array_elements_text(a) x);
      end if;
    when 'essay','essay_image' then check_answer:=true; a:=null;
    else check_answer:=false;
  end case;
  if not coalesce(check_answer,false) then raise exception 'Cần xác nhận đáp án hợp lệ và đủ phương án cho dạng câu hỏi đã chọn.'; end if;
  if k in ('single','multi','statements','match') and exists(
    select 1 from jsonb_array_elements_text(opts) x group by mint.normal_text(x) having count(*)>1
  ) then raise exception 'Các phương án hoặc mệnh đề cần có nội dung khác nhau.'; end if;
  if k='match' and exists(select 1 from jsonb_array_elements_text(rights) x group by mint.normal_text(x) having count(*)>1) then
    raise exception 'Các mục ở cột ghép cần có nội dung khác nhau.';
  end if;
  -- Keep only display data appropriate to the reviewed question type.
  if k not in ('single','multi','statements','match') then opts:='[]'; end if;
  if k<>'match' then rights:='[]'; end if;
  if k<>'number' then u:=''; tol:=0; end if;
  insert into mint.question_versions(question_id,revision,prompt,kind,difficulty,points,options,right_options,assets,unit)
    values(p_question,p_revision,pr,k,dist,pts,opts,rights,array(select jsonb_array_elements_text(asset_list)),u) returning id into v;
  insert into mint.question_answer_keys values(v,a,tol,coalesce(d->>'explanation',''),coalesce(d->>'rubric',''));
  return v;
end $$;

create function public.mint_confirm_file(p_version uuid,p_review jsonb) returns int
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); v mint.file_versions; item jsonb;
  i mint.question_import_items; q uuid; processed int:=0; imported int:=0;
begin
  select v0.* into v from mint.file_versions v0 join mint.source_files f0 on f0.id=v0.source_file_id
    where v0.id=p_version and f0.teacher_id=p.id and f0.archived_at is null for update of v0;
  if v.id is null then raise exception 'Tệp nằm ngoài phạm vi truy cập.' using errcode='42501'; end if;
  if v.status='approved' then return (select count(*)::int from mint.questions where file_version_id=v.id); end if;
  if v.status<>'review' or jsonb_typeof(p_review) is distinct from 'array' or pg_column_size(p_review)>3500000 then
    raise exception 'Tệp chưa sẵn sàng duyệt.';
  end if;
  if jsonb_array_length(p_review)<>(select count(*) from mint.question_import_items where file_version_id=v.id) then
    raise exception 'Cần quyết định duyệt hoặc bỏ qua cho mọi mục.';
  end if;
  for item in select value from jsonb_array_elements(p_review) loop
    select * into i from mint.question_import_items where id=(item->>'id')::uuid and file_version_id=v.id and reviewed_at is null;
    if i.id is null or jsonb_typeof(item->'include') is distinct from 'boolean' then raise exception 'Mục duyệt không hợp lệ hoặc bị lặp.'; end if;
    if (item->>'include')::boolean then
      insert into mint.questions(source_file_id,file_version_id,import_item_id,ordinal)
        values(v.source_file_id,v.id,i.id,i.ordinal) returning id into q;
      begin
        perform mint.write_question_version(q,1,v.id,item->'data');
      exception when raise_exception then
        raise exception '% — %',i.source_label,sqlerrm;
      end;
      imported:=imported+1;
    end if;
    update mint.question_import_items set reviewed_at=now(),disposition=case when q is null then 'skipped' else 'approved' end
      where id=i.id;
    q:=null;
    processed:=processed+1;
  end loop;
  if imported=0 then raise exception 'Cần giữ lại ít nhất một câu hỏi hợp lệ.'; end if;
  update mint.file_versions set status='approved',updated_at=now() where id=v.id;
  perform mint.audit(p.id,'confirm_file',v.id,jsonb_build_object('approved',imported,'skipped',processed-imported));
  return imported;
end $$;

create function public.mint_questions(p_file_version uuid default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  return coalesce((select jsonb_agg(row) from (
    select to_jsonb(v)||jsonb_build_object('id',q.id,'version_id',v.id,'file_version_id',q.file_version_id,'source_id',f.id,
      'source_title',f.title,'source_archived',f.archived_at is not null,'grade',f.grade,'subject',f.subject,'topic',f.topic,
      'ordinal',q.ordinal,'source_label',i.source_label,'answer',k.answer,'right',v.right_options,
      'explanation',k.explanation,'rubric',k.rubric,'tolerance',k.tolerance,'archived_at',q.archived_at) row
    from mint.questions q join mint.source_files f on f.id=q.source_file_id and f.teacher_id=p.id
    join mint.question_import_items i on i.id=q.import_item_id
    join mint.question_versions v on v.question_id=q.id and v.revision=q.current_version
    join mint.question_answer_keys k on k.question_version_id=v.id
    where (p_file_version is null or q.file_version_id=p_file_version)
    order by f.created_at desc,q.file_version_id,q.ordinal limit 2000
  ) pages),'[]');
end $$;

create function public.mint_edit_question(p_id uuid,p_expected int,p_data jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); q mint.questions; v uuid;
begin
  select q0.* into q from mint.questions q0 join mint.source_files f on f.id=q0.source_file_id
    where q0.id=p_id and q0.archived_at is null and f.teacher_id=p.id and f.archived_at is null for update of q0;
  if q.id is null then raise exception 'Câu hỏi nằm ngoài phạm vi truy cập.' using errcode='42501'; end if;
  if q.current_version is distinct from p_expected then raise exception 'Câu hỏi vừa được cập nhật. Hãy tải lại.'; end if;
  v:=mint.write_question_version(q.id,q.current_version+1,q.file_version_id,p_data);
  update mint.questions set current_version=current_version+1,updated_at=now() where id=q.id;
  perform mint.audit(p.id,'edit_question',q.id,jsonb_build_object('version_id',v));
  return v;
end $$;

create function public.mint_archive_file(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  update mint.source_files set archived_at=now(),updated_at=now() where id=p_id and teacher_id=p.id and archived_at is null;
  if not found then raise exception 'Tệp nằm ngoài phạm vi truy cập hoặc đã được lưu trữ.' using errcode='42501'; end if;
  perform mint.audit(p.id,'archive_file',p_id);
end $$;

create function public.mint_archive_question(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  update mint.questions q set archived_at=now(),updated_at=now() from mint.source_files f
    where q.id=p_id and q.source_file_id=f.id and f.teacher_id=p.id and q.archived_at is null;
  if not found then raise exception 'Câu hỏi nằm ngoài phạm vi truy cập hoặc đã được lưu trữ.' using errcode='42501'; end if;
  perform mint.audit(p.id,'archive_question',p_id);
end $$;

revoke all on function public.mint_register_file(text,text,smallint,text,text,text,text,int,uuid[],uuid),
  public.mint_stage_file(uuid,jsonb,jsonb),public.mint_files(),public.mint_review_file(uuid),public.mint_confirm_file(uuid,jsonb),
  public.mint_questions(uuid),public.mint_edit_question(uuid,int,jsonb),public.mint_archive_file(uuid),public.mint_archive_question(uuid)
  from public,anon,authenticated;
grant execute on function public.mint_register_file(text,text,smallint,text,text,text,text,int,uuid[],uuid),
  public.mint_stage_file(uuid,jsonb,jsonb),public.mint_files(),public.mint_review_file(uuid),public.mint_confirm_file(uuid,jsonb),
  public.mint_questions(uuid),public.mint_edit_question(uuid,int,jsonb),public.mint_archive_file(uuid),public.mint_archive_question(uuid)
  to authenticated;

-- 202612050003_activities.sql
create table mint.activities (
  id uuid primary key default gen_random_uuid(),
  teacher_id uuid not null references mint.profiles,
  grade smallint not null references mint.grades,
  title text not null check(char_length(title) between 1 and 140),
  kind text not null check(kind in ('practice','exam','assignment')),
  mode text not null check(mode in ('fixed','random')),
  state text not null default 'draft' check(state in ('draft','published','archived')),
  description text not null default '' check(char_length(description)<=1200),
  opens_at timestamptz not null default now(),
  closes_at timestamptz,
  duration_minutes int check(duration_minutes between 1 and 300),
  attempt_limit int not null default 1 check(attempt_limit between 0 and 100),
  max_score numeric(8,2) not null default 10 check(max_score between 0.01 and 1000),
  min_items int not null default 1 check(min_items between 1 and 100),
  max_items int not null default 100 check(max_items between 1 and 100),
  item_count int not null default 0 check(item_count between 0 and 100),
  allowed_kinds text[] not null default '{}',
  recipe jsonb not null default '[]',
  shuffle_questions boolean not null default false,
  shuffle_options boolean not null default false,
  partial_credit boolean not null default true,
  allow_late boolean not null default false,
  allow_question_support boolean not null default true,
  show_questions boolean not null default true,
  show_answers boolean not null default false,
  show_explanations boolean not null default false,
  scores_at timestamptz,
  answers_at timestamptz,
  completion_score numeric(8,2) check(completion_score>=0),
  mode_targets text not null default 'classes' check(mode_targets in ('classes','students')),
  published_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check(closes_at is null or closes_at>opens_at),
  check(min_items<=max_items),
  check(completion_score is null or completion_score<=max_score),
  check(kind<>'exam' or (closes_at is not null and duration_minutes is not null and attempt_limit>0
    and (scores_at is null or scores_at>=closes_at) and (answers_at is null or answers_at>=closes_at)))
);
create index activities_teacher on mint.activities(teacher_id,kind,state);
create table mint.activity_classes (
  activity_id uuid not null references mint.activities,
  class_id uuid not null references mint.classes,
  primary key(activity_id,class_id)
);
create index activity_classes_by_class on mint.activity_classes(class_id,activity_id);
create table mint.assignment_targets (
  activity_id uuid not null references mint.activities,
  student_id uuid not null references mint.profiles,
  primary key(activity_id,student_id)
);
create table mint.activity_sources (
  activity_id uuid not null references mint.activities,
  file_version_id uuid not null references mint.file_versions,
  ordinal int not null,
  primary key(activity_id,file_version_id),
  unique(activity_id,ordinal)
);
create table mint.activity_questions (
  activity_id uuid not null references mint.activities,
  question_id uuid not null references mint.questions,
  question_version_id uuid not null references mint.question_versions,
  ordinal int not null,
  primary key(activity_id,question_id),
  unique(activity_id,ordinal)
);

do $$
declare t text;
begin
  foreach t in array array['activities','activity_classes','assignment_targets','activity_sources','activity_questions']
  loop execute format('alter table mint.%I enable row level security',t); end loop;
end $$;

create function mint.kind_supported(v text) returns boolean
language sql immutable set search_path='' as $$
  select coalesce(v in ('single','multi','boolean','statements','number','text','blank','match','essay','essay_image'),false)
$$;
create function mint.difficulty_supported(v text) returns boolean
language sql immutable set search_path='' as $$
  select coalesce(v in ('recognition','understanding','application','advanced'),false)
$$;

create function mint.activity_access(a mint.activities,p_student uuid,p_class uuid) returns boolean
language sql stable set search_path='' as $$
  select exists(select 1 from mint.activity_classes ac where ac.activity_id=a.id and ac.class_id=p_class)
    and (a.mode_targets='classes' or exists(select 1 from mint.assignment_targets t where t.activity_id=a.id and t.student_id=p_student))
$$;

create function mint.activity_source_allowed(p_activity uuid,p_version uuid) returns boolean
language sql stable set search_path='' as $$
  select exists(
    select 1 from mint.activities a join mint.file_versions v on v.id=p_version
    join mint.source_files f on f.id=v.source_file_id and f.teacher_id=a.teacher_id and f.grade=a.grade
    where a.id=p_activity and v.status='approved' and f.archived_at is null
      and (f.purpose=a.kind or (a.kind in ('practice','assignment') and f.purpose='bank'))
      and not exists(
        select 1 from mint.activity_classes c where c.activity_id=a.id
          and not exists(select 1 from mint.file_access_scopes s where s.source_file_id=f.id and s.class_id=c.class_id)
      )
  )
$$;

create function public.mint_save_activity(p_id uuid,p_config jsonb,p_classes uuid[],p_sources uuid[],p_students uuid[] default '{}') returns uuid
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); a mint.activities; target uuid;
  kind_name text:=p_config->>'kind'; grade_no smallint:=(p_config->>'grade')::smallint;
  items jsonb:=coalesce(p_config->'recipe','[]'); allowed text[];
  part jsonb; recipe_total int:=0; source_count int; chosen int;
begin
  if jsonb_typeof(p_config) is distinct from 'object' or kind_name not in ('practice','exam','assignment')
    or grade_no not between 6 and 9 or coalesce(char_length(trim(p_config->>'title')),0) not between 1 and 140
    or coalesce(cardinality(p_classes),0) not between 1 and 100 or coalesce(cardinality(p_sources),0) not between 1 and 100
    or coalesce(cardinality(p_students),0)>1000 then raise exception 'Thiếu thông tin bài, lớp hoặc nguồn câu hỏi.'; end if;
  if exists(select 1 from unnest(p_classes) x where not exists(
    select 1 from mint.classes c where c.id=x and c.teacher_id=p.id and c.grade=grade_no and c.archived_at is null
  )) then raise exception 'Lớp được chọn phải thuộc đúng khối và do bạn quản lý.'; end if;
  if coalesce(cardinality(p_students),0)>0 and (kind_name<>'assignment' or exists(
    select 1 from unnest(p_students) x where not exists(
      select 1 from mint.class_memberships m join mint.profiles s on s.id=m.student_id and s.status='active'
      where m.student_id=x and m.class_id=any(p_classes)
    )
  )) then raise exception 'Đối tượng giao bài cần là học sinh đang hoạt động trong lớp đã chọn.'; end if;
  if not mint.string_list(coalesce(p_config->'allowed_kinds','[]'),0,10,20) then raise exception 'Dạng câu không hợp lệ.'; end if;
  allowed:=array(select distinct jsonb_array_elements_text(coalesce(p_config->'allowed_kinds','[]')));
  if exists(select 1 from unnest(allowed) x where not mint.kind_supported(x)) then raise exception 'Dạng câu không hợp lệ.'; end if;
  if jsonb_typeof(items) is distinct from 'array' then raise exception 'Cấu trúc đề không hợp lệ.'; end if;
  if jsonb_array_length(items)>40 then raise exception 'Cấu trúc có quá nhiều nhóm.'; end if;
  for part in select value from jsonb_array_elements(items) loop
    if jsonb_typeof(part) is distinct from 'object' or coalesce(part->>'count','') !~ '^[1-9][0-9]{0,2}$'
      or coalesce(part->>'kind',part->>'difficulty') is null
      or (part->>'kind' is not null and (not mint.kind_supported(part->>'kind') or
          (cardinality(allowed)>0 and not (part->>'kind'=any(allowed)))))
      or (part->>'difficulty' is not null and not mint.difficulty_supported(part->>'difficulty')) then
      raise exception 'Từng nhóm cần có dạng hoặc độ khó hợp lệ và số câu lớn hơn 0.';
    end if;
    recipe_total:=recipe_total+(part->>'count')::int;
  end loop;
  if exists(select 1 from jsonb_array_elements(items) with ordinality as x(v,i)
    cross join jsonb_array_elements(items) with ordinality as y(v,i) where x.i<y.i
      and (x.v->>'kind' is null or y.v->>'kind' is null or x.v->>'kind'=y.v->>'kind')
      and (x.v->>'difficulty' is null or y.v->>'difficulty' is null or x.v->>'difficulty'=y.v->>'difficulty')
  ) then raise exception 'Các nhóm cấu trúc đang chồng lên nhau. Hãy chọn các nhóm riêng biệt.'; end if;
  chosen:=coalesce((p_config->>'item_count')::int,0);
  if recipe_total>100 or (recipe_total>0 and (p_config->>'mode' is distinct from 'random' or chosen not in (0,recipe_total))) then
    raise exception 'Cấu trúc áp dụng cho đề ngẫu nhiên và tổng số câu cần khớp đề.';
  end if;
  if p_id is null then
    target:=gen_random_uuid();
    insert into mint.activities(id,teacher_id,grade,title,kind,mode,opens_at,closes_at,duration_minutes)
      values(target,p.id,grade_no,trim(p_config->>'title'),kind_name,coalesce(p_config->>'mode','random'),
        coalesce((p_config->>'opens_at')::timestamptz,now()),(p_config->>'closes_at')::timestamptz,(p_config->>'duration_minutes')::int);
  else
    select * into a from mint.activities where id=p_id and teacher_id=p.id and state='draft' for update;
    if a.id is null or a.kind<>kind_name or a.grade<>grade_no then
      raise exception 'Chỉ có thể sửa bản nháp cùng loại và khối.' using errcode='42501';
    end if;
    target:=a.id;
  end if;
  update mint.activities set title=trim(p_config->>'title'),mode=coalesce(p_config->>'mode','random'),
    description=coalesce(trim(p_config->>'description'),''),opens_at=coalesce((p_config->>'opens_at')::timestamptz,now()),
    closes_at=(p_config->>'closes_at')::timestamptz,duration_minutes=(p_config->>'duration_minutes')::int,
    attempt_limit=coalesce((p_config->>'attempt_limit')::int,case when kind_name='practice' then 0 else 1 end),
    max_score=coalesce((p_config->>'max_score')::numeric,10),min_items=coalesce((p_config->>'min_items')::int,1),
    max_items=coalesce((p_config->>'max_items')::int,100),item_count=case when recipe_total>0 then recipe_total else chosen end,
    allowed_kinds=allowed,recipe=items,shuffle_questions=coalesce((p_config->>'shuffle_questions')::boolean,false),
    shuffle_options=coalesce((p_config->>'shuffle_options')::boolean,false),partial_credit=coalesce((p_config->>'partial_credit')::boolean,true),
    allow_late=kind_name='assignment' and coalesce((p_config->>'allow_late')::boolean,false),
    allow_question_support=coalesce((p_config->>'allow_question_support')::boolean,kind_name<>'exam'),
    show_questions=coalesce((p_config->>'show_questions')::boolean,kind_name<>'exam'),
    show_answers=coalesce((p_config->>'show_answers')::boolean,false),show_explanations=coalesce((p_config->>'show_explanations')::boolean,false),
    scores_at=(p_config->>'scores_at')::timestamptz,answers_at=(p_config->>'answers_at')::timestamptz,
    completion_score=(p_config->>'completion_score')::numeric,
    mode_targets=case when coalesce(cardinality(p_students),0)>0 then 'students' else 'classes' end,
    updated_at=now() where id=target;
  delete from mint.activity_classes where activity_id=target;
  delete from mint.activity_sources where activity_id=target;
  delete from mint.assignment_targets where activity_id=target;
  insert into mint.activity_classes select distinct target,x from unnest(p_classes) x;
  insert into mint.activity_sources select target,x,min(n)::int from unnest(p_sources) with ordinality u(x,n)
    where mint.activity_source_allowed(target,x) group by x;
  get diagnostics source_count=row_count;
  if source_count<>(select count(distinct x) from unnest(p_sources) x) then
    raise exception 'Nguồn phải được duyệt, đúng loại đề, đúng khối và mở cho tất cả lớp đã chọn.';
  end if;
  insert into mint.assignment_targets select distinct target,x from unnest(p_students) x;
  perform mint.audit(p.id,'save_activity',target);
  return target;
end $$;

create function public.mint_publish_activity(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); a mint.activities; selected int; wanted int; part jsonb; available int;
begin
  select * into a from mint.activities where id=p_id and teacher_id=p.id for update;
  if a.id is null then raise exception 'Bài nằm ngoài phạm vi quản lý.' using errcode='42501'; end if;
  if a.state='published' then return; end if;
  if a.state<>'draft' or (a.closes_at<=clock_timestamp() and not a.allow_late) then
    raise exception 'Bài hoặc thời gian công bố không hợp lệ.';
  end if;
  if exists(select 1 from mint.activity_classes ac where ac.activity_id=a.id and not mint.owns_class(ac.class_id,p.id))
    or exists(select 1 from mint.activity_sources s where s.activity_id=a.id and not mint.activity_source_allowed(a.id,s.file_version_id)) then
    raise exception 'Lớp hoặc nguồn đã thay đổi. Hãy xem lại cấu hình.';
  end if;
  if a.mode_targets='students' and not exists(select 1 from mint.assignment_targets t
    join mint.class_memberships m on m.student_id=t.student_id join mint.profiles s on s.id=m.student_id and s.status='active'
    where t.activity_id=a.id and mint.activity_access(a,m.student_id,m.class_id)) then
    raise exception 'Danh sách giao bài không còn học sinh đủ điều kiện.';
  end if;
  insert into mint.activity_questions
    select a.id,q.id,v.id,row_number() over(order by s.ordinal,q.ordinal,q.id)::int
    from mint.activity_sources s join mint.questions q on q.file_version_id=s.file_version_id and q.archived_at is null
    join mint.question_versions v on v.question_id=q.id and v.revision=q.current_version
    where s.activity_id=a.id and (cardinality(a.allowed_kinds)=0 or v.kind=any(a.allowed_kinds));
  get diagnostics selected=row_count;
  wanted:=case when a.item_count>0 then a.item_count when a.kind='practice' and a.mode='random' then a.min_items else selected end;
  if wanted<1 or wanted>100 or selected<wanted or (a.kind='practice' and (wanted<a.min_items or (a.mode='fixed' and wanted>a.max_items))) then
    raise exception 'Cấu hình cần % câu, ngân hàng hiện có % câu phù hợp. Số câu mỗi lượt từ 1 đến 100.',wanted,selected;
  end if;
  for part in select value from jsonb_array_elements(a.recipe) loop
    select count(*) into available from mint.activity_questions aq join mint.question_versions v on v.id=aq.question_version_id
      where aq.activity_id=a.id and (part->>'kind' is null or v.kind=part->>'kind')
      and (part->>'difficulty' is null or v.difficulty=part->>'difficulty');
    if available<(part->>'count')::int then raise exception 'Một nhóm cần % câu, hiện có % câu phù hợp.',part->>'count',available; end if;
  end loop;
  update mint.activities set state='published',published_at=now(),updated_at=now() where id=a.id;
  insert into mint.notifications(user_id,title,body,link,event_key)
    select s.id,case a.kind when 'practice' then 'Bài tự luyện mới' when 'exam' then 'Bài kiểm tra mới' else 'Bài tập được giao' end,
      a.title,'/student/'||a.kind,'activity:'||a.id
    from mint.class_memberships m join mint.profiles s on s.id=m.student_id and s.status='active'
    where mint.activity_access(a,s.id,m.class_id)
    on conflict(user_id,event_key) do nothing;
  perform mint.audit(p.id,'publish_activity',a.id,jsonb_build_object('eligible',selected));
end $$;

create function public.mint_archive_activity(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  update mint.activities set state='archived',updated_at=now() where id=p_id and teacher_id=p.id and state<>'archived';
  if not found then raise exception 'Bài nằm ngoài phạm vi quản lý hoặc đã được lưu trữ.' using errcode='42501'; end if;
  perform mint.audit(p.id,'archive_activity',p_id);
end $$;

create function public.mint_activities(p_kind text default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles := mint.actor(); c mint.classes;
begin
  if p.role='teacher' then
    return coalesce((select jsonb_agg(to_jsonb(a)||jsonb_build_object(
      'class_ids',(select coalesce(jsonb_agg(x.class_id),'[]') from mint.activity_classes x where x.activity_id=a.id),
      'source_ids',(select coalesce(jsonb_agg(x.file_version_id order by x.ordinal),'[]') from mint.activity_sources x where x.activity_id=a.id),
      'student_ids',(select coalesce(jsonb_agg(x.student_id),'[]') from mint.assignment_targets x where x.activity_id=a.id),
      'eligible',(select count(*) from mint.activity_questions x where x.activity_id=a.id)
    ) order by a.created_at desc) from mint.activities a where a.teacher_id=p.id and (p_kind is null or a.kind=p_kind)),'[]');
  end if;
  if p.role<>'student' then raise exception 'Quyền truy cập không hợp lệ.' using errcode='42501'; end if;
  c:=mint.student_class(p.id);
  return coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'title',a.title,'kind',a.kind,'mode',a.mode,'grade',a.grade,
    'description',a.description,'opens_at',a.opens_at,'closes_at',a.closes_at,'duration_minutes',a.duration_minutes,
    'attempt_limit',a.attempt_limit,'max_score',a.max_score,'min_items',a.min_items,'max_items',a.max_items,
    'item_count',a.item_count,'allow_late',a.allow_late,
    'types',case when a.kind='practice' and a.opens_at<=now() then (select coalesce(jsonb_agg(z),'[]') from (
      select v.kind,v.difficulty,count(*)::int as available from mint.activity_questions q join mint.question_versions v on v.id=q.question_version_id
      where q.activity_id=a.id group by v.kind,v.difficulty
    ) z) else '[]'::jsonb end,
    'has_recipe',jsonb_array_length(a.recipe)>0,
    'topics',case when a.kind='practice' and a.opens_at<=now() then (select coalesce(jsonb_agg(distinct f.topic),'[]')
      from mint.activity_sources s join mint.file_versions v on v.id=s.file_version_id join mint.source_files f on f.id=v.source_file_id
      where s.activity_id=a.id) else '[]'::jsonb end
  ) order by a.opens_at desc,a.title) from mint.activities a
    where a.state='published' and (p_kind is null or a.kind=p_kind) and mint.activity_access(a,p.id,c.id)),'[]');
end $$;

revoke all on function public.mint_save_activity(uuid,jsonb,uuid[],uuid[],uuid[]),
  public.mint_publish_activity(uuid),public.mint_archive_activity(uuid),public.mint_activities(text)
  from public,anon,authenticated;
grant execute on function public.mint_save_activity(uuid,jsonb,uuid[],uuid[],uuid[]),
  public.mint_publish_activity(uuid),public.mint_archive_activity(uuid),public.mint_activities(text) to authenticated;

-- 202612050004_attempts.sql
create table mint.exam_attempts (
  id uuid primary key default gen_random_uuid(),
  activity_id uuid not null references mint.activities,
  student_id uuid not null references mint.profiles,
  class_id uuid not null references mint.classes,
  status text not null default 'working' check(status in ('working','submitted')),
  started_at timestamptz not null default clock_timestamp(),
  deadline_at timestamptz,
  submitted_at timestamptz,
  late boolean not null default false
);
create unique index attempt_one_in_progress on mint.exam_attempts(activity_id,student_id) where status='working';
create index attempt_student_history on mint.exam_attempts(student_id,started_at desc);
create index attempt_activity_class on mint.exam_attempts(activity_id,class_id,status);
create index attempt_expiration on mint.exam_attempts(deadline_at) where status='working';
create table mint.attempt_questions (
  id uuid primary key default gen_random_uuid(),
  attempt_id uuid not null references mint.exam_attempts,
  question_id uuid not null references mint.questions,
  question_version_id uuid not null references mint.question_versions,
  position int not null check(position between 1 and 100),
  option_order int[] not null default '{}',
  right_order int[] not null default '{}',
  unique(attempt_id,position),
  unique(attempt_id,question_id)
);
create index attempt_question_analytics on mint.attempt_questions(question_id,attempt_id);
create table mint.student_answers (
  attempt_question_id uuid primary key references mint.attempt_questions,
  answer jsonb,
  asset_path text,
  revision int not null default 1,
  updated_at timestamptz not null default now()
);
create table mint.manual_grading (
  attempt_question_id uuid primary key references mint.attempt_questions,
  teacher_id uuid not null references mint.profiles,
  points numeric not null check(points>=0),
  feedback text not null default '',
  updated_at timestamptz not null default now()
);
create table mint.grade_history (
  id uuid primary key default gen_random_uuid(),
  attempt_question_id uuid not null references mint.attempt_questions,
  teacher_id uuid not null references mint.profiles,
  previous_points numeric,
  points numeric not null,
  feedback text not null,
  created_at timestamptz not null default now()
);
create table mint.question_scores (
  attempt_question_id uuid primary key references mint.attempt_questions,
  awarded numeric,
  possible numeric not null,
  answered boolean not null
);
create table mint.exam_results (
  attempt_id uuid primary key references mint.exam_attempts,
  score numeric(10,2) not null,
  max_score numeric(10,2) not null,
  pending int not null,
  correct int not null,
  incorrect int not null,
  blank int not null,
  completed boolean not null default false,
  updated_at timestamptz not null default now()
);

do $$
declare t text;
begin
  foreach t in array array['exam_attempts','attempt_questions','student_answers','manual_grading','grade_history','question_scores','exam_results']
  loop execute format('alter table mint.%I enable row level security',t); end loop;
end $$;

create function mint.display_order(n int,p_shuffle boolean) returns int[]
language sql volatile set search_path='' as $$
  select coalesce(array_agg(i order by case when p_shuffle then random() else i::double precision end),'{}')
  from generate_series(0,n-1) i
$$;

create function mint.sample_questions(
  p_activity uuid,p_student uuid,p_take int,p_kind text,p_difficulty text,p_topic text
) returns uuid[]
language sql volatile set search_path='' as $$
  with recent as (
    select q.question_id,count(*) frequency
    from (select e.id from mint.exam_attempts e where e.activity_id=p_activity and e.student_id=p_student
          order by e.started_at desc limit 3) e join mint.attempt_questions q on q.attempt_id=e.id group by q.question_id
  )
  select coalesce(array_agg(candidate.question_version_id),'{}') from (
    select aq.question_version_id from mint.activity_questions aq
      join mint.question_versions v on v.id=aq.question_version_id
      join mint.questions q on q.id=aq.question_id join mint.source_files f on f.id=q.source_file_id
      left join recent r on r.question_id=aq.question_id
    where aq.activity_id=p_activity and (p_kind is null or v.kind=p_kind)
      and (p_difficulty is null or v.difficulty=p_difficulty) and (p_topic is null or f.topic=p_topic)
    order by coalesce(r.frequency,0),random() limit p_take
  ) candidate
$$;

create function mint.answer_valid(q mint.question_versions,v jsonb) returns boolean
language plpgsql immutable set search_path='' as $$
declare n int:=jsonb_array_length(q.options);
begin
  if v is null or v='null'::jsonb then return true; end if;
  if pg_column_size(v)>32000 then return false; end if;
  case q.kind
    when 'single' then
      return jsonb_typeof(v)='string' and exists(select 1 from generate_series(0,n-1) i where v#>>'{}'=i::text);
    when 'boolean' then return jsonb_typeof(v)='string' and v#>>'{}' in ('true','false');
    when 'number' then return jsonb_typeof(v)='object' and jsonb_typeof(v->'value')='string'
      and length(v->>'value')<=35 and coalesce(length(v->>'unit'),0)<=30;
    when 'essay','essay_image','text','blank' then return jsonb_typeof(v)='string' and length(v#>>'{}')<=16000;
    when 'multi' then
      if not mint.string_list(v,0,n,2) then return false; end if;
      return not exists(select 1 from jsonb_array_elements_text(v) x where not exists(select 1 from generate_series(0,n-1) i where i::text=x))
        and (select count(distinct x)=jsonb_array_length(v) from jsonb_array_elements_text(v) x);
    when 'statements' then
      if jsonb_typeof(v)<>'array' then return false; end if;
      return jsonb_array_length(v)=n and not exists(select 1 from jsonb_array_elements(v) x where x<>'null' and x not in ('"true"','"false"'));
    when 'match' then
      if jsonb_typeof(v)<>'array' then return false; end if;
      return jsonb_array_length(v)=n and not exists(select 1 from jsonb_array_elements(v) x where x<>'null' and
        (jsonb_typeof(x)<>'string' or not exists(select 1 from generate_series(0,n-1) i where i::text=x#>>'{}')))
        and not exists(select 1 from jsonb_array_elements_text(v) x where x is not null group by x having count(*)>1);
    else return false;
  end case;
end $$;

create function mint.answered(v jsonb,p_asset text default null) returns boolean
language sql immutable set search_path='' as $$
  select p_asset is not null or coalesce(case jsonb_typeof(v)
    when 'string' then trim(v#>>'{}')<>''
    when 'object' then trim(v->>'value')<>''
    when 'array' then exists(select 1 from jsonb_array_elements(v) x where x<>'null')
    else false end,false)
$$;

create function mint.auto_mark(q mint.question_versions,k mint.question_answer_keys,v jsonb,p_partial boolean) returns numeric
language plpgsql immutable set search_path='' as $$
declare fraction numeric; value_in numeric;
begin
  if not mint.answered(v) then return 0; end if;
  case q.kind
    when 'single','boolean' then return case when v=k.answer then q.points else 0 end;
    when 'multi' then return case when k.answer @> v and v @> k.answer then q.points else 0 end;
    when 'number' then
      value_in:=mint.decimal(v->>'value');
      return case when value_in is not null and abs(value_in-mint.decimal(k.answer#>>'{}'))<=k.tolerance
        and (q.unit='' or normalize(trim(v->>'unit'),NFC)=normalize(q.unit,NFC)) then q.points else 0 end;
    when 'text','blank' then
      return case when exists(select 1 from jsonb_array_elements_text(k.answer) x where mint.normal_text(x)=mint.normal_text(v#>>'{}'))
        then q.points else 0 end;
    when 'statements','match' then
      if not p_partial then return case when v=k.answer then q.points else 0 end; end if;
      select count(*) filter(where entry=k.answer->(n::int-1))::numeric/jsonb_array_length(k.answer)
        into fraction from jsonb_array_elements(v) with ordinality x(entry,n);
      return round(q.points*fraction,6);
    else return null;
  end case;
end $$;

create function mint.update_result(p_attempt uuid) returns void
language plpgsql set search_path='' as $$
declare e mint.exam_attempts; a mint.activities; r mint.exam_results; old_pending int;
begin
  select * into e from mint.exam_attempts where id=p_attempt;
  select * into a from mint.activities where id=e.activity_id;
  select pending into old_pending from mint.exam_results where attempt_id=e.id;
  insert into mint.question_scores(attempt_question_id,awarded,possible,answered)
    select aq.id,
      case when v.kind in ('essay','essay_image') then
        case when mint.answered(sa.answer,sa.asset_path) then g.points else 0 end
      else mint.auto_mark(v,k,sa.answer,a.partial_credit) end,
      v.points,mint.answered(sa.answer,sa.asset_path)
    from mint.attempt_questions aq join mint.question_versions v on v.id=aq.question_version_id
    join mint.question_answer_keys k on k.question_version_id=v.id
    left join mint.student_answers sa on sa.attempt_question_id=aq.id
    left join mint.manual_grading g on g.attempt_question_id=aq.id
    where aq.attempt_id=e.id
    on conflict(attempt_question_id) do update set awarded=excluded.awarded,possible=excluded.possible,answered=excluded.answered;
  select e.id,round(coalesce(sum(qs.awarded),0)*a.max_score/nullif(sum(qs.possible),0),2),a.max_score,
    count(*) filter(where qs.awarded is null),count(*) filter(where qs.answered and qs.awarded=qs.possible),
    count(*) filter(where qs.answered and qs.awarded<qs.possible),count(*) filter(where not qs.answered),false,now()
    into r from mint.question_scores qs join mint.attempt_questions q on q.id=qs.attempt_question_id where q.attempt_id=e.id;
  r.completed:=a.completion_score is null or (r.pending=0 and r.score>=a.completion_score);
  insert into mint.exam_results select r.* on conflict(attempt_id) do update
    set score=excluded.score,pending=excluded.pending,correct=excluded.correct,incorrect=excluded.incorrect,
      blank=excluded.blank,completed=excluded.completed,updated_at=excluded.updated_at;
  if r.pending=0 and (old_pending is null or old_pending>0)
    and coalesce(a.scores_at,case when a.kind='exam' then a.closes_at else now() end)<=now() then
    insert into mint.notifications(user_id,title,body,link,event_key) values(e.student_id,
      case when old_pending>0 then 'Giáo viên đã chấm bài' else 'Kết quả đã có' end,a.title,'/student/attempt/'||e.id,'result:'||e.id)
      on conflict(user_id,event_key) do nothing;
  end if;
end $$;

create function mint.finalize(p_attempt uuid,p_when timestamptz) returns void
language plpgsql set search_path='' as $$
declare e mint.exam_attempts; a mint.activities; submitted timestamptz;
begin
  select * into e from mint.exam_attempts where id=p_attempt for update;
  if e.id is null or e.status='submitted' then return; end if;
  select * into a from mint.activities where id=e.activity_id;
  submitted:=least(p_when,coalesce(e.deadline_at,p_when));
  update mint.exam_attempts set status='submitted',submitted_at=submitted,
    late=(a.kind='assignment' and a.closes_at is not null and submitted>a.closes_at)
    where id=e.id;
  perform mint.update_result(e.id);
end $$;

create function public.mint_start_attempt(
  p_id uuid,p_count int default null,p_kind text default null,p_difficulty text default null,p_topic text default null,
  p_mix jsonb default null
) returns uuid
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('student'); a mint.activities; c mint.classes; previous mint.exam_attempts;
  e uuid; t timestamptz; deadline timestamptz; take int; chosen uuid[]:='{}'; group_ids uuid[]; part jsonb;
  group_kind text; group_count jsonb; total_mix int:=0;
begin
  perform 1 from mint.profiles where id=p.id for update;
  p:=mint.actor('student');
  c:=mint.student_class(p.id);
  select * into a from mint.activities where id=p_id for share;
  if a.id is null or a.state='draft' or not mint.activity_access(a,p.id,c.id) then
    raise exception 'Bài này không thuộc phạm vi lớp của bạn.' using errcode='42501';
  end if;
  t:=clock_timestamp();
  select * into previous from mint.exam_attempts where activity_id=a.id and student_id=p.id and status='working' for update;
  if previous.id is not null then
    if previous.class_id<>c.id then
      perform mint.finalize(previous.id,t);
    else
      if previous.deadline_at<=t then perform mint.finalize(previous.id,t); end if;
      return previous.id;
    end if;
  end if;
  if a.state<>'published' or t<a.opens_at or (t>=a.closes_at and not a.allow_late) then
    raise exception 'Bài chưa mở hoặc đã hết thời gian làm.';
  end if;
  if a.attempt_limit>0 and (select count(*) from mint.exam_attempts where activity_id=a.id and student_id=p.id)>=a.attempt_limit then
    raise exception 'Bạn đã dùng hết số lượt làm bài.';
  end if;

  if a.kind<>'practice' or a.mode='fixed' or jsonb_array_length(a.recipe)>0 or a.item_count>0 then
    if p_count is not null or p_kind is not null or p_difficulty is not null or p_topic is not null or p_mix is not null then
      raise exception 'Bài này sử dụng cấu hình câu hỏi do giáo viên đặt.';
    end if;
  end if;
  if (p_kind is not null and not mint.kind_supported(p_kind)) or
     (p_difficulty is not null and not mint.difficulty_supported(p_difficulty)) then raise exception 'Bộ lọc câu hỏi không hợp lệ.'; end if;

  if a.mode='fixed' then
    chosen:=array(select q.question_version_id from mint.activity_questions q where q.activity_id=a.id
      order by q.ordinal limit nullif(a.item_count,0));
  elsif jsonb_array_length(a.recipe)>0 then
    for part in select value from jsonb_array_elements(a.recipe) loop
      take:=(part->>'count')::int;
      group_ids:=mint.sample_questions(a.id,p.id,take,part->>'kind',part->>'difficulty',null);
      if cardinality(group_ids)<take then raise exception 'Nhóm cần % câu, hiện có % câu.',take,cardinality(group_ids); end if;
      chosen:=chosen||group_ids;
    end loop;
  elsif p_mix is not null then
    if jsonb_typeof(p_mix)<>'object' or p_kind is not null or pg_column_size(p_mix)>1000 then
      raise exception 'Cơ cấu câu hỏi theo dạng không hợp lệ.';
    end if;
    for group_kind,group_count in select key,value from jsonb_each(p_mix) loop
      if not mint.kind_supported(group_kind) or group_count#>>'{}' !~ '^[1-9][0-9]{0,2}$' or jsonb_typeof(group_count)<>'number' then
        raise exception 'Số câu trong mỗi dạng cần là số nguyên dương.';
      end if;
      total_mix:=total_mix+(group_count#>>'{}')::int;
    end loop;
    if total_mix not between a.min_items and a.max_items or (p_count is not null and p_count<>total_mix) then
      raise exception 'Tổng số câu theo dạng phải nằm trong giới hạn %–% câu.',a.min_items,a.max_items;
    end if;
    for group_kind,group_count in select key,value from jsonb_each(p_mix) loop
      take:=(group_count#>>'{}')::int;
      group_ids:=mint.sample_questions(a.id,p.id,take,group_kind,p_difficulty,nullif(trim(p_topic),''));
      if cardinality(group_ids)<take then raise exception 'Một dạng cần % câu nhưng hiện có % câu phù hợp.',take,cardinality(group_ids); end if;
      chosen:=chosen||group_ids;
    end loop;
  else
    take:=coalesce(nullif(a.item_count,0),p_count,case when a.kind='practice' then a.min_items
      else (select count(*)::int from mint.activity_questions where activity_id=a.id) end);
    if take not between 1 and 100 or (a.kind='practice' and take not between a.min_items and a.max_items) then
      raise exception 'Số câu nằm ngoài giới hạn từ % đến % câu.',a.min_items,a.max_items;
    end if;
    chosen:=mint.sample_questions(a.id,p.id,take,p_kind,p_difficulty,nullif(trim(p_topic),''));
    if cardinality(chosen)<take then raise exception 'Bạn chọn % câu nhưng hiện có % câu phù hợp.',take,cardinality(chosen); end if;
  end if;
  if coalesce(cardinality(chosen),0) not between 1 and 100 then raise exception 'Bài chưa có câu hỏi hợp lệ.'; end if;

  deadline:=case when a.duration_minutes is not null then t+make_interval(mins=>a.duration_minutes) end;
  if a.closes_at is not null and not a.allow_late then deadline:=least(deadline,a.closes_at); end if;
  insert into mint.exam_attempts(activity_id,student_id,class_id,started_at,deadline_at)
    values(a.id,p.id,c.id,t,deadline) returning id into e;
  insert into mint.attempt_questions(attempt_id,question_id,question_version_id,position,option_order,right_order)
    select e,v.question_id,v.id,row_number() over(order by case when a.shuffle_questions or a.mode='random' then random() else u.n::double precision end)::int,
      mint.display_order(jsonb_array_length(v.options),a.shuffle_options and v.kind in ('single','multi')),
      mint.display_order(jsonb_array_length(v.right_options),v.kind='match')
    from unnest(chosen) with ordinality u(id,n) join mint.question_versions v on v.id=u.id;
  return e;
end $$;

create function mint.student_owns_attempt(e mint.exam_attempts,p_student uuid) returns boolean
language sql stable set search_path='' as $$
  select coalesce(e.student_id=p_student and e.class_id=(mint.student_class(p_student)).id,false)
$$;

create function public.mint_save_answer(p_attempt uuid,p_question uuid,p_answer jsonb,p_asset text default null,p_expected int default 0) returns jsonb
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('student'); e mint.exam_attempts; q mint.question_versions; s mint.student_answers;
begin
  perform 1 from mint.profiles where id=p.id for share;
  p:=mint.actor('student');
  select * into e from mint.exam_attempts where id=p_attempt and student_id=p.id for update;
  if not mint.student_owns_attempt(e,p.id) then raise exception 'Không có quyền lưu lượt làm bài.' using errcode='42501'; end if;
  if e.status<>'working' or e.deadline_at<=clock_timestamp() then
    perform mint.finalize(e.id,clock_timestamp());
    return jsonb_build_object('closed',true);
  end if;
  select v.* into q from mint.attempt_questions aq join mint.question_versions v on v.id=aq.question_version_id
    where aq.attempt_id=e.id and aq.id=p_question;
  if q.id is null or not coalesce(mint.answer_valid(q,p_answer),false) then raise exception 'Câu trả lời không hợp lệ.'; end if;
  if p_asset is not null and (q.kind<>'essay_image' or p_asset !~ '^[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}[.](png|jpg)$'
    or split_part(p_asset,'/',1)<>e.id::text or split_part(p_asset,'/',2)<>p_question::text or
    not exists(select 1 from storage.objects where bucket_id='mint-answers' and name=p_asset)) then
    raise exception 'Ảnh không thuộc câu hỏi trong lượt làm này.';
  end if;
  select * into s from mint.student_answers where attempt_question_id=p_question;
  p_answer:=nullif(p_answer,'null'::jsonb);
  if s.revision is not null and s.answer is not distinct from p_answer and s.asset_path is not distinct from p_asset then
    return jsonb_build_object('revision',s.revision);
  end if;
  if coalesce(s.revision,0) is distinct from p_expected then
    return jsonb_build_object('conflict',true,'revision',coalesce(s.revision,0));
  end if;
  insert into mint.student_answers(attempt_question_id,answer,asset_path) values(p_question,p_answer,p_asset)
    on conflict(attempt_question_id) do update set answer=excluded.answer,asset_path=excluded.asset_path,revision=student_answers.revision+1,updated_at=now()
    returning * into s;
  return jsonb_build_object('revision',s.revision);
end $$;

create function public.mint_submit_attempt(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('student'); e mint.exam_attempts;
begin
  perform 1 from mint.profiles where id=p.id for share;
  p:=mint.actor('student');
  select * into e from mint.exam_attempts where id=p_id and student_id=p.id for update;
  if not mint.student_owns_attempt(e,p.id) then raise exception 'Không có quyền nộp lượt làm bài.' using errcode='42501'; end if;
  perform mint.finalize(e.id,clock_timestamp());
end $$;

create function mint.scores_visible(a mint.activities) returns boolean
language sql stable set search_path='' as $$
  select coalesce(a.scores_at,case when a.kind='exam' then a.closes_at else now() end)<=now()
$$;
create function mint.answers_visible(a mint.activities) returns boolean
language sql stable set search_path='' as $$
  select coalesce(a.answers_at,case when a.kind='exam' then a.closes_at else now() end)<=now()
$$;

create function public.mint_attempt(p_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor(); e mint.exam_attempts; a mint.activities; teacher boolean;
  can_score boolean; can_view_paper boolean; can_review boolean; can_explain boolean;
begin
  select * into e from mint.exam_attempts where id=p_id;
  select * into a from mint.activities where id=e.activity_id;
  teacher:=p.role='teacher' and a.teacher_id=p.id;
  if e.id is null or not (teacher or (p.role='student' and mint.student_owns_attempt(e,p.id))) then
    raise exception 'Lượt làm bài không thuộc quyền truy cập.' using errcode='42501';
  end if;
  if e.status='working' and e.deadline_at<=clock_timestamp() then
    perform mint.finalize(e.id,clock_timestamp());
    select * into e from mint.exam_attempts where id=p_id;
  end if;
  can_score:=teacher or (e.status='submitted' and mint.scores_visible(a));
  can_view_paper:=teacher or e.status='working' or (a.show_questions and (a.kind<>'exam' or a.closes_at<=now()));
  can_review:=teacher or (e.status='submitted' and a.show_answers and mint.answers_visible(a));
  can_explain:=teacher or (e.status='submitted' and a.show_explanations and mint.answers_visible(a));
  return (to_jsonb(e)-'student_id')||jsonb_build_object(
    'title',a.title,'kind',a.kind,'grade',a.grade,'server_now',clock_timestamp(),'max_score',a.max_score,'teacher',teacher,
    'student_name',case when teacher then (select full_name from mint.profiles where id=e.student_id) end,
    'can_ask',not teacher and (a.kind<>'exam' or a.allow_question_support or a.closes_at<=clock_timestamp()),
    'result',case when can_score then (select to_jsonb(r) from mint.exam_results r where r.attempt_id=e.id) end,
    'questions',case when can_view_paper then (select coalesce(jsonb_agg(jsonb_build_object(
      'id',aq.id,'position',aq.position,'prompt',v.prompt,'kind',v.kind,'unit',v.unit,'points',v.points,'assets',v.assets,
      'options',(select coalesce(jsonb_agg(jsonb_build_object('id',i::text,'label',v.options->>i) order by n),'[]')
        from unnest(aq.option_order) with ordinality u(i,n)),
      'right',(select coalesce(jsonb_agg(jsonb_build_object('id',i::text,'label',v.right_options->>i) order by n),'[]')
        from unnest(aq.right_order) with ordinality u(i,n)),
      'answer',s.answer,'answer_asset',s.asset_path,'revision',coalesce(s.revision,0),
      'expected',case when can_review then k.answer end,'explanation',case when can_explain then k.explanation end,
      'rubric',case when teacher then k.rubric end,
      'awarded',case when can_score then qs.awarded end,'feedback',case when can_score then g.feedback end
    ) order by aq.position),'[]') from mint.attempt_questions aq
    join mint.question_versions v on v.id=aq.question_version_id join mint.question_answer_keys k on k.question_version_id=v.id
    left join mint.student_answers s on s.attempt_question_id=aq.id left join mint.question_scores qs on qs.attempt_question_id=aq.id
    left join mint.manual_grading g on g.attempt_question_id=aq.id where aq.attempt_id=e.id) else '[]'::jsonb end
  );
end $$;

create function public.mint_attempt_history(p_kind text default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('student'); c mint.classes:=mint.student_class(p.id);
begin
  return coalesce((select jsonb_agg(row order by started_at desc) from (
    select e.started_at,jsonb_build_object('id',e.id,'activity_id',a.id,'title',a.title,'kind',a.kind,
      'status',e.status,'started_at',e.started_at,'deadline_at',e.deadline_at,'submitted_at',e.submitted_at,'late',e.late,
      'subjects',(select jsonb_agg(distinct f.subject) from mint.activity_sources s join mint.file_versions v on v.id=s.file_version_id
        join mint.source_files f on f.id=v.source_file_id where s.activity_id=a.id),
      'topics',(select jsonb_agg(distinct f.topic) from mint.activity_sources s join mint.file_versions v on v.id=s.file_version_id
        join mint.source_files f on f.id=v.source_file_id where s.activity_id=a.id),
      'result',case when mint.scores_visible(a) then to_jsonb(r) end) row
    from mint.exam_attempts e join mint.activities a on a.id=e.activity_id left join mint.exam_results r on r.attempt_id=e.id
    where e.student_id=p.id and e.class_id=c.id and (p_kind is null or a.kind=p_kind)
    order by e.started_at desc limit 500
  ) recent),'[]');
end $$;

create function public.mint_teacher_attempts(p_activity uuid default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('teacher');
begin
  return coalesce((select jsonb_agg(row order by submitted_at desc) from (
    select e.submitted_at,jsonb_build_object('id',e.id,'activity_id',a.id,'title',a.title,'kind',a.kind,
      'student_name',s.full_name,'student_id',s.id,'class_id',c.id,'class_name',c.name,'late',e.late,
      'started_at',e.started_at,'submitted_at',e.submitted_at,'status',e.status,'result',to_jsonb(r)) row
    from mint.exam_attempts e join mint.activities a on a.id=e.activity_id and a.teacher_id=p.id
    join mint.classes c on c.id=e.class_id join mint.profiles s on s.id=e.student_id
    left join mint.exam_results r on r.attempt_id=e.id
    where e.status='submitted' and (p_activity is null or a.id=p_activity)
    order by e.submitted_at desc limit 1000
  ) submissions),'[]');
end $$;

create function public.mint_grade_essay(p_question uuid,p_points numeric,p_feedback text) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('teacher'); e mint.exam_attempts; v mint.question_versions; old_points numeric;
begin
  select e0.* into e from mint.attempt_questions aq join mint.exam_attempts e0 on e0.id=aq.attempt_id
    join mint.activities a on a.id=e0.activity_id and a.teacher_id=p.id
    where aq.id=p_question and e0.status='submitted' for update of e0;
  if e.id is null then raise exception 'Bài nộp nằm ngoài phạm vi quản lý.' using errcode='42501'; end if;
  select v0.* into v from mint.attempt_questions aq join mint.question_versions v0 on v0.id=aq.question_version_id where aq.id=p_question;
  if v.kind not in ('essay','essay_image') or p_points is null or p_points not between 0 and v.points
    or length(coalesce(p_feedback,''))>5000 or not exists(select 1 from mint.student_answers s where s.attempt_question_id=p_question and mint.answered(s.answer,s.asset_path)) then
    raise exception 'Điểm, nhận xét hoặc dạng câu hỏi không hợp lệ.';
  end if;
  select points into old_points from mint.manual_grading where attempt_question_id=p_question;
  insert into mint.manual_grading(attempt_question_id,teacher_id,points,feedback)
    values(p_question,p.id,round(p_points,2),coalesce(trim(p_feedback),''))
    on conflict(attempt_question_id) do update set teacher_id=excluded.teacher_id,points=excluded.points,feedback=excluded.feedback,updated_at=now();
  insert into mint.grade_history(attempt_question_id,teacher_id,previous_points,points,feedback)
    values(p_question,p.id,old_points,round(p_points,2),coalesce(trim(p_feedback),''));
  perform mint.update_result(e.id);
end $$;

create function public.mint_attempt_asset(p_bucket text,p_name text,p_write boolean) returns boolean
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles; e mint.exam_attempts;
begin
  select * into p from mint.profiles where id=auth.uid() and status='active';
  if p.id is null or mint.google_email(p.id) is distinct from p.email then return false; end if;
  if p_bucket='mint-assets' and not p_write then
    return p.role='student' and exists(select 1 from mint.exam_attempts e0 join mint.attempt_questions aq on aq.attempt_id=e0.id
      join mint.activities a on a.id=e0.activity_id
      join mint.question_versions v on v.id=aq.question_version_id where e0.student_id=p.id
      and mint.student_owns_attempt(e0,p.id) and p_name=any(v.assets)
      and ((e0.status='working' and (e0.deadline_at is null or e0.deadline_at>now()))
        or (a.show_questions and (a.kind<>'exam' or a.closes_at<=now()))));
  end if;
  if p_bucket<>'mint-answers' or p_name !~ '^[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}[.](png|jpg)$' then return false; end if;
  select * into e from mint.exam_attempts where id::text=split_part(p_name,'/',1);
  if e.id is null then return false; end if;
  if p_write then
    return p.role='student' and mint.student_owns_attempt(e,p.id) and e.status='working'
      and (e.deadline_at is null or e.deadline_at>now()) and exists(select 1 from mint.attempt_questions aq
         join mint.question_versions v on v.id=aq.question_version_id and v.kind='essay_image'
         where aq.attempt_id=e.id and aq.id::text=split_part(p_name,'/',2));
  end if;
  return (mint.student_owns_attempt(e,p.id) or (p.role='teacher' and exists(
    select 1 from mint.activities a where a.id=e.activity_id and a.teacher_id=p.id and e.status='submitted'
  ))) and exists(select 1 from mint.attempt_questions aq join mint.student_answers s on s.attempt_question_id=aq.id
    where aq.attempt_id=e.id and s.asset_path=p_name);
end $$;
create policy mint_attempt_read_asset on storage.objects for select to authenticated
  using (bucket_id in ('mint-assets','mint-answers') and public.mint_attempt_asset(bucket_id,name,false));
create policy mint_attempt_upload_asset on storage.objects for insert to authenticated
  with check (bucket_id='mint-answers' and public.mint_attempt_asset(bucket_id,name,true));

create function public.mint_finalize_expired() returns int
language plpgsql security definer set search_path='' as $$
declare e uuid; n int:=0;
begin
  for e in select id from mint.exam_attempts where status='working' and deadline_at<=clock_timestamp()
    order by deadline_at limit 100 for update skip locked
  loop
    perform mint.finalize(e,clock_timestamp());
    n:=n+1;
  end loop;
  return n;
end $$;

revoke all on function public.mint_start_attempt(uuid,int,text,text,text,jsonb),public.mint_save_answer(uuid,uuid,jsonb,text,int),
  public.mint_submit_attempt(uuid),public.mint_attempt(uuid),public.mint_attempt_history(text),public.mint_teacher_attempts(uuid),
  public.mint_grade_essay(uuid,numeric,text),public.mint_attempt_asset(text,text,boolean),public.mint_finalize_expired()
  from public,anon,authenticated;
grant execute on function public.mint_start_attempt(uuid,int,text,text,text,jsonb),public.mint_save_answer(uuid,uuid,jsonb,text,int),
  public.mint_submit_attempt(uuid),public.mint_attempt(uuid),public.mint_attempt_history(text),public.mint_teacher_attempts(uuid),
  public.mint_grade_essay(uuid,numeric,text),public.mint_attempt_asset(text,text,boolean) to authenticated;
grant execute on function public.mint_finalize_expired() to service_role;

-- 202612050005_support.sql
create table mint.support_requests (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references mint.profiles,
  class_id uuid not null references mint.classes,
  teacher_id uuid not null references mint.profiles,
  client_key uuid not null,
  student_name text not null,
  class_name text not null,
  reply_to text not null,
  recipient text not null,
  subject text not null check(char_length(subject) between 1 and 150),
  message text not null check(char_length(message) between 5 and 5000),
  attempt_question_id uuid references mint.attempt_questions,
  context jsonb,
  status text not null check(status in ('uploading','queued','processing','sent','failed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(student_id,client_key)
);
create index support_requests_recent on mint.support_requests(student_id,created_at desc);
create index support_by_teacher on mint.support_requests(teacher_id,created_at desc);
create table mint.support_attachments (
  request_id uuid primary key references mint.support_requests,
  path text not null unique,
  mime text not null check(mime in ('image/png','image/jpeg')),
  size_bytes int not null check(size_bytes between 1 and 2097152),
  sha256 text not null check(sha256~'^[a-f0-9]{64}$')
);
create table mint.email_outbox (
  request_id uuid primary key references mint.support_requests,
  attempts int not null default 0 check(attempts>=0),
  next_at timestamptz not null default now(),
  first_attempt_at timestamptz,
  lease_token uuid,
  lease_until timestamptz,
  provider_id text,
  last_error text,
  updated_at timestamptz not null default now()
);
create index email_outbox_ready on mint.email_outbox(next_at);
create table mint.email_delivery_logs (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null references mint.support_requests,
  attempt_number int not null,
  outcome text not null check(outcome in ('accepted','retry','failed')),
  reason text,
  created_at timestamptz not null default now(),
  unique(request_id,attempt_number)
);
alter table mint.support_requests enable row level security;
alter table mint.support_attachments enable row level security;
alter table mint.email_outbox enable row level security;
alter table mint.email_delivery_logs enable row level security;

create function mint.support_notice(p_request uuid,p_accepted boolean) returns void
language sql set search_path='' as $$
  insert into mint.notifications(user_id,title,body,link,event_key)
  select student_id,case when p_accepted then 'Đã gửi câu hỏi qua email' else 'Email gửi thất bại' end,
    subject,'/student/support','support:'||id from mint.support_requests where id=p_request
  on conflict(user_id,event_key) do nothing
$$;

create function public.mint_reserve_support(
  p_student uuid,p_key uuid,p_subject text,p_message text,p_question uuid default null,
  p_mime text default null,p_size int default null,p_hash text default null
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare s mint.profiles; t mint.profiles; c mint.classes; r mint.support_requests; f mint.support_attachments;
  subject_line text:=trim(regexp_replace(p_subject,'[[:cntrl:]]+',' ','g'));
  plain_message text:=trim(regexp_replace(p_message,'[[:cntrl:]]',' ','g'));
  attempt_context jsonb; path text; verified_recipient text; verified_student text;
begin
  select * into s from mint.profiles where id=p_student and role='student' and status='active' for update;
  verified_student:=mint.google_email(s.id);
  if s.id is null or verified_student is null or verified_student<>s.email then
    raise exception 'Bạn cần tài khoản học sinh đang hoạt động và Gmail đã xác thực.' using errcode='42501';
  end if;
  c:=mint.student_class(s.id);
  if c.id is null then raise exception 'Tài khoản chưa thuộc lớp đang hoạt động.' using errcode='42501'; end if;
  if p_key is null or coalesce(char_length(subject_line),0) not between 1 and 150
    or coalesce(char_length(plain_message),0) not between 5 and 5000 then
    raise exception 'Tiêu đề hoặc nội dung thắc mắc không hợp lệ.';
  end if;
  if (p_mime is not null or p_size is not null or p_hash is not null) and not coalesce(
    p_mime in ('image/png','image/jpeg') and p_size between 1 and 2097152 and p_hash~'^[a-f0-9]{64}$',false
  ) then raise exception 'Ảnh cần là PNG hoặc JPEG và không quá 2 MB.'; end if;
  select * into r from mint.support_requests where student_id=s.id and client_key=p_key;
  if r.id is not null then
    select * into f from mint.support_attachments where request_id=r.id;
    if r.subject is distinct from subject_line or r.message is distinct from plain_message
      or r.attempt_question_id is distinct from p_question or f.sha256 is distinct from p_hash
      or f.mime is distinct from p_mime or f.size_bytes is distinct from p_size then
      raise exception 'Mã gửi này đã dùng cho nội dung khác.';
    end if;
    return jsonb_build_object('id',r.id,'status',r.status,'path',f.path);
  end if;
  if (select count(*) from mint.support_requests where student_id=s.id and created_at>=now()-interval '10 minutes')>=3
    or (select count(*) from mint.support_requests where student_id=s.id and created_at>=now()-interval '24 hours')>=12 then
    return jsonb_build_object('rate_limited',true);
  end if;
  select * into t from mint.profiles where id=c.teacher_id and role='teacher' and status='active';
  verified_recipient:=mint.google_email(t.id);
  if t.id is null or verified_recipient is null or verified_recipient<>t.email then
    raise exception 'Lớp chưa có Gmail giáo viên đang hoạt động.';
  end if;
  if p_question is not null then
    select jsonb_build_object('activity_id',a.id,'title',a.title,'attempt_id',e.id,'position',q.position,'prompt',v.prompt)
      into attempt_context from mint.attempt_questions q join mint.exam_attempts e on e.id=q.attempt_id
      join mint.activities a on a.id=e.activity_id join mint.question_versions v on v.id=q.question_version_id
      where q.id=p_question and e.student_id=s.id and e.class_id=c.id and a.teacher_id=t.id
      and (a.kind<>'exam' or a.allow_question_support or a.closes_at<=now());
    if attempt_context is null then raise exception 'Chức năng hỏi về câu này chưa khả dụng.' using errcode='42501'; end if;
  end if;
  insert into mint.support_requests(student_id,class_id,teacher_id,client_key,student_name,class_name,reply_to,recipient,
    subject,message,attempt_question_id,context,status)
    values(s.id,c.id,t.id,p_key,s.full_name,c.name,verified_student,verified_recipient,subject_line,plain_message,p_question,attempt_context,
      case when p_hash is null then 'queued' else 'uploading' end) returning * into r;
  if p_hash is not null then
    path:=s.id||'/'||r.id||case when p_mime='image/png' then '.png' else '.jpg' end;
    insert into mint.support_attachments values(r.id,path,p_mime,p_size,p_hash);
  end if;
  insert into mint.email_outbox(request_id) values(r.id);
  perform mint.audit(s.id,'support_requested',r.id);
  return jsonb_build_object('id',r.id,'status',r.status,'path',path);
end $$;

create function public.mint_ready_support(p_student uuid,p_id uuid) returns text
language plpgsql security definer set search_path='' as $$
declare r mint.support_requests; s mint.support_attachments;
begin
  select * into r from mint.support_requests where id=p_id and student_id=p_student for update;
  if r.id is null then raise exception 'Yêu cầu gửi không hợp lệ.'; end if;
  if r.status<>'uploading' then return r.status; end if;
  select * into s from mint.support_attachments where request_id=p_id;
  if not exists(select 1 from storage.objects where bucket_id='mint-support' and name=s.path and metadata->>'size'=s.size_bytes::text) then
    raise exception 'Ảnh đính kèm chưa tải xong.';
  end if;
  update mint.support_requests set status='queued',updated_at=now() where id=p_id;
  return 'queued';
end $$;

create function public.mint_claim_email(p_id uuid default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare job mint.email_outbox; token uuid; jobs jsonb:='[]'; item jsonb;
begin
  for job in
    select o.* from mint.email_outbox o join mint.support_requests r on r.id=o.request_id
      where (p_id is null or r.id=p_id) and (
        (r.status in ('queued','processing') and o.next_at<=now() and (o.lease_until is null or o.lease_until<=now()))
        or (r.status='uploading' and r.created_at<=now()-interval '1 hour')
      )
      order by o.next_at limit 5 for update of o skip locked
  loop
    if job.attempts>=6 or job.first_attempt_at<=now()-interval '6 hours'
      or exists(select 1 from mint.support_requests r where r.id=job.request_id
        and (r.status='uploading' or r.created_at<now()-interval '12 hours')) then
      update mint.support_requests set status='failed',updated_at=now() where id=job.request_id;
      update mint.email_outbox set lease_token=null,lease_until=null,last_error='retry_window_closed',updated_at=now() where request_id=job.request_id;
      insert into mint.email_delivery_logs(request_id,attempt_number,outcome,reason)
        values(job.request_id,job.attempts+1,'failed','retry_window_closed') on conflict do nothing;
      perform mint.support_notice(job.request_id,false);
      continue;
    end if;
    token:=gen_random_uuid();
    update mint.email_outbox set attempts=attempts+1,first_attempt_at=coalesce(first_attempt_at,now()),
      lease_token=token,lease_until=now()+interval '90 seconds',updated_at=now() where request_id=job.request_id;
    update mint.support_requests set status='processing',updated_at=now() where id=job.request_id;
    select (to_jsonb(r)-'client_key')||jsonb_build_object('token',token,'attachment',to_jsonb(s)) into item
      from mint.support_requests r left join mint.support_attachments s on s.request_id=r.id where r.id=job.request_id;
    jobs:=jobs||jsonb_build_array(item);
  end loop;
  return jobs;
end $$;

create function public.mint_finish_email(p_id uuid,p_token uuid,p_provider text,p_retry boolean,p_error text) returns boolean
language plpgsql security definer set search_path='' as $$
declare o mint.email_outbox; accepted boolean:=coalesce(p_provider<>'',false); next_status text; outcome text;
begin
  select * into o from mint.email_outbox where request_id=p_id and lease_token=p_token for update;
  if o.request_id is null then return false; end if;
  next_status:=case when accepted then 'sent' when p_retry and o.attempts<6 then 'queued' else 'failed' end;
  outcome:=case next_status when 'sent' then 'accepted' when 'queued' then 'retry' else 'failed' end;
  update mint.email_outbox set provider_id=case when accepted then left(p_provider,140) end,
    next_at=now()+make_interval(secs=>least(3600,30*power(2,o.attempts)::int)),
    lease_token=null,lease_until=null,last_error=left(p_error,80),updated_at=now() where request_id=p_id;
  update mint.support_requests set status=next_status,updated_at=now() where id=p_id;
  insert into mint.email_delivery_logs(request_id,attempt_number,outcome,reason) values(p_id,o.attempts,outcome,left(p_error,80));
  if next_status in ('sent','failed') then perform mint.support_notice(p_id,accepted); end if;
  return true;
end $$;

create function public.mint_support_history() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles:=mint.actor();
begin
  return coalesce((select jsonb_agg(row order by created_at desc) from (
    select r.created_at,jsonb_build_object('id',r.id,'subject',r.subject,'message',r.message,'status',r.status,
      'context',r.context-'prompt','student_name',r.student_name,'class_name',r.class_name,'created_at',r.created_at,
      'attachment',exists(select 1 from mint.support_attachments a where a.request_id=r.id)) row
    from mint.support_requests r where (p.role='student' and r.student_id=p.id) or
      (p.role='teacher' and r.teacher_id=p.id)
    order by r.created_at desc limit 100
  ) recent),'[]');
end $$;

revoke all on function public.mint_reserve_support(uuid,uuid,text,text,uuid,text,int,text),
  public.mint_ready_support(uuid,uuid),public.mint_claim_email(uuid),public.mint_finish_email(uuid,uuid,text,boolean,text),
  public.mint_support_history() from public,anon,authenticated;
grant execute on function public.mint_reserve_support(uuid,uuid,text,text,uuid,text,int,text),
  public.mint_ready_support(uuid,uuid),public.mint_claim_email(uuid),public.mint_finish_email(uuid,uuid,text,boolean,text) to service_role;
grant execute on function public.mint_support_history() to authenticated;

-- 202612050006_reports.sql
create function public.mint_assignment_progress(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('teacher'); a mint.activities;
begin
  select * into a from mint.activities where id=p_id and teacher_id=p.id and kind='assignment';
  if a.id is null then raise exception 'Bài giao nằm ngoài phạm vi quản lý.' using errcode='42501'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'full_name',s.full_name,'class_name',c.name,
    'state',case when best.pending>0 then 'Chờ chấm'
      when best.completed and best.late then 'Nộp muộn'
      when best.completed then 'Đã chấm'
      when best.submitted_at is not null then 'Đã nộp · Chưa đạt'
      when best.id is not null and (best.deadline_at is null or best.deadline_at>now()) then 'Đang làm'
      when a.closes_at<=now() then 'Quá hạn' else 'Chưa bắt đầu' end,
    'submitted_at',best.submitted_at,'score',best.score,'completed',coalesce(best.completed,false)
  ) order by c.name,s.full_name) from mint.class_memberships m
    join mint.profiles s on s.id=m.student_id and s.status='active' join mint.classes c on c.id=m.class_id
    left join lateral (
      select e.id,e.submitted_at,e.deadline_at,e.late,r.completed,r.score,r.pending
      from mint.exam_attempts e left join mint.exam_results r on r.attempt_id=e.id
      where e.student_id=s.id and e.activity_id=a.id and e.class_id=c.id
      order by r.completed desc nulls last,e.started_at desc limit 1
    ) best on true
    where mint.activity_access(a,s.id,c.id)),'[]');
end $$;

create function public.mint_statistics(p_class uuid default null,p_student uuid default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('teacher'); data jsonb;
begin
  if p_class is not null and not exists(select 1 from mint.classes c where c.id=p_class and c.teacher_id=p.id) then
    raise exception 'Lớp nằm ngoài phạm vi quản lý.' using errcode='42501';
  end if;
  if p_student is not null and not exists(select 1 from mint.class_memberships m join mint.classes c on c.id=m.class_id
    where m.student_id=p_student and c.teacher_id=p.id) and not exists(select 1 from mint.exam_attempts e join mint.activities a on e.activity_id=a.id
    where e.student_id=p_student and a.teacher_id=p.id) then raise exception 'Học sinh nằm ngoài phạm vi quản lý.' using errcode='42501'; end if;
  with records as materialized (
    select e.id,e.student_id,e.class_id,e.activity_id,e.started_at,e.submitted_at,r.score,r.max_score,r.pending,r.correct,r.incorrect,r.blank,
      case when r.pending=0 then round(r.score/r.max_score*10,2) end as ten
    from mint.exam_attempts e join mint.activities a on a.id=e.activity_id and a.teacher_id=p.id
    join mint.exam_results r on r.attempt_id=e.id
    where (p_class is null or e.class_id=p_class) and (p_student is null or e.student_id=p_student)
  ), assignments as (
    select a.id,m.student_id,m.class_id from mint.activities a join mint.activity_classes ac on ac.activity_id=a.id
    join mint.class_memberships m on m.class_id=ac.class_id join mint.profiles s on s.id=m.student_id and s.status='active'
    where a.teacher_id=p.id and a.kind='assignment' and a.state='published' and a.opens_at<=now()
      and (p_class is null or m.class_id=p_class) and (p_student is null or m.student_id=p_student)
      and mint.activity_access(a,m.student_id,m.class_id)
  ), question_data as materialized (
    select aq.question_id,v.prompt,v.kind, f.topic,qs.answered,qs.awarded,qs.possible, sa.answer
    from records r join mint.attempt_questions aq on aq.attempt_id=r.id join mint.question_versions v on v.id=aq.question_version_id
    join mint.questions q on q.id=aq.question_id join mint.source_files f on f.id=q.source_file_id
    join mint.question_scores qs on qs.attempt_question_id=aq.id left join mint.student_answers sa on sa.attempt_question_id=aq.id
  )
  select jsonb_build_object(
    'summary',jsonb_build_object(
      'classes',(select count(*) from mint.classes c where c.teacher_id=p.id and c.archived_at is null and (p_class is null or c.id=p_class)),
      'students',(select count(*) from mint.class_memberships m join mint.profiles s on s.id=m.student_id and s.status='active'
        join mint.classes c on c.id=m.class_id and c.teacher_id=p.id and c.archived_at is null
        where (p_class is null or c.id=p_class) and (p_student is null or s.id=p_student)),
      'pending',(select count(*) from mint.enrollment_requests e join mint.classes c on c.id=e.class_id and c.teacher_id=p.id
        where e.status='pending' and (p_class is null or e.class_id=p_class)),
      'files',(select count(*) from mint.file_versions v join mint.source_files f on f.id=v.source_file_id
        where f.teacher_id=p.id and v.status<>'uploading' and f.archived_at is null and
          (p_class is null or exists(select 1 from mint.file_access_scopes sc where sc.class_id=p_class and sc.source_file_id=f.id))),
      'questions',(select count(*) from mint.questions q join mint.source_files f on f.id=q.source_file_id
        where f.teacher_id=p.id and f.archived_at is null and q.archived_at is null and
          (p_class is null or exists(select 1 from mint.file_access_scopes sc where sc.class_id=p_class and sc.source_file_id=f.id))),
      'exams',(select count(*) from mint.activities a where a.teacher_id=p.id and a.kind='exam' and a.state='published' and a.opens_at<=now() and a.closes_at>now()
        and (p_class is null or exists(select 1 from mint.activity_classes ac where ac.activity_id=a.id and ac.class_id=p_class))),
      'assignments',(select count(*) from mint.activities a where a.teacher_id=p.id and a.kind='assignment' and a.state='published'
        and (p_class is null or exists(select 1 from mint.activity_classes ac where ac.activity_id=a.id and ac.class_id=p_class))),
      'essays',(select coalesce(sum(pending),0) from records),
      'submissions',(select count(*) from records),
      'average',(select round(avg(ten),2) from records),'highest',(select max(ten) from records),'lowest',(select min(ten) from records),
      'average_minutes',(select round(avg(extract(epoch from (submitted_at-started_at)))/60,1) from records),
      'correct_rate',(select round((100.0*sum(correct))/nullif(sum(correct+incorrect+blank),0),1) from records where pending=0),
      'completion',(select round(100.0*count(*) filter(where exists(select 1 from mint.exam_attempts e join mint.exam_results r on r.attempt_id=e.id
        where e.activity_id=a.id and e.student_id=a.student_id and e.class_id=a.class_id and r.completed))/nullif(count(*),0),1) from assignments a)
    ),
    'classes',(select coalesce(jsonb_agg(to_jsonb(x) order by x.name),'[]') from (
      select c.name,round(avg(r.ten),2) as average,count(*)::int as submissions from records r join mint.classes c on c.id=r.class_id group by c.id
    ) x),
    'daily',(select coalesce(jsonb_agg(to_jsonb(x) order by x.day),'[]') from (
      select (submitted_at at time zone 'Asia/Ho_Chi_Minh')::date as day,count(*)::int as submissions
        from records where submitted_at>=now()-interval '30 days' group by 1
    ) x),
    'scores',(select coalesce(jsonb_agg(to_jsonb(x) order by x.bucket),'[]') from (
      select least(floor(ten/2)*2,8)::int as bucket,count(*)::int as submissions from records where ten is not null group by 1
    ) x),
    'topics',(select coalesce(jsonb_agg(to_jsonb(x) order by x.topic),'[]') from (
      select topic,count(*)::int as appearances,
        round(100.0*count(*) filter(where answered and awarded=possible)/nullif(count(*) filter(where awarded is not null),0),1) as correct
      from question_data group by topic
    ) x),
    'questions',(select coalesce(jsonb_agg(to_jsonb(x) order by x.correct nulls last,x.appearances desc),'[]') from (
      select question_id,max(prompt) as prompt,max(topic) as topic,count(*)::int as appearances,
        count(*) filter(where answered)::int as answered,
        round(100.0*count(*) filter(where not answered)/count(*),1) as blank,
        round(100.0*count(*) filter(where answered and awarded=possible)/nullif(count(*) filter(where awarded is not null),0),1) as correct,
        (select jsonb_object_agg(option_key,n) from (
          select q2.answer#>>'{}' as option_key,count(*)::int as n from question_data q2
          where q2.question_id=q.question_id and q2.kind='single' and jsonb_typeof(q2.answer)='string' group by 1
        ) choices) as choices
      from question_data q group by question_id order by correct nulls last,appearances desc limit 100
    ) x)
  ) into data;
  return data;
end $$;

create function public.mint_maintenance() returns jsonb
language plpgsql security definer set search_path='' as $$
declare finalized int; notices int; results int;
begin
  finalized:=public.mint_finalize_expired();
  insert into mint.notifications(user_id,title,body,link,event_key)
    select m.student_id,case a.kind when 'exam' then 'Bài kiểm tra sắp bắt đầu' else 'Bài tập sắp đến hạn' end,
      a.title,'/student/'||a.kind,'reminder:'||a.id
    from mint.activities a join mint.activity_classes ac on ac.activity_id=a.id
    join mint.class_memberships m on m.class_id=ac.class_id join mint.profiles s on s.id=m.student_id and s.status='active'
    where a.state='published' and ((a.kind='exam' and a.opens_at between now() and now()+interval '24 hours')
      or (a.kind='assignment' and a.closes_at between now() and now()+interval '24 hours' and a.opens_at<=now()))
      and mint.activity_access(a,m.student_id,m.class_id)
      and not exists(select 1 from mint.exam_attempts e join mint.exam_results r on r.attempt_id=e.id and r.completed
        where e.activity_id=a.id and e.student_id=m.student_id)
    on conflict(user_id,event_key) do nothing;
  get diagnostics notices=row_count;
  insert into mint.notifications(user_id,title,body,link,event_key)
    select e.student_id,'Điểm đã được công bố',a.title,'/student/attempt/'||e.id,'result:'||e.id
    from mint.exam_results r join mint.exam_attempts e on e.id=r.attempt_id
    join mint.activities a on a.id=e.activity_id join mint.profiles s on s.id=e.student_id and s.status='active'
    where r.pending=0 and mint.student_owns_attempt(e,s.id) and mint.scores_visible(a)
    on conflict(user_id,event_key) do nothing;
  get diagnostics results=row_count;
  return jsonb_build_object('finalized',finalized,'notices',notices+results);
end $$;

create function public.mint_release_results(p_activity uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('teacher'); a mint.activities;
begin
  select * into a from mint.activities where id=p_activity and teacher_id=p.id and published_at is not null for update;
  if a.id is null then raise exception 'Bài nằm ngoài phạm vi quản lý.' using errcode='42501'; end if;
  if a.kind='exam' and a.closes_at>clock_timestamp() then raise exception 'Chỉ công bố điểm kiểm tra sau giờ đóng bài.'; end if;
  update mint.activities set scores_at=clock_timestamp(),updated_at=now() where id=a.id;
  perform mint.audit(p.id,'release_results',a.id);
end $$;

revoke all on function public.mint_assignment_progress(uuid),public.mint_statistics(uuid,uuid),public.mint_maintenance(),public.mint_release_results(uuid)
  from public,anon,authenticated;
grant execute on function public.mint_assignment_progress(uuid),public.mint_statistics(uuid,uuid),public.mint_release_results(uuid) to authenticated;
grant execute on function public.mint_maintenance() to service_role;

-- 202612060001_teacher_password.sql
-- Password access is opt-in on a teacher profile and uses the confirmed Supabase Auth email.
alter table mint.profiles add column password_login_enabled boolean not null default false;

create function mint.verified_account_email(p_user uuid) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce(mint.google_email(p_user), (
    select p.email
      from mint.profiles p join auth.users u on u.id = p.id
      where p.id = p_user and p.role = 'teacher' and p.password_login_enabled
        and u.email_confirmed_at is not null and lower(u.email) = p.email
        and p.email ~ '^[a-z0-9._+%-]+@gmail[.]com$'
        and exists (select 1 from auth.identities i
          where i.user_id = u.id and i.provider = 'email'
            and lower(i.identity_data->>'email') = p.email)
  ))
$$;
revoke all on function mint.verified_account_email(uuid) from public, anon, authenticated;

create or replace function mint.actor(p_role text default null) returns mint.profiles
language plpgsql stable security definer set search_path = '' as $$
declare p mint.profiles;
begin
  select * into p from mint.profiles where id = auth.uid();
  if p.id is null or p.status <> 'active' or mint.verified_account_email(p.id) is distinct from p.email
    or (p_role is not null and p.role <> p_role) then
    raise exception 'Tài khoản hiện không có quyền thực hiện thao tác này.' using errcode = '42501';
  end if;
  return p;
end $$;

create or replace function public.mint_session() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare p mint.profiles; c mint.classes; email_address text; request_state text;
begin
  email_address := mint.verified_account_email(auth.uid());
  if email_address is null then return jsonb_build_object('verified',false); end if;
  insert into mint.profiles(id,email) values(auth.uid(),email_address) on conflict(id) do nothing;
  select * into p from mint.profiles where id = auth.uid();
  if p.email is distinct from email_address then
    return jsonb_build_object('verified',false);
  end if;
  c := mint.student_class(p.id);
  select status into request_state from mint.enrollment_requests
    where student_id=p.id order by created_at desc limit 1;
  return to_jsonb(p) || jsonb_build_object('verified',true,'class_id',c.id,'class_name',c.name,
    'grade',c.grade,'enrollment_status',request_state);
end $$;

create or replace function public.mint_admin_teacher(p_email text,p_name text,p_active boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare admin mint.profiles := mint.actor('super_admin'); target uuid; existing_role text;
begin
  if p_active is null or coalesce(char_length(trim(p_name)),0) not between 2 and 100 or p_name ~ '[[:cntrl:]]' then
    raise exception 'Họ tên giáo viên không hợp lệ.';
  end if;
  select id into target from auth.users where lower(email)=lower(trim(p_email)) and mint.verified_account_email(id) is not null;
  if target is null then raise exception 'Giáo viên cần đăng nhập Google lần đầu.'; end if;
  select role into existing_role from mint.profiles where id=target for update;
  if existing_role='super_admin' or exists(select 1 from mint.class_memberships where student_id=target)
    or exists(select 1 from mint.enrollment_requests where student_id=target and status='pending') then
    raise exception 'Tài khoản đã có vai trò hoặc yêu cầu học sinh.';
  end if;
  insert into mint.profiles(id,email,full_name,role,status) values(target,lower(trim(p_email)),trim(p_name),'teacher',case when p_active then 'active' else 'locked' end)
    on conflict(id) do update set full_name=excluded.full_name,role='teacher',status=excluded.status,updated_at=now()
    where mint.profiles.role<>'super_admin';
  perform mint.audit(admin.id,'manage_teacher',target);
  return target;
end $$;

create or replace function public.mint_storage_file(p_bucket text,p_name text,p_write boolean) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(
    select 1 from mint.file_versions v join mint.source_files f on f.id=v.source_file_id
      join mint.profiles p on p.id=f.teacher_id and p.id=auth.uid()
    where p.role='teacher' and p.status='active' and mint.verified_account_email(p.id)=p.email
      and (
        (p_bucket='mint-source' and v.storage_path=p_name and (not p_write or (v.status='uploading' and f.archived_at is null)))
        or
        (p_bucket='mint-assets' and split_part(p_name,'/',1)=v.id::text
          and p_name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}[.](png|jpg)$'
          and (not p_write or (v.status in ('uploading','review','approved') and f.archived_at is null)))
      )
  )
$$;

create or replace function public.mint_attempt_asset(p_bucket text,p_name text,p_write boolean) returns boolean
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles; e mint.exam_attempts;
begin
  select * into p from mint.profiles where id=auth.uid() and status='active';
  if p.id is null or mint.verified_account_email(p.id) is distinct from p.email then return false; end if;
  if p_bucket='mint-assets' and not p_write then
    return p.role='student' and exists(select 1 from mint.exam_attempts e0 join mint.attempt_questions aq on aq.attempt_id=e0.id
      join mint.activities a on a.id=e0.activity_id
      join mint.question_versions v on v.id=aq.question_version_id where e0.student_id=p.id
      and mint.student_owns_attempt(e0,p.id) and p_name=any(v.assets)
      and ((e0.status='working' and (e0.deadline_at is null or e0.deadline_at>now()))
        or (a.show_questions and (a.kind<>'exam' or a.closes_at<=now()))));
  end if;
  if p_bucket<>'mint-answers' or p_name !~ '^[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}[.](png|jpg)$' then return false; end if;
  select * into e from mint.exam_attempts where id::text=split_part(p_name,'/',1);
  if e.id is null then return false; end if;
  if p_write then
    return p.role='student' and mint.student_owns_attempt(e,p.id) and e.status='working'
      and (e.deadline_at is null or e.deadline_at>now()) and exists(select 1 from mint.attempt_questions aq
         join mint.question_versions v on v.id=aq.question_version_id and v.kind='essay_image'
         where aq.attempt_id=e.id and aq.id::text=split_part(p_name,'/',2));
  end if;
  return (mint.student_owns_attempt(e,p.id) or (p.role='teacher' and exists(
    select 1 from mint.activities a where a.id=e.activity_id and a.teacher_id=p.id and e.status='submitted'
  ))) and exists(select 1 from mint.attempt_questions aq join mint.student_answers s on s.attempt_question_id=aq.id
    where aq.attempt_id=e.id and s.asset_path=p_name);
end $$;

create or replace function public.mint_reserve_support(
  p_student uuid,p_key uuid,p_subject text,p_message text,p_question uuid default null,
  p_mime text default null,p_size int default null,p_hash text default null
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare s mint.profiles; t mint.profiles; c mint.classes; r mint.support_requests; f mint.support_attachments;
  subject_line text:=trim(regexp_replace(p_subject,'[[:cntrl:]]+',' ','g'));
  plain_message text:=trim(regexp_replace(p_message,'[[:cntrl:]]',' ','g'));
  attempt_context jsonb; path text; verified_recipient text; verified_student text;
begin
  select * into s from mint.profiles where id=p_student and role='student' and status='active' for update;
  verified_student:=mint.google_email(s.id);
  if s.id is null or verified_student is null or verified_student<>s.email then
    raise exception 'Bạn cần tài khoản học sinh đang hoạt động và Gmail đã xác thực.' using errcode='42501';
  end if;
  c:=mint.student_class(s.id);
  if c.id is null then raise exception 'Tài khoản chưa thuộc lớp đang hoạt động.' using errcode='42501'; end if;
  if p_key is null or coalesce(char_length(subject_line),0) not between 1 and 150
    or coalesce(char_length(plain_message),0) not between 5 and 5000 then
    raise exception 'Tiêu đề hoặc nội dung thắc mắc không hợp lệ.';
  end if;
  if (p_mime is not null or p_size is not null or p_hash is not null) and not coalesce(
    p_mime in ('image/png','image/jpeg') and p_size between 1 and 2097152 and p_hash~'^[a-f0-9]{64}$',false
  ) then raise exception 'Ảnh cần là PNG hoặc JPEG và không quá 2 MB.'; end if;
  select * into r from mint.support_requests where student_id=s.id and client_key=p_key;
  if r.id is not null then
    select * into f from mint.support_attachments where request_id=r.id;
    if r.subject is distinct from subject_line or r.message is distinct from plain_message
      or r.attempt_question_id is distinct from p_question or f.sha256 is distinct from p_hash
      or f.mime is distinct from p_mime or f.size_bytes is distinct from p_size then
      raise exception 'Mã gửi này đã dùng cho nội dung khác.';
    end if;
    return jsonb_build_object('id',r.id,'status',r.status,'path',f.path);
  end if;
  if (select count(*) from mint.support_requests where student_id=s.id and created_at>=now()-interval '10 minutes')>=3
    or (select count(*) from mint.support_requests where student_id=s.id and created_at>=now()-interval '24 hours')>=12 then
    return jsonb_build_object('rate_limited',true);
  end if;
  select * into t from mint.profiles where id=c.teacher_id and role='teacher' and status='active';
  verified_recipient:=mint.verified_account_email(t.id);
  if t.id is null or verified_recipient is null or verified_recipient<>t.email then
    raise exception 'Lớp chưa có Gmail giáo viên đang hoạt động.';
  end if;
  if p_question is not null then
    select jsonb_build_object('activity_id',a.id,'title',a.title,'attempt_id',e.id,'position',q.position,'prompt',v.prompt)
      into attempt_context from mint.attempt_questions q join mint.exam_attempts e on e.id=q.attempt_id
      join mint.activities a on a.id=e.activity_id join mint.question_versions v on v.id=q.question_version_id
      where q.id=p_question and e.student_id=s.id and e.class_id=c.id and a.teacher_id=t.id
      and (a.kind<>'exam' or a.allow_question_support or a.closes_at<=now());
    if attempt_context is null then raise exception 'Chức năng hỏi về câu này chưa khả dụng.' using errcode='42501'; end if;
  end if;
  insert into mint.support_requests(student_id,class_id,teacher_id,client_key,student_name,class_name,reply_to,recipient,
    subject,message,attempt_question_id,context,status)
    values(s.id,c.id,t.id,p_key,s.full_name,c.name,verified_student,verified_recipient,subject_line,plain_message,p_question,attempt_context,
      case when p_hash is null then 'queued' else 'uploading' end) returning * into r;
  if p_hash is not null then
    path:=s.id||'/'||r.id||case when p_mime='image/png' then '.png' else '.jpg' end;
    insert into mint.support_attachments values(r.id,path,p_mime,p_size,p_hash);
  end if;
  insert into mint.email_outbox(request_id) values(r.id);
  perform mint.audit(s.id,'support_requested',r.id);
  return jsonb_build_object('id',r.id,'status',r.status,'path',path);
end $$;

-- 202612080001_exam_sections.sql
alter table mint.activities add column sectioned boolean not null default false
  check (not sectioned or (kind='exam' and mode='random'));

create function mint.exam_sections() returns table(section text, section_order int, kinds text[])
language sql immutable set search_path='' as $$
  values ('multiple_choice', 1, array['single']),
         ('true_false', 2, array['statements','boolean']),
         ('written', 3, array['number','text','blank','essay','essay_image'])
$$;

-- Use the frozen question revisions selected when the activity was published.
create function mint.exam_section_questions(p_activity uuid,p_part jsonb) returns setof uuid
language sql stable set search_path='' as $$
  select aq.question_version_id
  from mint.activity_questions aq
  join mint.questions q on q.id=aq.question_id
  join mint.question_versions v on v.id=aq.question_version_id
  join mint.exam_sections() s on s.section=p_part->>'section' and v.kind=any(s.kinds)
  where aq.activity_id=p_activity and q.file_version_id=(p_part->>'file_version_id')::uuid
    and (p_part->>'kind' is null or v.kind=p_part->>'kind')
$$;
revoke all on function mint.exam_sections(), mint.exam_section_questions(uuid,jsonb) from public, anon, authenticated;

create or replace function public.mint_files() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  return coalesce((select jsonb_agg((to_jsonb(f)-'teacher_id')||jsonb_build_object(
    'classes',(select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name) order by c.name),'[]')
      from mint.file_access_scopes s join mint.classes c on c.id=s.class_id where s.source_file_id=f.id),
    'versions',(select coalesce(jsonb_agg(to_jsonb(v)||jsonb_build_object(
        'detected',(select count(*) from mint.question_import_items i where i.file_version_id=v.id),
        'approved',(select count(*) from mint.questions q where q.file_version_id=v.id and q.archived_at is null),
        'question_counts',(select coalesce(jsonb_object_agg(kind,total),'{}') from (
          select rev.kind,count(*) total
          from mint.questions q join mint.question_versions rev on rev.question_id=q.id and rev.revision=q.current_version
          where q.file_version_id=v.id and q.archived_at is null group by rev.kind
        ) counts),
        'needs_review',(select count(*) from mint.question_import_items i where i.file_version_id=v.id and i.disposition is null)) order by v.version desc),'[]')
      from mint.file_versions v where v.source_file_id=f.id)) order by f.created_at desc)
    from mint.source_files f where f.teacher_id=p.id),'[]');
end $$;

create or replace function public.mint_save_activity(p_id uuid,p_config jsonb,p_classes uuid[],p_sources uuid[],p_students uuid[] default '{}') returns uuid
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); a mint.activities; target uuid;
  kind_name text:=p_config->>'kind'; grade_no smallint:=(p_config->>'grade')::smallint;
  items jsonb:=coalesce(p_config->'recipe','[]'); allowed text[];
  part jsonb; recipe_total int:=0; source_count int; chosen int;
  by_file boolean:=coalesce(p_config->>'mode'='exam_by_file',false);
  mode_name text:=case when by_file then 'random' else coalesce(p_config->>'mode','random') end;
  section_kinds text[];
begin
  if jsonb_typeof(p_config) is distinct from 'object' or kind_name not in ('practice','exam','assignment')
    or grade_no not between 6 and 9 or coalesce(char_length(trim(p_config->>'title')),0) not between 1 and 140
    or coalesce(cardinality(p_classes),0) not between 1 and 100 or coalesce(cardinality(p_sources),0) not between 1 and 100
    or coalesce(cardinality(p_students),0)>1000 then raise exception 'Thiếu thông tin bài, lớp hoặc nguồn câu hỏi.'; end if;
  if exists(select 1 from unnest(p_classes) x where not exists(
    select 1 from mint.classes c where c.id=x and c.teacher_id=p.id and c.grade=grade_no and c.archived_at is null
  )) then raise exception 'Lớp được chọn phải thuộc đúng khối và do bạn quản lý.'; end if;
  if coalesce(cardinality(p_students),0)>0 and (kind_name<>'assignment' or exists(
    select 1 from unnest(p_students) x where not exists(
      select 1 from mint.class_memberships m join mint.profiles s on s.id=m.student_id and s.status='active'
      where m.student_id=x and m.class_id=any(p_classes)
    )
  )) then raise exception 'Đối tượng giao bài cần là học sinh đang hoạt động trong lớp đã chọn.'; end if;
  if not mint.string_list(coalesce(p_config->'allowed_kinds','[]'),0,10,20) then raise exception 'Dạng câu không hợp lệ.'; end if;
  allowed:=array(select distinct jsonb_array_elements_text(coalesce(p_config->'allowed_kinds','[]')));
  if exists(select 1 from unnest(allowed) x where not mint.kind_supported(x)) then raise exception 'Dạng câu không hợp lệ.'; end if;
  if jsonb_typeof(items) is distinct from 'array' then raise exception 'Cấu trúc đề không hợp lệ.'; end if;
  if by_file and (kind_name is distinct from 'exam' or jsonb_array_length(items)=0 or cardinality(allowed)>0) then
    raise exception 'Đề tổng hợp theo tệp chỉ áp dụng cho bài kiểm tra và cần ít nhất một dòng chọn câu.';
  end if;
  if jsonb_array_length(items)>(case when by_file then 100 else 40 end) then raise exception 'Cấu trúc có quá nhiều nhóm.'; end if;
  for part in select value from jsonb_array_elements(items) loop
    if jsonb_typeof(part) is distinct from 'object' or coalesce(part->>'count','') !~ '^[1-9][0-9]{0,2}$' then
      raise exception 'Từng nhóm cần có số câu nguyên lớn hơn 0.';
    end if;
    if by_file then
      select s.kinds into section_kinds from mint.exam_sections() s where s.section=part->>'section';
      if section_kinds is null or part->>'difficulty' is not null
        or (part->>'kind' is not null and not (part->>'kind'=any(section_kinds)))
        or not exists(select 1 from unnest(p_sources) x where x::text=lower(part->>'file_version_id')) then
        raise exception 'Từng dòng cần có phần, dạng câu phù hợp và phiên bản tệp đã chọn.';
      end if;
    elsif part ? 'section' or part ? 'file_version_id'
      or coalesce(part->>'kind',part->>'difficulty') is null
      or (part->>'kind' is not null and (not mint.kind_supported(part->>'kind') or
          (cardinality(allowed)>0 and not (part->>'kind'=any(allowed)))))
      or (part->>'difficulty' is not null and not mint.difficulty_supported(part->>'difficulty')) then
      raise exception 'Từng nhóm cần có dạng hoặc độ khó hợp lệ và số câu lớn hơn 0.';
    end if;
    recipe_total:=recipe_total+(part->>'count')::int;
  end loop;
  if by_file and exists(select 1 from unnest(p_sources) x where not exists(
    select 1 from jsonb_array_elements(items) part_value where x::text=lower(part_value->>'file_version_id')
  )) then raise exception 'Mỗi tệp được chọn phải xuất hiện trong ít nhất một dòng cấu trúc đề.'; end if;
  if exists(select 1 from jsonb_array_elements(items) with ordinality as x(v,i)
    cross join jsonb_array_elements(items) with ordinality as y(v,i) where x.i<y.i
      and (not by_file or (x.v->>'section'=y.v->>'section'
        and lower(x.v->>'file_version_id')=lower(y.v->>'file_version_id')))
      and (x.v->>'kind' is null or y.v->>'kind' is null or x.v->>'kind'=y.v->>'kind')
      and (x.v->>'difficulty' is null or y.v->>'difficulty' is null or x.v->>'difficulty'=y.v->>'difficulty')
  ) then raise exception 'Các nhóm cấu trúc đang chồng lên nhau. Hãy chọn các nhóm riêng biệt.'; end if;
  chosen:=coalesce((p_config->>'item_count')::int,0);
  if recipe_total>100 or (recipe_total>0 and (
    (not by_file and p_config->>'mode' is distinct from 'random') or chosen not in (0,recipe_total)
  )) then
    raise exception 'Cấu trúc áp dụng cho đề ngẫu nhiên và tổng số câu cần khớp đề.';
  end if;
  if p_id is null then
    target:=gen_random_uuid();
    insert into mint.activities(id,teacher_id,grade,title,kind,mode,opens_at,closes_at,duration_minutes)
      values(target,p.id,grade_no,trim(p_config->>'title'),kind_name,mode_name,
        coalesce((p_config->>'opens_at')::timestamptz,now()),(p_config->>'closes_at')::timestamptz,(p_config->>'duration_minutes')::int);
  else
    select * into a from mint.activities where id=p_id and teacher_id=p.id and state='draft' for update;
    if a.id is null or a.kind<>kind_name or a.grade<>grade_no then
      raise exception 'Chỉ có thể sửa bản nháp cùng loại và khối.' using errcode='42501';
    end if;
    target:=a.id;
  end if;
  update mint.activities set title=trim(p_config->>'title'),mode=mode_name,sectioned=by_file,
    description=coalesce(trim(p_config->>'description'),''),opens_at=coalesce((p_config->>'opens_at')::timestamptz,now()),
    closes_at=(p_config->>'closes_at')::timestamptz,duration_minutes=(p_config->>'duration_minutes')::int,
    attempt_limit=coalesce((p_config->>'attempt_limit')::int,case when kind_name='practice' then 0 else 1 end),
    max_score=coalesce((p_config->>'max_score')::numeric,10),min_items=coalesce((p_config->>'min_items')::int,1),
    max_items=coalesce((p_config->>'max_items')::int,100),item_count=case when recipe_total>0 then recipe_total else chosen end,
    allowed_kinds=allowed,recipe=items,shuffle_questions=coalesce((p_config->>'shuffle_questions')::boolean,false),
    shuffle_options=coalesce((p_config->>'shuffle_options')::boolean,false),partial_credit=coalesce((p_config->>'partial_credit')::boolean,true),
    allow_late=kind_name='assignment' and coalesce((p_config->>'allow_late')::boolean,false),
    allow_question_support=coalesce((p_config->>'allow_question_support')::boolean,kind_name<>'exam'),
    show_questions=coalesce((p_config->>'show_questions')::boolean,kind_name<>'exam'),
    show_answers=coalesce((p_config->>'show_answers')::boolean,false),show_explanations=coalesce((p_config->>'show_explanations')::boolean,false),
    scores_at=(p_config->>'scores_at')::timestamptz,answers_at=(p_config->>'answers_at')::timestamptz,
    completion_score=(p_config->>'completion_score')::numeric,
    mode_targets=case when coalesce(cardinality(p_students),0)>0 then 'students' else 'classes' end,
    updated_at=now() where id=target;
  delete from mint.activity_classes where activity_id=target;
  delete from mint.activity_sources where activity_id=target;
  delete from mint.assignment_targets where activity_id=target;
  insert into mint.activity_classes select distinct target,x from unnest(p_classes) x;
  insert into mint.activity_sources select target,x,min(n)::int from unnest(p_sources) with ordinality u(x,n)
    where mint.activity_source_allowed(target,x) group by x;
  get diagnostics source_count=row_count;
  if source_count<>(select count(distinct x) from unnest(p_sources) x) then
    raise exception 'Nguồn phải được duyệt, đúng loại đề, đúng khối và mở cho tất cả lớp đã chọn.';
  end if;
  insert into mint.assignment_targets select distinct target,x from unnest(p_students) x;
  perform mint.audit(p.id,'save_activity',target);
  return target;
end $$;

create or replace function public.mint_publish_activity(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); a mint.activities; selected int; wanted int; part jsonb; available int;
  required_count int; source_label text;
begin
  select * into a from mint.activities where id=p_id and teacher_id=p.id for update;
  if a.id is null then raise exception 'Bài nằm ngoài phạm vi quản lý.' using errcode='42501'; end if;
  if a.state='published' then return; end if;
  if a.state<>'draft' or (a.closes_at<=clock_timestamp() and not a.allow_late) then
    raise exception 'Bài hoặc thời gian công bố không hợp lệ.';
  end if;
  if exists(select 1 from mint.activity_classes ac where ac.activity_id=a.id and not mint.owns_class(ac.class_id,p.id))
    or exists(select 1 from mint.activity_sources s where s.activity_id=a.id and not mint.activity_source_allowed(a.id,s.file_version_id)) then
    raise exception 'Lớp hoặc nguồn đã thay đổi. Hãy xem lại cấu hình.';
  end if;
  if a.mode_targets='students' and not exists(select 1 from mint.assignment_targets t
    join mint.class_memberships m on m.student_id=t.student_id join mint.profiles s on s.id=m.student_id and s.status='active'
    where t.activity_id=a.id and mint.activity_access(a,m.student_id,m.class_id)) then
    raise exception 'Danh sách giao bài không còn học sinh đủ điều kiện.';
  end if;
  insert into mint.activity_questions
    select a.id,q.id,v.id,row_number() over(order by s.ordinal,q.ordinal,q.id)::int
    from mint.activity_sources s join mint.questions q on q.file_version_id=s.file_version_id and q.archived_at is null
    join mint.question_versions v on v.question_id=q.id and v.revision=q.current_version
    where s.activity_id=a.id and (cardinality(a.allowed_kinds)=0 or v.kind=any(a.allowed_kinds));
  get diagnostics selected=row_count;
  wanted:=case when a.item_count>0 then a.item_count when a.kind='practice' and a.mode='random' then a.min_items else selected end;
  if wanted<1 or wanted>100 or (selected<wanted and not a.sectioned)
    or (a.kind='practice' and (wanted<a.min_items or (a.mode='fixed' and wanted>a.max_items))) then
    raise exception 'Cấu hình cần % câu, ngân hàng hiện có % câu phù hợp. Số câu mỗi lượt từ 1 đến 100.',wanted,selected;
  end if;
  for part in select value from jsonb_array_elements(a.recipe) loop
    required_count:=(part->>'count')::int;
    if a.sectioned then
      select count(*) into available from mint.exam_section_questions(a.id,part);
      if available<required_count then
        select f.title||' · Phiên bản '||v.version into source_label
        from mint.file_versions v join mint.source_files f on f.id=v.source_file_id
        where v.id=(part->>'file_version_id')::uuid;
        raise exception 'Tệp “%” cần % câu trong một dòng của cấu trúc đề, hiện có % câu phù hợp.',source_label,required_count,available;
      end if;
    else
      select count(*) into available from mint.activity_questions aq join mint.question_versions v on v.id=aq.question_version_id
        where aq.activity_id=a.id and (part->>'kind' is null or v.kind=part->>'kind')
        and (part->>'difficulty' is null or v.difficulty=part->>'difficulty');
      if available<required_count then raise exception 'Một nhóm cần % câu, hiện có % câu phù hợp.',required_count,available; end if;
    end if;
  end loop;
  update mint.activities set state='published',published_at=now(),updated_at=now() where id=a.id;
  insert into mint.notifications(user_id,title,body,link,event_key)
    select s.id,case a.kind when 'practice' then 'Bài tự luyện mới' when 'exam' then 'Bài kiểm tra mới' else 'Bài tập được giao' end,
      a.title,'/student/'||a.kind,'activity:'||a.id
    from mint.class_memberships m join mint.profiles s on s.id=m.student_id and s.status='active'
    where mint.activity_access(a,s.id,m.class_id)
    on conflict(user_id,event_key) do nothing;
  perform mint.audit(p.id,'publish_activity',a.id,jsonb_build_object('eligible',selected));
end $$;

create or replace function public.mint_start_attempt(
  p_id uuid,p_count int default null,p_kind text default null,p_difficulty text default null,p_topic text default null,
  p_mix jsonb default null
) returns uuid
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('student'); a mint.activities; c mint.classes; previous mint.exam_attempts;
  e uuid; t timestamptz; deadline timestamptz; take int; chosen uuid[]:='{}'; group_ids uuid[]; part jsonb;
  group_kind text; group_count jsonb; total_mix int:=0;
begin
  perform 1 from mint.profiles where id=p.id for update;
  p:=mint.actor('student');
  c:=mint.student_class(p.id);
  select * into a from mint.activities where id=p_id for share;
  if a.id is null or a.state='draft' or not mint.activity_access(a,p.id,c.id) then
    raise exception 'Bài này không thuộc phạm vi lớp của bạn.' using errcode='42501';
  end if;
  t:=clock_timestamp();
  select * into previous from mint.exam_attempts where activity_id=a.id and student_id=p.id and status='working' for update;
  if previous.id is not null then
    if previous.class_id<>c.id then
      perform mint.finalize(previous.id,t);
    else
      if previous.deadline_at<=t then perform mint.finalize(previous.id,t); end if;
      return previous.id;
    end if;
  end if;
  if a.state<>'published' or t<a.opens_at or (t>=a.closes_at and not a.allow_late) then
    raise exception 'Bài chưa mở hoặc đã hết thời gian làm.';
  end if;
  if a.attempt_limit>0 and (select count(*) from mint.exam_attempts where activity_id=a.id and student_id=p.id)>=a.attempt_limit then
    raise exception 'Bạn đã dùng hết số lượt làm bài.';
  end if;

  if a.kind<>'practice' or a.mode='fixed' or jsonb_array_length(a.recipe)>0 or a.item_count>0 then
    if p_count is not null or p_kind is not null or p_difficulty is not null or p_topic is not null or p_mix is not null then
      raise exception 'Bài này sử dụng cấu hình câu hỏi do giáo viên đặt.';
    end if;
  end if;
  if (p_kind is not null and not mint.kind_supported(p_kind)) or
     (p_difficulty is not null and not mint.difficulty_supported(p_difficulty)) then raise exception 'Bộ lọc câu hỏi không hợp lệ.'; end if;

  if a.mode='fixed' then
    chosen:=array(select q.question_version_id from mint.activity_questions q where q.activity_id=a.id
      order by q.ordinal limit nullif(a.item_count,0));
  elsif jsonb_array_length(a.recipe)>0 then
    for part in select value from jsonb_array_elements(a.recipe) loop
      take:=(part->>'count')::int;
      if a.sectioned then
        group_ids:=array(select q.id from mint.exam_section_questions(a.id,part) q(id) order by random() limit take);
      else
        group_ids:=mint.sample_questions(a.id,p.id,take,part->>'kind',part->>'difficulty',null);
      end if;
      if cardinality(group_ids)<take then raise exception 'Nhóm cần % câu, hiện có % câu.',take,cardinality(group_ids); end if;
      chosen:=chosen||group_ids;
    end loop;
  elsif p_mix is not null then
    if jsonb_typeof(p_mix)<>'object' or p_kind is not null or pg_column_size(p_mix)>1000 then
      raise exception 'Cơ cấu câu hỏi theo dạng không hợp lệ.';
    end if;
    for group_kind,group_count in select key,value from jsonb_each(p_mix) loop
      if not mint.kind_supported(group_kind) or group_count#>>'{}' !~ '^[1-9][0-9]{0,2}$' or jsonb_typeof(group_count)<>'number' then
        raise exception 'Số câu trong mỗi dạng cần là số nguyên dương.';
      end if;
      total_mix:=total_mix+(group_count#>>'{}')::int;
    end loop;
    if total_mix not between a.min_items and a.max_items or (p_count is not null and p_count<>total_mix) then
      raise exception 'Tổng số câu theo dạng phải nằm trong giới hạn %–% câu.',a.min_items,a.max_items;
    end if;
    for group_kind,group_count in select key,value from jsonb_each(p_mix) loop
      take:=(group_count#>>'{}')::int;
      group_ids:=mint.sample_questions(a.id,p.id,take,group_kind,p_difficulty,nullif(trim(p_topic),''));
      if cardinality(group_ids)<take then raise exception 'Một dạng cần % câu nhưng hiện có % câu phù hợp.',take,cardinality(group_ids); end if;
      chosen:=chosen||group_ids;
    end loop;
  else
    take:=coalesce(nullif(a.item_count,0),p_count,case when a.kind='practice' then a.min_items
      else (select count(*)::int from mint.activity_questions where activity_id=a.id) end);
    if take not between 1 and 100 or (a.kind='practice' and take not between a.min_items and a.max_items) then
      raise exception 'Số câu nằm ngoài giới hạn từ % đến % câu.',a.min_items,a.max_items;
    end if;
    chosen:=mint.sample_questions(a.id,p.id,take,p_kind,p_difficulty,nullif(trim(p_topic),''));
    if cardinality(chosen)<take then raise exception 'Bạn chọn % câu nhưng hiện có % câu phù hợp.',take,cardinality(chosen); end if;
  end if;
  if coalesce(cardinality(chosen),0) not between 1 and 100 then raise exception 'Bài chưa có câu hỏi hợp lệ.'; end if;

  deadline:=case when a.duration_minutes is not null then t+make_interval(mins=>a.duration_minutes) end;
  if a.closes_at is not null and not a.allow_late then deadline:=least(deadline,a.closes_at); end if;
  insert into mint.exam_attempts(activity_id,student_id,class_id,started_at,deadline_at)
    values(a.id,p.id,c.id,t,deadline) returning id into e;
  insert into mint.attempt_questions(attempt_id,question_id,question_version_id,position,option_order,right_order)
    select e,v.question_id,v.id,row_number() over(order by section.section_order,
      case when a.shuffle_questions or (a.mode='random' and not a.sectioned) then random() else u.n::double precision end,u.n)::int,
      mint.display_order(jsonb_array_length(v.options),a.shuffle_options and v.kind in ('single','multi')),
      mint.display_order(jsonb_array_length(v.right_options),v.kind='match')
    from unnest(chosen) with ordinality u(id,n) join mint.question_versions v on v.id=u.id
    left join mint.exam_sections() section on a.sectioned and v.kind=any(section.kinds);
  return e;
end $$;

create or replace function public.mint_attempt(p_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor(); e mint.exam_attempts; a mint.activities; teacher boolean;
  can_score boolean; can_view_paper boolean; can_review boolean; can_explain boolean;
begin
  select * into e from mint.exam_attempts where id=p_id;
  select * into a from mint.activities where id=e.activity_id;
  teacher:=p.role='teacher' and a.teacher_id=p.id;
  if e.id is null or not (teacher or (p.role='student' and mint.student_owns_attempt(e,p.id))) then
    raise exception 'Lượt làm bài không thuộc quyền truy cập.' using errcode='42501';
  end if;
  if e.status='working' and e.deadline_at<=clock_timestamp() then
    perform mint.finalize(e.id,clock_timestamp());
    select * into e from mint.exam_attempts where id=p_id;
  end if;
  can_score:=teacher or (e.status='submitted' and mint.scores_visible(a));
  can_view_paper:=teacher or e.status='working' or (a.show_questions and (a.kind<>'exam' or a.closes_at<=now()));
  can_review:=teacher or (e.status='submitted' and a.show_answers and mint.answers_visible(a));
  can_explain:=teacher or (e.status='submitted' and a.show_explanations and mint.answers_visible(a));
  return (to_jsonb(e)-'student_id')||jsonb_build_object(
    'title',a.title,'kind',a.kind,'grade',a.grade,'server_now',clock_timestamp(),'max_score',a.max_score,'teacher',teacher,
    'sectioned',a.sectioned,
    'student_name',case when teacher then (select full_name from mint.profiles where id=e.student_id) end,
    'can_ask',not teacher and (a.kind<>'exam' or a.allow_question_support or a.closes_at<=clock_timestamp()),
    'result',case when can_score then (select to_jsonb(r) from mint.exam_results r where r.attempt_id=e.id) end,
    'questions',case when can_view_paper then (select coalesce(jsonb_agg(jsonb_build_object(
      'id',aq.id,'position',aq.position,'prompt',v.prompt,'kind',v.kind,'unit',v.unit,'points',v.points,'assets',v.assets,
      'options',(select coalesce(jsonb_agg(jsonb_build_object('id',i::text,'label',v.options->>i) order by n),'[]')
        from unnest(aq.option_order) with ordinality u(i,n)),
      'right',(select coalesce(jsonb_agg(jsonb_build_object('id',i::text,'label',v.right_options->>i) order by n),'[]')
        from unnest(aq.right_order) with ordinality u(i,n)),
      'answer',s.answer,'answer_asset',s.asset_path,'revision',coalesce(s.revision,0),
      'expected',case when can_review then k.answer end,'explanation',case when can_explain then k.explanation end,
      'rubric',case when teacher then k.rubric end,
      'awarded',case when can_score then qs.awarded end,'feedback',case when can_score then g.feedback end
    ) order by aq.position),'[]') from mint.attempt_questions aq
    join mint.question_versions v on v.id=aq.question_version_id join mint.question_answer_keys k on k.question_version_id=v.id
    left join mint.student_answers s on s.attempt_question_id=aq.id left join mint.question_scores qs on qs.attempt_question_id=aq.id
    left join mint.manual_grading g on g.attempt_question_id=aq.id where aq.attempt_id=e.id) else '[]'::jsonb end
  );
end $$;

-- 202612080002_exam_source_reuse.sql
create or replace function mint.activity_source_allowed(p_activity uuid,p_version uuid) returns boolean
language sql stable set search_path='' as $$
  select exists(
    select 1 from mint.activities a join mint.file_versions v on v.id=p_version
    join mint.source_files f on f.id=v.source_file_id and f.teacher_id=a.teacher_id and f.grade=a.grade
    where a.id=p_activity and v.status='approved' and f.archived_at is null
      and (
        f.purpose=a.kind
        or (a.kind in ('practice','assignment') and f.purpose='bank')
        or (a.kind='exam' and a.sectioned)
      )
      and not exists(
        select 1 from mint.activity_classes c where c.activity_id=a.id
          and not exists(select 1 from mint.file_access_scopes s where s.source_file_id=f.id and s.class_id=c.class_id)
      )
  )
$$;

-- 202612090001_attempt_score_delivery.sql
alter table mint.exam_results
  add column teacher_release_required boolean not null default false,
  add column sent_at timestamptz;

-- Keep the release rules for results that were already fully marked before this migration.
update mint.exam_results set teacher_release_required=true where pending>0;

create function mint.result_visible(a mint.activities,r mint.exam_results) returns boolean
language sql stable set search_path='' as $$
  select coalesce(r.pending=0 and (
    r.sent_at is not null or ((not r.teacher_release_required or a.scores_at is not null) and mint.scores_visible(a))
  ),false)
$$;

create function mint.result_recipient_active(e mint.exam_attempts) returns boolean
language sql stable set search_path='' as $$
  select mint.student_owns_attempt(e,e.student_id)
    and exists(select 1 from mint.profiles p where p.id=e.student_id and p.status='active')
$$;

create function mint.result_notice_body(p_title text,r mint.exam_results) returns text
language sql immutable set search_path='' as $$
  select p_title||' · '||replace(trim_scale(r.score)::text,'.',',')||'/'||replace(trim_scale(r.max_score)::text,'.',',')||' điểm'
$$;

create function mint.notify_result(e mint.exam_attempts,a mint.activities,r mint.exam_results) returns void
language sql set search_path='' as $$
  insert into mint.notifications as n(user_id,title,body,link,event_key)
    select e.student_id,'Điểm đã được công bố',mint.result_notice_body(a.title,r),'/student/attempt/'||e.id,'result:'||e.id
    where mint.result_recipient_active(e)
  on conflict(user_id,event_key) do update set body=excluded.body,read_at=null,created_at=clock_timestamp()
    where n.body is distinct from excluded.body
$$;

create function public.mint_send_attempt_score(p_attempt uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('teacher'); e mint.exam_attempts; a mint.activities; r mint.exam_results;
begin
  select e0.* into e from mint.exam_attempts e0 join mint.activities a0 on a0.id=e0.activity_id
    where e0.id=p_attempt and a0.teacher_id=p.id and e0.status='submitted' for update of e0;
  if e.id is null then raise exception 'Bài nộp nằm ngoài phạm vi quản lý.' using errcode='42501'; end if;
  select * into a from mint.activities where id=e.activity_id;
  if a.kind='exam' and a.closes_at>clock_timestamp() then
    raise exception 'Chỉ gửi điểm bài kiểm tra sau giờ đóng bài.';
  end if;
  select * into r from mint.exam_results where attempt_id=e.id;
  if r.attempt_id is null or r.pending<>0 then raise exception 'Hãy chấm xong các câu tự luận trước khi gửi điểm.'; end if;
  if r.sent_at is not null then return; end if;
  if not mint.result_recipient_active(e) then
    raise exception 'Học sinh cần đang hoạt động trong lớp của lượt làm để nhận điểm.';
  end if;
  update mint.exam_results set sent_at=clock_timestamp() where attempt_id=e.id returning * into r;
  perform mint.notify_result(e,a,r);
  perform mint.audit(p.id,'send_attempt_score',e.id);
end $$;

revoke all on function mint.result_visible(mint.activities,mint.exam_results),mint.result_recipient_active(mint.exam_attempts),
  mint.result_notice_body(text,mint.exam_results),mint.notify_result(mint.exam_attempts,mint.activities,mint.exam_results),
  public.mint_send_attempt_score(uuid) from public,anon,authenticated;
grant execute on function public.mint_send_attempt_score(uuid) to authenticated;

create or replace function mint.update_result(p_attempt uuid) returns void
language plpgsql set search_path='' as $$
declare e mint.exam_attempts; a mint.activities; r mint.exam_results; previous mint.exam_results;
begin
  select * into e from mint.exam_attempts where id=p_attempt;
  select * into a from mint.activities where id=e.activity_id;
  select * into previous from mint.exam_results where attempt_id=e.id;
  insert into mint.question_scores(attempt_question_id,awarded,possible,answered)
    select aq.id,
      case when v.kind in ('essay','essay_image') then
        case when mint.answered(sa.answer,sa.asset_path) then g.points else 0 end
      else mint.auto_mark(v,k,sa.answer,a.partial_credit) end,
      v.points,mint.answered(sa.answer,sa.asset_path)
    from mint.attempt_questions aq join mint.question_versions v on v.id=aq.question_version_id
    join mint.question_answer_keys k on k.question_version_id=v.id
    left join mint.student_answers sa on sa.attempt_question_id=aq.id
    left join mint.manual_grading g on g.attempt_question_id=aq.id
    where aq.attempt_id=e.id
    on conflict(attempt_question_id) do update set awarded=excluded.awarded,possible=excluded.possible,answered=excluded.answered;
  select round(coalesce(sum(qs.awarded),0)*a.max_score/nullif(sum(qs.possible),0),2),
    count(*) filter(where qs.awarded is null),count(*) filter(where qs.answered and qs.awarded=qs.possible),
    count(*) filter(where qs.answered and qs.awarded<qs.possible),count(*) filter(where not qs.answered)
    into r.score,r.pending,r.correct,r.incorrect,r.blank
    from mint.question_scores qs join mint.attempt_questions q on q.id=qs.attempt_question_id where q.attempt_id=e.id;
  r.completed:=a.completion_score is null or (r.pending=0 and r.score>=a.completion_score);
  insert into mint.exam_results(attempt_id,score,max_score,pending,correct,incorrect,blank,completed,updated_at,teacher_release_required)
    values (e.id,r.score,a.max_score,r.pending,r.correct,r.incorrect,r.blank,r.completed,now(),r.pending>0)
    on conflict(attempt_id) do update set score=excluded.score,pending=excluded.pending,correct=excluded.correct,
      incorrect=excluded.incorrect,blank=excluded.blank,completed=excluded.completed,updated_at=excluded.updated_at,
      teacher_release_required=mint.exam_results.teacher_release_required or excluded.teacher_release_required
    returning * into r;
  if mint.result_visible(a,r) and (previous.pending is distinct from r.pending or previous.score is distinct from r.score) then
    perform mint.notify_result(e,a,r);
  end if;
end $$;

create or replace function public.mint_attempt(p_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor(); e mint.exam_attempts; a mint.activities; teacher boolean;
  r mint.exam_results; can_score boolean; can_view_paper boolean; can_review boolean; can_explain boolean;
begin
  select * into e from mint.exam_attempts where id=p_id;
  select * into a from mint.activities where id=e.activity_id;
  teacher:=p.role='teacher' and a.teacher_id=p.id;
  if e.id is null or not (teacher or (p.role='student' and mint.student_owns_attempt(e,p.id))) then
    raise exception 'Lượt làm bài không thuộc quyền truy cập.' using errcode='42501';
  end if;
  if e.status='working' and e.deadline_at<=clock_timestamp() then
    perform mint.finalize(e.id,clock_timestamp());
    select * into e from mint.exam_attempts where id=p_id;
  end if;
  select * into r from mint.exam_results where attempt_id=e.id;
  can_score:=teacher or (e.status='submitted' and mint.result_visible(a,r));
  can_view_paper:=teacher or e.status='working' or (a.show_questions and (a.kind<>'exam' or a.closes_at<=now()));
  can_review:=teacher or (e.status='submitted' and a.show_answers and mint.answers_visible(a));
  can_explain:=teacher or (e.status='submitted' and a.show_explanations and mint.answers_visible(a));
  return (to_jsonb(e)-'student_id')||jsonb_build_object(
    'title',a.title,'kind',a.kind,'grade',a.grade,'server_now',clock_timestamp(),'max_score',a.max_score,'teacher',teacher,
    'sectioned',a.sectioned,
    'student_name',case when teacher then (select full_name from mint.profiles where id=e.student_id) end,
    'can_ask',not teacher and (a.kind<>'exam' or a.allow_question_support or a.closes_at<=clock_timestamp()),
    'result',case when can_score and r.attempt_id is not null then to_jsonb(r) end,
    'awaiting_grade',coalesce(r.pending>0,false),
    'can_send_score',teacher and e.status='submitted' and coalesce(r.pending=0,false) and r.sent_at is null
      and (a.kind<>'exam' or a.closes_at<=now()) and mint.result_recipient_active(e),
    'questions',case when can_view_paper then (select coalesce(jsonb_agg(jsonb_build_object(
      'id',aq.id,'position',aq.position,'prompt',v.prompt,'kind',v.kind,'unit',v.unit,'points',v.points,'assets',v.assets,
      'options',(select coalesce(jsonb_agg(jsonb_build_object('id',i::text,'label',v.options->>i) order by n),'[]')
        from unnest(aq.option_order) with ordinality u(i,n)),
      'right',(select coalesce(jsonb_agg(jsonb_build_object('id',i::text,'label',v.right_options->>i) order by n),'[]')
        from unnest(aq.right_order) with ordinality u(i,n)),
      'answer',s.answer,'answer_asset',s.asset_path,'revision',coalesce(s.revision,0),
      'expected',case when can_review then k.answer end,'explanation',case when can_explain then k.explanation end,
      'rubric',case when teacher then k.rubric end,
      'awarded',case when can_score then qs.awarded end,'feedback',case when can_score then g.feedback end
    ) order by aq.position),'[]') from mint.attempt_questions aq
    join mint.question_versions v on v.id=aq.question_version_id join mint.question_answer_keys k on k.question_version_id=v.id
    left join mint.student_answers s on s.attempt_question_id=aq.id left join mint.question_scores qs on qs.attempt_question_id=aq.id
    left join mint.manual_grading g on g.attempt_question_id=aq.id where aq.attempt_id=e.id) else '[]'::jsonb end
  );
end $$;

create or replace function public.mint_attempt_history(p_kind text default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('student'); c mint.classes:=mint.student_class(p.id);
begin
  return coalesce((select jsonb_agg(row order by started_at desc) from (
    select e.started_at,jsonb_build_object('id',e.id,'activity_id',a.id,'title',a.title,'kind',a.kind,
      'status',e.status,'started_at',e.started_at,'deadline_at',e.deadline_at,'submitted_at',e.submitted_at,'late',e.late,
      'subjects',(select jsonb_agg(distinct f.subject) from mint.activity_sources s join mint.file_versions v on v.id=s.file_version_id
        join mint.source_files f on f.id=v.source_file_id where s.activity_id=a.id),
      'topics',(select jsonb_agg(distinct f.topic) from mint.activity_sources s join mint.file_versions v on v.id=s.file_version_id
        join mint.source_files f on f.id=v.source_file_id where s.activity_id=a.id),
      'awaiting_grade',coalesce(r.pending>0,false),
      'result',case when mint.result_visible(a,r) then to_jsonb(r) end) row
    from mint.exam_attempts e join mint.activities a on a.id=e.activity_id left join mint.exam_results r on r.attempt_id=e.id
    where e.student_id=p.id and e.class_id=c.id and (p_kind is null or a.kind=p_kind)
    order by e.started_at desc limit 500
  ) recent),'[]');
end $$;

create or replace function public.mint_maintenance() returns jsonb
language plpgsql security definer set search_path='' as $$
declare finalized int; notices int; results int;
begin
  finalized:=public.mint_finalize_expired();
  insert into mint.notifications(user_id,title,body,link,event_key)
    select m.student_id,case a.kind when 'exam' then 'Bài kiểm tra sắp bắt đầu' else 'Bài tập sắp đến hạn' end,
      a.title,'/student/'||a.kind,'reminder:'||a.id
    from mint.activities a join mint.activity_classes ac on ac.activity_id=a.id
    join mint.class_memberships m on m.class_id=ac.class_id join mint.profiles s on s.id=m.student_id and s.status='active'
    where a.state='published' and ((a.kind='exam' and a.opens_at between now() and now()+interval '24 hours')
      or (a.kind='assignment' and a.closes_at between now() and now()+interval '24 hours' and a.opens_at<=now()))
      and mint.activity_access(a,m.student_id,m.class_id)
      and not exists(select 1 from mint.exam_attempts e join mint.exam_results r on r.attempt_id=e.id and r.completed
        where e.activity_id=a.id and e.student_id=m.student_id)
    on conflict(user_id,event_key) do nothing;
  get diagnostics notices=row_count;
  insert into mint.notifications(user_id,title,body,link,event_key)
    select e.student_id,'Điểm đã được công bố',mint.result_notice_body(a.title,r),'/student/attempt/'||e.id,'result:'||e.id
    from mint.exam_results r join mint.exam_attempts e on e.id=r.attempt_id
    join mint.activities a on a.id=e.activity_id join mint.profiles s on s.id=e.student_id and s.status='active'
    where mint.result_visible(a,r) and mint.student_owns_attempt(e,s.id)
    on conflict(user_id,event_key) do nothing;
  get diagnostics results=row_count;
  return jsonb_build_object('finalized',finalized,'notices',notices+results);
end $$;

-- 202612090002_practice_groups.sql
create table mint.practice_groups (
  id uuid primary key default gen_random_uuid(),
  teacher_id uuid not null references mint.profiles,
  grade smallint not null references mint.grades,
  title text not null check(char_length(title) between 1 and 140),
  unique(id,teacher_id,grade)
);
create index practice_groups_teacher on mint.practice_groups(teacher_id,grade);
alter table mint.practice_groups enable row level security;
revoke all on table mint.practice_groups from public,anon,authenticated;

alter table mint.activities
  add column practice_group_id uuid,
  add constraint activities_practice_group_kind check(practice_group_id is null or kind='practice'),
  add constraint activities_practice_group_scope foreign key(practice_group_id,teacher_id,grade)
    references mint.practice_groups(id,teacher_id,grade);
create index activities_practice_group on mint.activities(practice_group_id) where practice_group_id is not null;

create function mint.owns_practice_group(p_group uuid,p_teacher uuid,p_grade smallint) returns boolean
language sql stable set search_path='' as $$
  select exists(select 1 from mint.practice_groups g where g.id=p_group and g.teacher_id=p_teacher and g.grade=p_grade)
$$;

create function public.mint_practice_groups() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('teacher');
begin
  return coalesce((select jsonb_agg(to_jsonb(g)-'teacher_id' order by g.grade,g.title,g.id)
    from mint.practice_groups g where g.teacher_id=p.id),'[]');
end $$;

create function public.mint_save_practice_group(p_title text,p_grade smallint,p_id uuid default null) returns uuid
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('teacher'); target uuid;
begin
  if coalesce(char_length(trim(p_title)),0) not between 1 and 140 or not exists(select 1 from mint.grades where id=p_grade) then
    raise exception 'Nhập tên nhóm và chọn khối phù hợp.';
  end if;
  if p_id is null then
    insert into mint.practice_groups(teacher_id,grade,title) values(p.id,p_grade,trim(p_title)) returning id into target;
  else
    update mint.practice_groups set title=trim(p_title) where id=p_id and teacher_id=p.id and grade=p_grade returning id into target;
    if target is null then raise exception 'Nhóm bài nằm ngoài phạm vi quản lý.' using errcode='42501'; end if;
  end if;
  perform mint.audit(p.id,'save_practice_group',target);
  return target;
end $$;

create function public.mint_move_practice(p_activity uuid,p_group uuid default null) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('teacher'); a mint.activities;
begin
  select * into a from mint.activities where id=p_activity and teacher_id=p.id and kind='practice' and state<>'archived' for update;
  if a.id is null then raise exception 'Bài tự luyện nằm ngoài phạm vi quản lý.' using errcode='42501'; end if;
  if p_group is not null and not mint.owns_practice_group(p_group,p.id,a.grade) then
    raise exception 'Chọn nhóm bài tự luyện do bạn quản lý và thuộc cùng khối.' using errcode='42501';
  end if;
  if a.practice_group_id is not distinct from p_group then return; end if;
  update mint.activities set practice_group_id=p_group,updated_at=now() where id=a.id;
  perform mint.audit(p.id,'move_practice',a.id,jsonb_build_object('practice_group_id',p_group));
end $$;

revoke all on function mint.owns_practice_group(uuid,uuid,smallint),public.mint_practice_groups(),
  public.mint_save_practice_group(text,smallint,uuid),public.mint_move_practice(uuid,uuid) from public,anon,authenticated;
grant execute on function public.mint_practice_groups(),public.mint_save_practice_group(text,smallint,uuid),
  public.mint_move_practice(uuid,uuid) to authenticated;

create or replace function public.mint_save_activity(p_id uuid,p_config jsonb,p_classes uuid[],p_sources uuid[],p_students uuid[] default '{}') returns uuid
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); a mint.activities; target uuid;
  kind_name text:=p_config->>'kind'; grade_no smallint:=(p_config->>'grade')::smallint;
  items jsonb:=coalesce(p_config->'recipe','[]'); allowed text[];
  part jsonb; recipe_total int:=0; source_count int; chosen int;
  by_file boolean:=coalesce(p_config->>'mode'='exam_by_file',false);
  mode_name text:=case when by_file then 'random' else coalesce(p_config->>'mode','random') end;
  section_kinds text[]; group_id uuid:=nullif(p_config->>'practice_group_id','')::uuid;
begin
  if jsonb_typeof(p_config) is distinct from 'object' or kind_name not in ('practice','exam','assignment')
    or grade_no not between 6 and 9 or coalesce(char_length(trim(p_config->>'title')),0) not between 1 and 140
    or coalesce(cardinality(p_classes),0) not between 1 and 100 or coalesce(cardinality(p_sources),0) not between 1 and 100
    or coalesce(cardinality(p_students),0)>1000 then raise exception 'Thiếu thông tin bài, lớp hoặc nguồn câu hỏi.'; end if;
  if exists(select 1 from unnest(p_classes) x where not exists(
    select 1 from mint.classes c where c.id=x and c.teacher_id=p.id and c.grade=grade_no and c.archived_at is null
  )) then raise exception 'Lớp được chọn phải thuộc đúng khối và do bạn quản lý.'; end if;
  if group_id is not null and (kind_name<>'practice' or not mint.owns_practice_group(group_id,p.id,grade_no)) then
    raise exception 'Chọn nhóm bài tự luyện do bạn quản lý và thuộc cùng khối.' using errcode='42501';
  end if;
  if coalesce(cardinality(p_students),0)>0 and (kind_name<>'assignment' or exists(
    select 1 from unnest(p_students) x where not exists(
      select 1 from mint.class_memberships m join mint.profiles s on s.id=m.student_id and s.status='active'
      where m.student_id=x and m.class_id=any(p_classes)
    )
  )) then raise exception 'Đối tượng giao bài cần là học sinh đang hoạt động trong lớp đã chọn.'; end if;
  if not mint.string_list(coalesce(p_config->'allowed_kinds','[]'),0,10,20) then raise exception 'Dạng câu không hợp lệ.'; end if;
  allowed:=array(select distinct jsonb_array_elements_text(coalesce(p_config->'allowed_kinds','[]')));
  if exists(select 1 from unnest(allowed) x where not mint.kind_supported(x)) then raise exception 'Dạng câu không hợp lệ.'; end if;
  if jsonb_typeof(items) is distinct from 'array' then raise exception 'Cấu trúc đề không hợp lệ.'; end if;
  if by_file and (kind_name is distinct from 'exam' or jsonb_array_length(items)=0 or cardinality(allowed)>0) then
    raise exception 'Đề tổng hợp theo tệp chỉ áp dụng cho bài kiểm tra và cần ít nhất một dòng chọn câu.';
  end if;
  if jsonb_array_length(items)>(case when by_file then 100 else 40 end) then raise exception 'Cấu trúc có quá nhiều nhóm.'; end if;
  for part in select value from jsonb_array_elements(items) loop
    if jsonb_typeof(part) is distinct from 'object' or coalesce(part->>'count','') !~ '^[1-9][0-9]{0,2}$' then
      raise exception 'Từng nhóm cần có số câu nguyên lớn hơn 0.';
    end if;
    if by_file then
      select s.kinds into section_kinds from mint.exam_sections() s where s.section=part->>'section';
      if section_kinds is null or part->>'difficulty' is not null
        or (part->>'kind' is not null and not (part->>'kind'=any(section_kinds)))
        or not exists(select 1 from unnest(p_sources) x where x::text=lower(part->>'file_version_id')) then
        raise exception 'Từng dòng cần có phần, dạng câu phù hợp và phiên bản tệp đã chọn.';
      end if;
    elsif part ? 'section' or part ? 'file_version_id'
      or coalesce(part->>'kind',part->>'difficulty') is null
      or (part->>'kind' is not null and (not mint.kind_supported(part->>'kind') or
          (cardinality(allowed)>0 and not (part->>'kind'=any(allowed)))))
      or (part->>'difficulty' is not null and not mint.difficulty_supported(part->>'difficulty')) then
      raise exception 'Từng nhóm cần có dạng hoặc độ khó hợp lệ và số câu lớn hơn 0.';
    end if;
    recipe_total:=recipe_total+(part->>'count')::int;
  end loop;
  if by_file and exists(select 1 from unnest(p_sources) x where not exists(
    select 1 from jsonb_array_elements(items) part_value where x::text=lower(part_value->>'file_version_id')
  )) then raise exception 'Mỗi tệp được chọn phải xuất hiện trong ít nhất một dòng cấu trúc đề.'; end if;
  if exists(select 1 from jsonb_array_elements(items) with ordinality as x(v,i)
    cross join jsonb_array_elements(items) with ordinality as y(v,i) where x.i<y.i
      and (not by_file or (x.v->>'section'=y.v->>'section'
        and lower(x.v->>'file_version_id')=lower(y.v->>'file_version_id')))
      and (x.v->>'kind' is null or y.v->>'kind' is null or x.v->>'kind'=y.v->>'kind')
      and (x.v->>'difficulty' is null or y.v->>'difficulty' is null or x.v->>'difficulty'=y.v->>'difficulty')
  ) then raise exception 'Các nhóm cấu trúc đang chồng lên nhau. Hãy chọn các nhóm riêng biệt.'; end if;
  chosen:=coalesce((p_config->>'item_count')::int,0);
  if recipe_total>100 or (recipe_total>0 and (
    (not by_file and p_config->>'mode' is distinct from 'random') or chosen not in (0,recipe_total)
  )) then
    raise exception 'Cấu trúc áp dụng cho đề ngẫu nhiên và tổng số câu cần khớp đề.';
  end if;
  if p_id is null then
    target:=gen_random_uuid();
    insert into mint.activities(id,teacher_id,grade,title,kind,mode,opens_at,closes_at,duration_minutes)
      values(target,p.id,grade_no,trim(p_config->>'title'),kind_name,mode_name,
        coalesce((p_config->>'opens_at')::timestamptz,now()),(p_config->>'closes_at')::timestamptz,(p_config->>'duration_minutes')::int);
  else
    select * into a from mint.activities where id=p_id and teacher_id=p.id and state='draft' for update;
    if a.id is null or a.kind<>kind_name or a.grade<>grade_no then
      raise exception 'Chỉ có thể sửa bản nháp cùng loại và khối.' using errcode='42501';
    end if;
    target:=a.id;
  end if;
  update mint.activities set title=trim(p_config->>'title'),mode=mode_name,sectioned=by_file,
    description=coalesce(trim(p_config->>'description'),''),opens_at=coalesce((p_config->>'opens_at')::timestamptz,now()),
    closes_at=(p_config->>'closes_at')::timestamptz,duration_minutes=(p_config->>'duration_minutes')::int,
    attempt_limit=coalesce((p_config->>'attempt_limit')::int,case when kind_name='practice' then 0 else 1 end),
    max_score=coalesce((p_config->>'max_score')::numeric,10),min_items=coalesce((p_config->>'min_items')::int,1),
    max_items=coalesce((p_config->>'max_items')::int,100),item_count=case when recipe_total>0 then recipe_total else chosen end,
    allowed_kinds=allowed,recipe=items,shuffle_questions=coalesce((p_config->>'shuffle_questions')::boolean,false),
    shuffle_options=coalesce((p_config->>'shuffle_options')::boolean,false),partial_credit=coalesce((p_config->>'partial_credit')::boolean,true),
    allow_late=kind_name='assignment' and coalesce((p_config->>'allow_late')::boolean,false),
    allow_question_support=coalesce((p_config->>'allow_question_support')::boolean,kind_name<>'exam'),
    show_questions=coalesce((p_config->>'show_questions')::boolean,kind_name<>'exam'),
    show_answers=coalesce((p_config->>'show_answers')::boolean,false),show_explanations=coalesce((p_config->>'show_explanations')::boolean,false),
    scores_at=(p_config->>'scores_at')::timestamptz,answers_at=(p_config->>'answers_at')::timestamptz,
    completion_score=(p_config->>'completion_score')::numeric,
    practice_group_id=case when p_config ? 'practice_group_id' then group_id else a.practice_group_id end,
    mode_targets=case when coalesce(cardinality(p_students),0)>0 then 'students' else 'classes' end,
    updated_at=now() where id=target;
  delete from mint.activity_classes where activity_id=target;
  delete from mint.activity_sources where activity_id=target;
  delete from mint.assignment_targets where activity_id=target;
  insert into mint.activity_classes select distinct target,x from unnest(p_classes) x;
  insert into mint.activity_sources select target,x,min(n)::int from unnest(p_sources) with ordinality u(x,n)
    where mint.activity_source_allowed(target,x) group by x;
  get diagnostics source_count=row_count;
  if source_count<>(select count(distinct x) from unnest(p_sources) x) then
    raise exception 'Nguồn phải được duyệt, đúng loại đề, đúng khối và mở cho tất cả lớp đã chọn.';
  end if;
  insert into mint.assignment_targets select distinct target,x from unnest(p_students) x;
  perform mint.audit(p.id,'save_activity',target);
  return target;
end $$;

create or replace function public.mint_activities(p_kind text default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles := mint.actor(); c mint.classes;
begin
  if p.role='teacher' then
    return coalesce((select jsonb_agg(to_jsonb(a)||jsonb_build_object(
      'class_ids',(select coalesce(jsonb_agg(x.class_id),'[]') from mint.activity_classes x where x.activity_id=a.id),
      'source_ids',(select coalesce(jsonb_agg(x.file_version_id order by x.ordinal),'[]') from mint.activity_sources x where x.activity_id=a.id),
      'student_ids',(select coalesce(jsonb_agg(x.student_id),'[]') from mint.assignment_targets x where x.activity_id=a.id),
      'eligible',(select count(*) from mint.activity_questions x where x.activity_id=a.id)
    ) order by a.created_at desc) from mint.activities a where a.teacher_id=p.id and (p_kind is null or a.kind=p_kind)),'[]');
  end if;
  if p.role<>'student' then raise exception 'Quyền truy cập không hợp lệ.' using errcode='42501'; end if;
  c:=mint.student_class(p.id);
  return coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'title',a.title,'kind',a.kind,'mode',a.mode,'grade',a.grade,
    'description',a.description,'opens_at',a.opens_at,'closes_at',a.closes_at,'duration_minutes',a.duration_minutes,
    'attempt_limit',a.attempt_limit,'max_score',a.max_score,'min_items',a.min_items,'max_items',a.max_items,
    'item_count',a.item_count,'allow_late',a.allow_late,'practice_group_id',a.practice_group_id,'practice_group_title',g.title,
    'types',case when a.kind='practice' and a.opens_at<=now() then (select coalesce(jsonb_agg(z),'[]') from (
      select v.kind,v.difficulty,count(*)::int as available from mint.activity_questions q join mint.question_versions v on v.id=q.question_version_id
      where q.activity_id=a.id group by v.kind,v.difficulty
    ) z) else '[]'::jsonb end,
    'has_recipe',jsonb_array_length(a.recipe)>0,
    'topics',case when a.kind='practice' and a.opens_at<=now() then (select coalesce(jsonb_agg(distinct f.topic),'[]')
      from mint.activity_sources s join mint.file_versions v on v.id=s.file_version_id join mint.source_files f on f.id=v.source_file_id
      where s.activity_id=a.id) else '[]'::jsonb end
  ) order by a.opens_at desc,a.title) from mint.activities a
    left join mint.practice_groups g on g.id=a.practice_group_id
    where a.state='published' and (p_kind is null or a.kind=p_kind) and mint.activity_access(a,p.id,c.id)),'[]');
end $$;

-- 202612090003_student_priorities.sql
alter table mint.notifications add column is_class_announcement boolean not null default false;

-- The original class announcement function was the only producer without either field.
update mint.notifications set is_class_announcement=true where event_key is null and link is null;

create or replace function public.mint_class_announcement(p_class uuid,p_title text,p_body text) returns void
language plpgsql security definer set search_path = '' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  if not mint.owns_class(p_class,p.id) then raise exception 'Bạn không quản lý lớp này.' using errcode='42501'; end if;
  if coalesce(char_length(trim(p_title)),0) not between 1 and 120 or coalesce(char_length(trim(p_body)),0) not between 1 and 2000 then
    raise exception 'Tiêu đề hoặc nội dung thông báo không hợp lệ.';
  end if;
  insert into mint.notifications(user_id,title,body,is_class_announcement)
    select m.student_id,trim(p_title),trim(p_body),true from mint.class_memberships m
    join mint.profiles s on s.id=m.student_id and s.status='active' where m.class_id=p_class;
  perform mint.audit(p.id,'class_announcement',p_class);
end $$;

create or replace function public.mint_activities(p_kind text default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles := mint.actor(); c mint.classes;
begin
  if p.role='teacher' then
    return coalesce((select jsonb_agg(to_jsonb(a)||jsonb_build_object(
      'class_ids',(select coalesce(jsonb_agg(x.class_id),'[]') from mint.activity_classes x where x.activity_id=a.id),
      'source_ids',(select coalesce(jsonb_agg(x.file_version_id order by x.ordinal),'[]') from mint.activity_sources x where x.activity_id=a.id),
      'student_ids',(select coalesce(jsonb_agg(x.student_id),'[]') from mint.assignment_targets x where x.activity_id=a.id),
      'eligible',(select count(*) from mint.activity_questions x where x.activity_id=a.id)
    ) order by a.created_at desc) from mint.activities a where a.teacher_id=p.id and (p_kind is null or a.kind=p_kind)),'[]');
  end if;
  if p.role<>'student' then raise exception 'Quyền truy cập không hợp lệ.' using errcode='42501'; end if;
  c:=mint.student_class(p.id);
  return coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'title',a.title,'kind',a.kind,'mode',a.mode,'grade',a.grade,
    'description',a.description,'opens_at',a.opens_at,'closes_at',a.closes_at,'duration_minutes',a.duration_minutes,
    'attempt_limit',a.attempt_limit,'max_score',a.max_score,'min_items',a.min_items,'max_items',a.max_items,
    'submitted_count',(select count(*) from mint.exam_attempts e where e.activity_id=a.id
      and e.student_id=p.id and e.class_id=c.id and e.status='submitted'),
    'item_count',a.item_count,'allow_late',a.allow_late,'practice_group_id',a.practice_group_id,'practice_group_title',g.title,
    'types',case when a.kind='practice' and a.opens_at<=now() then (select coalesce(jsonb_agg(z),'[]') from (
      select v.kind,v.difficulty,count(*)::int as available from mint.activity_questions q join mint.question_versions v on v.id=q.question_version_id
      where q.activity_id=a.id group by v.kind,v.difficulty
    ) z) else '[]'::jsonb end,
    'has_recipe',jsonb_array_length(a.recipe)>0,
    'topics',case when a.kind='practice' and a.opens_at<=now() then (select coalesce(jsonb_agg(distinct f.topic),'[]')
      from mint.activity_sources s join mint.file_versions v on v.id=s.file_version_id join mint.source_files f on f.id=v.source_file_id
      where s.activity_id=a.id) else '[]'::jsonb end
  ) order by a.opens_at desc,a.title) from mint.activities a
    left join mint.practice_groups g on g.id=a.practice_group_id
    where a.state='published' and (p_kind is null or a.kind=p_kind) and mint.activity_access(a,p.id,c.id)),'[]');
end $$;

-- 202612090004_permanent_delete.sql
-- Storage objects are removed through the Storage API. Keep permissions for
-- exactly the objects queued by a successful, authorized database operation.
create table mint.purge_objects (
  actor_id uuid not null references mint.profiles on delete cascade,
  bucket text not null,
  path text not null,
  primary key(actor_id,bucket,path)
);
alter table mint.purge_objects enable row level security;

create function public.mint_can_remove_object(p_bucket text,p_path text) returns boolean
language sql stable security definer set search_path='' as $$
  select exists(select 1 from mint.purge_objects o join mint.profiles p on p.id=o.actor_id
    where p.id=auth.uid() and p.status='active' and p.role in ('teacher','super_admin')
      and mint.verified_account_email(p.id)=p.email
      and o.bucket=p_bucket and o.path=p_path)
$$;
create policy mint_purge_read on storage.objects for select to authenticated
  using (public.mint_can_remove_object(bucket_id,name));
create policy mint_purge_remove on storage.objects for delete to authenticated
  using (public.mint_can_remove_object(bucket_id,name));

create function public.mint_purge_pending() returns jsonb
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor();
begin
  delete from mint.purge_objects q where q.actor_id=p.id and not exists(
    select 1 from storage.objects o where (o.bucket_id,o.name)=(q.bucket,q.path));
  return coalesce((select jsonb_agg(jsonb_build_object('bucket',bucket,'path',path))
    from mint.purge_objects where actor_id=p.id),'[]');
end $$;

create function mint.purge_support(p_actor uuid,p_requests uuid[]) returns void
language plpgsql set search_path='' as $$
begin
  insert into mint.purge_objects select p_actor,'mint-support',path
    from mint.support_attachments where request_id=any(p_requests) on conflict do nothing;
  delete from mint.notifications where event_key in (select 'support:'||id from unnest(p_requests) as r(id));
  delete from mint.email_delivery_logs where request_id=any(p_requests);
  delete from mint.email_outbox where request_id=any(p_requests);
  delete from mint.support_attachments where request_id=any(p_requests);
  delete from mint.support_requests where id=any(p_requests);
end $$;

create function mint.purge_attempts(p_actor uuid,p_attempts uuid[]) returns void
language plpgsql set search_path='' as $$
declare question_ids uuid[];
begin
  if cardinality(p_attempts)=0 then return; end if;
  perform id from mint.exam_attempts where id=any(p_attempts) for update;
  select array(select id from mint.attempt_questions where attempt_id=any(p_attempts)) into question_ids;
  insert into mint.purge_objects
    select p_actor,o.bucket_id,o.name from storage.objects o
    where o.bucket_id='mint-answers'
      and split_part(o.name,'/',1) in (select id::text from unnest(p_attempts) a(id))
    on conflict do nothing;
  update mint.support_requests set attempt_question_id=null where attempt_question_id=any(question_ids);
  delete from mint.notifications where link in (select '/student/attempt/'||id from unnest(p_attempts) a(id));
  delete from mint.grade_history where attempt_question_id=any(question_ids);
  delete from mint.manual_grading where attempt_question_id=any(question_ids);
  delete from mint.question_scores where attempt_question_id=any(question_ids);
  delete from mint.student_answers where attempt_question_id=any(question_ids);
  delete from mint.attempt_questions where id=any(question_ids);
  delete from mint.exam_results where attempt_id=any(p_attempts);
  delete from mint.exam_attempts where id=any(p_attempts);
end $$;

create function public.mint_purge(p_kind text,p_id uuid) returns boolean
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor(); versions uuid[]; question_ids uuid[]; room uuid; target mint.profiles;
begin
  if p_kind='teacher' then
    perform mint.actor('super_admin');
    select * into target from mint.profiles where id=p_id and role='teacher' for update;
    if not found then raise exception 'Không tìm thấy tài khoản giáo viên.' using errcode='42501'; end if;
    if exists(select 1 from mint.purge_objects where actor_id=p_id) then
      raise exception 'Giáo viên còn tệp đang chờ dọn trong kho lưu trữ.';
    end if;
    if exists(select 1 from storage.objects where owner_id=p_id::text) then
      raise exception 'Giáo viên còn sở hữu tệp trong kho lưu trữ. Hãy xử lý các tệp đó trước.';
    end if;
    delete from mint.notifications where user_id=p_id;
    update mint.audit_logs set actor_id=null where actor_id=p_id;
    delete from auth.users where id=p_id;
    return true;
  end if;

  perform mint.actor('teacher');
  case p_kind
    when 'activity' then
      perform id from mint.activities where id=p_id and teacher_id=p.id for update;
      if not found then raise exception 'Bạn không có quyền xóa bài này.' using errcode='42501'; end if;
      perform mint.purge_attempts(p.id,array(select id from mint.exam_attempts where activity_id=p_id));
      delete from mint.notifications where event_key in ('activity:'||p_id,'reminder:'||p_id);
      delete from mint.assignment_targets where activity_id=p_id;
      delete from mint.activity_classes where activity_id=p_id;
      delete from mint.activity_questions where activity_id=p_id;
      delete from mint.activity_sources where activity_id=p_id;
      delete from mint.activities where id=p_id;

    when 'file' then
      perform id from mint.source_files where id=p_id and teacher_id=p.id for update;
      if not found then raise exception 'Bạn không có quyền xóa tệp này.' using errcode='42501'; end if;
      select array(select id from mint.file_versions where source_file_id=p_id for update) into versions;
      select array(select id from mint.questions where source_file_id=p_id for update) into question_ids;
      if exists(select 1 from mint.activity_sources where file_version_id=any(versions))
        or exists(select 1 from mint.activity_questions where question_id=any(question_ids))
        or exists(select 1 from mint.attempt_questions where question_id=any(question_ids)) then
        raise exception 'Tệp đang được dùng trong bài hoặc lượt làm. Hãy thay nguồn trong bản nháp, xóa bài liên quan hoặc lưu trữ tệp để giữ kết quả.';
      end if;
      insert into mint.purge_objects
        select p.id,'mint-source',storage_path from mint.file_versions where id=any(versions)
        union all
        select p.id,o.bucket_id,o.name from storage.objects o where o.bucket_id='mint-assets'
          and split_part(o.name,'/',1) in (select id::text from unnest(versions) v(id))
        on conflict do nothing;
      delete from mint.question_answer_keys where question_version_id in
        (select id from mint.question_versions where question_id=any(question_ids));
      delete from mint.question_versions where question_id=any(question_ids);
      delete from mint.questions where id=any(question_ids);
      delete from mint.question_import_items where file_version_id=any(versions);
      delete from mint.file_versions where id=any(versions);
      delete from mint.file_access_scopes where source_file_id=p_id;
      delete from mint.source_files where id=p_id;

    when 'class' then
      perform id from mint.classes where id=p_id and teacher_id=p.id for update;
      if not found then raise exception 'Bạn không có quyền xóa lớp này.' using errcode='42501'; end if;
      perform mint.purge_support(p.id,array(select id from mint.support_requests where class_id=p_id));
      perform mint.purge_attempts(p.id,array(select id from mint.exam_attempts where class_id=p_id));
      delete from mint.assignment_targets t using mint.activity_classes a, mint.class_memberships m
        where a.class_id=p_id and a.activity_id=t.activity_id and m.class_id=p_id and m.student_id=t.student_id;
      delete from mint.activity_classes where class_id=p_id;
      delete from mint.file_access_scopes where class_id=p_id;
      delete from mint.enrollment_requests where class_id=p_id;
      update mint.profiles p0 set status='pending',updated_at=now()
        from mint.class_memberships m where m.class_id=p_id and m.student_id=p0.id and p0.status='active';
      delete from mint.class_memberships where class_id=p_id;
      delete from mint.class_invites where class_id=p_id;
      delete from mint.classes where id=p_id;

    when 'student' then
      select * into target from mint.profiles where id=p_id and role='student' for update;
      if not found then raise exception 'Không tìm thấy tài khoản học sinh.' using errcode='42501'; end if;
      select class_id into room from mint.class_memberships where student_id=p_id for update;
      if room is null then
        select r.class_id into room from mint.enrollment_requests r where r.student_id=p_id and r.status='pending' for update;
      end if;
      if not exists(select 1 from mint.classes where id=room and teacher_id=p.id)
        or exists(select 1 from mint.exam_attempts e join mint.activities a on a.id=e.activity_id
          where e.student_id=p_id and a.teacher_id<>p.id)
        or exists(select 1 from mint.support_requests where student_id=p_id and teacher_id<>p.id)
        or exists(select 1 from mint.assignment_targets t join mint.activities a on a.id=t.activity_id
          where t.student_id=p_id and a.teacher_id<>p.id)
        or exists(select 1 from mint.enrollment_requests r join mint.classes c on c.id=r.class_id
          where r.student_id=p_id and c.teacher_id<>p.id) then
        raise exception 'Chỉ có thể xóa học sinh thuộc lớp của bạn và không có dữ liệu thuộc giáo viên khác.' using errcode='42501';
      end if;
      update mint.profiles set status='locked' where id=p_id;
      perform mint.purge_support(p.id,array(select id from mint.support_requests where student_id=p_id));
      perform mint.purge_attempts(p.id,array(select id from mint.exam_attempts where student_id=p_id));
      insert into mint.purge_objects
        select p.id,bucket_id,name from storage.objects where owner_id=p_id::text
          and bucket_id in ('mint-answers','mint-support')
        on conflict do nothing;
      if exists(select 1 from storage.objects where owner_id=p_id::text) then
        if exists(select 1 from storage.objects where owner_id=p_id::text and bucket_id not in ('mint-answers','mint-support')) then
          raise exception 'Tài khoản còn sở hữu tệp ở kho khác. Hãy liên hệ quản trị viên.';
        end if;
        return false;
      end if;
      delete from mint.assignment_targets where student_id=p_id;
      delete from mint.enrollment_limits where student_id=p_id;
      delete from mint.enrollment_requests where student_id=p_id;
      delete from mint.class_memberships where student_id=p_id;
      delete from mint.notifications where user_id=p_id;
      update mint.audit_logs set actor_id=null where actor_id=p_id;
      delete from auth.users where id=p_id;
    else
      raise exception 'Loại dữ liệu cần xóa không hợp lệ.';
  end case;
  return true;
exception when foreign_key_violation then
  raise exception 'Mục này còn dữ liệu liên kết. Hãy chuyển hoặc xử lý dữ liệu liên quan trước khi xóa.';
end $$;

revoke all on function public.mint_can_remove_object(text,text),public.mint_purge_pending(),public.mint_purge(text,uuid) from public,anon;
grant execute on function public.mint_can_remove_object(text,text),public.mint_purge_pending(),public.mint_purge(text,uuid) to authenticated;

-- 202612100001_delete_practice_groups.sql
-- Preserve the teacher and grade when removing a group's activity links.
alter table mint.activities
  drop constraint activities_practice_group_scope,
  add constraint activities_practice_group_scope foreign key(practice_group_id,teacher_id,grade)
    references mint.practice_groups(id,teacher_id,grade) on delete set null (practice_group_id);

create function public.mint_delete_practice_group(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('teacher');
begin
  delete from mint.practice_groups where id=p_id and teacher_id=p.id;
  if not found then raise exception 'Nhóm bài không tồn tại hoặc nằm ngoài phạm vi quản lý.' using errcode='42501'; end if;
  perform mint.audit(p.id,'delete_practice_group',p_id);
end $$;

revoke all on function public.mint_delete_practice_group(uuid) from public,anon,authenticated;
grant execute on function public.mint_delete_practice_group(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
