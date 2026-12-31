import { describe, expect, test } from "bun:test"
import {
  FILE_HREF_PREFIX,
  fileHref,
  fileRefFromHref,
  fileReferenceFromInlineCode,
  fileReferenceFromLink,
  fromInlineCode,
  fromLink,
  mentions,
  withLocation,
} from "../src/files/parse"
import { fileTarget } from "../src/files/target"
import { fromServerPath, kindOf, makeReference, mimeOf, typeLabel } from "../src/files/reference"

describe("inline code", () => {
  test("a source path in inline code is a file", () => {
    const ref = fromInlineCode("src/main.kt")
    expect(ref).not.toBeNull()
    expect(ref!.path).toBe("src/main.kt")
    expect(ref!.name).toBe("main.kt")
    expect(ref!.kind).toBe("text")
  })

  test("a video path is a video file", () => {
    const ref = fromInlineCode("demo.mp4")
    expect(ref).not.toBeNull()
    expect(ref!.kind).toBe("video")
  })

  test("a trailing line number is split off", () => {
    const ref = fromInlineCode("app/Main.kt:42")
    expect(ref).not.toBeNull()
    expect(ref!.path).toBe("app/Main.kt")
    expect(ref!.line).toBe(42)
  })

  test("an api route is not a file", () => {
    expect(fromInlineCode("/v1/fs/read")).toBeNull()
  })

  test("a command flag is not a file", () => {
    expect(fromInlineCode("--port")).toBeNull()
  })

  test("a call with arguments is not a file", () => {
    expect(fromInlineCode("Files.read(path)")).toBeNull()
  })

  test("an identifier is not a file", () => {
    expect(fromInlineCode("sessionDirectory")).toBeNull()
  })

  test("a web url in inline code is not a file", () => {
    expect(fromInlineCode("https://example.com/a.md")).toBeNull()
  })

  test("a bare word with an unknown extension is not a file", () => {
    expect(fromInlineCode("v1.2")).toBeNull()
  })

  test("a member access with a data suffix is not a file", () => {
    expect(fromInlineCode("Config.json")).toBeNull()
    expect(fromInlineCode("Package.Lock")).toBeNull()
  })

  test("a bare known file name with an extension is a file", () => {
    expect(fromInlineCode("README.md")?.name).toBe("README.md")
  })

  test("the alias is the same function", () => {
    expect(fileReferenceFromInlineCode).toBe(fromInlineCode)
  })
})

describe("markdown links", () => {
  test("a relative link destination is a file", () => {
    const ref = fromLink("reports/summary.pdf")
    expect(ref).not.toBeNull()
    expect(ref!.path).toBe("reports/summary.pdf")
    expect(ref!.kind).toBe("pdf")
  })

  test("a web link is not a file", () => {
    expect(fromLink("https://example.com/a.pdf")).toBeNull()
  })

  test("a fragment anchor is not a file", () => {
    expect(fromLink("#section")).toBeNull()
  })

  test("a link with a query is stripped to the file", () => {
    expect(fromLink("notes.md?raw=1")?.path).toBe("notes.md")
  })

  test("a hash line anchor becomes the line", () => {
    const ref = fromLink("src/main.kt#L42")
    expect(ref).not.toBeNull()
    expect(ref!.path).toBe("src/main.kt")
    expect(ref!.line).toBe(42)
  })

  test("a hash line range keeps the first line", () => {
    expect(fromLink("src/main.kt#L42-L50")?.line).toBe(42)
  })

  test("a file url with windows drive drops the leading slash", () => {
    expect(fromLink("file:///C:/Users/kit/report.pdf")?.path).toBe("C:/Users/kit/report.pdf")
  })

  test("a file url on localhost is a file", () => {
    expect(fromLink("file://localhost/home/me/a.md")?.path).toBe("/home/me/a.md")
  })

  test("a file url on a remote host is not a file", () => {
    expect(fromLink("file://server/share/a.md")).toBeNull()
  })

  test("a percent encoded name is decoded", () => {
    expect(fromLink("my%20notes.md")?.path).toBe("my notes.md")
  })

  test("a malformed percent escape keeps the raw path", () => {
    expect(fromLink("my%2notes.md")?.path).toBe("my%2notes.md")
  })

  test("a home path keeps its tilde", () => {
    expect(fromLink("~/notes.md")?.path).toBe("~/notes.md")
  })

  test("backslashes become forward slashes", () => {
    expect(fromLink("src\\main.kt")?.path).toBe("src/main.kt")
  })

  test("a scheme that is not a file is rejected", () => {
    expect(fromLink("mailto:someone@example.com")).toBeNull()
    expect(fromLink("?raw=1")).toBeNull()
    expect(fromLink("//host/a.md")).toBeNull()
  })

  test("the alias is the same function", () => {
    expect(fileReferenceFromLink).toBe(fromLink)
  })
})

