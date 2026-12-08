create or replace function mint.activity_source_allowed(p_activity uuid,p_version uuid) returns boolean
language sql stable set search_path='' as $$
  select exists(
    select 1 from mint.activities a join mint.file_versions v on v.id=p_version
    join mint.source_files f on f.id=v.source_file_id and f.teacher_id=a.teacher_id and f.grade=a.grade
    where a.id=p_activity and v.status='approved' and f.archived_at is null
      and (
        f.purpose=a.kind
        or (a.kind in ('practice','assignment') and f.purpose='bank')
        or (a.kind='exam' and a.sectioned)
      )
      and not exists(
        select 1 from mint.activity_classes c where c.activity_id=a.id
          and not exists(select 1 from mint.file_access_scopes s where s.source_file_id=f.id and s.class_id=c.class_id)
      )
  )
$$;
