// The part of lib.rt that calls OpenSSL.
//
// The proofs assume that each function here is safe with any arguments, on any threads at once. So the caller holds no
// pointers but numbers, and a number that names nothing does nothing. No function touches a socket.

#include <limits.h>
#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

enum { PLACES = 65536, NAME = 4096 };
enum { MORE = -1, FAILED = -2 };

// A context or a session.
struct place {
    pthread_mutex_t lock;
    SSL_CTX *context;
    SSL *ssl;
    // How often this place was used, which tells its number from those before it.
    uint32_t uses;
};

static struct place places[PLACES] = {[0 ... PLACES - 1] = {.lock = PTHREAD_MUTEX_INITIALIZER}};
static pthread_once_t once = PTHREAD_ONCE_INIT;

// Other threads may go on while the process exits, so OpenSSL mustn't clean up then.
static void start(void) {
    OPENSSL_init_ssl(OPENSSL_INIT_NO_ATEXIT, NULL);
}

static void explain(uint8_t *why, size_t size, const char *text) {
    if (size) {
        size_t length = strlen(text);
        memset(why, 0, size);
        memcpy(why, text, length < size ? length : size);
    }
}

static void explain_last(uint8_t *why, size_t size, const char *otherwise) {
    unsigned long code = ERR_peek_last_error();
    const char *reason = code ? ERR_reason_error_string(code) : NULL;
    explain(why, size, reason ? reason : otherwise);
}

static bool copy(char to[NAME], const uint8_t *from, size_t size) {
    if (size >= NAME || (size && memchr(from, 0, size))) {
        return false;
    }
    if (size) {
        memcpy(to, from, size);
    }
    to[size] = 0;
    return true;
}

// Gives the locked place of a number, or NULL.
static struct place *enter(int64_t number) {
    if (number <= 0) {
        return NULL;
    }
    struct place *place = &places[number % PLACES];
    pthread_mutex_lock(&place->lock);
    if ((place->context || place->ssl) && place->uses == number / PLACES) {
        return place;
    }
    pthread_mutex_unlock(&place->lock);
    return NULL;
}

static struct place *enter_session(int64_t number) {
    struct place *place = enter(number);
    if (place && !place->ssl) {
        pthread_mutex_unlock(&place->lock);
        return NULL;
    }
    return place;
}

static void leave(struct place *place) {
    pthread_mutex_unlock(&place->lock);
}

// Keeps one of the two, and returns its number or 0.
static int64_t keep(SSL_CTX *context, SSL *ssl) {
    for (int i = 0; i < PLACES; i++) {
        struct place *place = &places[i];
        // One that is busy is taken.
        if (pthread_mutex_trylock(&place->lock)) {
            continue;
        }
        int64_t number = 0;
        if (!place->context && !place->ssl && place->uses < UINT32_MAX) {
            place->context = context;
            place->ssl = ssl;
            place->uses++;
            number = (int64_t)place->uses * PLACES + i;
        }
        leave(place);
        if (number) {
            return number;
        }
    }
    return 0;
}

// Gives a key's password. Without one it is empty, as OpenSSL would ask at the terminal otherwise.
static int give_password(char *to, int size, int is_for_writing, void *password) {
    (void)is_for_writing;
    size_t length = strlen(password);
    if (size < 0 || length > (size_t)size) {
        return 0;
    }
    memcpy(to, password, length);
    return (int)length;
}

static bool set(SSL_CTX *context, const char *authorities, const char *folder, const char *certificate,
                const char *key, uint8_t *why, size_t size) {
    if (!SSL_CTX_set_min_proto_version(context, TLS1_2_VERSION)) {
        explain_last(why, size, "OpenSSL doesn't speak TLS 1.2");
        return false;
    }
    SSL_CTX_set_options(context, SSL_OP_NO_RENEGOTIATION);
    if (!*authorities && !*folder && !SSL_CTX_set_default_verify_paths(context)) {
        explain_last(why, size, "the system's authorities can't be read");
        return false;
    }
    if (*authorities && !SSL_CTX_load_verify_file(context, authorities)) {
        explain_last(why, size, "the file of authorities can't be read");
        return false;
    }
    if (*folder && !SSL_CTX_load_verify_dir(context, folder)) {
        explain_last(why, size, "the folder of authorities can't be read");
        return false;
    }
    if (*certificate && SSL_CTX_use_certificate_chain_file(context, certificate) != 1) {
        explain_last(why, size, "the certificate can't be read");
        return false;
    }
    if (*key && (SSL_CTX_use_PrivateKey_file(context, key, SSL_FILETYPE_PEM) != 1 ||
                 (*certificate && SSL_CTX_check_private_key(context) != 1))) {
        explain_last(why, size, "the key can't be read");
        return false;
    }
    return true;
}

