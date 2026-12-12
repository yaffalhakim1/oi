/* The TLS front end for oi's OpenTunnel client.
 *
 * The bridge carries opaque bytes, so this file turns those bytes into a TLS
 * session and hands back the decrypted stream. It is deliberately a thin C
 * surface over mbedTLS so the Zig side never sees mbedTLS types:
 *
 *   oi_tls *t = oi_tls_new(cert_pem, cert_len, key_pem, key_len, err, err_len);
 *   oi_tls_feed(t, bytes_from_the_bridge, n);      // ciphertext in
 *   while (oi_tls_handshake(t) == OI_TLS_WANT) {   // 0 when the handshake is done
 *       n = oi_tls_take(t, out, sizeof out);       // ciphertext out
 *       // send `out[0..n]` over the bridge
 *   }
 *   oi_tls_write(t, http_bytes, n);                // plaintext to the local daemon
 *   n = oi_tls_read(t, buf, sizeof buf);           // plaintext from the daemon
 *
 * No sockets, no threads, no globals: one context per bridge connection, all
 * I/O through the two buffers. That keeps the Zig side in control of timing and
 * makes the whole thing testable without a network.
 */

#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "oi_tls.h"

#ifdef _WIN32
#include <windows.h>
#include <bcrypt.h>
#endif

#include "mbedtls/ssl.h"
#include "mbedtls/entropy.h"
#include "mbedtls/ctr_drbg.h"
#include "mbedtls/x509_crt.h"
#include "mbedtls/pk.h"
#include "mbedtls/error.h"
#include "mbedtls/version.h"

#define OI_TLS_BUF 65536

typedef struct oi_tls {
    mbedtls_ssl_context ssl;
    mbedtls_ssl_config conf;
    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context drbg;
    mbedtls_x509_crt cert;
    mbedtls_pk_context key;
    int ready;

    unsigned char in[OI_TLS_BUF];
    size_t in_len;
    size_t in_pos;
    unsigned char out[OI_TLS_BUF];
    size_t out_len;
    size_t out_pos;

    char err[192];
} oi_tls;

/* ---- entropy ---------------------------------------------------------------- */

