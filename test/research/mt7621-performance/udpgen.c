/* Research-only UDP packet generator with optional IPv4 record-route options.
 *
 * Usage:
 *   udpgen <dst_ip> <dst_port> <payload_len> <duration_s> <target_pps> <options:0|1>
 *          [src_ip] [src_port]
 *
 * target_pps 0 means send as fast as the socket accepts. The optional IP
 * record-route option makes the packet HNAT-ineligible on the vendor ER-X
 * parser; the no-option mode is the matched HNAT control. The program reports
 * the socket-accepted count; the actual wire rate is measured at the ER-X.
 *
 * Build: gcc -O2 -Wall -Wextra -o udpgen udpgen.c
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define BATCH 64

static double now_sec(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

int main(int argc, char **argv)
{
    if (argc < 7) {
        fprintf(stderr,
                "usage: %s <dst_ip> <dst_port> <payload_len> <duration_s> "
                "<target_pps> <options:0|1> [src_ip] [src_port]\n",
                argv[0]);
        return 2;
    }

    const char *dst_ip = argv[1];
    int dst_port = atoi(argv[2]);
    int payload_len = atoi(argv[3]);
    double duration = atof(argv[4]);
    double target_pps = atof(argv[5]);
    int use_options = atoi(argv[6]);
    const char *src_ip = argc > 7 ? argv[7] : "198.51.100.2";
    int src_port = argc > 8 ? atoi(argv[8]) : 9999;

    if (payload_len <= 0 || duration <= 0 || target_pps < 0) {
        fprintf(stderr, "invalid payload/duration/rate\n");
        return 2;
    }

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        perror("socket");
        return 1;
    }

    int sndbuf = 4 * 1024 * 1024;
    (void)setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sndbuf, sizeof(sndbuf));

    if (use_options) {
        unsigned char opt[7] = {7, 7, 4, 0, 0, 0, 0}; /* IPOPT_RR, 7 bytes */
        if (setsockopt(fd, IPPROTO_IP, IP_OPTIONS, opt, sizeof(opt)) < 0) {
            perror("IP_OPTIONS");
            return 1;
        }
    }

    struct sockaddr_in src;
    memset(&src, 0, sizeof(src));
    src.sin_family = AF_INET;
    src.sin_port = htons((unsigned short)src_port);
    if (inet_pton(AF_INET, src_ip, &src.sin_addr) != 1) {
        fprintf(stderr, "bad source address\n");
        return 2;
    }
    if (bind(fd, (struct sockaddr *)&src, sizeof(src)) < 0) {
        perror("bind");
        return 1;
    }

    struct sockaddr_in dst;
    memset(&dst, 0, sizeof(dst));
    dst.sin_family = AF_INET;
    dst.sin_port = htons((unsigned short)dst_port);
    if (inet_pton(AF_INET, dst_ip, &dst.sin_addr) != 1) {
        fprintf(stderr, "bad destination address\n");
        return 2;
    }

    char *payload = calloc(1, (size_t)payload_len);
    if (!payload) {
        perror("calloc");
        return 1;
    }

    struct iovec iov[BATCH];
    struct mmsghdr msgs[BATCH];
    memset(msgs, 0, sizeof(msgs));
    for (int i = 0; i < BATCH; i++) {
        iov[i].iov_base = payload;
        iov[i].iov_len = (size_t)payload_len;
        msgs[i].msg_hdr.msg_iov = &iov[i];
        msgs[i].msg_hdr.msg_iovlen = 1;
        msgs[i].msg_hdr.msg_name = &dst;
        msgs[i].msg_hdr.msg_namelen = sizeof(dst);
    }

    double start = now_sec();
    double last = start;
    double tokens = 0.0;
    unsigned long long sent = 0;
    unsigned long long errors = 0;

    while (1) {
        double t = now_sec();
        if (t - start >= duration)
            break;

        int n;
        if (target_pps > 0.0) {
            tokens += target_pps * (t - last);
            last = t;
            if (tokens > (double)BATCH)
                tokens = (double)BATCH;
            n = (int)tokens;
            if (n <= 0) {
                usleep(100);
                continue;
            }
        } else {
            n = BATCH;
        }

        int m = sendmmsg(fd, msgs, (unsigned int)n, 0);
        if (m > 0) {
            sent += (unsigned long long)m;
            if (target_pps > 0.0)
                tokens -= (double)m;
        } else {
            errors++;
            if (errno != EAGAIN && errno != ENOBUFS) {
                perror("sendmmsg");
                break;
            }
            usleep(50);
        }
    }

    double elapsed = now_sec() - start;
    printf("sent=%llu errors=%llu elapsed=%.3f pps=%.0f options=%d payload=%d\n",
           sent, errors, elapsed, elapsed > 0 ? (double)sent / elapsed : 0.0,
           use_options, payload_len);
    return 0;
}