describe("withLocation", () => {
  test("a colon column suffix is dropped", () => {
    const ref = withLocation("src/main.kt:42:7")
    expect(ref?.path).toBe("src/main.kt")
    expect(ref?.line).toBe(42)
  })

  test("a bare root, tilde or dot segment yields nothing", () => {
    expect(withLocation("/")).toBeNull()
    expect(withLocation("~")).toBeNull()
    expect(withLocation(".")).toBeNull()
    expect(withLocation("..")).toBeNull()
    expect(withLocation("")).toBeNull()
  })
})

describe("mentions", () => {
  test("at paths in prompt text become references", () => {
    const refs = mentions("look at @src/a.kt and @docs/b.md")
    expect(refs.map((ref) => ref.path)).toEqual(["src/a.kt", "docs/b.md"])
  })

  test("an email address is not a mention", () => {
    expect(mentions("write to someone@example.com")).toHaveLength(0)
  })

  test("a duplicate mention appears once", () => {
    expect(mentions("@src/a.kt and again @src/a.kt")).toHaveLength(1)
  })

  test("a quoted path keeps its spaces", () => {
    expect(mentions('open @"my notes.md" now')[0]?.path).toBe("my notes.md")
  })

  test("trailing punctuation is trimmed", () => {
    expect(mentions("see @docs/b.md.")[0]?.path).toBe("docs/b.md")
  })

  test("a mention inside brackets counts", () => {
    expect(mentions("(@src/a.kt)")[0]?.path).toBe("src/a.kt")
  })
})

describe("file links", () => {
  test("a reference round-trips through a link with spaces and a line", () => {
    const ref = makeReference("docs/my notes.md", 42)
    const href = fileHref(ref)
    expect(href.startsWith(FILE_HREF_PREFIX)).toBe(true)
    const back = fileRefFromHref(href)
    expect(back?.path).toBe("docs/my notes.md")
    expect(back?.line).toBe(42)
  })

  test("a link with no line round-trips", () => {
    const back = fileRefFromHref(fileHref(makeReference("src/main.kt")))
    expect(back?.path).toBe("src/main.kt")
    expect(back?.line).toBeUndefined()
  })

  test("a plain destination falls through to the link parser", () => {
    expect(fileRefFromHref("reports/summary.pdf")?.name).toBe("summary.pdf")
  })

  test("a file link with no path is null", () => {
    expect(fileRefFromHref(FILE_HREF_PREFIX)).toBeNull()
    expect(fileRefFromHref(`${FILE_HREF_PREFIX}line=4`)).toBeNull()
  })
})

describe("server paths and labels", () => {
  test("a server path builds a reference with the server mime", () => {
    const ref = fromServerPath("/home/me/project/clip.mov", "clip.mov", "video/mp4")
    expect(ref).not.toBeNull()
    expect(ref!.name).toBe("clip.mov")
    expect(ref!.kind).toBe("video")
    expect(ref!.mime).toBe("video/mp4")
  })

  test("a server path with no name uses the file name", () => {
    const ref = fromServerPath("/home/me/project/src/main.kt")
    expect(ref?.name).toBe("main.kt")
    expect(ref?.kind).toBe("text")
  })

  test("an empty server path is null", () => {
    expect(fromServerPath("   ")).toBeNull()
  })

  test("an extension picks the chip label", () => {
    expect(typeLabel("a.pdf", kindOf("a.pdf"))).toBe("PDF")
    expect(typeLabel("a.mp4", kindOf("a.mp4"))).toBe("Video · MP4")
    expect(kindOf("a.kt")).toBe("text")
  })

  test("a picker attachment name gets a type label without a reference", () => {
    const pdfMime = "application/pdf"
    expect(typeLabel("report.pdf", kindOf("report.pdf", pdfMime), pdfMime)).toBe("PDF")
    const pngMime = mimeOf("shot.png")
    expect(typeLabel("shot.png", kindOf("shot.png", pngMime), pngMime)).toBe("PNG image")
  })
})

