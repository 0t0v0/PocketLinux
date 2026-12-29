/*
 * PocketLinux - Thread-safe C bridge over Fabrice Bellard's TinyEMU (RISC-V)
 * Provides non-JIT Linux emulation, virtio console I/O, optional SLIRP NAT
 * networking, optional virtio-9p shared folder, and zlib gzip decompression.
 */

#include "include/tinyemu_bridge.h"
#include "include/tinyemu_platform.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <netinet/in.h>
#include <pthread.h>
#include <setjmp.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

#include "tinyemu/cutils.h"
#include "tinyemu/iomem.h"
#include "tinyemu/virtio.h"
#include "tinyemu/machine.h"
#ifdef CONFIG_SLIRP
#include "tinyemu/slirp/libslirp.h"
#endif

#define INPUT_FIFO_SIZE 16384
#define MAX_EXEC_CYCLE 250000
#define MAX_SLEEP_TIME_MS 10
#define SECTOR_SIZE 512

typedef enum {
    BF_MODE_RO = 0,
    BF_MODE_RW = 1,
    BF_MODE_SNAPSHOT = 2,
} BlockDeviceModeEnum;

typedef struct {
    FILE *f;
    int64_t nb_sectors;
    BlockDeviceModeEnum mode;
    uint8_t **sector_table;
} BlockDeviceFile;

typedef struct {
    char *machine_name;
    uint32_t ram_mb;
    char *bios_path;
    char *kernel_path;
    char *initrd_path;
    char *drive_path;
    bool drive_writable;
    char *shared_dir;
    char *cmdline;
    bool enable_network;
    int cols;
    int rows;
} OwnedVMConfig;

struct TemuVM {
    pthread_mutex_t lock;
    pthread_t thread;
    bool thread_active;

    _Atomic bool stop_requested;
    _Atomic bool running;
    _Atomic uint64_t total_cycles;
    double start_time;

    void *cb_ctx;
    TemuConsoleOutputCB on_output;
    TemuStateChangedCB on_state;

    uint8_t input_fifo[INPUT_FIFO_SIZE];
    int fifo_r;
    int fifo_w;
    int fifo_count;

    int wakeup_pipe[2];

    int console_cols;
    int console_rows;
    bool resize_pending;

    OwnedVMConfig cfg;
    char last_error[512];

    /* Active handles inside worker thread */
    BlockDevice *block_dev;
    BlockDeviceFile *block_file;
    CharacterDevice *console_dev;
#ifdef CONFIG_SLIRP
    Slirp *slirp;
#endif
};

/* Thread-local unwind context for TinyEMU exit()/vm_error() hooks */
static _Thread_local TemuVM *tls_active_vm = NULL;
static _Thread_local jmp_buf tls_exit_jmp;
static _Thread_local bool tls_exit_jmp_armed = false;
static _Thread_local int tls_exit_code = 0;

void tinyemu_platform_error(const char *msg)
{
    TemuVM *vm = tls_active_vm;
    if (!vm || !msg) {
        if (msg) {
            fprintf(stderr, "[PocketLinux] %s", msg);
        }
        return;
    }

    pthread_mutex_lock(&vm->lock);
    snprintf(vm->last_error, sizeof(vm->last_error), "%s", msg);
    TemuConsoleOutputCB cb = vm->on_output;
    void *ctx = vm->cb_ctx;
    pthread_mutex_unlock(&vm->lock);

    if (cb) {
        cb(ctx, (const uint8_t *)msg, (int)strlen(msg));
    }
}

void tinyemu_platform_exit(int code)
{
    tls_exit_code = code;
    if (tls_exit_jmp_armed) {
        longjmp(tls_exit_jmp, 1);
    }
    _exit(code);
}

