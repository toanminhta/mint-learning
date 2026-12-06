import { strToU8, zipSync } from 'fflate';
import * as xlsx from 'xlsx';

export function docxFixture() {
  const lines = ['Câu 1. Nội dung Word kiểm thử', 'A. Dòng A', 'B. Dòng B', 'C. Dòng C', 'D. Dòng D', 'Đáp án: B'];
  return Buffer.from(zipSync({
    '[Content_Types].xml': strToU8('<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="xml" ContentType="application/xml"/><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>'),
    '_rels/.rels': strToU8('<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>'),
    'word/document.xml': strToU8('<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>' +
      lines.map((item) => '<w:p><w:r><w:t>' + item + '</w:t></w:r></w:p>').join('') + '</w:body></w:document>'),
  }));
}
export function excelFixture() {
  const book = xlsx.utils.book_new();
  const sheet = xlsx.utils.aoa_to_sheet([
    ['Câu hỏi', 'Dạng câu', 'A', 'B', 'C', 'D', 'Đáp án'],
    ['Nội dung Excel kiểm thử', 'single', 'Dòng A', 'Dòng B', 'Dòng C', 'Dòng D', 'C'],
  ]);
  xlsx.utils.book_append_sheet(book, sheet, 'Câu hỏi');
  return Buffer.from(xlsx.write(book, { type: 'buffer', bookType: 'xlsx' }));
}
export function pdfFixture() {
  const lines = ['Question 1. PDF fixture prompt', 'A. Alpha', 'B. Beta', 'C. Gamma', 'D. Delta', 'Answer: D'];
  const stream = 'BT /F1 14 Tf 72 740 Td 21 TL ' + lines.map((line, index) => (index ? 'T* ' : '') + '(' + line + ') Tj').join(' ') + ' ET';
  const objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Length ' + stream.length + ' >>\nstream\n' + stream + '\nendstream',
  ];
  let body = '%PDF-1.4\n';
  const entries = ['0000000000 65535 f \n'];
  for (const [i, object] of objects.entries()) {
    entries.push(String(body.length).padStart(10, '0') + ' 00000 n \n');
    body += (i + 1) + ' 0 obj\n' + object + '\nendobj\n';
  }
  return Buffer.from(body + 'xref\n0 6\n' + entries.join('') + 'trailer\n<< /Root 1 0 R /Size 6 >>\nstartxref\n' + body.length + '\n%%EOF\n');
}