int mbedtls_hardware_poll(void *data, unsigned char *output, size_t len, size_t *olen)
{
    (void)data;
#ifdef _WIN32
    if (BCryptGenRandom(NULL, output, (ULONG)len, BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0) {
        *olen = 0;
        return -1;
    }
    *olen = len;
    return 0;
#else
    (void)output;
    (void)len;
    *olen = 0;
    return -1;
#endif
}

/* ---- buffers ---------------------------------------------------------------- */

static int bio_send(void *ctx, const unsigned char *buf, size_t len)
{
    oi_tls *t = (oi_tls *)ctx;
    size_t room = OI_TLS_BUF - t->out_len;
    if (room == 0) return MBEDTLS_ERR_SSL_WANT_WRITE;
    if (len > room) len = room;
    memcpy(t->out + t->out_len, buf, len);
    t->out_len += len;
    return (int)len;
}

static int bio_recv(void *ctx, unsigned char *buf, size_t len)
{
    oi_tls *t = (oi_tls *)ctx;
    size_t avail = t->in_len - t->in_pos;
    if (avail == 0) return MBEDTLS_ERR_SSL_WANT_READ;
    if (len > avail) len = avail;
    memcpy(buf, t->in + t->in_pos, len);
    t->in_pos += len;
    if (t->in_pos == t->in_len) {
        t->in_pos = 0;
        t->in_len = 0;
    }
    return (int)len;
}

static void set_err(oi_tls *t, const char *what, int code)
{
    if (t->err[0] == 0) {
        t->err[0] = 0;
        mbedtls_strerror(code, t->err, sizeof t->err - 32);
        size_t used = strlen(t->err);
        if (used < sizeof t->err - 1) {
            snprintf(t->err + used, sizeof t->err - used, " (%s: rc=%d)", what, code);
        }
    }
}

/* ---- public surface ---------------------------------------------------------- */

oi_tls *oi_tls_new(const unsigned char *cert_pem, size_t cert_len,
                   const unsigned char *key_pem, size_t key_len,
                   char *err, size_t err_len)
{
    if (err != NULL && err_len > 0) err[0] = 0;
    oi_tls *t = (oi_tls *)calloc(1, sizeof(oi_tls));
    if (t == NULL) {
        if (err != NULL && err_len > 0) snprintf(err, err_len, "out of memory");
        return NULL;
    }
    mbedtls_ssl_init(&t->ssl);
    mbedtls_ssl_config_init(&t->conf);
    mbedtls_entropy_init(&t->entropy);
    mbedtls_ctr_drbg_init(&t->drbg);
    mbedtls_x509_crt_init(&t->cert);
    mbedtls_pk_init(&t->key);

    int rc;
    if ((rc = mbedtls_ctr_drbg_seed(&t->drbg, mbedtls_entropy_func, &t->entropy,
                                    (const unsigned char *)"oi-tunnel", 9)) != 0) {
        set_err(t, "ctr_drbg_seed", rc);
        goto fail;
    }
    /* One buffer holds the leaf and the chain: mbedtls parses PEM sequences. */
    /* A positive return counts certificates that failed while the rest parsed.
     * The chain is usable as long as at least one certificate is present. */
    rc = mbedtls_x509_crt_parse(&t->cert, cert_pem, cert_len);
    if (rc < 0) {
        set_err(t, "x509_crt_parse", rc);
        goto fail;
    }
    if (t->cert.version == 0) {
        if (err != NULL && err_len > 0) snprintf(err, err_len, "no certificate parsed");
        goto fail;
    }
    /* The key is a NUL-terminated PEM block; mbedtls wants the length with it. */
    if ((rc = mbedtls_pk_parse_key(&t->key, key_pem, key_len, NULL, 0,
                                   mbedtls_ctr_drbg_random, &t->drbg)) != 0) {
        set_err(t, "pk_parse_key", rc);
        goto fail;
    }
    if ((rc = mbedtls_ssl_config_defaults(&t->conf, MBEDTLS_SSL_IS_SERVER,
                                          MBEDTLS_SSL_TRANSPORT_STREAM,
                                          MBEDTLS_SSL_PRESET_DEFAULT)) != 0) {
        set_err(t, "config_defaults", rc);
        goto fail;
    }
    mbedtls_ssl_conf_rng(&t->conf, mbedtls_ctr_drbg_random, &t->drbg);
    /* Visitors are not authenticated with client certificates: the public URL
     * is the only gate, and the daemon checks its own bearer token. */
    mbedtls_ssl_conf_authmode(&t->conf, MBEDTLS_SSL_VERIFY_NONE);
    if ((rc = mbedtls_ssl_conf_own_cert(&t->conf, &t->cert, &t->key)) != 0) {
        set_err(t, "conf_own_cert", rc);
        goto fail;
    }
    if ((rc = mbedtls_ssl_setup(&t->ssl, &t->conf)) != 0) {
        set_err(t, "ssl_setup", rc);
        goto fail;
    }
    mbedtls_ssl_set_bio(&t->ssl, t, bio_send, bio_recv, NULL);
    /* Rehandshake and tickets are off: one connection, one session. */
    t->ready = 1;
    return t;

fail:
    if (err != NULL && err_len > 0) snprintf(err, err_len, "%s", t->err);
    oi_tls_free(t);
    return NULL;
}

void oi_tls_free(oi_tls *t)
{
    if (t == NULL) return;
    mbedtls_ssl_free(&t->ssl);
    mbedtls_ssl_config_free(&t->conf);
    mbedtls_ctr_drbg_free(&t->drbg);
    mbedtls_entropy_free(&t->entropy);
    mbedtls_x509_crt_free(&t->cert);
    mbedtls_pk_free(&t->key);
    free(t);
}

/* Ciphertext from the bridge. Returns how many bytes were accepted, which is
 * less than len only when the buffer is full: the caller then drains with
 * oi_tls_take and feeds the rest. */
size_t oi_tls_feed(oi_tls *t, const unsigned char *in, size_t len)
{
    if (t == NULL || !t->ready) return 0;
    /* Drop the consumed prefix so the room check is meaningful. */
    if (t->in_pos > 0) {
        size_t left = t->in_len - t->in_pos;
        memmove(t->in, t->in + t->in_pos, left);
        t->in_len = left;
        t->in_pos = 0;
    }
    size_t room = OI_TLS_BUF - t->in_len;
    if (len > room) len = room;
    memcpy(t->in + t->in_len, in, len);
    t->in_len += len;
    return len;
}

size_t oi_tls_take(oi_tls *t, unsigned char *out, size_t max)
{
    if (t == NULL) return 0;
    size_t avail = t->out_len - t->out_pos;
    if (avail == 0) return 0;
    if (max < avail) {
        memcpy(out, t->out + t->out_pos, max);
        t->out_pos += max;
        return max;
    }
    memcpy(out, t->out + t->out_pos, avail);
    t->out_pos = t->out_len = 0;
    return avail;
}

size_t oi_tls_pending_out(oi_tls *t)
{
    if (t == NULL) return 0;
    return t->out_len - t->out_pos;
}

int oi_tls_handshake(oi_tls *t)
{
    if (t == NULL || !t->ready) return OI_TLS_ERROR;
    if (mbedtls_ssl_is_handshake_over(&t->ssl)) {
        return t->out_len > t->out_pos ? OI_TLS_WANT_WRITE : OI_TLS_OK;
    }
    int rc = mbedtls_ssl_handshake(&t->ssl);
    if (rc == 0) return t->out_len > t->out_pos ? OI_TLS_WANT_WRITE : OI_TLS_OK;
    if (rc == MBEDTLS_ERR_SSL_WANT_READ) {
        return t->out_len > t->out_pos ? OI_TLS_WANT_WRITE : OI_TLS_WANT_READ;
    }
    if (rc == MBEDTLS_ERR_SSL_WANT_WRITE) return OI_TLS_WANT_WRITE;
    set_err(t, "handshake", rc);
    return OI_TLS_ERROR;
}

int oi_tls_write(oi_tls *t, const unsigned char *in, size_t len, size_t *consumed)
{
    /* mbedtls_ssl_write may take part of the buffer and then report WANT_WRITE.
     * The caller must know how far it got, or it retries the whole slice and
     * encrypts the same bytes twice (a corrupted response on the bridge). */
    if (consumed != NULL) *consumed = 0;
    if (t == NULL || !t->ready) return OI_TLS_ERROR;
    size_t off = 0;
    while (off < len) {
        int rc = mbedtls_ssl_write(&t->ssl, in + off, len - off);
        if (rc == MBEDTLS_ERR_SSL_WANT_WRITE || rc == MBEDTLS_ERR_SSL_WANT_READ) {
            if (consumed != NULL) *consumed = off;
            return rc == MBEDTLS_ERR_SSL_WANT_WRITE ? OI_TLS_WANT_WRITE : OI_TLS_WANT_READ;
        }
        if (rc < 0) {
            set_err(t, "write", rc);
            if (consumed != NULL) *consumed = off;
            return OI_TLS_ERROR;
        }
        off += (size_t)rc;
    }
    if (consumed != NULL) *consumed = off;
    return OI_TLS_OK;
}

/* Decrypted application bytes. Returns the count, 0 for "nothing yet", or a
 * negative OI_TLS_* state. */
int oi_tls_read(oi_tls *t, unsigned char *out, size_t max)
{
    if (t == NULL || !t->ready) return OI_TLS_ERROR;
    int rc = mbedtls_ssl_read(&t->ssl, out, max);
    if (rc > 0) return rc;
    if (rc == 0) return OI_TLS_CLOSED;
    if (rc == MBEDTLS_ERR_SSL_WANT_READ) return 0;
    if (rc == MBEDTLS_ERR_SSL_WANT_WRITE) return OI_TLS_WANT_WRITE;
    if (rc == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY) return OI_TLS_CLOSED;
    if (rc == MBEDTLS_ERR_SSL_CONN_EOF) return OI_TLS_CLOSED;
    set_err(t, "read", rc);
    return OI_TLS_ERROR;
}

/* The last error text, or "" when none was recorded. */
const char *oi_tls_error_text(oi_tls *t)
{
    if (t == NULL) return "";
    return t->err;
}
