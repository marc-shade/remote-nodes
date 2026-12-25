// Standalone integration test only. Never part of the app or widget.
// Own one loopback connection. LibVNCServer uses the accepted socket as
// its inetd transport and never opens a listener of its own.
#include <rfb/rfb.h>
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

enum { WIDTH = 640, HEIGHT = 384 };
static unsigned char frame[HEIGHT][WIDTH][4];

static void paint(unsigned tick) {
    for (unsigned y = 0; y < HEIGHT; y++) {
        for (unsigned x = 0; x < WIDTH; x++) {
            frame[y][x][0] = (unsigned char)(32 + (x / 32) * 8);
            frame[y][x][1] = (unsigned char)(40 + (y / 24) * 10);
            frame[y][x][2] = (unsigned char)(tick % 2 == 0 ? 223 : 74);
            frame[y][x][3] = 0;
        }
    }
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    alarm(120);
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t length = sizeof(address);
    if (listener < 0 || bind(listener, (struct sockaddr *)&address, length) < 0 ||
        listen(listener, 1) < 0 || getsockname(listener, (struct sockaddr *)&address, &length) < 0 ||
        address.sin_addr.s_addr != htonl(INADDR_LOOPBACK)) return 10;
    printf("%u\n", (unsigned)ntohs(address.sin_port));
    fflush(stdout);
    int fd = accept(listener, (struct sockaddr *)&address, &length);
    close(listener);
    if (fd < 0 || address.sin_addr.s_addr != htonl(INADDR_LOOPBACK)) return 11;
    rfbLogEnable(0);
    rfbScreenInfoPtr screen = rfbGetScreen(&argc, argv, WIDTH, HEIGHT, 8, 3, 4);
    if (screen == NULL) return 12;
    screen->desktopName = "Private display check";
    screen->inetdSock = fd;
    screen->listenInterface = htonl(INADDR_LOOPBACK);
    screen->port = 0;
    screen->httpPort = 0;
    screen->udpPort = 0;
    screen->autoPort = FALSE;
    screen->alwaysShared = TRUE;
    screen->frameBuffer = (char *)frame;
    screen->serverFormat.redShift = 0;
    screen->serverFormat.greenShift = 8;
    screen->serverFormat.blueShift = 16;
    screen->deferUpdateTime = 3;
    paint(0);
    rfbInitServer(screen);
    if (screen->listenSock != RFB_INVALID_SOCKET) return 13;
    unsigned iterations = 0;
    while (rfbIsActive(screen)) {
        rfbProcessEvents(screen, 8000);
        if (screen->clientHead == NULL && iterations > 0) break;
        if (++iterations % 24 == 0) {
            paint(iterations / 24);
            rfbMarkRectAsModified(screen, 0, 0, WIDTH, HEIGHT);
        }
    }
    rfbScreenCleanup(screen);
    return iterations >= 24 ? 0 : 14;
}
