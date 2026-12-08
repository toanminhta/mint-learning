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