static double monotonic_seconds(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static char *dup_opt(const char *s)
{
    if (!s || s[0] == '\0')
        return NULL;
    return strdup(s);
}

static void free_owned_config(OwnedVMConfig *cfg)
{
    free(cfg->machine_name);
    free(cfg->bios_path);
    free(cfg->kernel_path);
    free(cfg->initrd_path);
    free(cfg->drive_path);
    free(cfg->shared_dir);
    free(cfg->cmdline);
    memset(cfg, 0, sizeof(*cfg));
}

static void emit_state(TemuVM *vm, TemuVMState state, int exit_code, const char *msg)
{
    pthread_mutex_lock(&vm->lock);
    TemuStateChangedCB cb = vm->on_state;
    void *ctx = vm->cb_ctx;
    pthread_mutex_unlock(&vm->lock);

    if (cb) {
        cb(ctx, state, exit_code, msg ? msg : "");
    }
}

static void console_write_cb(void *opaque, const uint8_t *buf, int len)
{
    TemuVM *vm = (TemuVM *)opaque;
    if (!vm || !buf || len <= 0)
        return;

    pthread_mutex_lock(&vm->lock);
    TemuConsoleOutputCB cb = vm->on_output;
    void *ctx = vm->cb_ctx;
    pthread_mutex_unlock(&vm->lock);

    if (cb) {
        cb(ctx, buf, len);
    }
}

static int console_read_cb(void *opaque, uint8_t *buf, int len)
{
    TemuVM *vm = (TemuVM *)opaque;
    if (!vm || !buf || len <= 0)
        return 0;

    pthread_mutex_lock(&vm->lock);
    int to_copy = len < vm->fifo_count ? len : vm->fifo_count;
    int copied = 0;
    while (copied < to_copy) {
        int chunk = INPUT_FIFO_SIZE - vm->fifo_r;
        int remain = to_copy - copied;
        if (chunk > remain)
            chunk = remain;
        memcpy(buf + copied, vm->input_fifo + vm->fifo_r, (size_t)chunk);
        vm->fifo_r = (vm->fifo_r + chunk) % INPUT_FIFO_SIZE;
        copied += chunk;
    }
    vm->fifo_count -= copied;
    pthread_mutex_unlock(&vm->lock);
    return copied;
}

/* Local block device with safe snapshot mode */
static int64_t bf_get_sector_count(BlockDevice *bs)
{
    BlockDeviceFile *bf = (BlockDeviceFile *)bs->opaque;
    return bf->nb_sectors;
}

static int bf_read_async(BlockDevice *bs,
                         uint64_t sector_num, uint8_t *buf, int n,
                         BlockDeviceCompletionFunc *cb, void *opaque)
{
    BlockDeviceFile *bf = (BlockDeviceFile *)bs->opaque;
    (void)cb;
    (void)opaque;

    if (!bf->f || (int64_t)(sector_num + (uint64_t)n) > bf->nb_sectors)
        return -1;

    if (bf->mode == BF_MODE_SNAPSHOT) {
        for (int i = 0; i < n; i++) {
            uint64_t s = sector_num + (uint64_t)i;
            if (!bf->sector_table[s]) {
                fseeko(bf->f, (off_t)(s * SECTOR_SIZE), SEEK_SET);
                if (fread(buf, 1, SECTOR_SIZE, bf->f) != SECTOR_SIZE)
                    memset(buf, 0, SECTOR_SIZE);
            } else {
                memcpy(buf, bf->sector_table[s], SECTOR_SIZE);
            }
            buf += SECTOR_SIZE;
        }
    } else {
        fseeko(bf->f, (off_t)(sector_num * SECTOR_SIZE), SEEK_SET);
        size_t want = (size_t)n * SECTOR_SIZE;
        size_t got = fread(buf, 1, want, bf->f);
        if (got < want)
            memset(buf + got, 0, want - got);
    }
    return 0;
}

static int bf_write_async(BlockDevice *bs,
                          uint64_t sector_num, const uint8_t *buf, int n,
                          BlockDeviceCompletionFunc *cb, void *opaque)
{
    BlockDeviceFile *bf = (BlockDeviceFile *)bs->opaque;
    (void)cb;
    (void)opaque;

    if (!bf->f || (int64_t)(sector_num + (uint64_t)n) > bf->nb_sectors)
        return -1;

    if (bf->mode == BF_MODE_RO)
        return -1;

    if (bf->mode == BF_MODE_RW) {
        fseeko(bf->f, (off_t)(sector_num * SECTOR_SIZE), SEEK_SET);
        if (fwrite(buf, 1, (size_t)n * SECTOR_SIZE, bf->f) != (size_t)n * SECTOR_SIZE)
            return -1;
        return 0;
    }

    for (int i = 0; i < n; i++) {
        uint64_t s = sector_num + (uint64_t)i;
        if (!bf->sector_table[s]) {
            bf->sector_table[s] = (uint8_t *)malloc(SECTOR_SIZE);
            if (!bf->sector_table[s])
                return -1;
        }
        memcpy(bf->sector_table[s], buf, SECTOR_SIZE);
        buf += SECTOR_SIZE;
    }
    return 0;
}

static BlockDevice *open_block_device(TemuVM *vm, const char *filename, BlockDeviceModeEnum mode)
{
    const char *mode_str = (mode == BF_MODE_RW) ? "r+b" : "rb";
    FILE *f = fopen(filename, mode_str);
    if (!f) {
        char msg[512];
        snprintf(msg, sizeof(msg), "Cannot open disk image: %s (%s)\n", filename, strerror(errno));
        tinyemu_platform_error(msg);
        return NULL;
    }
    if (fseeko(f, 0, SEEK_END) != 0) {
        fclose(f);
        return NULL;
    }
    off_t size = ftello(f);
    if (size < SECTOR_SIZE) {
        fclose(f);
        tinyemu_platform_error("Disk image is too small or invalid.\n");
        return NULL;
    }

    BlockDevice *bs = (BlockDevice *)mallocz(sizeof(*bs));
    BlockDeviceFile *bf = (BlockDeviceFile *)mallocz(sizeof(*bf));
    bf->f = f;
    bf->mode = mode;
    bf->nb_sectors = (int64_t)(size / SECTOR_SIZE);
    if (mode == BF_MODE_SNAPSHOT) {
        bf->sector_table = (uint8_t **)mallocz(sizeof(uint8_t *) * (size_t)bf->nb_sectors);
    }

    bs->opaque = bf;
    bs->get_sector_count = bf_get_sector_count;
    bs->read_async = bf_read_async;
    bs->write_async = bf_write_async;

    vm->block_dev = bs;
    vm->block_file = bf;
    return bs;
}

static void close_block_device(TemuVM *vm)
{
    if (vm->block_file) {
        BlockDeviceFile *bf = vm->block_file;
        if (bf->sector_table) {
            for (int64_t i = 0; i < bf->nb_sectors; i++) {
                free(bf->sector_table[i]);
            }
            free(bf->sector_table);
        }
        if (bf->f) {
            fflush(bf->f);
            fclose(bf->f);
        }
        free(bf);
        vm->block_file = NULL;
    }
    if (vm->block_dev) {
        free(vm->block_dev);
        vm->block_dev = NULL;
    }
}

static bool load_binary_file(const char *path, uint8_t **out_buf, int *out_len)
{
    FILE *f = fopen(path, "rb");
    if (!f) {
        char msg[512];
        snprintf(msg, sizeof(msg), "Cannot open file: %s (%s)\n", path, strerror(errno));
        tinyemu_platform_error(msg);
        return false;
    }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0 || sz > 256L * 1024 * 1024) {
        fclose(f);
        tinyemu_platform_error("Binary file size is invalid or exceeds 256 MB.\n");
        return false;
    }
    uint8_t *buf = (uint8_t *)malloc((size_t)sz);
    if (!buf) {
        fclose(f);
        tinyemu_platform_error("Out of memory loading binary file.\n");
        return false;
    }
    if (fread(buf, 1, (size_t)sz, f) != (size_t)sz) {
        free(buf);
        fclose(f);
        tinyemu_platform_error("Failed reading binary file.\n");
        return false;
    }
    fclose(f);
    *out_buf = buf;
    *out_len = (int)sz;
    return true;
}

