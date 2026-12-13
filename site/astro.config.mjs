import { defineConfig } from 'astro/config';

// GitHub Pages serves the repository under /oi.
export default defineConfig({
  site: 'https://yaffalhakim1.github.io',
  base: '/oi',
  output: 'static',
  trailingSlash: 'always',
  build: {
    format: 'directory',
    inlineStylesheets: 'always',
  },
  devToolbar: { enabled: false },
});
