// Shared JSON fetch helpers for the oi HTTP API.

export class ApiError extends Error {
  constructor(
    readonly status: number,
    message: string,
  ) {
    super(message)
  }
}

export async function request<T>(method: string, path: string, body?: unknown): Promise<T> {
  const res = await fetch(path, {
    method,
    credentials: "same-origin",
    headers: body === undefined ? undefined : { "content-type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  })
  const text = await res.text()
  let data: any = null
  try {
    data = text ? JSON.parse(text) : null
  } catch {
    data = text
  }
  if (!res.ok) throw new ApiError(res.status, data?.error ?? (typeof data === "string" && data) ?? res.statusText)
  // every route answers JSON: anything else (a dev server's index.html) is not oi
  if (typeof data !== "object" || data === null) {
    throw new ApiError(502, `${path}: unexpected response (is this oi serve, and up to date?)`)
  }
  return data as T
}

export function query(params: Record<string, string | number | undefined>): string {
  const q = new URLSearchParams()
  for (const [key, value] of Object.entries(params)) {
    if (value === undefined || value === "") continue
    q.set(key, String(value))
  }
  return q.toString()
}