// Reads what is to be trusted and used, and returns a number for it, or 0 and why. Empty names are for nothing.
int64_t redis_tls_context(const uint8_t *authorities, size_t authorities_size, const uint8_t *folder,
                          size_t folder_size, const uint8_t *certificate, size_t certificate_size, const uint8_t *key,
                          size_t key_size, const uint8_t *password, size_t password_size, uint8_t *why, size_t size) {
    char names[4][NAME], secret[NAME];
    if (!copy(names[0], authorities, authorities_size) || !copy(names[1], folder, folder_size) ||
        !copy(names[2], certificate, certificate_size) || !copy(names[3], key, key_size) ||
        !copy(secret, password, password_size)) {
        explain(why, size, "a name is too long or has a zero in it");
        return 0;
    }
    pthread_once(&once, start);
    ERR_clear_error();
    int64_t number = 0;
    SSL_CTX *context = SSL_CTX_new(TLS_client_method());
    if (!context) {
        explain_last(why, size, "OpenSSL can't start");
    } else {
        SSL_CTX_set_default_passwd_cb(context, give_password);
        SSL_CTX_set_default_passwd_cb_userdata(context, secret);
        if (set(context, names[0], names[1], names[2], names[3], why, size)) {
            number = keep(context, NULL);
            if (!number) {
                explain(why, size, "there are too many connections");
            }
        }
        SSL_CTX_set_default_passwd_cb_userdata(context, NULL);
        SSL_CTX_set_default_passwd_cb(context, NULL);
        if (!number) {
            SSL_CTX_free(context);
        }
    }
    OPENSSL_cleanse(secret, sizeof secret);
    return number;
}

// Whom the server has to be.
static bool expect(SSL *ssl, const char *host) {
    ASN1_OCTET_STRING *address = a2i_IPADDRESS(host);
    if (address) {
        ASN1_OCTET_STRING_free(address);
        return X509_VERIFY_PARAM_set1_ip_asc(SSL_get0_param(ssl), host);
    }
    SSL_set_hostflags(ssl, X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS);
    return SSL_set1_host(ssl, host) && SSL_set_tlsext_host_name(ssl, host);
}

// Prepares a session with a host, and returns its number, or 0 and why.
int64_t redis_tls_session(int64_t context, const uint8_t *host, size_t host_size, bool is_checked, uint8_t *why,
                          size_t size) {
    char name[NAME];
    if (!host_size || !copy(name, host, host_size)) {
        explain(why, size, "the host's name is empty, too long or has a zero in it");
        return 0;
    }
    struct place *place = enter(context);
    if (!place) {
        explain(why, size, "there is no such context");
        return 0;
    }
    ERR_clear_error();
    SSL *ssl = place->context ? SSL_new(place->context) : NULL;
    leave(place);
    BIO *in = BIO_new(BIO_s_mem()), *out = BIO_new(BIO_s_mem());
    if (!ssl || !in || !out || !expect(ssl, name)) {
        explain_last(why, size, "OpenSSL can't start a session");
        BIO_free(in);
        BIO_free(out);
        SSL_free(ssl);
        return 0;
    }
    // More may come after what is there, so its end isn't the end.
    BIO_set_mem_eof_return(in, -1);
    BIO_set_mem_eof_return(out, -1);
    SSL_set_bio(ssl, in, out);
    SSL_set_verify(ssl, is_checked ? SSL_VERIFY_PEER : SSL_VERIFY_NONE, NULL);
    SSL_set_connect_state(ssl);
    int64_t number = keep(NULL, ssl);
    if (!number) {
        explain(why, size, "there are too many connections");
        SSL_free(ssl);
    }
    return number;
}

