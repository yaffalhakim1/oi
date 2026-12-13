// Every internal link goes through here, so the /oi base path is applied once.
// Callers pass paths as if the site lived at the root, e.g. url('/docs/api/').
export function url(path = '/'): string {
  const base = import.meta.env.BASE_URL.replace(/\/+$/, '');
  const clean = path.replace(/^\/+/, '');
  return clean ? `${base}/${clean}` : `${base}/`;
}

export const repository = 'https://github.com/yaffalhakim1/oi';
