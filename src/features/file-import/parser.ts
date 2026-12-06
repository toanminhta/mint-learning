import { unzipSync } from 'fflate';
import { difficulties } from '../../lib/domain';
import type { Answer, Difficulty, Kind, QuestionData } from '../../lib/domain';

export const MAX_FILE = 10 * 1024 * 1024;
export const MAX_QUESTIONS = 500;
export const acceptSource = '.docx,.pdf,.xlsx,.csv,.txt,.json';
export type Extracted = { ordinal: number; source: string; data: QuestionData };
export type ParsedFile = { items: Extracted[]; warnings: string[]; images: Map<string, Blob> };
type Row = Record<string, unknown>;
const marker = /\bMINTINLINEIMAGE[0-9]+\b/g;

function cue(value: string): string {
  return value.toLocaleLowerCase('vi').normalize('NFD').replace(/\p{M}/gu, '').replace(/đ/g, 'd')
    .replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, '');
}
function string(value: unknown): string {
  return typeof value === 'string' ? value.trim() : typeof value === 'number' || typeof value === 'boolean' ? String(value) : '';
}
function cells(value: unknown): string[] {
  return Array.isArray(value) ? value.map(string).filter(Boolean) : string(value).split('|').map((part) => part.trim()).filter(Boolean);
}
const aliases: Record<string, Kind> = {
  single: 'single', trac_nghiem: 'single', trac_nghiem_mot_dap_an: 'single', mcq: 'single',
  multi: 'multi', nhieu_dap_an: 'multi', trac_nghiem_nhieu_dap_an: 'multi', boolean: 'boolean', dung_sai: 'boolean',
  statements: 'statements', dung_sai_nhieu_menh_de: 'statements', number: 'number', tra_loi_bang_so: 'number', so: 'number',
  text: 'text', tra_loi_ngan: 'text', blank: 'blank', dien_vao_cho_trong: 'blank', match: 'match', ghep_doi: 'match',
  essay: 'essay', tu_luan: 'essay', essay_image: 'essay_image', tu_luan_co_anh: 'essay_image',
};
function truth(value: string): string | null {
  const text = cue(value);
  if (['true', 'dung', 'd', 't', '1'].includes(text)) return 'true';
  if (['false', 'sai', 's', 'f', '0'].includes(text)) return 'false';
  return null;
}
export function decodeAnswer(kind: Kind, value: unknown): Answer {
  const text = string(value);
  const array = Array.isArray(value) ? value.map(string) : text.split(/[|,;\s]+/).filter(Boolean);
  const letter = (token: string) => /^[a-p]$/i.test(token) ? String(token.toUpperCase().charCodeAt(0) - 65) : /^\d{1,2}$/.test(token) ? token : null;
  if (kind === 'single') return letter(text);
  if (kind === 'multi' || kind === 'match') return array.length ? array.map(letter) : null;
  if (kind === 'boolean') return truth(text);
  if (kind === 'statements') return array.length ? array.map(truth) : null;
  if (kind === 'number') return text || null;
  if (kind === 'text' || kind === 'blank') return cells(value).length ? cells(value) : null;
  return null;
}
export function encodeAnswer(kind: Kind, value: Answer): string {
  const show = (item: string | null) => item === null ? '' : kind === 'boolean' || kind === 'statements' ? (item === 'true' ? 'Đúng' : 'Sai')
    : ['single', 'multi', 'match'].includes(kind) && /^\d+$/.test(item) ? String.fromCharCode(65 + Number(item)) : item;
  if (Array.isArray(value)) return value.map(show).join(' | ');
  return typeof value === 'string' ? show(value) : '';
}
function difficulty(value: unknown, fallback: Difficulty): Difficulty {
  const candidate = cue(string(value));
  const found = Object.entries(difficulties).find(([key, label]) => key === candidate || cue(label) === candidate);
  return found ? found[0] as Difficulty : fallback;
}
function first(row: Row, ...keys: string[]): unknown {
  return keys.map((key) => row[key]).find((value) => value !== undefined && value !== '');
}
function parseRow(raw: Row, fallback: Difficulty): QuestionData {
  const row = Object.fromEntries(Object.entries(raw).map(([key, value]) => [cue(key), value]));
  const issues = Array.isArray(row.issues) ? row.issues.map(string) : [];
  let options = cells(first(row, 'options', 'phuong_an', 'menh_de', 'cot_trai'));
  if (!options.length) options = 'abcdefgh'.split('').map((letter) => string(row[letter])).filter(Boolean);
  const right = cells(first(row, 'right', 'right_options', 'cot_phai'));
  const given = string(first(row, 'kind', 'type', 'dang_cau', 'loai', 'loai_cau'));
  const answer = first(row, 'answer', 'dap_an');
  const kind = aliases[cue(given)] ?? (options.length ? (typeof answer === 'string' && /^[A-H](?:[,|; ]+[A-H])+$/i.test(answer) ? 'multi' : 'single') : 'text');
  if (given && !aliases[cue(given)]) issues.push('Chưa nhận diện được dạng câu ghi trong nguồn.');
  if (!given && !options.length) issues.push('Hãy xác nhận dạng câu hoặc chọn Tự luận nếu phù hợp.');
  const promptRaw = string(first(row, 'prompt', 'question', 'cau_hoi', 'noi_dung'));
  const assets = Array.from(new Set([promptRaw, ...options, ...right].flatMap((value) => value.match(marker) ?? []))).slice(0, 4);
  const prompt = promptRaw.replace(marker, '').replace(/[ \t]+\n/g, '\n').trim();
  if (!prompt) issues.push('Nội dung câu bị thiếu hoặc đọc không được.');
  const dollars = prompt.match(/(?<!\\)\$/g)?.length ?? 0;
  if (dollars % 2 !== 0 || /\uFFFD|\\(?:frac|sqrt)\b(?!\s*\{)/.test(prompt)) issues.push('Kiểm tra ký tự và công thức trong câu hỏi.');
  if ((kind === 'single' && options.length !== 4) || (['multi', 'statements', 'match'].includes(kind) && options.length < 2))
    issues.push('Số phương án hoặc mệnh đề đọc được chưa phù hợp.');
  const decoded = decodeAnswer(kind, answer);
  if ((!decoded || (Array.isArray(decoded) && decoded.some((value) => value === null))) && kind !== 'essay' && kind !== 'essay_image')
    issues.push('Chưa tìm thấy đáp án hợp lệ trong nguồn.');
  const numeric = (value: unknown, defaultValue: number) => {
    const text = string(value);
    const number = Number(text.replace(',', '.'));
    return text && Number.isFinite(number) ? number : defaultValue;
  };
  return {
    kind, prompt, options: options.map((value) => value.replace(marker, '').trim()), right: right.map((value) => value.replace(marker, '').trim()),
    difficulty: difficulty(first(row, 'difficulty', 'do_kho'), fallback),
    answer: decoded, points: numeric(first(row, 'points', 'diem'), 1), tolerance: numeric(first(row, 'tolerance', 'sai_so'), 0),
    unit: string(first(row, 'unit', 'don_vi')), explanation: string(first(row, 'explanation', 'loi_giai')),
    rubric: string(first(row, 'rubric', 'tieu_chi_cham')), assets, issues,
  };
}

const startQuestion = /^\s*(?:Câu(?:\s+hỏi)?|Question|Q)\s*(\d{1,5})\s*[:.)\u2013-]?\s*(.*)$/i;
const answerLine = /^\s*(?:Đáp\s*án|Answer)\s*[:=]\s*(.*)$/i;
const explanationLine = /^\s*(?:Lời\s*giải|Giải\s*thích)\s*:\s*(.*)$/i;
const optionLine = /^\s*([A-Ha-h])[.)]\s+(.+)$/;
export function parseText(content: string, fallback: Difficulty = 'recognition'): Extracted[] {
  const rows: { number: string; lines: string[] }[] = [];
  const answerKeys = new Map<string, string>();
  let current: typeof rows[number] | undefined;
  let answerSection = false;
  for (const line of content.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').split('\n')) {
    if (/^\s*(?:bảng\s+)?(?:đáp án|answer key)\s*[:\s-]*$/i.test(line) && (rows.length > 0 || !current)) {
      answerSection = true;
      continue;
    }
    if (answerSection) {
      const keys = line.matchAll(/(?:Câu\s*)?(\d+)\s*[\s:.)=-]+\s*([A-H](?:[|,;]\s*[A-H])?)(?=\s|$)/gi);
      for (const key of keys) answerKeys.set(String(Number(key[1])), key[2]);
      continue;
    }
    const match = startQuestion.exec(line);
    if (match) {
      current = { number: match[1], lines: [match[2]] };
      rows.push(current);
    } else if (current) current.lines.push(line);
  }
  return rows.map(({ number, lines }, index) => {
    const options: string[] = [];
    const promptParts: string[] = [];
    const explanations: string[] = [];
    let answer = answerKeys.get(String(Number(number))) ?? '';
    let kind = '';
    let mode: 'prompt' | 'options' | 'explanation' = 'prompt';
    for (const line of lines) {
      const key = answerLine.exec(line);
      const solution = explanationLine.exec(line);
      const type = /^\s*(?:Dạng câu|Loại câu|Type)\s*:\s*(.*)$/i.exec(line);
      if (type) { kind = type[1]; continue; }
      if (key) { answer = key[1]; continue; }
      if (solution) { explanations.push(solution[1]); mode = 'explanation'; continue; }
      if (mode === 'explanation') { explanations.push(line); continue; }
      const pieces = line.split(/\s+(?=[A-H][.)]\s)/g);
      for (const segment of pieces) {
        const option = optionLine.exec(segment);
        if (option) {
          const position = option[1].toUpperCase().charCodeAt(0) - 65;
          if (position === options.length) { options.push(option[2]); mode = 'options'; continue; }
        }
        if (mode === 'options' && options.length && segment.trim() && !marker.test(segment)) {
          options[options.length - 1] += '\n' + segment.trim();
        } else {
          promptParts.push(segment);
        }
        marker.lastIndex = 0;
      }
    }
    return { ordinal: index + 1, source: 'Câu ' + number + ' · Mục ' + (index + 1),
      data: parseRow({ prompt: promptParts.join('\n'), options, answer, kind, explanation: explanations.join('\n') }, fallback) };
  });
}
function tableRows(rows: unknown[][], label: string, fallback: Difficulty): Extracted[] {
  const head = rows.findIndex((row) => row.some((x) => ['cau_hoi', 'noi_dung', 'question', 'prompt'].includes(cue(string(x)))));
  if (head < 0) return [];
  const headers = rows[head].map(string);
  return rows.slice(head + 1).flatMap((row, index) => {
    if (!row.some((cell) => string(cell))) return [];
    const object = Object.fromEntries(headers.map((name, column) => [name, row[column]]));
    return [{ ordinal: index + 1, source: label + ' · Dòng ' + (head + index + 2), data: parseRow(object, fallback) }];
  });
}

