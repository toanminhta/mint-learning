alter table mint.notifications add column is_class_announcement boolean not null default false;

-- The original class announcement function was the only producer without either field.
update mint.notifications set is_class_announcement=true where event_key is null and link is null;

create or replace function public.mint_class_announcement(p_class uuid,p_title text,p_body text) returns void
language plpgsql security definer set search_path = '' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  if not mint.owns_class(p_class,p.id) then raise exception 'Bạn không quản lý lớp này.' using errcode='42501'; end if;
  if coalesce(char_length(trim(p_title)),0) not between 1 and 120 or coalesce(char_length(trim(p_body)),0) not between 1 and 2000 then
    raise exception 'Tiêu đề hoặc nội dung thông báo không hợp lệ.';
  end if;
  insert into mint.notifications(user_id,title,body,is_class_announcement)
    select m.student_id,trim(p_title),trim(p_body),true from mint.class_memberships m
    join mint.profiles s on s.id=m.student_id and s.status='active' where m.class_id=p_class;
  perform mint.audit(p.id,'class_announcement',p_class);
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
    'submitted_count',(select count(*) from mint.exam_attempts e where e.activity_id=a.id
      and e.student_id=p.id and e.class_id=c.id and e.status='submitted'),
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