#ifdef CONFIG_SLIRP
static void slirp_write_packet_cb(EthernetDevice *net, const uint8_t *buf, int len)
{
    Slirp *slirp = (Slirp *)net->opaque;
    if (slirp)
        slirp_input(slirp, buf, len);
}

int slirp_can_output(void *opaque)
{
    EthernetDevice *net = (EthernetDevice *)opaque;
    return net && net->device_can_write_packet ? net->device_can_write_packet(net) : 0;
}

void slirp_output(void *opaque, const uint8_t *pkt, int pkt_len)
{
    EthernetDevice *net = (EthernetDevice *)opaque;
    if (net && net->device_write_packet)
        net->device_write_packet(net, pkt, pkt_len);
}

static void slirp_select_fill_cb(EthernetDevice *net, int *pfd_max,
                                 fd_set *rfds, fd_set *wfds, fd_set *efds,
                                 int *pdelay)
{
    (void)pdelay;
    Slirp *slirp = (Slirp *)net->opaque;
    if (slirp)
        slirp_select_fill(slirp, pfd_max, rfds, wfds, efds);
}

static void slirp_select_poll_cb(EthernetDevice *net,
                                 fd_set *rfds, fd_set *wfds, fd_set *efds,
                                 int select_ret)
{
    Slirp *slirp = (Slirp *)net->opaque;
    if (slirp)
        slirp_select_poll(slirp, rfds, wfds, efds, select_ret <= 0);
}

