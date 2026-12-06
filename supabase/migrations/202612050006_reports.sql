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
