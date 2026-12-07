/*
 * fbsplash - tiny macOS-style boot splash for the Linux framebuffer.
 *
 * No external libraries: only the kernel framebuffer ioctls and a static
 * image generated at build time.  If /dev/fb0 is unavailable (for example
 * QEMU -nographic), the daemon exits silently with status 0 and never touches
 * the serial console.
 */
#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "splash_logo.h"

#define FIFO_PATH "/run/splash.fifo"
#define FIFO_SURVIVOR "/dev/splash.fifo"
#define BAR_HEIGHT 6u
#define BAR_MAX_WIDTH 280u
#define BAR_MIN_WIDTH 140u

struct framebuffer {
    int fd;
    uint8_t *mem;
    size_t size;
    unsigned int width;
    unsigned int height;
    unsigned int bpp;
    unsigned int line;
    struct fb_var_screeninfo var;
    struct fb_fix_screeninfo fix;
};

static volatile sig_atomic_t stop_requested;

static void
on_signal(int sig)
{
    (void)sig;
    stop_requested = 1;
}

static void
sleep_ms(long ms)
{
    struct timespec ts;

    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (ms % 1000) * 1000000L;
    while (nanosleep(&ts, &ts) < 0 && errno == EINTR)
        ;
}

static uint32_t
channel(uint8_t value, unsigned int length, unsigned int offset)
{
    uint32_t scaled;

    if (length == 0)
        return 0;
    if (length >= 8)
        scaled = value;
    else
        scaled = ((unsigned int)value * ((1u << length) - 1u) + 127u) / 255u;
    return scaled << offset;
}

static uint32_t
pixel_value(const struct framebuffer *fb, uint8_t r, uint8_t g, uint8_t b)
{
    return channel(r, fb->var.red.length, fb->var.red.offset) |
           channel(g, fb->var.green.length, fb->var.green.offset) |
           channel(b, fb->var.blue.length, fb->var.blue.offset);
}

static void
put_pixel(struct framebuffer *fb, unsigned int x, unsigned int y,
          uint32_t value)
{
    size_t off;

    if (x >= fb->width || y >= fb->height)
        return;
    off = (size_t)y * fb->line + (size_t)x * (fb->bpp / 8u);
    if (off + (fb->bpp / 8u) > fb->size)
        return;
    switch (fb->bpp) {
    case 32:
        memcpy(fb->mem + off, &value, sizeof(uint32_t));
        break;
    case 24: {
        uint8_t bytes[3];

        bytes[0] = (uint8_t)(value & 0xffu);
        bytes[1] = (uint8_t)((value >> 8) & 0xffu);
        bytes[2] = (uint8_t)((value >> 16) & 0xffu);
        memcpy(fb->mem + off, bytes, sizeof(bytes));
        break;
    }
    case 16: {
        uint16_t v16 = (uint16_t)value;

        memcpy(fb->mem + off, &v16, sizeof(v16));
        break;
    }
    default:
        break;
    }
}

static void
fill_rect(struct framebuffer *fb, unsigned int x0, unsigned int y0,
          unsigned int w, unsigned int h, uint8_t r, uint8_t g, uint8_t b)
{
    uint32_t value = pixel_value(fb, r, g, b);
    unsigned int x, y;

    for (y = y0; y < y0 + h && y < fb->height; y++)
        for (x = x0; x < x0 + w && x < fb->width; x++)
            put_pixel(fb, x, y, value);
}

static int
inside_rounded(unsigned int x, unsigned int y, unsigned int x0,
               unsigned int y0, unsigned int w, unsigned int h,
               unsigned int radius)
{
    int cx = -1, cy = -1;
    int dx, dy;

    if (x < x0 || x >= x0 + w || y < y0 || y >= y0 + h)
        return 0;
    if (radius == 0 || radius * 2u > w || radius * 2u > h)
        return 1;
    if (x < x0 + radius)
        cx = (int)(x0 + radius);
    else if (x >= x0 + w - radius)
        cx = (int)(x0 + w - radius);
    if (y < y0 + radius)
        cy = (int)(y0 + radius);
    else if (y >= y0 + h - radius)
        cy = (int)(y0 + h - radius);
    if (cx < 0 || cy < 0)
        return 1;
    dx = (int)x - cx;
    dy = (int)y - cy;
    return dx * dx + dy * dy <= (int)(radius * radius);
}

