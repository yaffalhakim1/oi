/* Minimal mbedTLS configuration for the OpenTunnel front end.
 *
 * What we need: a TLS 1.2 server that presents an ECDSA P-256 leaf plus chain
 * over a memory transport (the bridge WebSocket supplies the bytes).
 *
 * What we deliberately leave out: TLS 1.3, client certificates, sessions,
 * tickets, DTLS, PSK, RSA key exchange, sockets. Every omission is a smaller
 * attack surface and a smaller binary.
 */
#ifndef OI_MBEDTLS_CONFIG_H
#define OI_MBEDTLS_CONFIG_H

#define MBEDTLS_PLATFORM_C

#define MBEDTLS_AES_C
#define MBEDTLS_GCM_C
#define MBEDTLS_CIPHER_C
#define MBEDTLS_CIPHER_MODE_CBC
#define MBEDTLS_CIPHER_MODE_CTR

#define MBEDTLS_MD_C
#define MBEDTLS_SHA1_C
#define MBEDTLS_SHA224_C
#define MBEDTLS_SHA256_C
#define MBEDTLS_SHA384_C
#define MBEDTLS_SHA512_C
#define MBEDTLS_BASE64_C

#define MBEDTLS_BIGNUM_C
#define MBEDTLS_ECP_C
#define MBEDTLS_ECP_DP_SECP256R1_ENABLED
#define MBEDTLS_ECDSA_C
#define MBEDTLS_ECDH_C
#define MBEDTLS_ASN1_PARSE_C
#define MBEDTLS_ASN1_WRITE_C
#define MBEDTLS_OID_C

#define MBEDTLS_PEM_PARSE_C
#define MBEDTLS_PEM_WRITE_C
#define MBEDTLS_PK_C
#define MBEDTLS_PK_PARSE_C
#define MBEDTLS_PK_WRITE_C

#define MBEDTLS_X509_USE_C
#define MBEDTLS_X509_CRT_PARSE_C

#define MBEDTLS_SSL_TLS_C
#define MBEDTLS_SSL_SRV_C
#define MBEDTLS_SSL_PROTO_TLS1_2
#define MBEDTLS_KEY_EXCHANGE_ECDHE_ECDSA_ENABLED
#define MBEDTLS_SSL_SERVER_NAME_INDICATION

#define MBEDTLS_CTR_DRBG_C
#define MBEDTLS_ENTROPY_C
#define MBEDTLS_ENTROPY_HARDWARE_ALT
#define MBEDTLS_NO_PLATFORM_ENTROPY

#define MBEDTLS_ERROR_C
#define MBEDTLS_VERSION_C

/* The shim supplies the entropy hook (MBEDTLS_ENTROPY_HARDWARE_ALT). */

#endif /* OI_MBEDTLS_CONFIG_H */
