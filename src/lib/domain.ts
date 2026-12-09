export const grades = [6, 7, 8, 9] as const;
export type Grade = typeof grades[number];
export const subjects = { science: 'Khoa học tự nhiên', physics: 'Vật lý', chemistry: 'Hóa học', biology: 'Sinh học' } as const;
export const difficulties = { recognition: 'Nhận biết', understanding: 'Thông hiểu', application: 'Vận dụng', advanced: 'Vận dụng cao' } as const;
export const questionKinds = {
  single: 'Trắc nghiệm một đáp án', multi: 'Trắc nghiệm nhiều đáp án', boolean: 'Đúng / Sai',
  statements: 'Đúng / Sai nhiều mệnh đề', number: 'Trả lời bằng số', text: 'Trả lời ngắn',
  blank: 'Điền vào chỗ trống', match: 'Ghép đôi', essay: 'Tự luận', essay_image: 'Tự luận có ảnh',
} as const;
export const activities = { practice: 'Bài tập tự luyện', exam: 'Bài kiểm tra', assignment: 'Bài tập được giao' } as const;
export const purposes = { ...activities, bank: 'Ngân hàng chưa công bố' } as const;
export type Kind = keyof typeof questionKinds;
export const examSections = {
  multiple_choice: { label: questionKinds.single, kinds: ['single'] },
  true_false: { label: 'Đúng / Sai', kinds: ['statements', 'boolean'] },
  written: { label: 'Trả lời ngắn và tự luận', kinds: ['number', 'text', 'blank', 'essay', 'essay_image'] },
} satisfies Record<string, { label: string; kinds: Kind[] }>;
export type ExamSection = keyof typeof examSections;
export type Difficulty = keyof typeof difficulties;
export type Subject = keyof typeof subjects;
export type ActivityKind = keyof typeof activities;
export type Purpose = keyof typeof purposes;
export type Answer = string | (string | null)[] | { value: string; unit: string } | null;

export type Account = {
  verified: true; id: string; full_name: string; email: string;
  role: 'student' | 'teacher' | 'super_admin'; status: 'pending' | 'active' | 'locked' | 'inactive';
  class_id: string | null; class_name: string | null; grade: Grade | null;
  enrollment_status: 'pending' | 'rejected' | 'approved' | null;
};
export type ClassRoom = { id: string; grade: Grade; name: string; code: string; students: number; archived_at: string | null };
export type Person = { id: string; full_name: string; email: string; status: Account['status']; class_id: string; class_name: string; grade: Grade };
export type Enrollment = Pick<Person, 'id' | 'full_name' | 'email' | 'class_id' | 'class_name'> & { student_id: string; created_at: string };
export type Roster = { members: Person[]; requests: Enrollment[] };
export type Notification = { id: string; title: string; body: string; link: string | null; read_at: string | null; created_at: string; is_class_announcement?: boolean };

export type QuestionData = {
  prompt: string; kind: Kind; difficulty: Difficulty; points: number; options: string[]; right: string[];
  answer: Answer; explanation: string; rubric: string; tolerance: number; unit: string; assets: string[]; issues: string[];
};
export type FileVersion = {
  id: string; source_file_id: string; version: number; original_name: string; format: string;
  size_bytes: number; storage_path: string; status: 'uploading' | 'review' | 'approved' | 'failed';
  warnings: string[]; created_at: string; detected: number; approved: number; needs_review: number;
  question_counts?: Partial<Record<Kind, number>>;
};
export type SourceFile = {
  id: string; title: string; grade: Grade; subject: Subject; topic: string; purpose: Purpose; difficulty: Difficulty;
  archived_at: string | null; created_at: string; classes: { id: string; name: string }[]; versions: FileVersion[];
};
export type ImportItem = { id: string; ordinal: number; source_label: string; draft: QuestionData; disposition: 'approved' | 'skipped' | null };
export type ImportReview = { file: FileVersion; source: SourceFile; items: ImportItem[] };
export type BankQuestion = QuestionData & {
  id: string; revision: number; source_id: string; file_version_id: string; source_title: string; source_label: string;
  source_archived: boolean; grade: Grade; subject: Subject; topic: string; archived_at: string | null; ordinal: number;
};

