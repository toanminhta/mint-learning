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
