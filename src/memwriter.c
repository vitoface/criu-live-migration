#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* usage: memwriter <total_MB> <dirty_MB_per_sec> */
int main(int argc, char **argv) {
    long total = atol(argv[1]) * 1024L * 1024L;
    long rate  = atol(argv[2]) * 1024L * 1024L;
    const long PAGE = 4096;
    unsigned int *buf = malloc(total);
    srand(time(NULL));
    for (long i = 0; i < total / 4; i++) buf[i] = rand();
    char *p = (char *)buf;
    long pages_per_tick = rate / PAGE / 100;
    struct timespec ts = {0, 10 * 1000 * 1000};
    long pos = 0, tick = 0;
    for (;;) {
        for (long i = 0; i < pages_per_tick; i++) {
            p[pos]++;
            pos += PAGE;
            if (pos >= total) pos = 0;
        }
        nanosleep(&ts, NULL);
        if (++tick % 100 == 0) {
            FILE *f = fopen("/progress", "w");
            if (f) { fprintf(f, "%ld\n", tick / 100); fclose(f); }
        }
    }
}