export type RecipeRow = { kind?: Kind; difficulty?: Difficulty; count: number };
export type ExamRecipeRow = { section: ExamSection; file_version_id: string; kind?: Kind; count: number };
export type PracticeGroup = { id: string; title: string; grade: Grade };
export type Activity = {
  id: string; title: string; description: string; kind: ActivityKind; grade: Grade; mode: 'fixed' | 'random';
  state: 'draft' | 'published' | 'archived'; opens_at: string; closes_at: string | null; duration_minutes: number | null;
  attempt_limit: number; min_items: number; max_items: number; item_count: number; max_score: number; eligible: number;
  allow_late: boolean; allow_question_support: boolean; show_questions: boolean; show_answers: boolean; show_explanations: boolean;
  scores_at: string | null; answers_at: string | null; completion_score: number | null; partial_credit: boolean;
  shuffle_questions: boolean; shuffle_options: boolean; allowed_kinds: Kind[]; recipe: (RecipeRow | ExamRecipeRow)[];
  sectioned?: boolean;
  practice_group_id?: string | null;
  class_ids: string[]; source_ids: string[]; student_ids: string[];
};
export type StudentActivity = Pick<Activity, 'id' | 'title' | 'description' | 'kind' | 'grade' | 'mode' | 'opens_at' | 'closes_at' |
  'duration_minutes' | 'allow_late' | 'min_items' | 'max_items' | 'item_count' | 'attempt_limit' | 'max_score' | 'practice_group_id'> & {
  practice_group_title?: string | null;
  submitted_count?: number;
  has_recipe: boolean; topics: string[]; types: { kind: Kind; difficulty: Difficulty; available: number }[];
};
export type Result = {
  attempt_id: string; score: number; max_score: number; pending: number; correct: number; incorrect: number; blank: number; completed: boolean;
  sent_at?: string | null;
};
export type HistoryEntry = {
  id: string; activity_id: string; title: string; kind: ActivityKind; status: 'working' | 'submitted'; started_at: string;
  deadline_at: string | null; submitted_at: string | null; late: boolean; result: Result | null;
  awaiting_grade?: boolean;
  subjects?: Subject[]; topics?: string[]; student_id?: string; student_name?: string; class_id?: string; class_name?: string;
};
export type AttemptQuestion = {
  id: string; position: number; prompt: string; kind: Kind; unit: string; points: number; assets: string[];
  options: { id: string; label: string }[]; right: { id: string; label: string }[];
  answer: Answer; answer_asset: string | null; revision: number; expected: Answer; explanation: string | null;
  rubric: string | null; awarded: number | null; feedback: string | null;
};
export type Attempt = HistoryEntry & {
  teacher: boolean; can_ask: boolean; max_score: number; grade: Grade; server_now: string; questions: AttemptQuestion[];
  sectioned?: boolean;
  can_send_score?: boolean;
};
export type SupportContext = { activity_id: string; title: string; attempt_id: string; position: number };
export type SupportRecord = {
  id: string; subject: string; message: string; status: 'uploading' | 'queued' | 'processing' | 'sent' | 'failed';
  context: SupportContext | null; student_name: string; class_name: string; created_at: string; attachment: boolean;
};

export const dateFormat = new Intl.DateTimeFormat('vi-VN', { dateStyle: 'short', timeStyle: 'short', timeZone: 'Asia/Ho_Chi_Minh' });
export function date(value: string | null | undefined): string {
  return value ? dateFormat.format(new Date(value)) : '—';
}
export const countFormat = new Intl.NumberFormat('vi-VN', { maximumFractionDigits: 2 });
export function isAnswered(answer: Answer, asset?: string | null): boolean {
  if (asset) return true;
  if (Array.isArray(answer)) return answer.some((value) => value !== null && value.trim() !== '');
  if (typeof answer === 'string') return answer.trim() !== '';
  return Boolean(answer?.value.trim());
}