describe("file targets", () => {
  const project = "/home/me/project"

  test("a relative path inside the session folder uses the session folder", () => {
    const target = fileTarget("src/main.kt", project)
    expect(target).toEqual({ cwd: project, path: "src/main.kt", name: "main.kt" })
  })

  test("an absolute path inside the session folder is shortened", () => {
    const target = fileTarget("/home/me/project/src/main.kt", project)
    expect(target?.cwd).toBe(project)
    expect(target?.path).toBe("src/main.kt")
  })

  test("an absolute path outside the session folder uses its parent folder", () => {
    const target = fileTarget("/tmp/shot.png", project)
    expect(target?.cwd).toBe("/tmp")
    expect(target?.path).toBe("shot.png")
  })

  test("a dot-dot path is normalized before the split", () => {
    const target = fileTarget("src/../docs/a.md", project)
    expect(target?.cwd).toBe(project)
    expect(target?.path).toBe("docs/a.md")
  })

  test("a home path guesses the home folder from the session folder", () => {
    const target = fileTarget("~/notes.md", project)
    expect(target?.cwd).toBe("/home/me")
    expect(target?.path).toBe("notes.md")
  })

  test("a home path uses the explicit home folder", () => {
    const target = fileTarget("~/notes.md", project, "/Users/kit")
    expect(target?.cwd).toBe("/Users/kit")
    expect(target?.path).toBe("notes.md")
  })

  test("an unusable home folder falls back to the guess", () => {
    const target = fileTarget("~/notes.md", project, "kit")
    expect(target?.cwd).toBe("/home/me")
  })

  test("a home path with no home folder fails cleanly", () => {
    expect(fileTarget("~/notes.md", "")).toBeNull()
  })

  test("a relative path with no session folder fails cleanly", () => {
    expect(fileTarget("src/main.kt", "")).toBeNull()
  })

  test("a windows path inside a windows session stays relative", () => {
    const target = fileTarget("C:\\project\\src\\main.kt", "C:/project")
    expect(target?.cwd).toBe("C:/project")
    expect(target?.path).toBe("src/main.kt")
  })

  test("a windows path outside the session uses its parent folder", () => {
    const target = fileTarget("D:\\work\\a.pdf", "C:/project")
    expect(target?.cwd).toBe("D:/work")
    expect(target?.path).toBe("a.pdf")
  })

  test("a windows home path uses the explicit home folder", () => {
    const target = fileTarget("~/notes.md", "C:/Users/kit/project", "D:\\home\\kit")
    expect(target?.cwd).toBe("D:/home/kit")
    expect(target?.path).toBe("notes.md")
  })

  test("a windows home path guesses the home folder", () => {
    const target = fileTarget("~/notes.md", "C:/Users/kit/project")
    expect(target?.cwd).toBe("C:/Users/kit")
    expect(target?.path).toBe("notes.md")
  })

  test("a windows relative path joins the session folder", () => {
    const target = fileTarget("src/main.kt", "C:\\project")
    expect(target?.cwd).toBe("C:\\project")
    expect(target?.path).toBe("src/main.kt")
  })

  test("a bare slash is not a readable target", () => {
    expect(fileTarget("/", project)).toBeNull()
  })

  test("a tilde alone is not a readable target", () => {
    expect(fileTarget("~", project)).toBeNull()
  })

  test("a slash path on a windows session sits on the session drive", () => {
    const target = fileTarget("/tmp/a.log", "C:/project")
    expect(target?.cwd).toBe("C:/tmp")
    expect(target?.path).toBe("a.log")
  })

  test("a windows path on a posix session uses its own parent", () => {
    const target = fileTarget("D:/work/a.pdf", "/home/me/project")
    expect(target?.cwd).toBe("D:/work")
    expect(target?.path).toBe("a.pdf")
  })

  test("a server path becomes a target on the session folder", () => {
    const ref = fromServerPath("/home/me/project/src/main.kt")
    expect(ref).not.toBeNull()
    const target = fileTarget(ref!.path, project)
    expect(target).toEqual({ cwd: project, path: "src/main.kt", name: "main.kt" })
  })
})