function checkedArchive(bytes: Uint8Array, required: string): boolean {
  let size = 0;
  let files = 0;
  let found = false;
  if (bytes[0] !== 0x50 || bytes[1] !== 0x4b) throw new Error('Nội dung tệp không đúng định dạng Word hoặc Excel.');
  const selected = unzipSync(bytes, { filter: ({ name, originalSize, size: compressed }) => {
    files += 1;
    size += originalSize;
    if (files > 2500 || size > 55 * 1024 * 1024 || originalSize > 24 * 1024 * 1024 ||
        (originalSize > 1024 * 1024 && originalSize / Math.max(1, compressed) > 500)) throw new Error('Cấu trúc tệp vượt giới hạn xử lý.');
    if (/vbaProject[.]bin$/i.test(name)) throw new Error('Tệp có macro không được hỗ trợ.');
    if (name === required) found = true;
    return required === 'word/document.xml' && name === required;
  } });
  if (!found) throw new Error('Tệp không có cấu trúc đúng của định dạng đã chọn.');
  const document = selected[required];
  return Boolean(document && /<m:oMath(?:Para)?\b/.test(new TextDecoder().decode(document)));
}

async function readWord(bytes: Uint8Array<ArrayBuffer>, fallback: Difficulty, images: Map<string, Blob>, warnings: string[]): Promise<Extracted[]> {
  if (checkedArchive(bytes, 'word/document.xml')) warnings.push('Word có công thức dựng sẵn. Đối chiếu các biểu thức và sửa ký hiệu trong phần duyệt.');
  const mammoth = await import('mammoth/mammoth.browser');
  const extracted = await mammoth.convertToHtml({ arrayBuffer: bytes.buffer }, {
    externalFileAccess: false,
    convertImage: mammoth.images.imgElement(async (image) => {
      if (!['image/png', 'image/jpeg'].includes(image.contentType) || images.size >= 80) {
        warnings.push('Có hình Word cần kiểm tra hoặc đính kèm thủ công.');
        return { src: '' };
      }
      const raw = await image.read('base64');
      if (raw.length > 2 * 1024 * 1024 * 4 / 3) { warnings.push('Có hình Word vượt giới hạn 2 MB.'); return { src: '' }; }
      const id = 'MINTINLINEIMAGE' + images.size;
      images.set(id, new Blob([Uint8Array.from(atob(raw), (character) => character.charCodeAt(0))], { type: image.contentType }));
      return { src: '', alt: id };
    }),
  });
  const template = document.createElement('template');
  template.innerHTML = extracted.value;
  template.content.querySelectorAll('img').forEach((image) => image.replaceWith(document.createTextNode(' ' + image.alt + ' ')));
  template.content.querySelectorAll('br').forEach((element) => element.replaceWith('\n'));
  const fromTables: Extracted[] = [];
  for (const [index, table] of Array.from(template.content.querySelectorAll('table')).entries()) {
    const imported = tableRows(Array.from(table.rows, (row) => Array.from(row.cells, (cell) => cell.textContent ?? '')), 'Bảng ' + (index + 1), fallback);
    if (imported.length) { fromTables.push(...imported); table.remove(); }
    else warnings.push('Có bảng Word không theo cấu trúc mẫu. Kiểm tra nội dung khi duyệt.');
  }
  const text = Array.from(template.content.querySelectorAll('p,li,h1,h2,h3,h4,h5,h6'))
    .filter((element) => !element.querySelector('p,li')).map((element) => element.textContent ?? '').join('\n');
  if (extracted.messages.length) warnings.push('Bộ đọc Word báo ' + extracted.messages.length + ' mục định dạng cần đối chiếu.');
  return [...parseText(text, fallback), ...fromTables];
}

