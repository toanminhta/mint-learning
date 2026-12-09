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
