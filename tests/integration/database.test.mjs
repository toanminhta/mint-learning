import test from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { localPostgres } from './local-postgres.mjs';

test('SQL Editor bootstrap installs a private database and protects an existing install', async (t) => {
  const db = await localPostgres({ bootstrap: true });
  t.after(() => db.close());
  const tables = await db.query("select rowsecurity from pg_tables where schemaname='mint'");
  assert.ok(tables.rows.length > 0 && tables.rows.every((table) => table.rowsecurity));
  const privacy = await db.query(`select
    has_schema_privilege('authenticated', 'mint', 'usage') as direct_access,
    has_function_privilege('anon', 'public.mint_session()', 'execute') as anonymous_login,
    has_function_privilege('authenticated', 'public.mint_session()', 'execute') as authenticated_login`);
  assert.deepEqual(privacy.rows[0], { direct_access: false, anonymous_login: false, authenticated_login: true });
  const buckets = await db.query("select id, public from storage.buckets where id like 'mint-%' order by id");
  assert.deepEqual(buckets.rows, ['mint-answers', 'mint-assets', 'mint-source', 'mint-support'].map((id) => ({ id, public: false })));

  const sql = await readFile(new URL('../../supabase/bootstrap.sql', import.meta.url), 'utf8');
  await assert.rejects(db.exec(sql), /Schema mint đã tồn tại/);
  await db.exec('rollback');
  assert.deepEqual((await db.query('select id from mint.grades order by id')).rows.map(({ id }) => id), [6, 7, 8, 9]);
});