static EthernetDevice *open_slirp_device(TemuVM *vm)
{
    struct in_addr net_addr = { .s_addr = htonl(0x0a000200) }; /* 10.0.2.0 */
    struct in_addr mask     = { .s_addr = htonl(0xffffff00) }; /* 255.255.255.0 */
    struct in_addr host     = { .s_addr = htonl(0x0a000202) }; /* 10.0.2.2 */
    struct in_addr dhcp     = { .s_addr = htonl(0x0a00020f) }; /* 10.0.2.15 */
    struct in_addr dns      = { .s_addr = htonl(0x0a000203) }; /* 10.0.2.3 */

    EthernetDevice *net = (EthernetDevice *)mallocz(sizeof(*net));
    Slirp *slirp = slirp_init(0, net_addr, mask, host, NULL, "", NULL, dhcp, dns, net);
    if (!slirp) {
        free(net);
        return NULL;
    }

    net->mac_addr[0] = 0x02;
    net->mac_addr[1] = 0x00;
    net->mac_addr[2] = 0x00;
    net->mac_addr[3] = 0x00;
    net->mac_addr[4] = 0x00;
    net->mac_addr[5] = 0x01;
    net->opaque = slirp;
    net->write_packet = slirp_write_packet_cb;
    net->select_fill = slirp_select_fill_cb;
    net->select_poll = slirp_select_poll_cb;
    vm->slirp = slirp;
    return net;
}
#endif

static void drain_wakeup_pipe(TemuVM *vm)
{
    if (vm->wakeup_pipe[0] < 0)
        return;
    uint8_t tmp[64];
    while (read(vm->wakeup_pipe[0], tmp, sizeof(tmp)) > 0) {
        /* drain */
    }
}

static void signal_wakeup_pipe(TemuVM *vm)
{
    if (vm->wakeup_pipe[1] >= 0) {
        uint8_t b = 1;
        ssize_t ignored = write(vm->wakeup_pipe[1], &b, 1);
        (void)ignored;
    }
}

