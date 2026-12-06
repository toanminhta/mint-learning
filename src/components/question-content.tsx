import { lazy, Suspense, useEffect, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import { signedUrl } from '../lib/api';

const MathRender = lazy(() => import('./math-render'));
export function MathText({ value }: { value: string }) {
  const split = value.split(/(\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\$\$[\s\S]+?\$\$|(?<!\\)\$[^$\n]+?(?<!\\)\$)/g);
  return <span className="math-text">{split.map((chunk, index) => {
    if (index % 2 === 0) return <span key={index}>{chunk}</span>;
    const displayMode = chunk.startsWith('$$') || chunk.startsWith('\\[');
    const delimiter = chunk.startsWith('$') && !displayMode ? 1 : 2;
    return <Suspense key={index} fallback={<span>{chunk}</span>}>
      <MathRender expression={chunk.slice(delimiter, -delimiter)} displayMode={displayMode} />
    </Suspense>;
  })}</span>;
}
export function PrivateImage({ path, bucket = 'mint-assets', alt = 'Hình minh họa câu hỏi' }: { path: string; bucket?: string; alt?: string }) {
  const result = useQuery({
    queryKey: ['private-image', bucket, path], queryFn: () => signedUrl(bucket, path), staleTime: 65_000,
    refetchInterval: 70_000, retry: 1,
  });
  return result.data ? <img src={result.data} alt={alt} className="question-image" loading="lazy" referrerPolicy="no-referrer" />
    : result.isError ? <small className="muted">Không mở được hình minh họa.</small> : <small className="muted">Đang tải hình…</small>;
}
export function LocalImage({ blob }: { blob: Blob }) {
  const [src, setSrc] = useState('');
  useEffect(() => {
    const url = URL.createObjectURL(blob);
    setSrc(url);
    return () => URL.revokeObjectURL(url);
  }, [blob]);
  return src ? <img className="question-image" src={src} alt="Hình trích xuất từ tệp" /> : null;
}

export async function cleanImage(file: File): Promise<{ data: Blob; extension: 'png' | 'jpg' }> {
  if (!['image/png', 'image/jpeg'].includes(file.type) || !file.size || file.size > 2 * 1024 * 1024) {
    throw new Error('Chỉ hỗ trợ ảnh PNG hoặc JPEG tối đa 2 MB.');
  }
  const image = await createImageBitmap(file).catch(() => { throw new Error('Không đọc được nội dung ảnh.'); });
  try {
    const scale = Math.min(1, 1800 / Math.max(image.width, image.height));
    const canvas = document.createElement('canvas');
    canvas.width = Math.max(1, Math.round(image.width * scale));
    canvas.height = Math.max(1, Math.round(image.height * scale));
    const context = canvas.getContext('2d');
    if (!context) throw new Error('Trình duyệt chưa hỗ trợ xử lý ảnh.');
    context.drawImage(image, 0, 0, canvas.width, canvas.height);
    const blob = await new Promise<Blob | null>((complete) => canvas.toBlob(complete, file.type, 0.88));
    if (!blob || blob.size > 2 * 1024 * 1024) throw new Error('Ảnh đã xử lý vượt quá 2 MB. Hãy giảm kích thước ảnh.');
    return { data: blob, extension: file.type === 'image/png' ? 'png' : 'jpg' };
  } finally {
    image.close();
  }
}
