#include <stdint.h>
typedef struct {
    int pid, parent, threads;
    uint32_t uid;
    uint64_t birth;
    double cpu, memory, io;
    char name[128];
} Job;
typedef struct {
    double busy[128], total[128];
    int count, pressure;
    double used, wired, compressed, cached, swap, read, write, gpu, gpuMemory;
} Machine;
int jobs(Job **out);
int stopJob(Job job, int force);
void executable(int pid, char *path);
Machine measure(void);
double ticks(Machine *m, int i, int total);
