create table mint.source_files (
  id uuid primary key default gen_random_uuid(),
  teacher_id uuid not null references mint.profiles,
  grade smallint not null references mint.grades,
  subject text not null check (subject in ('physics','chemistry','biology','science')),
  topic text not null check (char_length(topic) between 1 and 100),
  title text not null check (char_length(title) between 1 and 140),
  purpose text not null check (purpose in ('practice','exam','assignment','bank')),
  difficulty text not null check (difficulty in ('recognition','understanding','application','advanced')),
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index source_files_teacher on mint.source_files(teacher_id,grade,created_at desc);
create table mint.file_access_scopes (
  source_file_id uuid not null references mint.source_files,
  class_id uuid not null references mint.classes,
  primary key(source_file_id,class_id)
);
create table mint.file_versions (
  id uuid primary key default gen_random_uuid(),
  source_file_id uuid not null references mint.source_files,
  version int not null check(version>0),
  original_name text not null check(char_length(original_name) between 1 and 255),
  format text not null check(format in ('docx','pdf','xlsx','csv','txt','json')),
  size_bytes int not null check(size_bytes between 1 and 10485760),
  storage_path text not null unique,
  status text not null default 'uploading' check(status in ('uploading','review','approved','failed')),
  warnings jsonb not null default '[]',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(source_file_id,version),
  unique(id,source_file_id)
);
create table mint.question_import_items (
  id uuid primary key default gen_random_uuid(),
  file_version_id uuid not null references mint.file_versions,
  ordinal int not null check(ordinal between 1 and 100000),
  source_label text not null,
  draft jsonb not null,
  reviewed_at timestamptz,
  disposition text check(disposition in ('approved','skipped')),
  created_at timestamptz not null default now(),
  unique(file_version_id,ordinal)
);
create table mint.questions (
  id uuid primary key default gen_random_uuid(),
  source_file_id uuid not null references mint.source_files,
  file_version_id uuid not null,
  import_item_id uuid not null unique references mint.question_import_items,
  ordinal int not null,
  current_version int not null default 1,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key(file_version_id,source_file_id) references mint.file_versions(id,source_file_id)
);
create index questions_version_idx on mint.questions(file_version_id,ordinal);
create table mint.question_versions (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references mint.questions,
  revision int not null check(revision>0),
  prompt text not null,
  kind text not null check(kind in ('single','multi','boolean','statements','number','text','blank','match','essay','essay_image')),
  difficulty text not null check(difficulty in ('recognition','understanding','application','advanced')),
  points numeric(8,2) not null check(points between 0.01 and 1000),
  options jsonb not null default '[]',
  right_options jsonb not null default '[]',
  assets text[] not null default '{}',
  unit text not null default '',
  created_at timestamptz not null default now(),
  unique(question_id,revision)
);
create table mint.question_answer_keys (
  question_version_id uuid primary key references mint.question_versions,
  answer jsonb,
  tolerance numeric not null default 0 check(tolerance between 0 and 1000000000),
  explanation text not null default '',
  rubric text not null default ''
);

do $$
declare t text;
begin
  foreach t in array array['source_files','file_access_scopes','file_versions','question_import_items',
    'questions','question_versions','question_answer_keys']
  loop execute format('alter table mint.%I enable row level security',t); end loop;
end $$;

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values
  ('mint-source','mint-source',false,10485760,array['application/octet-stream']),
  ('mint-assets','mint-assets',false,2097152,array['image/png','image/jpeg']),
  ('mint-answers','mint-answers',false,2097152,array['image/png','image/jpeg']),
  ('mint-support','mint-support',false,2097152,array['image/png','image/jpeg']);

-- Storage calls this function without exposing the business tables.
create function public.mint_storage_file(p_bucket text,p_name text,p_write boolean) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(
    select 1 from mint.file_versions v join mint.source_files f on f.id=v.source_file_id
      join mint.profiles p on p.id=f.teacher_id and p.id=auth.uid()
    where p.role='teacher' and p.status='active' and mint.google_email(p.id)=p.email
      and (
        (p_bucket='mint-source' and v.storage_path=p_name and (not p_write or (v.status='uploading' and f.archived_at is null)))
        or
        (p_bucket='mint-assets' and split_part(p_name,'/',1)=v.id::text
          and p_name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}[.](png|jpg)$'
          and (not p_write or (v.status in ('uploading','review','approved') and f.archived_at is null)))
      )
  )
