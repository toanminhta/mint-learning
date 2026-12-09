# Triển khai MinT Learning

MinT Learning dùng React + Vite cho frontend tĩnh. Website trên GitHub Pages kết nối trực tiếp đến Supabase qua HTTPS. Dự án Supabase hiện tại có mã `ohkytzpfwgrwgxbprzfm`.

## 1. Khởi tạo dữ liệu trên Supabase

1. Mở [SQL Editor của dự án](https://supabase.com/dashboard/project/ohkytzpfwgrwgxbprzfm/sql/new).
2. Tạo một truy vấn mới. Dán **toàn bộ** nội dung [supabase/bootstrap.sql](supabase/bootstrap.sql), rồi bấm **Run** một lần trên dự án mới.
3. Tệp SQL tạo schema `mint`, các hàm RPC, RLS và bốn bucket private. Giữ `public` trong **Exposed schemas** của Data API. Để `mint` là schema nội bộ.

Chạy truy vấn sau trong một tab SQL mới để kiểm tra. `tables_with_rls` phải bằng `total_tables`. Cả bốn bucket phải có `public = false`.

```sql
select count(*) as total_tables, count(*) filter (where rowsecurity) as tables_with_rls
from pg_catalog.pg_tables
where schemaname = 'mint';

select id, public
from storage.buckets
where id in ('mint-source', 'mint-assets', 'mint-answers', 'mint-support')
order by id;
```

`bootstrap.sql` chạy trong một giao dịch và báo lỗi khi schema `mint` đã tồn tại. Các migration gốc nằm trong `supabase/migrations/`. Có thể dùng Supabase CLI để cài trên một dự án mới thay cho SQL Editor.

```sh
supabase login
supabase link --project-ref ohkytzpfwgrwgxbprzfm
supabase db push --remote
```

Khi đã cài bằng SQL Editor và chuyển sang CLI, đối chiếu schema và lịch sử migration. Dùng `supabase migration repair <phiên-bản-đã-chạy> --status applied --remote` để ghi nhận các migration đã thực sự chạy trước lần `db push` tiếp theo. [Supabase database migrations](https://supabase.com/docs/guides/deployment/database-migrations), [Lệnh migration repair](https://supabase.com/docs/reference/cli/supabase-migration-repair)

Với dự án đang chạy, áp dụng migration mới theo thứ tự trước khi xuất bản frontend. Tính năng đề tổng hợp theo tệp dùng [202612080001_exam_sections.sql](supabase/migrations/202612080001_exam_sections.sql) và [202612080002_exam_source_reuse.sql](supabase/migrations/202612080002_exam_source_reuse.sql) để dùng các tệp đã duyệt thuộc mọi loại đề. Khi chạy bằng SQL Editor, đặt nội dung migration giữa `begin;` và `commit;` trong cùng một truy vấn.

Bản cập nhật cho giáo viên và học sinh cần [202612090001_attempt_score_delivery.sql](supabase/migrations/202612090001_attempt_score_delivery.sql), [202612090002_practice_groups.sql](supabase/migrations/202612090002_practice_groups.sql) và [202612090003_student_priorities.sql](supabase/migrations/202612090003_student_priorities.sql) theo thứ tự.

## 2. Bật đăng ký và đăng nhập Google

1. Trong Google Cloud, tạo OAuth client kiểu **Web application** và cấu hình màn hình đồng ý. Khi ứng dụng Google ở chế độ thử nghiệm, thêm các tài khoản dự định kiểm tra vào danh sách Test users.
2. Trong **Authorized redirect URIs** của Google, nhập `https://ohkytzpfwgrwgxbprzfm.supabase.co/auth/v1/callback`. Trong **Authorized JavaScript origins**, thêm `https://USERNAME.github.io` với tên tài khoản GitHub thực tế.
3. Trong Supabase **Authentication → Sign In / Providers**, bật **Google** rồi nhập Client ID và Client Secret ở đó. Bật **Allow new users to sign up** để Google có thể tạo tài khoản trong lần đăng nhập đầu. MinT dùng Gmail đã xác thực và đưa học sinh mới vào luồng chờ duyệt lớp.
4. Trong **Authentication → URL Configuration**, đặt **Site URL** và thêm **Redirect URL** là `https://USERNAME.github.io/REPOSITORY/`. Dùng URL thực của Pages, gồm dấu `/` cuối và bỏ phần `#/…`. Sau khi đổi mã PKCE ở đường dẫn gốc, HashRouter mở trang theo quyền của tài khoản.

Để thử trên máy, thêm URL gốc tương ứng vào **Redirect URLs**. Dùng `http://localhost:5173/` nếu Vite in địa chỉ đó, hoặc `http://localhost:4173/mint-learning/` cho bản xem trước trong Codex. Giữ **Site URL** là địa chỉ HTTPS trên Pages. [Google OAuth qua Supabase](https://supabase.com/docs/guides/auth/social-sign-in/auth-google), [Redirect URLs](https://supabase.com/docs/guides/auth/redirect-urls)

## 3. Xuất bản GitHub Pages

1. Tạo repository GitHub với nhánh mặc định `main`. Thư mục `mint-learning` là gốc của repository, nơi có `package.json` và `.github/workflows`.
2. Trong **Settings → Secrets and variables → Actions → Variables**, tạo hai **Repository variables** sau.

   | Tên biến | Giá trị |
   | --- | --- |
   | `VITE_SUPABASE_URL` | `https://ohkytzpfwgrwgxbprzfm.supabase.co` |
   | `VITE_SUPABASE_PUBLISHABLE_KEY` | Publishable key bắt đầu bằng `sb_publishable_` trong Supabase **Connect** hoặc **Settings → API Keys** |

3. Trong **Settings → Pages**, chọn **GitHub Actions** làm Source.
4. Commit và push mã nguồn lên `main`. Bản build đọc biến lúc chạy GitHub Actions. Workflow **Deploy GitHub Pages** chạy sau khi **CI** đạt và kiểm tra kết nối Supabase trước khi xuất bản.
5. Mở URL được hiển thị trong **Settings → Pages**. Tải lại một trang con như `https://USERNAME.github.io/REPOSITORY/#/teacher/imports` để kiểm tra định tuyến.

Publishable key được đóng gói trong JavaScript của website. Đặt Google Client Secret trong Supabase Auth và các khóa đặc quyền trong môi trường backend. Giữ `.env.local` trong tệp bỏ qua của Git. [Vite trên GitHub Pages](https://vite.dev/guide/static-deploy.html#github-pages), [Thiết lập nguồn GitHub Pages](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site), [Supabase API keys](https://supabase.com/docs/guides/getting-started/api-keys)

## 4. Tài khoản quản trị và giáo viên đầu tiên

1. Đăng nhập Google trên website bằng Gmail của người quản trị. Khi xuất hiện trang tham gia lớp, dừng ở đó.
2. Người quản trị Supabase chạy truy vấn sau trong SQL Editor. Điền đúng Gmail đã đăng nhập. Câu lệnh chỉ cấp quyền khi danh tính Google đã xác thực.

```sql
insert into mint.profiles(id, email, full_name, role, status)
select id, mint.google_email(id), 'Họ tên quản trị viên', 'super_admin', 'active'
from auth.users
where lower(email) = lower('REPLACE_WITH_ADMIN_GMAIL')
  and mint.google_email(id) is not null
  and not exists (select 1 from mint.class_memberships where student_id = auth.users.id)
  and not exists (select 1 from mint.enrollment_requests where student_id = auth.users.id)
on conflict (id) do update
  set role = 'super_admin', status = 'active', full_name = excluded.full_name, updated_at = now();
```

3. Tải lại website bằng tài khoản này để mở trang quản trị. Giáo viên đăng nhập Google một lần. Quản trị viên chọn **Cấp quyền giáo viên** và điền Gmail đã dùng.
4. Giáo viên tải lại trang, tạo lớp và gửi mã tham gia cho học sinh. Học sinh đăng nhập bằng Google, điền họ tên và mã, rồi chờ giáo viên phê duyệt.
5. Giáo viên tải tệp lên và công bố một bài cho lớp. Dùng một học sinh trong lớp đã duyệt và một học sinh lớp khác để xác nhận bài chỉ xuất hiện với đúng lớp.

### Giáo viên đăng nhập bằng mật khẩu

Áp dụng migration `202612060001_teacher_password.sql` cho cơ sở dữ liệu đã cài các migration trước đó. Bật nhà cung cấp **Email** và giữ yêu cầu xác nhận email trong Supabase Auth. Trong **Authentication → Users**, tạo tài khoản cho địa chỉ Gmail của giáo viên và xác nhận địa chỉ đó. Nhập mật khẩu trực tiếp trong Supabase.

Trong SQL Editor, dùng địa chỉ Gmail đã xác nhận và họ tên giáo viên để cấp quyền cho một tài khoản mới.

```sql
insert into mint.profiles(id,email,full_name,role,status,password_login_enabled)
select u.id,lower(u.email),'Họ và tên giáo viên','teacher','active',true
from auth.users u
where lower(u.email)=lower('TEACHER_GMAIL')
  and lower(u.email) ~ '^[a-z0-9._+%-]+@gmail[.]com$'
  and u.email_confirmed_at is not null
  and exists (select 1 from auth.identities i where i.user_id=u.id and i.provider='email'
    and lower(i.identity_data->>'email')=lower(u.email))
on conflict(id) do nothing
returning email,role,status;
```

Khi truy vấn trả về `teacher` và `active`, giáo viên có thể chọn **Giáo viên đăng nhập bằng mật khẩu** trên trang đăng nhập.

## 5. Edge Functions và email

Tạo cấu hình email trong dự án của bạn bằng Resend. Xác thực tên miền của địa chỉ gửi. Địa chỉ nhận là Gmail của giáo viên phụ trách, được xác định từ lớp khi học sinh gửi.

Thêm các secrets phía Supabase. Dùng Dashboard hoặc `supabase secrets set --env-file PATH_TO_PRIVATE_FILE` với tệp nằm ngoài repository.

| Biến | Giá trị |
| --- | --- |
| `RESEND_API_KEY` | Khóa gửi email của Resend |
| `MINT_EMAIL_FROM` | `MinT Learning <...@ten-mien-da-xac-thuc>` |
| `MINT_ALLOWED_ORIGINS` | Một hoặc nhiều origin phân cách bằng dấu phẩy. Dùng `https://USERNAME.github.io` và, cho thử nghiệm, `http://localhost:5173` |
| `MINT_WORKER_SECRET` | Khóa gọi worker riêng do chủ dự án tạo và giữ trong Vault |

CORS dùng origin, vì vậy bỏ phần `/REPOSITORY/` khỏi `MINT_ALLOWED_ORIGINS`. Edge runtime cấp `SUPABASE_URL` và `SUPABASE_SERVICE_ROLE_KEY` ở phía máy chủ. Các function tự xác thực JWT người dùng hoặc khóa worker, vì cổng JWT chung được tắt cho hai endpoint.

```sh
supabase login
supabase link --project-ref ohkytzpfwgrwgxbprzfm
supabase functions deploy send-support-request --no-verify-jwt
supabase functions deploy process-email-outbox --no-verify-jwt
```

Bật **Cron**, **pg_net** và **Vault** trong dự án. Thêm hai secret trong Vault tên `mint_worker_url` và `mint_worker_secret`. URL là `https://ohkytzpfwgrwgxbprzfm.supabase.co/functions/v1/process-email-outbox`. Secret có cùng giá trị với `MINT_WORKER_SECRET`. Mở SQL Editor và chạy đoạn sau.

```sql
select cron.schedule(
  'mint-maintenance', '* * * * *',
  $job$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'mint_worker_url'),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name = 'mint_worker_secret')
    ),
    body := '{}'::jsonb,
    timeout_milliseconds := 45000
  );
  $job$
);
```

Worker gửi lại lỗi tạm thời, chốt lượt làm đã hết giờ và tạo thông báo đến hạn. Kiểm tra Cron Runs và Edge Logs. Trạng thái **Đã gửi** tương ứng với email được Resend tiếp nhận. Để xác nhận vào inbox, kiểm tra Gmail giáo viên, thư rác và nhật ký Resend. Nhấn **Trả lời** và kiểm tra người nhận là Gmail học sinh. [Supabase Cron](https://supabase.com/docs/guides/cron), [Supabase Vault](https://supabase.com/docs/guides/database/vault), [Resend Send Email](https://resend.com/docs/api-reference/emails/send-email)

## 6. Sao lưu và khôi phục

Sao lưu database theo chính sách của dự án Supabase. Sao lưu riêng các object trong bốn bucket private, giữ nguyên bucket và đường dẫn. Bản sao PostgreSQL chỉ chứa metadata của object. Giữ bản sao trong nơi lưu trữ có phân quyền, ngoài repository. Trên môi trường phục hồi tách biệt, phục hồi PostgreSQL, các object, cấu hình OAuth, Edge Functions, secret email và lịch Cron. Kiểm tra quyền lớp và mở một tệp nguồn trước khi chuyển người dùng. [Sao lưu Supabase](https://supabase.com/docs/guides/platform/backups)
