import katex from 'katex';
import 'katex/dist/katex.min.css';

export default function MathRender({ expression, displayMode }: { expression: string; displayMode: boolean }) {
  const html = katex.renderToString(expression, { throwOnError: false, trust: false, displayMode, maxExpand: 200, maxSize: 15 });
  return <span dangerouslySetInnerHTML={{ __html: html }} />;
}
