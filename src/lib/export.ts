type Cell = string | number | boolean | null;
type Table = Cell[][];

export async function exportExcel(name: string, rows: Table) {
  const xlsx = await import('xlsx');
  const book = xlsx.utils.book_new();
  xlsx.utils.book_append_sheet(book, xlsx.utils.aoa_to_sheet(rows), 'MinT Learning');
  xlsx.writeFile(book, name + '.xlsx', { compression: true });
}
export function exportCsv(name: string, rows: Table) {
  const escape = (cell: Cell) => {
    const text = String(cell ?? '');
    const safe = typeof cell === 'string' && /^[\s]*[=+\-@\t\r]/.test(text) ? "'" + text : text;
    return '"' + safe.replaceAll('"', '""') + '"';
  };
  const content = '\ufeff' + rows.map((row) => row.map(escape).join(',')).join('\r\n');
  const url = URL.createObjectURL(new Blob([content], { type: 'text/csv;charset=utf-8' }));
  const anchor = document.createElement('a');
  anchor.href = url;
  anchor.download = name + '.csv';
  anchor.click();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
}
