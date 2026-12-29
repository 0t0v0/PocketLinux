#ifndef TINYEMU_PLATFORM_H
#define TINYEMU_PLATFORM_H

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Platform hooks used by TinyEMU on iOS / embedded hosts so that
 * guest poweroff or fatal VM errors return cleanly to the host app
 * instead of terminating the process with exit().
 */
void tinyemu_platform_exit(int code) __attribute__((noreturn));
void tinyemu_platform_error(const char *msg);

#ifdef __cplusplus
}
#endif

#ifdef TINYEMU_EMBEDDED
#define exit(code) tinyemu_platform_exit(code)
#endif

#endif /* TINYEMU_PLATFORM_H */
