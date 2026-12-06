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