static void
draw_logo(struct framebuffer *fb)
{
    unsigned int x0, y0, x, y;

    if (SPLASH_LOGO_WIDTH == 0 || SPLASH_LOGO_HEIGHT == 0)
        return;
    x0 = (fb->width > SPLASH_LOGO_WIDTH) ?
        (fb->width - SPLASH_LOGO_WIDTH) / 2u : 0;
    y0 = (fb->height * 40u) / 100u;
    y0 = (y0 > SPLASH_LOGO_HEIGHT / 2u) ?
        y0 - SPLASH_LOGO_HEIGHT / 2u : 0;

    for (y = 0; y < SPLASH_LOGO_HEIGHT; y++) {
        for (x = 0; x < SPLASH_LOGO_WIDTH; x++) {
            uint32_t argb = splash_logo_pixels[
                (size_t)y * SPLASH_LOGO_WIDTH + x];
            unsigned int a = argb >> 24;
            unsigned int r = (argb >> 16) & 0xffu;
            unsigned int g = (argb >> 8) & 0xffu;
            unsigned int b = argb & 0xffu;

            if (a == 0)
                continue;
            /* The screen is black, so compositing is a simple scale. */
            r = (r * a + 127u) / 255u;
            g = (g * a + 127u) / 255u;
            b = (b * a + 127u) / 255u;
            put_pixel(fb, x0 + x, y0 + y,
                      pixel_value(fb, (uint8_t)r, (uint8_t)g, (uint8_t)b));
        }
    }
}

static void
draw_bar(struct framebuffer *fb, unsigned int percent)
{
    unsigned int bar_w, x0, y0, x, y, filled;
    unsigned int radius = BAR_HEIGHT / 2u;

    bar_w = (fb->width * 60u) / 100u;
    if (bar_w > BAR_MAX_WIDTH)
        bar_w = BAR_MAX_WIDTH;
    if (bar_w < BAR_MIN_WIDTH)
        bar_w = BAR_MIN_WIDTH;
    if (bar_w > fb->width)
        bar_w = fb->width;
    if (percent > 100u)
        percent = 100u;
    filled = (bar_w * percent) / 100u;
    x0 = (fb->width - bar_w) / 2u;
    y0 = (fb->height * 65u) / 100u;
    if (y0 > BAR_HEIGHT / 2u)
        y0 -= BAR_HEIGHT / 2u;
    else
        y0 = 0;

    /* Erase the previous bar, then paint the track and the white fill. */
    fill_rect(fb, x0, y0, bar_w, BAR_HEIGHT, 0, 0, 0);
    for (y = y0; y < y0 + BAR_HEIGHT; y++) {
        for (x = x0; x < x0 + bar_w; x++) {
            if (!inside_rounded(x, y, x0, y0, bar_w, BAR_HEIGHT, radius))
                continue;
            if (x < x0 + filled)
                put_pixel(fb, x, y, pixel_value(fb, 255, 255, 255));
            else
                put_pixel(fb, x, y, pixel_value(fb, 0x33, 0x33, 0x33));
        }
    }
}

static void
clear_screen(struct framebuffer *fb)
{
    memset(fb->mem, 0, fb->size);
}

static int
send_progress(const char *text)
{
    char *end = NULL;
    long value = strtol(text, &end, 10);
    char buf[24];
    int fd, len;

    if (end == text || value < 0 || value > 100)
        return 0;
    fd = open(FIFO_PATH, O_WRONLY | O_NONBLOCK);
    if (fd < 0)
        return 0;
    len = snprintf(buf, sizeof(buf), "%ld\n", value);
    if (len > 0)
        (void)write(fd, buf, (size_t)len);
    close(fd);
    return 0;
}

