// Native HTTP GET over a raw BSD socket: getaddrinfo() + socket() + connect() + send()/recv().
// Bypasses every Java networking stack, so if this request reaches the upstream proxy,
// the interception is truly library-agnostic.
#include <jni.h>
#include <errno.h>
#include <netdb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#include <arpa/inet.h>

#define MAX_RESP (64 * 1024)

static jbyteArray to_bytes(JNIEnv *env, const char *buf, int len) {
    jbyteArray arr = (*env)->NewByteArray(env, len);
    if (arr) (*env)->SetByteArrayRegion(env, arr, 0, len, (const jbyte *) buf);
    return arr;
}

static jbyteArray err_bytes(JNIEnv *env, const char *fmt, const char *a, int e) {
    char msg[512];
    snprintf(msg, sizeof msg, fmt, a, e, strerror(e));
    return to_bytes(env, msg, (int) strlen(msg));
}

JNIEXPORT jbyteArray JNICALL
Java_com_proxytest_app_MainActivity_nativeHttpGet(JNIEnv *env, jclass clazz,
                                                  jstring jhost, jint port, jstring jpath) {
    (void) clazz;
    const char *host = (*env)->GetStringUTFChars(env, jhost, NULL);
    const char *path = (*env)->GetStringUTFChars(env, jpath, NULL);
    jbyteArray result = NULL;
    int fd = -1;
    struct addrinfo hints, *res = NULL;
    char portstr[8];
    char *buf = NULL;

    memset(&hints, 0, sizeof hints);
    hints.ai_family = AF_INET; // IPv4, same as what the transparent proxy handles
    hints.ai_socktype = SOCK_STREAM;
    snprintf(portstr, sizeof portstr, "%d", port);
    int gai = getaddrinfo(host, portstr, &hints, &res);
    if (gai != 0 || !res) {
        char msg[256];
        snprintf(msg, sizeof msg, "NATIVE_ERROR getaddrinfo(%s): %s", host, gai_strerror(gai));
        result = to_bytes(env, msg, (int) strlen(msg));
        goto out;
    }

    fd = socket(res->ai_family, SOCK_STREAM, 0);
    if (fd < 0) { result = err_bytes(env, "NATIVE_ERROR socket(%s): errno=%d %s", host, errno); goto out; }
    struct timeval tv = {15, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);

    char ip[64] = "?";
    inet_ntop(AF_INET, &((struct sockaddr_in *) res->ai_addr)->sin_addr, ip, sizeof ip);
    if (connect(fd, res->ai_addr, res->ai_addrlen) != 0) {
        result = err_bytes(env, "NATIVE_ERROR connect(%s): errno=%d %s", ip, errno);
        goto out;
    }

    char req[1024];
    int n = snprintf(req, sizeof req,
                     "GET %s HTTP/1.0\r\nHost: %s\r\nUser-Agent: proxytest-native\r\n"
                     "Accept: */*\r\nConnection: close\r\n\r\n", path, host);
    if (send(fd, req, n, 0) != n) {
        result = err_bytes(env, "NATIVE_ERROR send(%s): errno=%d %s", ip, errno);
        goto out;
    }

    buf = malloc(MAX_RESP);
    int total = 0;
    while (total < MAX_RESP) {
        ssize_t r = recv(fd, buf + total, MAX_RESP - total, 0);
        if (r <= 0) break;
        total += (int) r;
    }
    if (total == 0) {
        result = err_bytes(env, "NATIVE_ERROR recv(%s): errno=%d %s", ip, errno);
        goto out;
    }
    result = to_bytes(env, buf, total);

out:
    free(buf);
    if (fd >= 0) close(fd);
    if (res) freeaddrinfo(res);
    (*env)->ReleaseStringUTFChars(env, jhost, host);
    (*env)->ReleaseStringUTFChars(env, jpath, path);
    return result;
}
