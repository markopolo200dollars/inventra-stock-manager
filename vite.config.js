import { defineConfig } from 'vite';
const githubPages = process.env.GITHUB_ACTIONS === 'true';
export default defineConfig({
  base: githubPages ? '/inventra-stock-manager/' : '/',
  build: { outDir: 'dist', emptyOutDir: true },
});

