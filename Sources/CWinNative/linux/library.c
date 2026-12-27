// The engine of the voices is downloaded to a folder of the person and runs inside the app: only the files this app knows are loaded.
#define _GNU_SOURCE
#include "versailles_win_native.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <gio/gio.h>
#include <pthread.h>
#include <sys/mman.h>
#include <sys/sendfile.h>
#include <sys/stat.h>
#include <unistd.h>

// A copy in memory that does not change any more. -1 when it is not the file of `sha256`.
static int sealed_copy(const char *path, const char *name, const char *sha256) {
    const ssize_t largest = 256 << 20;
    // Something that is no file must not hold the voices waiting.
    const int file = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    struct stat found_there;
    if (file < 0) return -1;
    if (fstat(file, &found_there) != 0 || !S_ISREG(found_there.st_mode) || found_there.st_size >= largest) {
        close(file);
        return -1;
    }
    const int copy = memfd_create(name, MFD_CLOEXEC | MFD_ALLOW_SEALING);
    ssize_t size = 0, count = -1;
    while (copy >= 0 && size < largest && (count = sendfile(copy, file, NULL, 1 << 24)) > 0) size += count;
    close(file);
    // Sealed first and read after: what was read is what is loaded.
    int is_known = count == 0 && fcntl(copy, F_ADD_SEALS, F_SEAL_WRITE | F_SEAL_GROW | F_SEAL_SHRINK | F_SEAL_SEAL) == 0;
    if (is_known) {
        char place[32], found[65];
        g_snprintf(place, sizeof place, "/proc/self/fd/%d", copy);
        is_known = versailles_win_sha256(place, found) && g_str_equal(found, sha256);
    }
    if (is_known) return copy;
    if (copy >= 0) close(copy);
    return -1;
}

void *versailles_linux_library(const char *folder, const char *name, const char *sha256) {
    static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
    // By hash. The code of one stays mapped until the app ends, so its file is read once, and two folders share it.
    static GHashTable *loaded;
    if (!folder || !name || !sha256) return NULL;
    pthread_mutex_lock(&mutex);
    if (!loaded) loaded = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    void *library = g_hash_table_lookup(loaded, sha256);
    char *path = library ? NULL : g_build_filename(folder, name, NULL);
    const int copy = path ? sealed_copy(path, name, sha256) : -1;
    g_free(path);
    if (copy >= 0) {
        char place[32];
        g_snprintf(place, sizeof place, "/proc/self/fd/%d", copy);
        library = dlopen(place, RTLD_NOW | RTLD_LOCAL);
        // It stays open: with its number free, the next library would come by the same path and be taken for this one.
        if (library) g_hash_table_insert(loaded, g_strdup(sha256), library); else close(copy);
    }
    pthread_mutex_unlock(&mutex);
    return library;
}
