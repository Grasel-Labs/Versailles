// The libraries every GNOME desktop already has: the bus the programs talk through, the keyring, and pictures.
#include <libintl.h>
#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#include <libsecret/secret.h>
#include <gcrypt.h>
#include <png.h>
#include <turbojpeg.h>
#include <sys/prctl.h>
#include <sys/socket.h>

// The C library shows them only to who defines _GNU_SOURCE, which a module cannot.
extern int memfd_create(const char *name, unsigned int flags);
extern int pipe2(int ends[2], int flags);
extern int accept4(int server, struct sockaddr *address, socklen_t *size, int flags);

// No other program of the person may read the memory or the files of this one, nor take its descriptors, however the system was set up.
static inline void versailles_keep_to_itself(void) { prctl(PR_SET_DUMPABLE, 0, 0, 0, 0); }

// The keyring. Its functions take a list of any length, which Swift cannot call. Each secret has one name; the errors carry
// no secret.
static const SecretSchema versailles_secret_schema = {
    "dev.versailles.Secret", SECRET_SCHEMA_NONE, {{"name", SECRET_SCHEMA_ATTRIBUTE_STRING}, {NULL, 0}}, 0, 0, 0, 0, 0, 0, 0, 0,
};
// Release with secret_password_free. NULL without an error: there is none with that name.
static inline char *versailles_secret_read(const char *name, GError **error) {
    GError *problem = NULL;
    char *secret = secret_password_lookup_sync(&versailles_secret_schema, NULL, &problem, "name", name, NULL);
    // The person who does not open the keyring gets the same answer as the one who never saved a key: ask whether there is one.
    if (secret == NULL && problem == NULL) {
        GList *found = secret_password_search_sync(&versailles_secret_schema, SECRET_SEARCH_ALL, NULL, &problem, "name", name, NULL);
        if (found != NULL && problem == NULL) problem = g_error_new_literal(SECRET_ERROR, SECRET_ERROR_IS_LOCKED, "locked");
        g_list_free_full(found, g_object_unref);
    }
    if (problem != NULL) g_propagate_error(error, problem);
    return secret;
}
// Why the keyring said no: 1 it is closed, or there is none to ask; 2 the person said no; 0 something else.
static inline int versailles_secret_refusal(const GError *error) {
    if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED)) return 2;
    if (g_error_matches(error, SECRET_ERROR, SECRET_ERROR_IS_LOCKED) || error->domain == G_DBUS_ERROR) return 1;
    return error->domain == G_IO_ERROR || error->domain == G_SPAWN_ERROR ? 1 : 0;
}
static inline gboolean versailles_secret_write(const char *name, const char *label, const char *secret, GError **error) {
    return secret_password_store_sync(&versailles_secret_schema, SECRET_COLLECTION_DEFAULT, label, secret, NULL, error, "name", name, NULL);
}
static inline gboolean versailles_secret_remove(const char *name, GError **error) {
    return secret_password_clear_sync(&versailles_secret_schema, NULL, error, "name", name, NULL);
}
/// Puts an extension among the ones that are on, in the settings of the shell. 0 when there are none.
static inline int versailles_extension_turn_on(const char *extension) {
    // Asking for settings nobody installed ends the program.
    GSettingsSchema *schema = g_settings_schema_source_lookup(g_settings_schema_source_get_default(), "org.gnome.shell", TRUE);
    if (!schema) return 0;
    g_settings_schema_unref(schema);
    GSettings *shell = g_settings_new("org.gnome.shell");
    gchar **on = g_settings_get_strv(shell, "enabled-extensions");
    int done = 1;
    if (!g_strv_contains((const gchar *const *)on, extension)) {
        const guint count = g_strv_length(on);
        on = g_renew(gchar *, on, count + 2);
        on[count] = g_strdup(extension);
        on[count + 1] = NULL;
        done = g_settings_set_strv(shell, "enabled-extensions", (const gchar *const *)on);
        g_settings_sync();
    }
    g_strfreev(on);
    g_object_unref(shell);
    return done;
}

// The digests and the signatures of the sign-in, by the library the keyring already brings. Whoever comes first gets it ready.
static inline void versailles_crypto_ready(void) {
    static gsize is_ready = 0;
    if (!g_once_init_enter(&is_ready)) return;
    if (!gcry_control(GCRYCTL_INITIALIZATION_FINISHED_P)) {
        gcry_check_version(NULL);
        gcry_control(GCRYCTL_INIT_SECMEM, 32768, 0);
        gcry_control(GCRYCTL_INITIALIZATION_FINISHED, 0);
    }
    g_once_init_leave(&is_ready, 1);
}
static inline void versailles_sha256(const void *bytes, size_t count, unsigned char digest[32]) {
    versailles_crypto_ready();
    gcry_md_hash_buffer(GCRY_MD_SHA256, digest, count ? bytes : "", count);
}
/// ECDSA P-256 of a SHA-256 digest: X and Y of the key, and r and s of the signature, 32 bytes each. Only public values too.
static inline int versailles_p256_signed(const unsigned char key[64], const unsigned char digest[32], const unsigned char signature[64]) {
    versailles_crypto_ready();
    unsigned char point[65] = {4};
    memcpy(point + 1, key, 64);
    gcry_mpi_t numbers[3] = {NULL, NULL, NULL};
    const unsigned char *const bytes[3] = {digest, signature, signature + 32};
    int is_valid = 1;
    // As numbers without a sign: the first bit of any of them may be on.
    for (int i = 0; i < 3; ++i) is_valid = is_valid && gcry_mpi_scan(&numbers[i], GCRYMPI_FMT_USG, bytes[i], 32, NULL) == 0;
    gcry_sexp_t public_key = NULL, data = NULL, signed_data = NULL;
    is_valid = is_valid && gcry_sexp_build(&public_key, NULL, "(public-key (ecc (curve \"NIST P-256\") (q %b)))", 65, point) == 0
        && gcry_sexp_build(&data, NULL, "(data (flags raw) (value %m))", numbers[0]) == 0
        && gcry_sexp_build(&signed_data, NULL, "(sig-val (ecdsa (r %m) (s %m)))", numbers[1], numbers[2]) == 0
        && gcry_pk_verify(signed_data, data, public_key) == 0;
    gcry_sexp_release(public_key);
    gcry_sexp_release(data);
    gcry_sexp_release(signed_data);
    for (int i = 0; i < 3; ++i) gcry_mpi_release(numbers[i]);
    return is_valid;
}
/// RSASSA-PKCS1-v1_5 of a SHA-256 digest. Only public values come in here. Anything that is not a yes is a no.
static inline int versailles_rsa_signed(const unsigned char *modulus, int modulus_count, const unsigned char *exponent, int exponent_count,
                                        const unsigned char digest[32], const unsigned char *signature, int signature_count) {
    versailles_crypto_ready();
    gcry_sexp_t key = NULL, data = NULL, signed_data = NULL;
    const int is_valid = gcry_sexp_build(&key, NULL, "(public-key (rsa (n %b) (e %b)))", modulus_count, modulus, exponent_count, exponent) == 0
        && gcry_sexp_build(&data, NULL, "(data (flags pkcs1) (hash sha256 %b))", 32, digest) == 0
        && gcry_sexp_build(&signed_data, NULL, "(sig-val (rsa (s %b)))", signature_count, signature) == 0
        && gcry_pk_verify(signed_data, data, key) == 0;
    gcry_sexp_release(key);
    gcry_sexp_release(data);
    gcry_sexp_release(signed_data);
    return is_valid;
}