// What a call that didn't succeed came to: 0 is the session's end.
static int outcome(SSL *ssl, int result, uint8_t *why, size_t size) {
    int error = SSL_get_error(ssl, result);
    if (error == SSL_ERROR_ZERO_RETURN) {
        return 0;
    }
    if (error == SSL_ERROR_WANT_READ) {
        return MORE;
    }
    long verified = SSL_get_verify_result(ssl);
    if (ERR_GET_REASON(ERR_peek_last_error()) == SSL_R_CERTIFICATE_VERIFY_FAILED && verified != X509_V_OK) {
        char text[256];
        snprintf(text, sizeof text, "the server's certificate is refused: %s", X509_verify_cert_error_string(verified));
        explain(why, size, text);
    } else {
        explain_last(why, size, "the session broke");
    }
    return FAILED;
}

// Returns 1 once the handshake is done.
int redis_tls_shake(int64_t number, uint8_t *why, size_t size) {
    struct place *place = enter_session(number);
    if (!place) {
        return FAILED;
    }
    ERR_clear_error();
    int result = SSL_do_handshake(place->ssl);
    int made = result == 1 ? 1 : outcome(place->ssl, result, why, size);
    leave(place);
    if (!made) {
        explain(why, size, "the server ended the session during the handshake");
        return FAILED;
    }
    return made;
}

// Takes bytes from the server, or returns that there is no room for them.
bool redis_tls_feed(int64_t number, const uint8_t *bytes, size_t count) {
    struct place *place = enter_session(number);
    if (!place) {
        return false;
    }
    size_t done = 0;
    bool is_done = !count || (BIO_write_ex(SSL_get_rbio(place->ssl), bytes, count, &done) && done == count);
    leave(place);
    return is_done;
}

// Gives bytes for the server, and returns how many.
int redis_tls_drain(int64_t number, uint8_t *bytes, size_t count) {
    struct place *place = enter_session(number);
    if (!place) {
        return 0;
    }
    int made = count ? BIO_read(SSL_get_wbio(place->ssl), bytes, count < INT_MAX ? (int)count : INT_MAX) : 0;
    leave(place);
    return made > 0 ? made : 0;
}

// Returns how many bytes were read, or an outcome.
int redis_tls_read(int64_t number, uint8_t *bytes, size_t count, uint8_t *why, size_t size) {
    struct place *place = enter_session(number);
    if (!place || !count) {
        if (place) {
            leave(place);
        }
        explain(why, size, "there is no such session, or no room");
        return FAILED;
    }
    ERR_clear_error();
    int result = SSL_read(place->ssl, bytes, count < INT_MAX ? (int)count : INT_MAX);
    int made = result > 0 ? result : outcome(place->ssl, result, why, size);
    leave(place);
    return made;
}

// Encrypts all the bytes, for which memory always has room.
bool redis_tls_write(int64_t number, const uint8_t *bytes, size_t count, uint8_t *why, size_t size) {
    struct place *place = enter_session(number);
    if (!place) {
        explain(why, size, "there is no such session");
        return false;
    }
    ERR_clear_error();
    size_t done = 0;
    bool is_done = !count || (SSL_write_ex(place->ssl, bytes, count, &done) && done == count);
    if (!is_done) {
        explain_last(why, size, "the session broke");
    }
    leave(place);
    return is_done;
}

// Writes the session's end, if it has begun.
void redis_tls_end(int64_t number) {
    struct place *place = enter_session(number);
    if (place) {
        ERR_clear_error();
        if (SSL_is_init_finished(place->ssl)) {
            SSL_shutdown(place->ssl);
        }
        leave(place);
    }
}

void redis_tls_free(int64_t number) {
    struct place *place = enter(number);
    if (place) {
        SSL_free(place->ssl);
        SSL_CTX_free(place->context);
        place->ssl = NULL;
        place->context = NULL;
        leave(place);
    }
}
