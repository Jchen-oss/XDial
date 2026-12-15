#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int (*check_core)(void);

static void *run_checks(void *unused) {
    for (int round = 0; round < 20; round++) {
        if (check_core() != 0) return (void *)1;
    }
    return NULL;
}

int main(void) {
    alarm(45);
    void *library = dlopen("./libcheck.so", RTLD_NOW | RTLD_LOCAL);
    if (!library || !(check_core = dlsym(library, "XDialCheckCore"))) {
        puts(dlerror());
        return EXIT_FAILURE;
    }
    pthread_t threads[4];
    for (size_t index = 0; index < 4; index++) {
        if (pthread_create(&threads[index], NULL, run_checks, NULL)) return EXIT_FAILURE;
    }
    for (size_t index = 0; index < 4; index++) {
        void *result;
        if (pthread_join(threads[index], &result) || result) return EXIT_FAILURE;
    }
    puts("PASS: 4 threads x 20 core lifecycle checks");
    return EXIT_SUCCESS;
}
