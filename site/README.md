# oi site

Landing page and documentation for oi. Built with Astro. Plain CSS, no UI framework.

## Run

```sh
bun install
bun run dev      # http://localhost:4321/oi/
bun run build    # output in site/dist
bun run preview  # serve site/dist on http://localhost:4321/oi/
```

The site is published at `https://yaffalhakim1.github.io/oi`. The `base` path is
`/oi`, so every internal link goes through `url()` in `src/lib/urls.ts`. Do not
write a bare `/docs/` href in a component. Call `url('/docs/')` instead.

## Files

```text
site/
  astro.config.mjs          site URL, base path, build format
  pages.example.yml         copy to .github/workflows/pages.yml
  public/.nojekyll          keeps GitHub Pages from running Jekyll
  public/favicon.svg
  src/
    content.config.ts       docs collection schema
    content/docs/*.md       one markdown file per docs page
    layouts/Base.astro      head, header, footer, theme and copy scripts
    layouts/DocsLayout.astro  sidebar and docs body
    pages/index.astro       landing page
    pages/docs/index.astro  docs landing page, lists every page
    pages/docs/[slug].astro renders a docs page
    components/             header, footer, terminal mock, install block
    lib/urls.ts             base path helper and repository URL
    styles/global.css       design tokens and shared styles
```

## Write a docs page

Each page is one markdown file in `src/content/docs/`. The file name becomes the
URL slug, so `permission-rules.md` is served at `/oi/docs/permission-rules/`.

```md
---
title: Permission rules
summary: Allow, ask, and deny rules for tools and paths.
order: 7
---

Body text comes here.
```

The sidebar reads the collection and sorts pages by `order`. To add a page, add a
file and pick the next free `order` value. The landing page lists every entry, so
no other file needs to change.

## Deployment

The workflow cannot live in this folder. Copy `pages.example.yml` to
`.github/workflows/pages.yml` in the repository root. In the repository
settings, set Pages source to "GitHub Actions".
