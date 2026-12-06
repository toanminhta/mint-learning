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