$$;
revoke all on function public.mint_storage_file(text,text,boolean) from public,anon,authenticated;
grant execute on function public.mint_storage_file(text,text,boolean) to authenticated;
create policy mint_teacher_read_source on storage.objects for select to authenticated
using (bucket_id in ('mint-source','mint-assets') and public.mint_storage_file(bucket_id,name,false));
create policy mint_teacher_upload_source on storage.objects for insert to authenticated
with check (bucket_id in ('mint-source','mint-assets') and public.mint_storage_file(bucket_id,name,true));

create function public.mint_register_file(
  p_name text,p_title text,p_grade smallint,p_subject text,p_topic text,p_purpose text,
  p_difficulty text,p_size int,p_classes uuid[],p_replace uuid default null
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); f mint.source_files; vid uuid:=gen_random_uuid();
  extension text; version_no int; path text;
begin
  if coalesce(char_length(trim(p_name)),0) not between 1 and 255 or p_name ~ '[[:cntrl:]]'
    or position('/' in p_name)>0 or position(chr(92) in p_name)>0
    or p_size is null or p_size not between 1 and 10485760 then raise exception 'Tên hoặc dung lượng tệp không hợp lệ.'; end if;
  extension:=lower(regexp_replace(p_name,'^.*[.]',''));
  if extension not in ('docx','pdf','xlsx','csv','txt','json') then raise exception 'Định dạng tệp chưa được hỗ trợ.'; end if;
  if p_replace is null then
    if coalesce(cardinality(p_classes),0) not between 1 and 100 or exists(
      select 1 from unnest(p_classes) x
      where not exists(select 1 from mint.classes c where c.id=x and c.teacher_id=p.id and c.grade=p_grade and c.archived_at is null)
    ) then raise exception 'Chọn ít nhất một lớp đang hoạt động thuộc đúng khối.'; end if;
    insert into mint.source_files(teacher_id,grade,subject,topic,title,purpose,difficulty)
      values(p.id,p_grade,p_subject,trim(p_topic),trim(p_title),p_purpose,p_difficulty) returning * into f;
    insert into mint.file_access_scopes select f.id,x from (select distinct unnest(p_classes) as x) scopes;
  else
    select * into f from mint.source_files where id=p_replace and teacher_id=p.id and archived_at is null for update;
    if f.id is null then raise exception 'Bạn không có quyền thay thế tệp này.' using errcode='42501'; end if;
  end if;
  select coalesce(max(version),0)+1 into version_no from mint.file_versions where source_file_id=f.id;
  path:=p.id::text||'/'||vid::text||'.'||extension;
  insert into mint.file_versions(id,source_file_id,version,original_name,format,size_bytes,storage_path)
    values(vid,f.id,version_no,trim(p_name),extension,p_size,path);
  perform mint.audit(p.id,'register_file',f.id,jsonb_build_object('version_id',vid));
  return jsonb_build_object('id',vid,'source_id',f.id,'path',path,'version',version_no);
end $$;

create function mint.normal_text(value text) returns text
language sql immutable set search_path='' as $$
  select normalize(lower(trim(regexp_replace(value,'[[:space:]]+',' ','g'))),NFC)
$$;

create function public.mint_stage_file(p_version uuid,p_items jsonb,p_warnings jsonb default '[]') returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); v mint.file_versions; f mint.source_files;
  already_count int; object_size text; item jsonb; issues jsonb;
