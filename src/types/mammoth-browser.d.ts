declare module 'mammoth/mammoth.browser' {
  type Image = { contentType: string; read(encoding: 'base64'): Promise<string> };
  export const images: { imgElement(transform: (image: Image) => Promise<{ src: string; alt?: string }>): unknown };
  export function convertToHtml(input: { arrayBuffer: ArrayBuffer }, options?: { externalFileAccess?: boolean; convertImage?: unknown }):
    Promise<{ value: string; messages: unknown[] }>;
}