static void *vm_worker_thread(void *arg)
{
    TemuVM *vm = (TemuVM *)arg;
    VirtMachineParams p;
    VirtMachine *m = NULL;
    EthernetDevice *net_dev = NULL;
    int exit_code = 0;
    bool errored = false;

    memset(&p, 0, sizeof(p));
    tls_active_vm = vm;
    tls_exit_code = 0;
    tls_exit_jmp_armed = true;

    if (setjmp(tls_exit_jmp) != 0) {
        exit_code = tls_exit_code;
        if (exit_code != 0) {
            errored = true;
        }
        goto cleanup;
    }

    virt_machine_set_defaults(&p);
    p.vmc = &riscv_machine_class;
    p.machine_name = dup_opt(vm->cfg.machine_name ? vm->cfg.machine_name : "riscv64");
    uint32_t ram_mb = vm->cfg.ram_mb > 0 ? vm->cfg.ram_mb : 128;
    p.ram_size = ((uint64_t)ram_mb) << 20;
    p.rtc_real_time = TRUE;

    if (vm->cfg.cmdline && vm->cfg.cmdline[0] != '\0') {
        p.cmdline = dup_opt(vm->cfg.cmdline);
    } else if (vm->cfg.drive_path && vm->cfg.drive_path[0] != '\0') {
        p.cmdline = strdup("console=hvc0 root=/dev/vda rw");
    } else {
        p.cmdline = strdup("console=hvc0");
    }

    if (!vm->cfg.bios_path || vm->cfg.bios_path[0] == '\0') {
        tinyemu_platform_error("Missing BIOS path.\n");
        errored = true;
        exit_code = 1;
        goto cleanup;
    }
    if (!load_binary_file(vm->cfg.bios_path,
                          &p.files[VM_FILE_BIOS].buf,
                          &p.files[VM_FILE_BIOS].len)) {
        errored = true;
        exit_code = 1;
        goto cleanup;
    }

    if (vm->cfg.kernel_path && vm->cfg.kernel_path[0] != '\0') {
        if (!load_binary_file(vm->cfg.kernel_path,
                              &p.files[VM_FILE_KERNEL].buf,
                              &p.files[VM_FILE_KERNEL].len)) {
            errored = true;
            exit_code = 1;
            goto cleanup;
        }
    }

    if (vm->cfg.initrd_path && vm->cfg.initrd_path[0] != '\0') {
        if (!load_binary_file(vm->cfg.initrd_path,
                              &p.files[VM_FILE_INITRD].buf,
                              &p.files[VM_FILE_INITRD].len)) {
            errored = true;
            exit_code = 1;
            goto cleanup;
        }
    }

    if (vm->cfg.drive_path && vm->cfg.drive_path[0] != '\0') {
        BlockDeviceModeEnum mode = vm->cfg.drive_writable ? BF_MODE_RW : BF_MODE_SNAPSHOT;
        BlockDevice *bs = open_block_device(vm, vm->cfg.drive_path, mode);
        if (!bs) {
            errored = true;
            exit_code = 1;
            goto cleanup;
        }
        p.tab_drive[p.drive_count].block_dev = bs;
        p.drive_count++;
    }

    if (vm->cfg.shared_dir && vm->cfg.shared_dir[0] != '\0') {
        FSDevice *fs = fs_disk_init(vm->cfg.shared_dir);
        if (fs) {
            p.tab_fs[p.fs_count].fs_dev = fs;
            p.tab_fs[p.fs_count].tag = strdup("/dev/root");
            p.fs_count++;
        }
    }

#ifdef CONFIG_SLIRP
    if (vm->cfg.enable_network) {
        net_dev = open_slirp_device(vm);
        if (net_dev) {
            p.tab_eth[0].net = net_dev;
            p.eth_count = 1;
        }
    }
#endif

    CharacterDevice *console = (CharacterDevice *)mallocz(sizeof(*console));
    console->opaque = vm;
    console->write_data = console_write_cb;
    console->read_data = console_read_cb;
    p.console = console;
    vm->console_dev = console;

    m = virt_machine_init(&p);
    if (!m) {
        tinyemu_platform_error("Failed to initialize RISC-V virtual machine.\n");
        errored = true;
        exit_code = 1;
        goto cleanup;
    }

    virt_machine_free_config(&p);
    memset(&p, 0, sizeof(p));

    atomic_store(&vm->running, true);
    atomic_store(&vm->total_cycles, 0);
    vm->start_time = monotonic_seconds();
    emit_state(vm, TEMU_STATE_RUNNING, 0, "Running");

    while (!atomic_load(&vm->stop_requested)) {
        fd_set rfds, wfds, efds;
        int fd_max = -1;
        int delay = virt_machine_get_sleep_duration(m, MAX_SLEEP_TIME_MS);

        FD_ZERO(&rfds);
        FD_ZERO(&wfds);
        FD_ZERO(&efds);

        bool has_input = false;
        bool do_resize = false;
        int rcols = 80, rrows = 24;

        pthread_mutex_lock(&vm->lock);
        has_input = (vm->fifo_count > 0);
        if (vm->resize_pending) {
            do_resize = true;
            rcols = vm->console_cols;
            rrows = vm->console_rows;
            vm->resize_pending = false;
        }
        pthread_mutex_unlock(&vm->lock);

        if (m->console_dev && virtio_console_can_write_data(m->console_dev)) {
            if (do_resize) {
                virtio_console_resize_event(m->console_dev, rcols, rrows);
            }
            if (has_input) {
                uint8_t buf[128];
                int max_len = virtio_console_get_write_len(m->console_dev);
                if (max_len > (int)sizeof(buf))
                    max_len = (int)sizeof(buf);
                if (max_len > 0) {
                    int n = console_read_cb(vm, buf, max_len);
                    if (n > 0) {
                        virtio_console_write_data(m->console_dev, buf, n);
                    }
                }
                delay = 0;
            }
        }

        if (vm->wakeup_pipe[0] >= 0) {
            FD_SET(vm->wakeup_pipe[0], &rfds);
            if (vm->wakeup_pipe[0] > fd_max)
                fd_max = vm->wakeup_pipe[0];
        }

        if (m->net && m->net->select_fill) {
            m->net->select_fill(m->net, &fd_max, &rfds, &wfds, &efds, &delay);
        }

        if (delay < 0)
            delay = 0;
        if (delay > MAX_SLEEP_TIME_MS)
            delay = MAX_SLEEP_TIME_MS;

        struct timeval tv;
        tv.tv_sec = delay / 1000;
        tv.tv_usec = (delay % 1000) * 1000;
        int ret = select(fd_max + 1, &rfds, &wfds, &efds, &tv);

        if (vm->wakeup_pipe[0] >= 0 && ret > 0 && FD_ISSET(vm->wakeup_pipe[0], &rfds)) {
            drain_wakeup_pipe(vm);
        }

        if (m->net && m->net->select_poll) {
            m->net->select_poll(m->net, &rfds, &wfds, &efds, ret);
        }

        if (atomic_load(&vm->stop_requested))
            break;

        virt_machine_interp(m, MAX_EXEC_CYCLE);
        atomic_fetch_add(&vm->total_cycles, MAX_EXEC_CYCLE);
    }

cleanup:
    tls_exit_jmp_armed = false;
    atomic_store(&vm->running, false);

    if (m) {
        virt_machine_end(m);
        m = NULL;
    }
    virt_machine_free_config(&p);

#ifdef CONFIG_SLIRP
    if (vm->slirp) {
        slirp_cleanup(vm->slirp);
        vm->slirp = NULL;
    }
#endif
    free(net_dev);

    if (vm->console_dev) {
        free(vm->console_dev);
        vm->console_dev = NULL;
    }

    close_block_device(vm);
    tls_active_vm = NULL;

    pthread_mutex_lock(&vm->lock);
    char err_copy[512];
    snprintf(err_copy, sizeof(err_copy), "%s", vm->last_error);
    pthread_mutex_unlock(&vm->lock);

    if (errored) {
        emit_state(vm, TEMU_STATE_ERROR, exit_code, err_copy[0] ? err_copy : "VM stopped with error");
    } else {
        emit_state(vm, TEMU_STATE_STOPPED, exit_code, exit_code == 0 ? "Power off" : "Stopped");
    }

    return NULL;
}