static int
open_framebuffer(struct framebuffer *fb)
{
    fb->fd = open("/dev/fb0", O_RDWR);
    if (fb->fd < 0)
        return -1;
    if (ioctl(fb->fd, FBIOGET_VSCREENINFO, &fb->var) < 0 ||
        ioctl(fb->fd, FBIOGET_FSCREENINFO, &fb->fix) < 0) {
        close(fb->fd);
        fb->fd = -1;
        return -1;
    }
    fb->width = fb->var.xres;
    fb->height = fb->var.yres;
    fb->bpp = fb->var.bits_per_pixel;
    fb->line = fb->fix.line_length;
    if (fb->width == 0 || fb->height == 0 ||
        (fb->bpp != 16 && fb->bpp != 24 && fb->bpp != 32) ||
        fb->line < (fb->width * fb->bpp) / 8u) {
        close(fb->fd);
        fb->fd = -1;
        return -1;
    }
    fb->size = (size_t)fb->line * fb->height;
    fb->mem = mmap(NULL, fb->size, PROT_READ | PROT_WRITE, MAP_SHARED,
                   fb->fd, 0);
    if (fb->mem == MAP_FAILED) {
        fb->mem = NULL;
        close(fb->fd);
        fb->fd = -1;
        return -1;
    }
    return 0;
}

static void
close_framebuffer(struct framebuffer *fb)
{
    if (fb->mem)
        munmap(fb->mem, fb->size);
    if (fb->fd >= 0)
        close(fb->fd);
    fb->mem = NULL;
    fb->fd = -1;
}

static int
open_splash_fifo(void)
{
    int fd = open(FIFO_SURVIVOR, O_RDWR | O_NONBLOCK);

    if (fd >= 0)
        return fd;
    if (errno == ENOENT && mkfifo(FIFO_SURVIVOR, 0600) == 0)
        fd = open(FIFO_SURVIVOR, O_RDWR | O_NONBLOCK);
    return fd;
}

static void
feed_progress(int *pending, int *have, int *target,
              const char *data, size_t len)
{
    size_t i;

    for (i = 0; i < len; i++) {
        char c = data[i];

        if (c >= '0' && c <= '9') {
            if (*pending < 1000) {
                *pending = *pending * 10 + (c - '0');
                *have = 1;
            }
        } else if (*have) {
            int value = *pending;

            if (value > 100)
                value = 100;
            if (value > *target)
                *target = value;
            *pending = 0;
            *have = 0;
        }
    }
}

static int
run_splash(void)
{
    struct framebuffer fb;
    struct sigaction sa;
    struct pollfd pfd;
    int fifo = -1;
    int target = 0;
    int current = -1;
    int pending = 0;
    int have = 0;
    char buf[128];

    /* Open the FIFO before touching the framebuffer.  The reader must exist
     * as early as possible: boot scripts write progress to it while this
     * process is still painting the logo.  It lives on devtmpfs so the
     * s6-linux-init remount of /run cannot invalidate the path. */
    fifo = open_splash_fifo();

    memset(&fb, 0, sizeof(fb));
    fb.fd = -1;
    if (open_framebuffer(&fb) < 0) {
        if (fifo >= 0)
            close(fifo);
        unlink(FIFO_PATH);
        unlink(FIFO_SURVIVOR);
        return 0;
    }

    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGUSR1, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);

    clear_screen(&fb);
    draw_logo(&fb);
    draw_bar(&fb, 0);
    current = 0;

    memset(&pfd, 0, sizeof(pfd));
    pfd.fd = fifo;
    pfd.events = POLLIN;

    for (;;) {
        int changed = 0;

        if (stop_requested && target < 100)
            target = 100;
        while (current < target) {
            int step = (target - current + 7) / 8;

            if (step < 1)
                step = 1;
            current += step;
            if (current > target)
                current = target;
            changed = 1;
        }
        if (changed)
            draw_bar(&fb, (unsigned int)current);
        if (target >= 100 && current >= 100)
            break;
        if (fifo < 0) {
            target = target < 100 ? 100 : target;
            continue;
        }
        if (poll(&pfd, 1, 16) > 0 && (pfd.revents & POLLIN)) {
            ssize_t n = read(fifo, buf, sizeof(buf));

            if (n > 0)
                feed_progress(&pending, &have, &target, buf, (size_t)n);
        }
    }

    sleep_ms(200);
    clear_screen(&fb);
    if (fifo >= 0)
        close(fifo);
    close_framebuffer(&fb);
    unlink(FIFO_PATH);
    unlink(FIFO_SURVIVOR);
    return 0;
}

int
main(int argc, char **argv)
{
    if (argc == 3 && strcmp(argv[1], "--set") == 0)
        return send_progress(argv[2]);
    return run_splash();
}
