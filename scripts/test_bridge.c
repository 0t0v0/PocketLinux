#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <stdatomic.h>
#include "tinyemu_bridge.h"

static _Atomic bool vm_done = false;
static _Atomic bool saw_prompt = false;
static _Atomic bool sent_cmd = false;
static char tail_buf[256];
static int tail_len = 0;

static void on_output(void *ctx, const uint8_t *data, int len)
{
    (void)ctx;
    fwrite(data, 1, (size_t)len, stdout);
    fflush(stdout);

    for (int i = 0; i < len; i++) {
        if (tail_len < (int)sizeof(tail_buf) - 1) {
            tail_buf[tail_len++] = (char)data[i];
        } else {
            memmove(tail_buf, tail_buf + 1, sizeof(tail_buf) - 2);
            tail_buf[sizeof(tail_buf) - 2] = (char)data[i];
        }
        tail_buf[tail_len] = '\0';
    }
    if (strstr(tail_buf, "/ #") || strstr(tail_buf, "~ #") || strstr(tail_buf, "login:")) {
        atomic_store(&saw_prompt, true);
    }
}

static void on_state(void *ctx, TemuVMState state, int exit_code, const char *msg)
{
    (void)ctx;
    fprintf(stderr, "\n[TEST STATE] state=%d exit_code=%d msg=%s\n", (int)state, exit_code, msg ? msg : "");
    if (state == TEMU_STATE_STOPPED || state == TEMU_STATE_ERROR) {
        atomic_store(&vm_done, true);
    }
}

int main(int argc, char **argv)
{
    if (argc < 4) {
        fprintf(stderr, "Usage: %s <bios> <kernel> <rootfs>\n", argv[0]);
        return 1;
    }

    TemuVM *vm = temu_vm_create();
    temu_vm_set_callbacks(vm, NULL, on_output, on_state);

    TemuVMConfig cfg = {
        .machine_name = "riscv64",
        .ram_mb = 128,
        .bios_path = argv[1],
        .kernel_path = argv[2],
        .initrd_path = NULL,
        .drive_path = argv[3],
        .drive_writable = false,
        .shared_dir = NULL,
        .cmdline = "console=hvc0 root=/dev/vda rw",
        .enable_network = true,
        .cols = 80,
        .rows = 24,
    };

    if (!temu_vm_start(vm, &cfg)) {
        fprintf(stderr, "Failed to start VM\n");
        temu_vm_destroy(vm);
        return 1;
    }

    for (int t = 0; t < 150 && !atomic_load(&vm_done); t++) {
        usleep(100000);
        if (atomic_load(&saw_prompt) && !atomic_load(&sent_cmd)) {
            atomic_store(&sent_cmd, true);
            const char *cmd = "uname -a; cat /proc/version; ls /; poweroff\n";
            temu_vm_send_input(vm, (const uint8_t *)cmd, (int)strlen(cmd));
        }
    }

    if (!atomic_load(&vm_done)) {
        fprintf(stderr, "\n[TEST] Stopping VM after timeout...\n");
        temu_vm_stop(vm);
    }

    fprintf(stderr, "[TEST] Cycles executed: %llu, prompt_seen=%d\n",
            (unsigned long long)temu_vm_get_cycles(vm),
            (int)atomic_load(&saw_prompt));
    temu_vm_destroy(vm);
    return atomic_load(&saw_prompt) ? 0 : 1;
}
