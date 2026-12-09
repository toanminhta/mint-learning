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
