import { defineConfig, loadEnv } from 'vite';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';

const publicVariables = ['VITE_SUPABASE_URL', 'VITE_SUPABASE_PUBLISHABLE_KEY'];

function validateConnection(mode: string) {
  const env = loadEnv(mode, process.cwd(), publicVariables);
  const url = env.VITE_SUPABASE_URL?.trim();
  const key = env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim();

  if (!url && !key && mode !== 'pages') return;
  if (!url || !key) {
    throw new Error('Cần cả VITE_SUPABASE_URL và VITE_SUPABASE_PUBLISHABLE_KEY.');
  }
  if (!/^sb_publishable_[a-zA-Z0-9_-]+$/.test(key)) {
    throw new Error('VITE_SUPABASE_PUBLISHABLE_KEY phải là khóa công khai sb_publishable_.');
  }
  if (!URL.canParse(url)) {
    throw new Error('VITE_SUPABASE_URL không hợp lệ.');
  }
  const endpoint = new URL(url);
  const host = endpoint.hostname.replace(/\.$/, '');
  const loopback = host === 'localhost' || host.endsWith('.localhost') || host === '[::1]' ||
    host === '0.0.0.0' || /^127\./.test(host);
  const allowedProtocol = endpoint.protocol === 'https:' ||
    (mode !== 'pages' && loopback && endpoint.protocol === 'http:');
  if (!allowedProtocol || endpoint.username || endpoint.password || endpoint.search || endpoint.hash ||
      (mode === 'pages' && loopback)) {
    throw new Error('VITE_SUPABASE_URL phải là URL API hợp lệ. GitHub Pages yêu cầu HTTPS và một máy chủ Supabase có thể truy cập từ Internet.');
  }
}

export default defineConfig(({ mode }) => {
  const standalone = mode === 'standalone';
  if (!standalone) validateConnection(mode);
  return {
    base: './',
    envDir: standalone ? false : undefined,
    envPrefix: standalone ? [] : publicVariables,
    plugins: [react(), tailwindcss()],
  };
});