async function readPdf(bytes: Uint8Array<ArrayBuffer>, fallback: Difficulty, warnings: string[]): Promise<Extracted[]> {
  if (new TextDecoder().decode(bytes.subarray(0, 8)).slice(0, 5) !== '%PDF-') throw new Error('Nội dung tệp không phải PDF.');
  const pdf = await import('pdfjs-dist');
  const worker = await import('pdfjs-dist/build/pdf.worker.min.mjs?url');
  pdf.GlobalWorkerOptions.workerSrc = worker.default;
  const load = pdf.getDocument({ data: bytes, disableFontFace: true });
  try {
    const doc = await load.promise;
    if (doc.numPages > 200) throw new Error('Mỗi tệp PDF tối đa 200 trang. Hãy chia thành nhiều tệp.');
    const pages: string[] = [];
    const withoutText: number[] = [];
    let imagesFound = false;
    for (let pageNumber = 1; pageNumber <= doc.numPages; pageNumber++) {
      const page = await doc.getPage(pageNumber);
      const content = await page.getTextContent();
      const operations = await page.getOperatorList();
      imagesFound ||= operations.fnArray.some((op) => op === pdf.OPS.paintImageXObject || op === pdf.OPS.paintInlineImageXObject);
      let lastY: number | undefined;
      let text = '';
      for (const item of content.items) {
        if (!('str' in item)) continue;
        if (lastY !== undefined && Math.abs(item.transform[5] - lastY) > 2 && !text.endsWith('\n')) text += '\n';
        text += item.str + (item.hasEOL ? '\n' : ' ');
        lastY = item.transform[5];
      }
      if (!text.trim()) withoutText.push(pageNumber);
      pages.push(text);
      page.cleanup();
    }
    if (withoutText.length) warnings.push('Không có lớp văn bản ở trang ' + withoutText.join(', ') + '. Hãy xuất PDF có chữ hoặc chuyển qua OCR trước khi nhập.');
    if (imagesFound) warnings.push('PDF có hình. Hãy đối chiếu bố cục và đính kèm hình cần thiết tại câu hỏi.');
    return parseText(pages.join('\n'), fallback);
  } finally {
    await load.destroy();
  }
}

