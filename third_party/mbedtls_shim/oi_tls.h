/* The C surface Zig calls. No mbedTLS types leak through this header. */
#ifndef OI_TLS_H
#define OI_TLS_H

#include <stddef.h>

typedef struct oi_tls oi_tls;

enum {
    OI_TLS_OK = 0,
    OI_TLS_WANT_READ = 1,
    OI_TLS_WANT_WRITE = 2,
    OI_TLS_CLOSED = 3,
    OI_TLS_ERROR = -1
};

oi_tls *oi_tls_new(const unsigned char *cert_pem, size_t cert_len,
                   const unsigned char *key_pem, size_t key_len,
                   char *err, size_t err_len);
void oi_tls_free(oi_tls *t);
size_t oi_tls_feed(oi_tls *t, const unsigned char *in, size_t len);
size_t oi_tls_take(oi_tls *t, unsigned char *out, size_t max);
size_t oi_tls_pending_out(oi_tls *t);
int oi_tls_handshake(oi_tls *t);
int oi_tls_write(oi_tls *t, const unsigned char *in, size_t len, size_t *consumed);
int oi_tls_read(oi_tls *t, unsigned char *out, size_t max);
const char *oi_tls_error_text(oi_tls *t);

#endif /* OI_TLS_H */
