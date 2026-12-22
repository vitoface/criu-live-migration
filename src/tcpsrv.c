/* TCP 計數伺服器：每收到一行就回一個遞增的數字
   用法: tcpsrv <記憶體MB> <每秒改寫MB> <實驗編號>   (參數都可省略)
   回覆格式: "<實驗編號> <數字>"，讓客戶端知道這筆屬於哪一次實驗 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <pthread.h>
#include <netinet/in.h>
#include <sys/socket.h>

static long total, rate;

static void *dirty(void *arg) {
    (void)arg;
    if (total == 0) return NULL;
    const long PAGE = 4096;
    unsigned int *buf = malloc(total);
    srand(time(NULL));
    for (long i = 0; i < total / 4; i++) buf[i] = rand();
    char *p = (char *)buf;
    long pages_per_tick = rate / PAGE / 100, pos = 0;
    struct timespec ts = {0, 10 * 1000 * 1000};
    for (;;) {
        for (long i = 0; i < pages_per_tick; i++) {
            p[pos]++; pos += PAGE; if (pos >= total) pos = 0;
        }
        nanosleep(&ts, NULL);
    }
}

int main(int argc, char **argv) {
    total = (argc > 1 ? atol(argv[1]) : 0) * 1024L * 1024L;
    rate  = (argc > 2 ? atol(argv[2]) : 0) * 1024L * 1024L;
    const char *run = argc > 3 ? argv[3] : "-";
    pthread_t t; pthread_create(&t, NULL, dirty, NULL);

    int s = socket(AF_INET, SOCK_STREAM, 0), one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a = {0};
    a.sin_family = AF_INET; a.sin_port = htons(5000); a.sin_addr.s_addr = INADDR_ANY;
    bind(s, (struct sockaddr *)&a, sizeof a);
    listen(s, 1);
    for (;;) {
        int c = accept(s, NULL, NULL);
        if (c < 0) continue;
        long n = 0; char buf[256], out[128];
        for (;;) {
            ssize_t r = read(c, buf, sizeof buf);
            if (r <= 0) break;
            n++;
            int k = snprintf(out, sizeof out, "%s %ld\n", run, n);
            if (write(c, out, k) < 0) break;
        }
        close(c);
    }
}
