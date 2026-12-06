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
