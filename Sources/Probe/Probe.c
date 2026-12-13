#include "Probe.h"
#include <libproc.h>
#include <mach/mach.h>
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <IOKit/IOKitLib.h>
#include <signal.h>
#include <errno.h>
#include <unistd.h>

static uint64_t birth(struct proc_bsdinfo b) {
    return b.pbi_start_tvsec * 1000000 + b.pbi_start_tvusec;
}

int jobs(Job **out) {
    int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t size = 0;
    *out = NULL;
    if (sysctl(mib, 4, NULL, &size, NULL, 0)) return 0;
    size += 256 * sizeof(struct kinfo_proc);
    struct kinfo_proc *records = malloc(size);
    if (!records || sysctl(mib, 4, records, &size, NULL, 0)) {
        free(records);
        return 0;
    }
    int n = (int)(size / sizeof(*records)), count = 0;
    Job *list = calloc(n, sizeof(Job));
    *out = list;
    if (!list) { free(records); return 0; }
    mach_timebase_info_data_t time;
    mach_timebase_info(&time);
    for (int i = 0; i < n; i++) {
        struct kinfo_proc *k = &records[i];
        int pid = k->kp_proc.p_pid;
        if (pid <= 0) continue;
        struct proc_taskinfo task = {0};
        int full = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, sizeof(task)) == sizeof(task);
        Job *j = &list[count++];
        j->pid = pid;
        j->parent = k->kp_eproc.e_ppid;
        j->uid = k->kp_eproc.e_ucred.cr_uid;
        struct timeval start = k->kp_proc.p_starttime;
        j->birth = start.tv_sec * 1000000 + start.tv_usec;
        if (!proc_name(pid, j->name, sizeof(j->name)))
            strlcpy(j->name, k->kp_proc.p_comm, sizeof(j->name));
        j->threads = task.pti_threadnum;
        j->cpu = j->memory = j->io = -1;
        struct rusage_info_v4 r;
        if (!proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&r)) {
            j->memory = r.ri_phys_footprint;
            j->io = r.ri_diskio_bytesread + r.ri_diskio_byteswritten;
            j->cpu = (r.ri_user_time + r.ri_system_time) * (double)time.numer / time.denom / 1e9;
        } else if (full) {
            j->cpu = (task.pti_total_user + task.pti_total_system) * (double)time.numer / time.denom / 1e9;
            j->memory = task.pti_resident_size;
        }
    }
    free(records);
    return count;
}

int stopJob(Job j, int force) {
    struct proc_bsdinfo b;
    if (j.pid <= 1 || j.pid == getpid() || j.uid != getuid()) return EPERM;
    if (proc_pidinfo(j.pid, PROC_PIDTBSDINFO, 0, &b, sizeof(b)) != sizeof(b)
        || birth(b) != j.birth || b.pbi_uid != j.uid) return ESRCH;
    return kill(j.pid, force ? SIGKILL : SIGTERM) ? errno : 0;
}

void executable(int pid, char *path) { proc_pidpath(pid, path, PROC_PIDPATHINFO_MAXSIZE); }

static double number(CFDictionaryRef dict, CFStringRef key) {
    CFNumberRef value = CFDictionaryGetValue(dict, key);
    double result = -1;
    if (value && CFGetTypeID(value) == CFNumberGetTypeID())
        CFNumberGetValue(value, kCFNumberDoubleType, &result);
    return result;
}

static void devices(Machine *m, int gpu) {
    io_iterator_t it;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,
        IOServiceMatching(gpu ? "IOAccelerator" : "IOBlockStorageDriver"), &it)) return;
    io_service_t service;
    while ((service = IOIteratorNext(it))) {
        CFDictionaryRef d = IORegistryEntryCreateCFProperty(service,
            gpu ? CFSTR("PerformanceStatistics") : CFSTR("Statistics"), NULL, 0);
        if (d && CFGetTypeID(d) == CFDictionaryGetTypeID()) {
            if (gpu) {
                m->gpu = number(d, CFSTR("Device Utilization %"));
                m->gpuMemory = number(d, CFSTR("In use system memory"));
            } else {
                double r = number(d, CFSTR("Bytes (Read)"));
                double w = number(d, CFSTR("Bytes (Write)"));
                if (r >= 0 && w >= 0) {
                    m->read = fmax(0, m->read) + r;
                    m->write = fmax(0, m->write) + w;
                }
            }
        }
        if (d) CFRelease(d);
        IOObjectRelease(service);
    }
    IOObjectRelease(it);
}

double ticks(Machine *m, int i, int total) { return total ? m->total[i] : m->busy[i]; }

Machine measure(void) {
    Machine m = {.gpu = -1, .gpuMemory = -1, .read = -1, .write = -1, .used = -1, .swap = -1};
    natural_t cores;
    processor_info_array_t info;
    mach_msg_type_number_t len;
    host_t host = mach_host_self();
    if (!host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &len)) {
        m.count = cores > 128 ? 128 : cores;
        for (int i = 0; i < m.count; ++i) {
            natural_t *c = ((processor_cpu_load_info_t)info)[i].cpu_ticks;
            m.busy[i] = (double)c[CPU_STATE_USER] + c[CPU_STATE_SYSTEM] + c[CPU_STATE_NICE];
            m.total[i] = m.busy[i] + c[CPU_STATE_IDLE];
        }
        vm_deallocate(mach_task_self(), (vm_address_t)info, len * sizeof(integer_t));
    }
    vm_statistics64_data_t v;
    len = HOST_VM_INFO64_COUNT;
    if (!host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&v, &len)) {
        double page = vm_kernel_page_size;
        m.wired = v.wire_count * page;
        m.compressed = v.compressor_page_count * page;
        m.used = m.wired + m.compressed + fmax(0, (double)v.internal_page_count - v.purgeable_count) * page;
        m.cached = (v.external_page_count + v.purgeable_count) * page;
    }
    mach_port_deallocate(mach_task_self(), host);
    size_t size = sizeof(m.pressure);
    sysctlbyname("kern.memorystatus_vm_pressure_level", &m.pressure, &size, NULL, 0);
    struct xsw_usage swap;
    size = sizeof(swap);
    if (!sysctlbyname("vm.swapusage", &swap, &size, NULL, 0)) m.swap = swap.xsu_used;
    devices(&m, 0);
    devices(&m, 1);
    return m;
}