TemuVM *temu_vm_create(void)
{
    TemuVM *vm = (TemuVM *)calloc(1, sizeof(TemuVM));
    if (!vm)
        return NULL;

    pthread_mutex_init(&vm->lock, NULL);
    vm->console_cols = 80;
    vm->console_rows = 24;
    vm->resize_pending = true;
    vm->wakeup_pipe[0] = -1;
    vm->wakeup_pipe[1] = -1;

    if (pipe(vm->wakeup_pipe) == 0) {
        int flags0 = fcntl(vm->wakeup_pipe[0], F_GETFL, 0);
        int flags1 = fcntl(vm->wakeup_pipe[1], F_GETFL, 0);
        fcntl(vm->wakeup_pipe[0], F_SETFL, flags0 | O_NONBLOCK);
        fcntl(vm->wakeup_pipe[1], F_SETFL, flags1 | O_NONBLOCK);
    }

    atomic_init(&vm->stop_requested, false);
    atomic_init(&vm->running, false);
    atomic_init(&vm->total_cycles, 0);
    return vm;
}

void temu_vm_destroy(TemuVM *vm)
{
    if (!vm)
        return;
    temu_vm_stop(vm);
    if (vm->wakeup_pipe[0] >= 0)
        close(vm->wakeup_pipe[0]);
    if (vm->wakeup_pipe[1] >= 0)
        close(vm->wakeup_pipe[1]);
    free_owned_config(&vm->cfg);
    pthread_mutex_destroy(&vm->lock);
    free(vm);
}