begin
  select v0.* into v from mint.file_versions v0 join mint.source_files f0 on f0.id=v0.source_file_id
    where v0.id=p_version and f0.teacher_id=p.id and f0.archived_at is null for update of v0;
  if v.id is null then raise exception 'Tệp nằm ngoài phạm vi truy cập.' using errcode='42501'; end if;
  if v.status in ('review','approved','failed') then
    return;
  end if;
  select * into f from mint.source_files where id=v.source_file_id;
  select metadata->>'size' into object_size from storage.objects where bucket_id='mint-source' and name=v.storage_path;
  if object_size is distinct from v.size_bytes::text then raise exception 'Tệp nguồn chưa được tải đầy đủ.'; end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_typeof(p_warnings) is distinct from 'array'
    or pg_column_size(p_items)>3500000 or pg_column_size(p_warnings)>35000 then raise exception 'Bản trích xuất không hợp lệ.'; end if;
  already_count:=jsonb_array_length(p_items);
  if already_count>500 then raise exception 'Mỗi tệp được nhập tối đa 500 câu. Hãy chia thành nhiều tệp.'; end if;
  for item in select value from jsonb_array_elements(p_items) loop
    if jsonb_typeof(item) is distinct from 'object' or coalesce(length(item->>'source'),0) not between 1 and 220
      or coalesce(item->>'ordinal','') !~ '^[1-9][0-9]{0,4}$'
      or jsonb_typeof(item->'data') is distinct from 'object' then raise exception 'Mục trích xuất không hợp lệ.'; end if;
    issues:=case when jsonb_typeof(item->'data'->'issues')='array' then item->'data'->'issues' else '[]'::jsonb end;
    if coalesce(trim(item->'data'->>'prompt'),'')<>'' and exists(
      select 1 from mint.questions q join mint.source_files old on old.id=q.source_file_id and old.teacher_id=p.id and old.grade=f.grade
      join mint.question_versions rev on rev.question_id=q.id and rev.revision=q.current_version
      where q.archived_at is null and mint.normal_text(rev.prompt)=mint.normal_text(item->'data'->>'prompt')
    ) then issues:=issues||jsonb_build_array('Nội dung trùng với một câu đã có trong ngân hàng của khối.'); end if;
    insert into mint.question_import_items(file_version_id,ordinal,source_label,draft)
      values(v.id,(item->>'ordinal')::int,item->>'source',item->'data'||jsonb_build_object('issues',issues));
  end loop;
  update mint.file_versions set status=case when already_count=0 then 'failed' else 'review' end,
    warnings=p_warnings,updated_at=now() where id=v.id;
end $$;

create function public.mint_files() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  return coalesce((select jsonb_agg((to_jsonb(f)-'teacher_id')||jsonb_build_object(
    'classes',(select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name) order by c.name),'[]')
      from mint.file_access_scopes s join mint.classes c on c.id=s.class_id where s.source_file_id=f.id),
    'versions',(select coalesce(jsonb_agg(to_jsonb(v)||jsonb_build_object(
        'detected',(select count(*) from mint.question_import_items i where i.file_version_id=v.id),
        'approved',(select count(*) from mint.questions q where q.file_version_id=v.id and q.archived_at is null),
        'needs_review',(select count(*) from mint.question_import_items i where i.file_version_id=v.id and i.disposition is null)) order by v.version desc),'[]')
      from mint.file_versions v where v.source_file_id=f.id)) order by f.created_at desc)
    from mint.source_files f where f.teacher_id=p.id),'[]');
end $$;

create function public.mint_review_file(p_version uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); v mint.file_versions; f mint.source_files;
begin
  select v0.* into v from mint.file_versions v0 join mint.source_files f0 on f0.id=v0.source_file_id where v0.id=p_version and f0.teacher_id=p.id;
  if v.id is null then raise exception 'Tệp nằm ngoài phạm vi truy cập.' using errcode='42501'; end if;
  select * into f from mint.source_files where id=v.source_file_id;
  return jsonb_build_object('file',to_jsonb(v),'source',to_jsonb(f)-'teacher_id',
    'items',(select coalesce(jsonb_agg(to_jsonb(i) order by i.ordinal),'[]') from mint.question_import_items i where i.file_version_id=v.id));
