package dev.oi.android.data.files

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Range parsing, sizes, cache keys and validators. */
class FileDownloadPartsTest {

    @Test
    fun `a full content range parses start, end and total`() {
        val range = ContentRange.parse("bytes 0-1/2048")!!

        assertEquals(0L, range.start)
        assertEquals(1L, range.end)
        assertEquals(2048L, range.total)
    }

    @Test
    fun `a star total leaves the total unknown`() {
        val range = ContentRange.parse("bytes 0-7/*")!!

        assertEquals(0L, range.start)
        assertNull(range.total)
    }

    @Test
    fun `a star range carries only the total`() {
        val range = ContentRange.parse("bytes */100")!!

        assertNull(range.start)
        assertEquals(100L, range.total)
    }

    @Test
    fun `garbage is not a range`() {
        assertNull(ContentRange.parse(null))
        assertNull(ContentRange.parse("items 0-1/10"))
        assertNull(ContentRange.parse("bytes 5-2/10"))
    }

    @Test
    fun `sizes read as short human units`() {
        assertEquals("512 B", formatBytes(512))
        assertEquals("1 KB", formatBytes(1024))
        assertEquals("1.5 MB", formatBytes(1536L * 1024))
        assertEquals("2 GB", formatBytes(2L * 1024 * 1024 * 1024))
    }

    @Test
    fun `validators round trip through the sidecar text`() {
        val validators = FileValidators(etag = "\"12-ab\"", lastModified = "Fri, 19 Dec 2026 10:00:00 GMT")

        val decoded = FileValidators.decode(validators.encode())

        assertEquals(validators, decoded)
    }

    @Test
    fun `an empty validator set encodes to nothing and deletes the sidecar`() {
        assertEquals("", FileValidators().encode())
        assertEquals(true, FileValidators.decode("").isEmpty)
    }

    @Test
    fun `the cache path depends on location and relative path`() {
        val dir = java.io.File(System.getProperty("java.io.tmpdir"), "oi-cache-test")
        val cache = FileCache(dir)

        val one = cache.file(FileTarget("/home/me/a", "same.txt", "same.txt"))
        val two = cache.file(FileTarget("/home/me/b", "same.txt", "same.txt"))

        assertEquals("same.txt", one.name)
        assertEquals(FileCache.DIR_NAME, one.parentFile.parentFile.name)
        assertEquals(false, one == two)
    }

    @Test
    fun `a cache file name is sanitized but keeps its extension`() {
        assertEquals("a_b.pdf", FileCache.sanitize("a?b.pdf"))
        assertEquals("file", FileCache.sanitize("   "))
    }

    @Test
    fun `the read url carries path and cwd`() {
        val url = dev.oi.android.data.remote.FilesApi.readUrl(
            "http://192.168.1.20:4096",
            FileTarget("/home/me/project", "src/main.kt", "main.kt"),
        )

        // OkHttp percent-encodes the query values; the server decodes them
        // before it resolves the path.
        assertEquals(
            "http://192.168.1.20:4096/v1/fs/read?path=src%2Fmain.kt&cwd=%2Fhome%2Fme%2Fproject",
            url,
        )
    }
}