test('MinT Learning database, classroom scope and email outbox', async (t) => {
  const db = await localPostgres();
  t.after(() => db.close());
  const ids = Object.fromEntries(['teacher','teacher2','student','sameGrade','otherGrade','pending','unverified'].map((name) => [name,randomUUID()]));
  const alumni = new Map();
  for (const [index, [name, id]] of Object.entries(ids).entries()) {
    const email = 'mint-fixture-' + (name.startsWith('teacher') ? 'teacher' : 'student') + '-' + index + '@gmail.com';
    alumni.set(id,email);
    await db.query('insert into auth.users values($1,$2,now())',[id,email]);
    const provider = name === 'teacher' ? 'email' : 'google';
    await db.query('insert into auth.identities values($1,$2,$3)',[id,provider,{ email, email_verified: name !== 'unverified' }]);
  }
  for (const teacher of [ids.teacher, ids.teacher2]) await db.query(
    "insert into mint.profiles(id,email,full_name,role,status) values($1,$2,'Giáo viên kiểm thử','teacher','active')",[teacher,alumni.get(teacher)]);

  async function as(role,id,sql,params=[]) {
    await db.exec('set role '+role);
    try {
      await db.query("select set_config('request.jwt.claim.sub',$1,false)",[id ?? '']);
      return await db.query(sql,params);
    } finally {
      await db.exec('reset role');
    }
  }
  async function call(id,expression,params=[],role='authenticated') {
    const result=await as(role,id,'select public.'+expression+' as data',params);
    return result.rows[0]?.data;
  }
  async function makeClass(name,grade) {
    return call(ids.teacher,'mint_save_class($1,$2::smallint)',[name,grade]);
  }
  async function enroll(student,id,approve=true) {
    const list=await call(ids.teacher,'mint_classes()');
    const row=list.find((item)=>item.id===id);
    const result=await call(student,'mint_enroll($1,$2)',['Học sinh kiểm thử',row.code]);
    assert.equal(result.ok,true);
    if (approve) {
      const roster=await call(ids.teacher,'mint_roster()');
      const entry=roster.requests.find((item)=>item.student_id===student);
      await call(ids.teacher,'mint_review_enrollment($1,true)',[entry.id]);
    }
  }
  await t.test('Password sign-in requires a confirmed Gmail and an opted-in teacher profile', async () => {
    assert.deepEqual(await call(ids.teacher,'mint_session()'),{verified:false});
    await assert.rejects(call(ids.teacher,'mint_classes()'),/không có quyền/);

    await db.query('update mint.profiles set password_login_enabled=true where id=$1',[ids.teacher]);
    await db.query('update auth.users set email_confirmed_at=null where id=$1',[ids.teacher]);
    assert.deepEqual(await call(ids.teacher,'mint_session()'),{verified:false});
    await db.query('update auth.users set email_confirmed_at=now() where id=$1',[ids.teacher]);

    const teacher = await call(ids.teacher,'mint_session()');
    assert.equal(teacher.email,alumni.get(ids.teacher));
    assert.equal(teacher.role,'teacher');
    assert.equal(teacher.verified,true);
    assert.deepEqual(await call(ids.teacher,'mint_classes()'),[]);
    assert.equal((await call(ids.teacher2,'mint_session()')).role,'teacher');
  });

  const classA=await makeClass('7A1',7);
  const classB=await makeClass('7A2',7);
  const classC=await makeClass('8A1',8);

  await t.test('Google identity, pending account, locked account and role assignment',async ()=>{
    assert.deepEqual(await call(ids.unverified,'mint_session()'),{verified:false});
    await enroll(ids.pending,classA,false);
    assert.equal((await call(ids.pending,'mint_session()')).status,'pending');
    await assert.rejects(call(ids.pending,'mint_activities()'),/không có quyền/);
    await assert.rejects(call(ids.pending,"mint_admin_teacher('nobody@gmail.com','Test',true)"),/không có quyền/);
    await enroll(ids.student,classA);
    await enroll(ids.sameGrade,classB);
    await enroll(ids.otherGrade,classC);
    await call(ids.teacher,"mint_manage_student($1,'lock')",[ids.student]);
    await assert.rejects(call(ids.student,'mint_attempt_history()'),/không có quyền/);
    await call(ids.teacher,"mint_manage_student($1,'unlock')",[ids.student]);
    const me=await call(ids.student,'mint_session()');
    assert.equal(me.email,alumni.get(ids.student));
    assert.equal(me.grade,7);
    assert.equal(me.role,'student');
  });

  const question = (i,kind='single') => ({
    prompt:'Câu kiểm thử số '+i,kind,difficulty:'recognition',points:1,
    options:kind==='single'?['Dòng A','Dòng B','Dòng C','Dòng D']:[],right:[],
    answer:kind==='single'?'1':kind==='number'?'1.25':null,tolerance:kind==='number'?0.05:0,unit:kind==='number'?'m':'',
    explanation:'Giải thích trong tệp kiểm thử',rubric:kind==='essay'?'Tiêu chí kiểm thử':'',assets:[],issues:[],
  });
  async function register(kind,title,grade,room) {
    const version=await call(ids.teacher,
      "mint_register_file('input.txt',$1,$2::smallint,'science','Chủ đề kiểm thử',$3,'recognition',24,$4::uuid[])",
      [title,grade,kind,[room]]);
    await as('authenticated',ids.teacher,"insert into storage.objects values('mint-source',$1,'{\"size\":24}')",[version.path]);
    return version;
  }
  async function stage(version,items) {
    await call(ids.teacher,'mint_stage_file($1,$2)',[version.id,JSON.stringify(items.map((data,index)=>({ordinal:index+1,source:'Câu '+(index+1),data})))]);
    return (await call(ids.teacher,'mint_review_file($1)',[version.id])).items;
  }
  async function approve(version,items) {
    return call(ids.teacher,'mint_confirm_file($1,$2)',[version.id,JSON.stringify(items.map((i)=>({id:i.id,include:true,data:i.draft})))]);
  }
  async function activity(kind,title,grade,room,source,extra={}) {
    const now=Date.now();
    const config={kind,title,grade,mode:kind==='practice'?'random':'fixed',opens_at:new Date(now-10000).toISOString(),
      ...(kind==='exam'?{ closes_at:new Date(now+3600000).toISOString(),duration_minutes:20 }:{}),
      ...(kind==='practice'?{min_items:1,max_items:5,show_answers:true,show_explanations:true,shuffle_options:true}:{}),...extra};
    return call(ids.teacher,'mint_save_activity(null,$1,$2::uuid[],$3::uuid[])',[config,[room],[source.id]]);
  }

  let practice; let attempt; let exam; let examAttempt; let examQuestion; let duplicateVersion;
  await t.test('empty bank, private Storage, review and source provenance',async ()=>{
    assert.deepEqual(await call(ids.student,'mint_activities()'),[]);
    assert.deepEqual(await call(ids.teacher,'mint_questions()'),[]);
    const source=await register('practice','Nguồn tự luyện',7,classA);
    const incoming=await stage(source,[question(1),question(2,'number'),question(3,'essay')]);
    assert.equal(incoming.length,3);
    const studentRead=await as('authenticated',ids.student,'select name from storage.objects where name=$1',[source.path]);
    assert.equal(studentRead.rows.length,0);
    await assert.rejects(as('authenticated',ids.student,"insert into storage.objects values('mint-source','other','{}')"),/row-level security/);
    assert.equal((await as('authenticated',ids.teacher,'select name from storage.objects where name=$1',[source.path])).rows.length,1);
    assert.equal((await as('authenticated',ids.teacher2,'select name from storage.objects where name=$1',[source.path])).rows.length,0);
    await assert.rejects(as('authenticated',ids.student,'select * from mint.question_answer_keys'),/permission denied/);
    await assert.rejects(call(ids.teacher2,'mint_review_file($1)',[source.id]),/phạm vi/);
    await assert.rejects(activity('practice','Chưa duyệt',7,classA,source),/phải được duyệt/);
    await assert.rejects(approve(source,[{...incoming[0],draft:{...incoming[0].draft,answer:null}},...incoming.slice(1)]),/đáp án hợp lệ/);
    assert.equal((await call(ids.teacher,'mint_questions()')).length,0);
    assert.equal(await approve(source,incoming),3);
    assert.equal(await approve(source,incoming),3);
    const bank=await call(ids.teacher,'mint_questions($1)',[source.id]);
    assert.ok(bank.every((item)=>item.source_id===source.source_id));
    duplicateVersion=await register('practice','Bản trùng',7,classA);
    const duplicates=await stage(duplicateVersion,[question(1)]);
    assert.match(duplicates[0].draft.issues.join(' '),/trùng/);
    practice=await activity('practice','Bài luyện tập',7,classA,source);
    assert.deepEqual(await call(ids.student,'mint_activities()'),[]);
    await assert.rejects(call(ids.student,'mint_start_attempt($1)',[practice]),/phạm vi/);
    await call(ids.teacher,'mint_publish_activity($1)',[practice]);
    await call(ids.teacher,'mint_publish_activity($1)',[practice]);
  });

  await t.test('random practice count, fixed versions, time, grading and idempotent submit', async ()=>{
    assert.equal((await call(ids.student,'mint_activities()')).length,1);
    assert.deepEqual(await call(ids.sameGrade,'mint_activities()'),[]);
    assert.deepEqual(await call(ids.otherGrade,'mint_activities()'),[]);
    await assert.rejects(call(ids.sameGrade,'mint_start_attempt($1)',[practice]),/phạm vi/);
    await assert.rejects(call(ids.student,'mint_start_attempt($1,4)',[practice]),/hiện có 3/);
    await assert.rejects(call(ids.student,'mint_start_attempt($1,3,null,null,null,$2)',[practice,{single:2,number:1}]),/hiện có 1 câu/);
    attempt=await call(ids.student,'mint_start_attempt($1,3,null,null,null,$2)',[practice,{single:1,number:1,essay:1}]);
    assert.equal(await call(ids.student,'mint_start_attempt($1,3)',[practice]),attempt);
    let paper=await call(ids.student,'mint_attempt($1)',[attempt]);
    assert.equal(paper.questions.length,3);
    assert.equal(new Set(paper.questions.map((q)=>q.prompt)).size,3);
    assert.ok(paper.questions.every((q)=>q.expected===null));
    const selected=paper.questions.find((q)=>q.kind==='single');
    const numeric=paper.questions.find((q)=>q.kind==='number');
    const essay=paper.questions.find((q)=>q.kind==='essay');
    assert.deepEqual(await call(ids.student,'mint_save_answer($1,$2,$3)',[attempt,selected.id,'"1"']),{revision:1});
    assert.deepEqual(await call(ids.student,'mint_save_answer($1,$2,$3)',[attempt,selected.id,'"1"']),{revision:1});
    assert.equal((await call(ids.student,'mint_save_answer($1,$2,$3)',[attempt,selected.id,'"0"'])).conflict,true);
    await call(ids.student,'mint_save_answer($1,$2,$3)',[attempt,numeric.id,{value:'1,27',unit:'m'}]);
    await call(ids.student,'mint_save_answer($1,$2,$3)',[attempt,essay.id,'"Nội dung tự luận kiểm thử"']);
    const original=(await call(ids.teacher,'mint_questions()')).find((q)=>q.kind==='single');
    await call(ids.teacher,'mint_edit_question($1,$2,$3)',[original.id,original.revision,{...original,prompt:'Phiên bản mới'}]);
    paper=await call(ids.student,'mint_attempt($1)',[attempt]);
    const retained=paper.questions.find((q)=>q.id===selected.id);
    assert.equal(retained.prompt,selected.prompt);
    assert.deepEqual(retained.options,selected.options);
    assert.equal(retained.answer,'1');
    await assert.rejects(call(ids.sameGrade,'mint_attempt($1)',[attempt]),/không thuộc quyền/);
    await call(ids.student,'mint_submit_attempt($1)',[attempt]);
    await call(ids.student,'mint_submit_attempt($1)',[attempt]);
    paper=await call(ids.student,'mint_attempt($1)',[attempt]);
    assert.equal(paper.status,'submitted');
    assert.equal(paper.result,null);
    assert.equal(paper.awaiting_grade,true);
    assert.equal(paper.questions.find((q)=>q.id===selected.id).awarded,null);
    assert.equal(paper.questions.find((q)=>q.id===selected.id).expected,'1');
    await assert.rejects(call(ids.teacher,'mint_send_attempt_score($1)',[attempt]),/chấm xong/);
    await assert.rejects(call(ids.student,"mint_grade_essay($1,1,'test')",[essay.id]),/không có quyền/);
    await call(ids.teacher,"mint_grade_essay($1,1,'Đạt')",[essay.id]);
    const marked=await call(ids.teacher,'mint_attempt($1)',[attempt]);
    assert.equal(marked.result.score,10);
    assert.equal(marked.can_send_score,true);
    const history=()=>call(ids.student,'mint_attempt_history()');
    const notices=async (student=ids.student)=>(await call(student,'mint_notifications()')).filter((n)=>n.link==='/student/attempt/'+attempt);
    assert.equal((await history()).find((item)=>item.id===attempt).result,null);
    await call(null,'mint_maintenance()',[],'service_role');
    assert.deepEqual(await notices(),[]);
    await assert.rejects(call(ids.student,'mint_send_attempt_score($1)',[attempt]),/không có quyền/);
    await assert.rejects(call(ids.teacher2,'mint_send_attempt_score($1)',[attempt]),/ngoài phạm vi/);
    await call(ids.teacher,'mint_send_attempt_score($1)',[attempt]);
    await call(ids.teacher,'mint_send_attempt_score($1)',[attempt]);
    paper=await call(ids.student,'mint_attempt($1)',[attempt]);
    assert.equal(paper.result.score,10);
    assert.equal(paper.result.pending,0);
    assert.equal(paper.questions.find((q)=>q.id===essay.id).feedback,'Đạt');
    assert.equal((await history()).find((item)=>item.id===attempt).result.score,10);
    const sent=await notices();
    assert.equal(sent.length,1);
    assert.match(sent[0].body,/10\/10 điểm/);
    assert.deepEqual(await notices(ids.sameGrade),[]);
    await call(ids.student,'mint_read_notification($1)',[sent[0].id]);
    await call(ids.teacher,"mint_grade_essay($1,0.5,'Điểm đã điều chỉnh')",[essay.id]);
    const corrected=await notices();
    assert.equal(corrected.length,1);
    assert.equal(corrected[0].id,sent[0].id);
    assert.equal(corrected[0].read_at,null);
    assert.match(corrected[0].body,/8,33\/10 điểm/);
    assert.equal((await history()).find((item)=>item.id===attempt).result.score,8.33);
    assert.equal((await call(ids.teacher,'mint_statistics()')).summary.submissions,1);
  });

  await t.test('official exam is private, honors opening and deadline, and locks keys', async ()=>{
    const version=await register('exam','Đề chính thức',7,classA);
    const items=await stage(version,[question(7)]);
    await approve(version,items);
    await assert.rejects(activity('practice','Không dùng được',7,classA,version),/phải được duyệt, đúng loại/);
    const future=await activity('exam','Chưa mở',7,classA,version,{opens_at:new Date(Date.now()+60000).toISOString()});
    await call(ids.teacher,'mint_publish_activity($1)',[future]);
    await assert.rejects(call(ids.student,'mint_start_attempt($1)',[future]),/chưa mở/);
    exam=await activity('exam','Đề kiểm tra',7,classA,version,{show_questions:true,show_answers:true,allow_question_support:false});
    await call(ids.teacher,'mint_publish_activity($1)',[exam]);
    examAttempt=await call(ids.student,'mint_start_attempt($1)',[exam]);
    const paper=await call(ids.student,'mint_attempt($1)',[examAttempt]);
    assert.equal(paper.can_ask,false);
    assert.ok(paper.deadline_at);
    assert.equal(paper.questions[0].expected,null);
    examQuestion=paper.questions[0].id;
    await db.query("update mint.exam_attempts set deadline_at=now()-interval '1 second' where id=$1",[examAttempt]);
    const saved=await call(ids.student,'mint_save_answer($1,$2,$3)',[examAttempt,paper.questions[0].id,'"1"']);
    assert.equal(saved.closed,true);
    const submitted=await call(ids.student,'mint_attempt($1)',[examAttempt]);
    assert.equal(submitted.status,'submitted');
    assert.equal(submitted.result,null);
    assert.deepEqual(submitted.questions,[]);
    await assert.rejects(call(ids.teacher,'mint_send_attempt_score($1)',[examAttempt]),/sau giờ đóng bài/);
    await assert.rejects(call(ids.student,'mint_start_attempt($1)',[exam]),/hết số lượt/);
  });

  await t.test('practice groups organize drafts and published work within the teacher and grade', async () => {
    const group=await call(ids.teacher,'mint_save_practice_group($1,7::smallint)',['Bài 16']);
    const otherGroup=await call(ids.teacher2,'mint_save_practice_group($1,7::smallint)',['Nhóm giáo viên khác']);
    const otherGradeGroup=await call(ids.teacher,'mint_save_practice_group($1,8::smallint)',['Nhóm khối 8']);
    await assert.rejects(call(ids.student,'mint_practice_groups()'),/không có quyền/);
    await assert.rejects(call(ids.teacher,'mint_save_practice_group($1,7::smallint,$2)',['Sửa nhóm khác',otherGroup]),/ngoài phạm vi/);
    await call(ids.teacher,'mint_save_practice_group($1,7::smallint,$2)',['Bài 16 · Áp suất',group]);
    const groups=await call(ids.teacher,'mint_practice_groups()');
    assert.equal(groups.find((item)=>item.id===group).title,'Bài 16 · Áp suất');
    assert.ok(!groups.some((item)=>item.id===otherGroup));
    const version=await register('practice','Nguồn nhóm tự luyện',7,classA);
    await approve(version,await stage(version,[question(51)]));
    for (const invalid of [otherGroup,otherGradeGroup]) {
      await assert.rejects(activity('practice','Bài sai nhóm',7,classA,version,{practice_group_id:invalid}),/cùng khối/);
      await assert.rejects(call(ids.teacher,'mint_move_practice($1,$2)',[practice,invalid]),/cùng khối/);
    }
    const child=await activity('practice','Luyện tập 2',7,classA,version,{practice_group_id:group});
    const studentList=()=>call(ids.student,"mint_activities('practice')");
    assert.ok(!(await studentList()).some((item)=>item.id===child));
    await call(ids.teacher,'mint_publish_activity($1)',[child]);
    await call(ids.teacher,'mint_move_practice($1,$2)',[practice,group]);
    await assert.rejects(call(ids.teacher2,'mint_move_practice($1,$2)',[practice,otherGroup]),/ngoài phạm vi/);
    const visible=await studentList();
    assert.equal(visible.find((item)=>item.id===child).practice_group_title,'Bài 16 · Áp suất');
    assert.equal(visible.find((item)=>item.id===child).submitted_count,0);
    assert.equal(visible.find((item)=>item.id===practice).submitted_count,1);
    assert.equal(visible.find((item)=>item.id===practice).practice_group_id,group);
    assert.deepEqual(await call(ids.sameGrade,"mint_activities('practice')"),[]);
    await call(ids.teacher,'mint_move_practice($1,null)',[practice]);
    assert.equal((await studentList()).find((item)=>item.id===practice).practice_group_id,null);
    await call(ids.teacher,'mint_move_practice($1,$2)',[practice,group]);
    const draft=await activity('practice','Bản nháp trong nhóm',7,classA,version,{practice_group_id:group});
    const archived=await activity('practice','Bài lưu trữ trong nhóm',7,classA,version,{practice_group_id:group});
    await call(ids.teacher,'mint_archive_activity($1)',[archived]);

    const deleteGroup='mint_delete_practice_group($1)';
    await assert.rejects(call(null,deleteGroup,[group],'anon'),/permission denied/);
    await assert.rejects(call(ids.student,deleteGroup,[group]),/không có quyền/);
    await assert.rejects(call(ids.teacher2,deleteGroup,[group]),/ngoài phạm vi/);
    await call(ids.teacher,deleteGroup,[otherGradeGroup]);
    await call(ids.teacher,deleteGroup,[group]);

    assert.deepEqual(await call(ids.teacher,'mint_practice_groups()'),[]);
    assert.ok((await call(ids.teacher2,'mint_practice_groups()')).some((item)=>item.id===otherGroup));
    const teacherActivities=await call(ids.teacher,"mint_activities('practice')");
    assert.deepEqual([draft,archived,child].map((id)=>teacherActivities.find((item)=>item.id===id).state),
      ['draft','archived','published']);
    assert.equal((await db.query('select count(*)::int as remaining from mint.activities where practice_group_id=$1',[group])).rows[0].remaining,0);
    const afterDeletion=await studentList();
    assert.equal(afterDeletion.find((item)=>item.id===practice).practice_group_id,null);
    assert.equal(afterDeletion.find((item)=>item.id===practice).submitted_count,1);
    assert.equal(afterDeletion.find((item)=>item.id===child).practice_group_title,null);
    assert.deepEqual(await call(ids.sameGrade,"mint_activities('practice')"),[]);
    assert.equal((await call(ids.student,'mint_attempt($1)',[attempt])).result.score,8.33);
  });

  await t.test('class announcements reach class members and read status belongs to each student', async () => {
    const roster=await call(ids.teacher,'mint_roster()');
    const request=roster.requests.find((item)=>item.student_id===ids.pending);
    await call(ids.teacher,'mint_review_enrollment($1,true)',[request.id]);
    await assert.rejects(call(ids.teacher2,'mint_class_announcement($1,$2,$3)',[classA,'Nhắc lớp','Nội dung']),/không quản lý/);
    await call(ids.teacher,'mint_class_announcement($1,$2,$3)',[classA,'Nhắc lớp','Ôn tập trước tiết sau.']);
    const announcements=async (id)=>(await call(id,'mint_notifications()')).filter((item)=>item.is_class_announcement);
    const [notice]=await announcements(ids.student);
    assert.equal(notice.title,'Nhắc lớp');
    assert.equal(notice.read_at,null);
    const [otherRecipient]=await announcements(ids.pending);
    assert.equal(otherRecipient.body,'Ôn tập trước tiết sau.');
    assert.deepEqual(await announcements(ids.sameGrade),[]);
    await call(ids.student,'mint_read_notification($1)',[otherRecipient.id]);
    assert.equal((await announcements(ids.pending))[0].read_at,null);
    await call(ids.student,'mint_read_notification($1)',[notice.id]);
    assert.ok((await announcements(ids.student))[0].read_at);
  });

  await t.test('exam sections fill each file quota, keep section order and route essays to the teacher', async () => {
    const fileA = await register('practice', 'Bài 16', 7, classA);
    const fileB = await register('bank', 'Bài 10', 7, classA);
    const differentClass = await register('practice', 'Nguồn lớp khác', 7, classB);
    const pending = await register('bank', 'Nguồn chờ duyệt', 7, classA);
    await approve(fileA, await stage(fileA, [
      question(21), question(22), question(23), question(24, 'number'),
      { ...question(25, 'statements'), options: ['Mệnh đề A', 'Mệnh đề B', 'Mệnh đề C', 'Mệnh đề D'], answer: ['true', 'false', 'true', 'false'] },
    ]));
    await approve(fileB, await stage(fileB, [
      question(31), question(32), question(33, 'essay'),
      { ...question(34, 'boolean'), answer: 'true' },
      { ...question(35, 'text'), answer: ['Dòng trả lời'] },
    ]));
    await approve(differentClass, await stage(differentClass, [question(41)]));
    await stage(pending, [question(42)]);

    const plan = [
      { section: 'written', kind: 'essay', file_version_id: fileB.id, count: 1 },
      { section: 'multiple_choice', file_version_id: fileA.id, count: 2 },
      { section: 'true_false', kind: 'statements', file_version_id: fileA.id, count: 1 },
      { section: 'multiple_choice', file_version_id: fileB.id, count: 1 },
      { section: 'written', kind: 'number', file_version_id: fileA.id, count: 1 },
      { section: 'true_false', file_version_id: fileB.id, count: 1 },
      { section: 'written', kind: 'text', file_version_id: fileB.id, count: 1 },
    ];
    const now = Date.now();
    const config = {
      kind: 'exam', grade: 7, title: 'Đề theo tệp', mode: 'exam_by_file', duration_minutes: 20,
      opens_at: new Date(now - 10000).toISOString(), closes_at: new Date(now + 3600000).toISOString(),
      shuffle_questions: true,
    };
    const sources = [fileA.id, fileB.id];
    function save(recipe, sourceIds = sources, id = null) {
      return call(ids.teacher, 'mint_save_activity($1,$2,$3::uuid[],$4::uuid[])', [id, { ...config, recipe }, [classA], sourceIds]);
    }
    await assert.rejects(save([...plan, plan[1]]), /chồng lên nhau/);
    await assert.rejects(save([{ ...plan[1], kind: 'essay' }], [fileA.id]), /dạng câu phù hợp/);
    await assert.rejects(save([{ ...plan[1], file_version_id: differentClass.id }], [fileA.id]), /phiên bản tệp đã chọn/);
    await assert.rejects(save([{ ...plan[1], file_version_id: differentClass.id }], [differentClass.id]), /mở cho tất cả lớp/);
    await assert.rejects(save([{ ...plan[1], file_version_id: pending.id }], [pending.id]), /Nguồn phải được duyệt/);
    await assert.rejects(call(ids.teacher, 'mint_save_activity($1,$2,$3::uuid[],$4::uuid[])', [
      null, { ...config, mode: 'fixed' }, [classA], [fileA.id],
    ]), /đúng loại đề/);
    await assert.rejects(save([{ ...plan[1], count: 101 }], [fileA.id]), /tổng số câu/);

    const shortPlan = plan.map((row, index) => index === 1 ? { ...row, count: 4 } : row);
    const draft = await save(shortPlan);
    await assert.rejects(call(ids.teacher, 'mint_publish_activity($1)', [draft]), /Bài 16.*cần 4 câu.*có 3 câu/);
    assert.equal((await db.query('select count(*)::int as count from mint.activity_questions where activity_id=$1', [draft])).rows[0].count, 0);
    assert.equal(await save(plan, sources, draft), draft);
    const activity = (await call(ids.teacher, "mint_activities('exam')")).find((item) => item.id === draft);
    assert.equal(activity.sectioned, true);
    assert.equal(activity.item_count, 8);
    assert.deepEqual(activity.recipe, plan);
    const files = await call(ids.teacher, 'mint_files()');
    assert.deepEqual(files.find((file) => file.id === fileA.source_id).versions[0].question_counts, { single: 3, statements: 1, number: 1 });

    await call(ids.teacher, 'mint_publish_activity($1)', [draft]);
    await call(ids.teacher, 'mint_archive_file($1)', [fileA.source_id]);
    await assert.rejects(call(ids.sameGrade, 'mint_start_attempt($1)', [draft]), /phạm vi/);
    await assert.rejects(call(ids.student, 'mint_start_attempt($1,2)', [draft]), /cấu hình câu hỏi do giáo viên đặt/);
    const id = await call(ids.student, 'mint_start_attempt($1)', [draft]);
    assert.equal(await call(ids.student, 'mint_start_attempt($1)', [draft]), id);
    const paper = await call(ids.student, 'mint_attempt($1)', [id]);
    assert.equal(paper.sectioned, true);
    assert.equal(paper.questions.length, 8);
    assert.ok(paper.questions.every((row) => row.expected === null));
    assert.deepEqual(paper.questions.slice(0,3).map((row) => row.kind), ['single','single','single']);
    assert.deepEqual(paper.questions.slice(3,5).map((row) => row.kind).sort(), ['boolean','statements']);
    assert.deepEqual(paper.questions.slice(5).map((row) => row.kind).sort(), ['essay','number','text']);
    const drawn = (await db.query(`select q.id,q.file_version_id,v.kind from mint.attempt_questions aq
      join mint.questions q on q.id=aq.question_id join mint.question_versions v on v.id=aq.question_version_id where aq.attempt_id=$1`, [id])).rows;
    assert.equal(new Set(drawn.map((row) => row.id)).size, 8);
    assert.deepEqual(drawn.filter((row) => row.file_version_id === fileA.id).map((row) => row.kind).sort(), ['number','single','single','statements']);
    assert.deepEqual(drawn.filter((row) => row.file_version_id === fileB.id).map((row) => row.kind).sort(), ['boolean','essay','single','text']);

    const essay = paper.questions.find((row) => row.kind === 'essay');
    const number = paper.questions.find((row) => row.kind === 'number');
    await call(ids.student, 'mint_save_answer($1,$2,$3)', [id, essay.id, JSON.stringify('Học sinh giải thích bằng lời.')]);
    await call(ids.student, 'mint_save_answer($1,$2,$3)', [id, number.id, JSON.stringify({ value: '1.25', unit: 'm' })]);
    await call(ids.student, 'mint_submit_attempt($1)', [id]);
    const marked = await call(ids.teacher, 'mint_attempt($1)', [id]);
    assert.equal(marked.result.pending, 1);
    assert.equal(marked.result.correct, 1);
    await call(ids.teacher, "mint_grade_essay($1,1,'Đạt')", [essay.id]);
    assert.equal((await call(ids.teacher, 'mint_attempt($1)', [id])).result.pending, 0);
  });

  await t.test('email recipient and Reply-To are bound, retry safe, rate limited',async ()=>{
    const key=randomUUID();
    const args=[ids.student,key,'Câu hỏi trong lượt làm','Nhờ kiểm tra nội dung này',null];
    const expr='mint_reserve_support($1,$2,$3,$4,$5)';
    await assert.rejects(call(ids.student,expr,args),/permission denied/);
    const task=await call(null,expr,args,'service_role');
    assert.equal(task.status,'queued');
    assert.equal((await call(null,expr,args,'service_role')).id,task.id);
    await assert.rejects(call(null,expr,[...args.slice(0,3),'Nội dung khác',null],'service_role'),/đã dùng/);
    await assert.rejects(call(null,expr,[ids.student,randomUUID(),'Câu thi','Câu hỏi giữa giờ',examQuestion],'service_role'),/chưa khả dụng/);
    let jobs=await call(null,'mint_claim_email($1)',[task.id],'service_role');
    assert.equal(jobs.length,1);
    assert.equal(jobs[0].recipient,alumni.get(ids.teacher));
    assert.equal(jobs[0].reply_to,alumni.get(ids.student));
    assert.equal((await call(null,'mint_claim_email($1)',[task.id],'service_role')).length,0);
    await call(null,"mint_finish_email($1,$2,null,true,'resend_429')",[task.id,jobs[0].token],'service_role');
    assert.equal((await call(ids.student,'mint_support_history()'))[0].status,'queued');
    await db.query("update mint.email_outbox set next_at=now() where request_id=$1",[task.id]);
    jobs=await call(null,'mint_claim_email($1)',[task.id],'service_role');
    assert.equal(jobs[0].id,task.id);
    await call(null,"mint_finish_email($1,$2,'mock-accepted-id',false,null)",[task.id,jobs[0].token],'service_role');
    assert.equal((await call(ids.student,'mint_support_history()'))[0].status,'sent');
    assert.equal((await call(ids.sameGrade,'mint_support_history()')).length,0);
    for(let i=0;i<2;i++) await call(null,expr,[ids.student,randomUUID(),'Thắc mắc','Kiểm tra giới hạn gửi',null],'service_role');
    assert.equal((await call(null,expr,[ids.student,randomUUID(),'Thắc mắc','Kiểm tra giới hạn gửi',null],'service_role')).rate_limited,true);
    assert.equal((await call(null,'mint_maintenance()',[],'service_role')).finalized,0);
    assert.ok((await call(ids.student,'mint_notifications()')).some((notice)=>notice.link==='/student/support'));
    await db.query("update mint.activities set closes_at=now()-interval '1 second' where id=$1",[exam]);
    const afterClose=await call(ids.student,'mint_attempt($1)',[examAttempt]);
    assert.equal(afterClose.questions[0].expected,'1');
  });

  await t.test('permanent deletion enforces ownership and cleans only linked records', async () => {
    const purge = 'mint_purge($1,$2)';
    const [source] = (await db.query(`select v.source_file_id id from mint.activity_sources s
      join mint.file_versions v on v.id=s.file_version_id where s.activity_id=$1`, [exam])).rows;
    await assert.rejects(call(ids.teacher2, purge, ['activity',exam]), /không có quyền/);
    await assert.rejects(call(ids.student, purge, ['activity',exam]), /không có quyền/);
    await assert.rejects(call(ids.teacher, purge, ['activity',exam], 'anon'), /permission denied/);
    await assert.rejects(call(ids.teacher, purge, ['file',source.id]), /đang được dùng/);
    assert.equal(await call(ids.teacher, purge, ['activity',exam]), true);
    assert.equal((await db.query('select id from mint.exam_attempts where id=$1',[examAttempt])).rows.length,0);
    assert.equal((await db.query('select id from mint.source_files where id=$1',[source.id])).rows.length,1);
    assert.equal(await call(ids.teacher, purge, ['activity',practice]), true);

    const file = await register('bank','Tệp cần xóa',7,classA);
    const unrelated = await register('bank','Tệp giữ lại',7,classA);
    await approve(file,await stage(file,[question(901)]));
    await approve(unrelated,await stage(unrelated,[question(902)]));
    assert.equal(await call(ids.teacher, purge, ['file',file.source_id]), true);
    const countQuestions = (id) => db.query('select id from mint.questions where source_file_id=$1',[id]);
    assert.equal((await countQuestions(file.source_id)).rows.length,0);
    assert.equal((await countQuestions(unrelated.source_id)).rows.length,1);
    const pendingObjects = await call(ids.teacher,'mint_purge_pending()');
    assert.ok(pendingObjects.some((item) => item.path === file.path));
    const erase = "delete from storage.objects where bucket_id='mint-source' and name=$1 returning name";
    assert.equal((await as('authenticated',ids.teacher2,erase,[file.path])).rows.length,0);
    assert.equal((await as('authenticated',ids.teacher,erase,[unrelated.path])).rows.length,0);
    assert.equal((await as('authenticated',ids.teacher,erase,[file.path])).rows.length,1);
    assert.deepEqual(await call(ids.teacher,'mint_purge_pending()'),[]);

    const asset = randomUUID() + '/test.png';
    await db.query("insert into storage.objects (bucket_id,name,owner_id) values ('mint-answers',$1,$2)",[asset,ids.student]);
    await assert.rejects(call(ids.teacher2,purge,['student',ids.student]),/thuộc lớp của bạn/);
    assert.equal(await call(ids.teacher,purge,['student',ids.student]),false);
    assert.equal((await call(ids.student,'mint_session()')).status,'locked');
    const deleteAsset="delete from storage.objects where bucket_id='mint-answers' and name=$1 returning name";
    assert.equal((await as('authenticated',ids.teacher,deleteAsset,[asset])).rows.length,1);
    assert.equal(await call(ids.teacher,purge,['student',ids.student]),true);
    assert.equal((await db.query('select id from auth.users where id=$1',[ids.student])).rows.length,0);

    assert.equal(await call(ids.teacher,purge,['class',classB]),true);
    assert.equal((await db.query('select id from auth.users where id=$1',[ids.sameGrade])).rows.length,1);
    assert.equal((await call(ids.sameGrade,'mint_session()')).status,'pending');
    assert.ok((await call(ids.teacher,'mint_classes()')).some((room)=>room.id===classA));
    await assert.rejects(call(ids.teacher,purge,['teacher',ids.teacher2]),/không có quyền/);
  });
});
