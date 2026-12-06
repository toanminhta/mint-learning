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