end $$;

create function mint.string_list(v jsonb,min_items int,max_items int,max_length int) returns boolean
language plpgsql immutable set search_path='' as $$
begin
  if jsonb_typeof(v) is distinct from 'array' then return false; end if;
  return jsonb_array_length(v) between min_items and max_items and not exists(
    select 1 from jsonb_array_elements(v) x where jsonb_typeof(x)<>'string' or char_length(trim(x#>>'{}')) not between 1 and max_length);
end $$;

create function mint.decimal(p_value text) returns numeric
language sql immutable set search_path='' as $$
  select case when trim(p_value) ~ '^[+-]?([0-9]{1,18}([.,][0-9]{1,12})?|[.,][0-9]{1,12})$'
    then replace(trim(p_value),',','.')::numeric end
$$;

create function mint.write_question_version(p_question uuid,p_revision int,p_file_version uuid,d jsonb) returns uuid
language plpgsql set search_path='' as $$
declare k text:=d->>'kind'; pr text:=trim(d->>'prompt'); a jsonb:=d->'answer';
  opts jsonb:=coalesce(d->'options','[]'); rights jsonb:=coalesce(d->'right','[]');
  pts numeric:=mint.decimal(d->>'points'); tol numeric:=coalesce(mint.decimal(d->>'tolerance'),0);
  dist text:=d->>'difficulty'; u text:=coalesce(trim(d->>'unit'),''); asset_list jsonb:=coalesce(d->'assets','[]');
  v uuid; n int; e text; check_answer boolean:=false;
begin
  if coalesce(length(pr),0) not between 1 and 10000 or dist is null
    or dist not in ('recognition','understanding','application','advanced')
    or pts is null or pts not between 0.01 and 1000 or tol not between 0 and 1000000000
    or (nullif(d->>'tolerance','') is not null and mint.decimal(d->>'tolerance') is null)
    or length(u)>30 or length(coalesce(d->>'explanation',''))>10000 or length(coalesce(d->>'rubric',''))>4000 then
    raise exception 'Nội dung, độ khó, điểm, đơn vị hoặc sai số chưa hợp lệ.';
  end if;
  if not mint.string_list(opts,0,16,3000) or not mint.string_list(rights,0,16,3000) or not mint.string_list(asset_list,0,4,100) then
    raise exception 'Phương án hoặc hình minh họa không đúng định dạng.';
  end if;
  for e in select value from jsonb_array_elements_text(asset_list) loop
    if split_part(e,'/',1)<>p_file_version::text or not exists(select 1 from storage.objects where bucket_id='mint-assets' and name=e) then
      raise exception 'Hình minh họa không thuộc phiên bản nguồn.';
    end if;
  end loop;
  n:=jsonb_array_length(opts);
  case k
    when 'single' then
      check_answer:=n=4 and jsonb_typeof(a)='string' and exists(select 1 from generate_series(0,n-1) i where a#>>'{}'=i::text);
    when 'multi' then
      if mint.string_list(a,1,n,2) then
        check_answer:=(select count(distinct x)=jsonb_array_length(a) and bool_and(exists(select 1 from generate_series(0,n-1) i where i::text=x))
          from jsonb_array_elements_text(a) x) and n>=2;
      end if;
    when 'boolean' then
      check_answer:=jsonb_typeof(a)='string' and a#>>'{}' in ('true','false');
    when 'statements' then
      if n>=2 and mint.string_list(a,n,n,5) then
        check_answer:=not exists(select 1 from jsonb_array_elements_text(a) x where x not in ('true','false'));
      end if;
    when 'number' then
      check_answer:=jsonb_typeof(a)='string' and mint.decimal(a#>>'{}') is not null;
    when 'text','blank' then
      check_answer:=mint.string_list(a,1,20,1000);
    when 'match' then
      if n>=2 and jsonb_array_length(rights)=n and mint.string_list(a,n,n,2) then
        check_answer:=(select count(distinct x)=n and bool_and(exists(select 1 from generate_series(0,n-1) i where i::text=x))
          from jsonb_array_elements_text(a) x);
      end if;
    when 'essay','essay_image' then check_answer:=true; a:=null;
    else check_answer:=false;
  end case;
  if not coalesce(check_answer,false) then raise exception 'Cần xác nhận đáp án hợp lệ và đủ phương án cho dạng câu hỏi đã chọn.'; end if;
  if k in ('single','multi','statements','match') and exists(
    select 1 from jsonb_array_elements_text(opts) x group by mint.normal_text(x) having count(*)>1
  ) then raise exception 'Các phương án hoặc mệnh đề cần có nội dung khác nhau.'; end if;
  if k='match' and exists(select 1 from jsonb_array_elements_text(rights) x group by mint.normal_text(x) having count(*)>1) then
    raise exception 'Các mục ở cột ghép cần có nội dung khác nhau.';
  end if;
  -- Keep only display data appropriate to the reviewed question type.
  if k not in ('single','multi','statements','match') then opts:='[]'; end if;
  if k<>'match' then rights:='[]'; end if;
  if k<>'number' then u:=''; tol:=0; end if;
  insert into mint.question_versions(question_id,revision,prompt,kind,difficulty,points,options,right_options,assets,unit)
    values(p_question,p_revision,pr,k,dist,pts,opts,rights,array(select jsonb_array_elements_text(asset_list)),u) returning id into v;
  insert into mint.question_answer_keys values(v,a,tol,coalesce(d->>'explanation',''),coalesce(d->>'rubric',''));
  return v;
end $$;

create function public.mint_confirm_file(p_version uuid,p_review jsonb) returns int
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); v mint.file_versions; item jsonb;
  i mint.question_import_items; q uuid; processed int:=0; imported int:=0;
begin
  select v0.* into v from mint.file_versions v0 join mint.source_files f0 on f0.id=v0.source_file_id
    where v0.id=p_version and f0.teacher_id=p.id and f0.archived_at is null for update of v0;
  if v.id is null then raise exception 'Tệp nằm ngoài phạm vi truy cập.' using errcode='42501'; end if;
  if v.status='approved' then return (select count(*)::int from mint.questions where file_version_id=v.id); end if;
  if v.status<>'review' or jsonb_typeof(p_review) is distinct from 'array' or pg_column_size(p_review)>3500000 then
    raise exception 'Tệp chưa sẵn sàng duyệt.';
  end if;
  if jsonb_array_length(p_review)<>(select count(*) from mint.question_import_items where file_version_id=v.id) then
    raise exception 'Cần quyết định duyệt hoặc bỏ qua cho mọi mục.';
  end if;
  for item in select value from jsonb_array_elements(p_review) loop
    select * into i from mint.question_import_items where id=(item->>'id')::uuid and file_version_id=v.id and reviewed_at is null;
    if i.id is null or jsonb_typeof(item->'include') is distinct from 'boolean' then raise exception 'Mục duyệt không hợp lệ hoặc bị lặp.'; end if;
    if (item->>'include')::boolean then
      insert into mint.questions(source_file_id,file_version_id,import_item_id,ordinal)
        values(v.source_file_id,v.id,i.id,i.ordinal) returning id into q;
      begin
        perform mint.write_question_version(q,1,v.id,item->'data');
      exception when raise_exception then
        raise exception '% — %',i.source_label,sqlerrm;
      end;
      imported:=imported+1;
    end if;
    update mint.question_import_items set reviewed_at=now(),disposition=case when q is null then 'skipped' else 'approved' end
      where id=i.id;
    q:=null;
    processed:=processed+1;
  end loop;
  if imported=0 then raise exception 'Cần giữ lại ít nhất một câu hỏi hợp lệ.'; end if;
  update mint.file_versions set status='approved',updated_at=now() where id=v.id;
  perform mint.audit(p.id,'confirm_file',v.id,jsonb_build_object('approved',imported,'skipped',processed-imported));
  return imported;
end $$;

create function public.mint_questions(p_file_version uuid default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  return coalesce((select jsonb_agg(row) from (
    select to_jsonb(v)||jsonb_build_object('id',q.id,'version_id',v.id,'file_version_id',q.file_version_id,'source_id',f.id,
      'source_title',f.title,'source_archived',f.archived_at is not null,'grade',f.grade,'subject',f.subject,'topic',f.topic,
      'ordinal',q.ordinal,'source_label',i.source_label,'answer',k.answer,'right',v.right_options,
      'explanation',k.explanation,'rubric',k.rubric,'tolerance',k.tolerance,'archived_at',q.archived_at) row
    from mint.questions q join mint.source_files f on f.id=q.source_file_id and f.teacher_id=p.id
    join mint.question_import_items i on i.id=q.import_item_id
    join mint.question_versions v on v.question_id=q.id and v.revision=q.current_version
    join mint.question_answer_keys k on k.question_version_id=v.id
    where (p_file_version is null or q.file_version_id=p_file_version)
    order by f.created_at desc,q.file_version_id,q.ordinal limit 2000
  ) pages),'[]');
end $$;

create function public.mint_edit_question(p_id uuid,p_expected int,p_data jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher'); q mint.questions; v uuid;
begin
  select q0.* into q from mint.questions q0 join mint.source_files f on f.id=q0.source_file_id
    where q0.id=p_id and q0.archived_at is null and f.teacher_id=p.id and f.archived_at is null for update of q0;
  if q.id is null then raise exception 'Câu hỏi nằm ngoài phạm vi truy cập.' using errcode='42501'; end if;
  if q.current_version is distinct from p_expected then raise exception 'Câu hỏi vừa được cập nhật. Hãy tải lại.'; end if;
  v:=mint.write_question_version(q.id,q.current_version+1,q.file_version_id,p_data);
  update mint.questions set current_version=current_version+1,updated_at=now() where id=q.id;
  perform mint.audit(p.id,'edit_question',q.id,jsonb_build_object('version_id',v));
  return v;
end $$;

create function public.mint_archive_file(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  update mint.source_files set archived_at=now(),updated_at=now() where id=p_id and teacher_id=p.id and archived_at is null;
  if not found then raise exception 'Tệp nằm ngoài phạm vi truy cập hoặc đã được lưu trữ.' using errcode='42501'; end if;
  perform mint.audit(p.id,'archive_file',p_id);
end $$;

create function public.mint_archive_question(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare p mint.profiles := mint.actor('teacher');
begin
  update mint.questions q set archived_at=now(),updated_at=now() from mint.source_files f
    where q.id=p_id and q.source_file_id=f.id and f.teacher_id=p.id and q.archived_at is null;
  if not found then raise exception 'Câu hỏi nằm ngoài phạm vi truy cập hoặc đã được lưu trữ.' using errcode='42501'; end if;
  perform mint.audit(p.id,'archive_question',p_id);
end $$;

revoke all on function public.mint_register_file(text,text,smallint,text,text,text,text,int,uuid[],uuid),
  public.mint_stage_file(uuid,jsonb,jsonb),public.mint_files(),public.mint_review_file(uuid),public.mint_confirm_file(uuid,jsonb),
  public.mint_questions(uuid),public.mint_edit_question(uuid,int,jsonb),public.mint_archive_file(uuid),public.mint_archive_question(uuid)
  from public,anon,authenticated;
grant execute on function public.mint_register_file(text,text,smallint,text,text,text,text,int,uuid[],uuid),
  public.mint_stage_file(uuid,jsonb,jsonb),public.mint_files(),public.mint_review_file(uuid),public.mint_confirm_file(uuid,jsonb),
  public.mint_questions(uuid),public.mint_edit_question(uuid,int,jsonb),public.mint_archive_file(uuid),public.mint_archive_question(uuid)
  to authenticated;