void temu_vm_set_callbacks(TemuVM *vm,
                           void *ctx,
                           TemuConsoleOutputCB on_output,
                           TemuStateChangedCB on_state)
{
    if (!vm)
        return;
    pthread_mutex_lock(&vm->lock);
    vm->cb_ctx = ctx;
    vm->on_output = on_output;
    vm->on_state = on_state;
    pthread_mutex_unlock(&vm->lock);
}

bool temu_vm_start(TemuVM *vm, const TemuVMConfig *config)
{
    if (!vm || !config)
        return false;

    if (vm->thread_active) {
        temu_vm_stop(vm);
    }

    pthread_mutex_lock(&vm->lock);
    free_owned_config(&vm->cfg);
    vm->cfg.machine_name = dup_opt(config->machine_name ? config->machine_name : "riscv64");
    vm->cfg.ram_mb = config->ram_mb;
    vm->cfg.bios_path = dup_opt(config->bios_path);
    vm->cfg.kernel_path = dup_opt(config->kernel_path);
    vm->cfg.initrd_path = dup_opt(config->initrd_path);
    vm->cfg.drive_path = dup_opt(config->drive_path);
    vm->cfg.drive_writable = config->drive_writable;
    vm->cfg.shared_dir = dup_opt(config->shared_dir);
    vm->cfg.cmdline = dup_opt(config->cmdline);
    vm->cfg.enable_network = config->enable_network;
    vm->cfg.cols = config->cols >= 20 ? config->cols : 80;
    vm->cfg.rows = config->rows >= 8 ? config->rows : 24;

    vm->console_cols = vm->cfg.cols;
    vm->console_rows = vm->cfg.rows;
    vm->resize_pending = true;
    vm->fifo_r = 0;
    vm->fifo_w = 0;
    vm->fifo_count = 0;
    vm->last_error[0] = '\0';
    pthread_mutex_unlock(&vm->lock);

    atomic_store(&vm->stop_requested, false);
    atomic_store(&vm->total_cycles, 0);
    emit_state(vm, TEMU_STATE_STARTING, 0, "Booting...");

    if (pthread_create(&vm->thread, NULL, vm_worker_thread, vm) != 0) {
        emit_state(vm, TEMU_STATE_ERROR, -1, "Failed to spawn VM thread");
        return false;
    }

    vm->thread_active = true;
    return true;
}