export async function parseFile(file: File, fallback: Difficulty = 'recognition'): Promise<ParsedFile> {
  const ext = file.name.split('.').at(-1)?.toLowerCase();
  if (!ext || !acceptSource.split(',').includes('.' + ext)) throw new Error('Chọn tệp DOCX, PDF, XLSX, CSV, TXT hoặc JSON.');
  if (!file.size || file.size > MAX_FILE) throw new Error('Tệp cần có nội dung và dung lượng tối đa 10 MB.');
  const bytes = new Uint8Array(await file.arrayBuffer());
  const warnings: string[] = [];
  const images = new Map<string, Blob>();
  let items: Extracted[];
  if (ext === 'docx') items = await readWord(bytes, fallback, images, warnings);
  else if (ext === 'pdf') items = await readPdf(bytes, fallback, warnings);
  else if (ext === 'xlsx') {
    checkedArchive(bytes, 'xl/workbook.xml');
    const xlsx = await import('xlsx');
    const workbook = xlsx.read(bytes, { type: 'array', bookVBA: false, cellFormula: false, cellHTML: false });
    items = workbook.SheetNames.flatMap((name) => {
      const sheet = workbook.Sheets[name];
      if (!sheet['!ref']) return [];
      const area = xlsx.utils.decode_range(sheet['!ref']);
      if (area.e.r - area.s.r > 6000 || area.e.c - area.s.c > 200) throw new Error('Bảng Excel có phạm vi quá lớn.');
      const result = tableRows(xlsx.utils.sheet_to_json<unknown[]>(sheet, { header: 1, raw: false, defval: '' }), name, fallback);
      if (!result.length) warnings.push('Trang tính ' + name + ' thiếu cột Câu hỏi hoặc chưa có dữ liệu.');
      return result;
    });
  } else {
    let text: string;
    try { text = new TextDecoder('utf-8', { fatal: true }).decode(bytes); }
    catch { throw new Error('Hãy lưu tệp văn bản với mã hóa UTF-8.'); }
    if (text.includes('\0')) throw new Error('Tệp không phải văn bản hợp lệ.');
    if (ext === 'csv') {
      const { default: Papa } = await import('papaparse');
      const result = Papa.parse<string[]>(text, { skipEmptyLines: 'greedy' });
      if (result.errors.some((error) => error.type === 'Quotes')) warnings.push('Có hàng CSV lỗi dấu nháy. Đối chiếu dữ liệu trước khi duyệt.');
      items = tableRows(result.data, 'CSV', fallback);
    } else if (ext === 'json') {
      const decoded: unknown = JSON.parse(text);
      const rows: unknown = decoded && typeof decoded === 'object' && 'questions' in decoded ? decoded.questions : decoded;
      if (!Array.isArray(rows)) throw new Error('JSON cần là mảng câu hỏi hoặc có trường questions.');
      items = rows.map((value: unknown, index: number) => ({
        ordinal: index + 1, source: 'JSON · Mục ' + (index + 1),
        data: parseRow(value && typeof value === 'object' && !Array.isArray(value) ? value as Row : {}, fallback),
      }));
    } else items = parseText(text, fallback);
  }
  if (!items.length) warnings.push('Chưa nhận diện được câu hỏi. Dùng tiêu đề “Câu 1.” trong văn bản hoặc cột “Câu hỏi” trong bảng.');
  if (items.length > MAX_QUESTIONS) throw new Error('Đã phát hiện ' + items.length + ' mục. Hãy chia tệp để mỗi lần nhập tối đa 500 câu.');
  const numbered = items.flatMap((item) => {
    const match = /^Câu (\d+) ·/.exec(item.source);
    return match ? [Number(match[1])] : [];
  });
  if (numbered[0] === 1 && numbered.every((value, index) => index === 0 || value > numbered[index - 1])) {
    const highest = numbered.at(-1) ?? 0;
    const gapCount = highest - numbered.length;
    if (gapCount > 0) warnings.push('Chuỗi đánh số có ' + gapCount + ' vị trí bị khuyết từ câu 1 đến câu ' + highest +
      '. Đối chiếu các câu chưa đọc được hoặc đánh số không liên tục trong tệp gốc.');
  }
  const frequency = new Map<string, number>();
  const keyOf = (item: Extracted) => item.data.prompt.trim().replace(/\s+/g, ' ').toLocaleLowerCase('vi').normalize('NFC');
  for (const item of items) frequency.set(keyOf(item), (frequency.get(keyOf(item)) ?? 0) + 1);
  items.forEach((item, index) => {
    item.ordinal = index + 1;
    if (item.data.prompt && (frequency.get(keyOf(item)) ?? 0) > 1) item.data.issues.push('Trùng nội dung với câu khác trong tệp.');
  });
  return { items, warnings: Array.from(new Set(warnings)), images };
}
