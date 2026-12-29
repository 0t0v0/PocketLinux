#ifndef TINYEMU_BRIDGE_H
#define TINYEMU_BRIDGE_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    TEMU_STATE_STOPPED  = 0,
    TEMU_STATE_STARTING = 1,
    TEMU_STATE_RUNNING  = 2,
    TEMU_STATE_STOPPING = 3,
    TEMU_STATE_ERROR    = 4,
} TemuVMState;

typedef struct {
    const char *machine_name;   /* "riscv64" or "riscv32" */
    uint32_t ram_mb;            /* RAM in megabytes (e.g. 128, 256, 512) */
    const char *bios_path;      /* Bootloader binary (e.g. bbl64.bin) */
    const char *kernel_path;    /* Linux kernel image (e.g. kernel-riscv64.bin) */
    const char *initrd_path;    /* Optional initrd path */
    const char *drive_path;     /* Rootfs ext2/raw block device path */
    bool drive_writable;        /* true = persistent RW, false = RAM snapshot */
    const char *shared_dir;     /* Optional host folder exposed via virtio-9p */
    const char *cmdline;        /* Kernel command line */
    bool enable_network;        /* Enable SLIRP user-mode TCP/IP NAT */
    int cols;                   /* Initial terminal columns */
    int rows;                   /* Initial terminal rows */
} TemuVMConfig;

typedef void (*TemuConsoleOutputCB)(void *ctx, const uint8_t *data, int len);
typedef void (*TemuStateChangedCB)(void *ctx, TemuVMState state, int exit_code, const char *message);

typedef struct TemuVM TemuVM;

TemuVM *temu_vm_create(void);
void temu_vm_destroy(TemuVM *vm);

void temu_vm_set_callbacks(TemuVM *vm,
                           void *ctx,
                           TemuConsoleOutputCB on_output,
                           TemuStateChangedCB on_state);

bool temu_vm_start(TemuVM *vm, const TemuVMConfig *config);
void temu_vm_stop(TemuVM *vm);
bool temu_vm_is_running(TemuVM *vm);

void temu_vm_send_input(TemuVM *vm, const uint8_t *data, int len);
void temu_vm_resize_console(TemuVM *vm, int cols, int rows);

uint64_t temu_vm_get_cycles(TemuVM *vm);
double temu_vm_get_uptime_seconds(TemuVM *vm);

/* Decompress a .gz file to dst_path using system zlib. */
bool temu_gunzip_file(const char *src_gz_path,
                      const char *dst_path,
                      char *err_buf,
                      int err_buf_len);

#ifdef __cplusplus
}
#endif

#endif /* TINYEMU_BRIDGE_H */