void temu_vm_stop(TemuVM *vm)
{
    if (!vm || !vm->thread_active)
        return;

    atomic_store(&vm->stop_requested, true);
    emit_state(vm, TEMU_STATE_STOPPING, 0, "Stopping...");
    signal_wakeup_pipe(vm);
    pthread_join(vm->thread, NULL);
    vm->thread_active = false;
}

bool temu_vm_is_running(TemuVM *vm)
{
    if (!vm)
        return false;
    return atomic_load(&vm->running);
}

void temu_vm_send_input(TemuVM *vm, const uint8_t *data, int len)
{
    if (!vm || !data || len <= 0)
        return;

    pthread_mutex_lock(&vm->lock);
    for (int i = 0; i < len; i++) {
        if (vm->fifo_count >= INPUT_FIFO_SIZE)
            break;
        vm->input_fifo[vm->fifo_w] = data[i];
        vm->fifo_w = (vm->fifo_w + 1) % INPUT_FIFO_SIZE;
        vm->fifo_count++;
    }
    pthread_mutex_unlock(&vm->lock);
    signal_wakeup_pipe(vm);
}

void temu_vm_resize_console(TemuVM *vm, int cols, int rows)
{
    if (!vm || cols < 10 || rows < 4)
        return;

    pthread_mutex_lock(&vm->lock);
    if (vm->console_cols != cols || vm->console_rows != rows) {
        vm->console_cols = cols;
        vm->console_rows = rows;
        vm->resize_pending = true;
    }
    pthread_mutex_unlock(&vm->lock);
    signal_wakeup_pipe(vm);
}

uint64_t temu_vm_get_cycles(TemuVM *vm)
{
    if (!vm)
        return 0;
    return atomic_load(&vm->total_cycles);
}

double temu_vm_get_uptime_seconds(TemuVM *vm)
{
    if (!vm || !atomic_load(&vm->running))
        return 0.0;
    double dt = monotonic_seconds() - vm->start_time;
    return dt > 0.0 ? dt : 0.0;
}

bool temu_gunzip_file(const char *src_gz_path,
                      const char *dst_path,
                      char *err_buf,
                      int err_buf_len)
{
    gzFile gz = gzopen(src_gz_path, "rb");
    if (!gz) {
        if (err_buf && err_buf_len > 0)
            snprintf(err_buf, (size_t)err_buf_len, "Cannot open gzip archive: %s", strerror(errno));
        return false;
    }

    FILE *out = fopen(dst_path, "wb");
    if (!out) {
        int e = errno;
        gzclose(gz);
        if (err_buf && err_buf_len > 0)
            snprintf(err_buf, (size_t)err_buf_len, "Cannot create output file: %s", strerror(e));
        return false;
    }

    uint8_t buf[65536];
    int n;
    while ((n = gzread(gz, buf, sizeof(buf))) > 0) {
        if (fwrite(buf, 1, (size_t)n, out) != (size_t)n) {
            if (err_buf && err_buf_len > 0)
                snprintf(err_buf, (size_t)err_buf_len, "Write failed during decompression.");
            fclose(out);
            gzclose(gz);
            return false;
        }
    }

    if (n < 0) {
        int zerr = 0;
        const char *zmsg = gzerror(gz, &zerr);
        if (err_buf && err_buf_len > 0)
            snprintf(err_buf, (size_t)err_buf_len, "Gzip read error: %s", zmsg ? zmsg : "unknown");
        fclose(out);
        gzclose(gz);
        return false;
    }

    fclose(out);
    gzclose(gz);
    return true;
}
