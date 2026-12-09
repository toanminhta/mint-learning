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
