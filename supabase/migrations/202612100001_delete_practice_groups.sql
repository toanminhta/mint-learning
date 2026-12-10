-- Preserve the teacher and grade when removing a group's activity links.
alter table mint.activities
  drop constraint activities_practice_group_scope,
  add constraint activities_practice_group_scope foreign key(practice_group_id,teacher_id,grade)
    references mint.practice_groups(id,teacher_id,grade) on delete set null (practice_group_id);

create function public.mint_delete_practice_group(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles:=mint.actor('teacher');
begin
  delete from mint.practice_groups where id=p_id and teacher_id=p.id;
  if not found then raise exception 'Nhóm bài không tồn tại hoặc nằm ngoài phạm vi quản lý.' using errcode='42501'; end if;
  perform mint.audit(p.id,'delete_practice_group',p_id);
end $$;

revoke all on function public.mint_delete_practice_group(uuid) from public,anon,authenticated;
grant execute on function public.mint_delete_practice_group(uuid) to authenticated;
