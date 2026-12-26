// Minimal libmpv event source. Inject failed submissions without real media.
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

typedef struct { const char *name; int format; void *data; } property;
typedef struct { int id, error; uint64_t userdata; void *data; } event;
typedef struct { void (*wake)(void*); void *arg; int initial; } player;
static int destroyed, commands, loads, lists, remaining, reject, hook, query, pos, header, started;
static struct {const char *name; uint64_t id;} data = {"on_load", 22};
static event load = {25, 0, 0, &data};
int property_reads(void) { return query; }
int header_value(void) { return header; }
int start_value(void) { return started; }
void emit_load(player *p, int index) {
    pos=index;
    header=started=0;
    hook=1;
    p->wake(p->arg);
}
int mpv_get_property(player *p, const char* name, int format, void* value) {
    if (!strcmp(name, "playlist-pos")) {
        ++query;
        *(int64_t*)value=pos;
        return 0;
    }
    return -1;
}
int mpv_set_property_string(player *p, const char* name, const char* value) {
    if (!strcmp(name, "start")) started=(int)(atof(value)*1000);
    return 0;
}
int continued;
int hook_count(void) { return continued; }
int mpv_hook_continue(player *p, uint64_t id) { ++continued; return 0; }
int fail_initialize(void) { reject=1; return 0; }
void mpv_destroy(player *p) { ++destroyed; free(p); }
void mpv_wakeup(player *p) {}
struct node;
struct list {int n;struct node *items; char **keys;};
struct node {union { struct list *list; char *text; double data; } u; int format;};

static double seconds;
static property time_pos = {"time-pos", 5, &seconds};
static event position = {22, 0, 0, &time_pos};
void emit_positions(player *p,int n) {
    remaining=n;
    seconds=0;
    p->wake(p->arg);
}
static property idle = {"idle-active", 3, NULL};
static event ready = {22, 0, 0, &idle}, empty;
int destroy_count(void) { return destroyed; }
int file_count(void) { return loads; }
int list_count(void) { return lists; }
int command_count(void) { return commands; }
player *mpv_create(void) { return calloc(1,sizeof(player)); }
int mpv_set_option_string(player *p,const char* k,const char* v) { return 0; }
int mpv_initialize(player *p) { if (reject) {reject=0; return -1;} return 0; }
void mpv_set_wakeup_callback(player *p,void(*cb)(void*),void *arg) {p->wake=cb;p->arg=arg;}
void mpv_terminate_destroy(player *p) { if (p->wake) abort(); ++destroyed; free(p); }
int mpv_observe_property(player *p,uint64_t id,const char *name,int f) {
    if (!strcmp(name,"idle-active")) { p->initial=1; p->wake(p->arg); }
    return 0;
}
event *mpv_wait_event(player *p,double timeout) {
    if (hook) { hook=0; return &load; }
    if (remaining > 0) {
        --remaining;
        seconds++;
        return &position;
    }
    if (!p->initial) return &empty;
    p->initial=0;
    return &ready;
}
// Auto-selection already picked embedded track 1. Setting the same sid
// produces no new sub-text event in mpv.
static int sid_reads, sid_frees;
int subtitle_reads(void) { return sid_reads; }
int subtitle_frees(void) { return sid_frees; }
char *mpv_get_property_string(player *p,const char *k) {
    if (strcmp(k, "sid")) return NULL;
    ++sid_reads;
    return strdup("1");
}
void mpv_free(void *p) { ++sid_frees; free(p); }
int mpv_request_log_messages(player *p,const char *s) { return 0; }
int mpv_hook_add(player *p,uint64_t id,const char *s,int prio) { return 0; }
int mpv_set_property(player *p,const char *s,int format,void *data) {
    if (!strcmp(s,"http-header-fields") && format==6) {
        struct node *node=data;
        if (node->format==7 && node->u.list->n==1)
            header=atoi(node->u.list->items[0].u.text+7);
    }
    return 0;
}
int mpv_set_property_async(player *p,uint64_t id,const char *s,int f,void *data) {return -1;}
const char *mpv_error_string(int code) {return "controlled failure";}
static char path[4096];
const char *file_arg(void) { return path; }
static int parsed;
int playlist_valid(void) { return parsed; }
int mpv_command(player *p,const char **args) {
    if (!strcmp(args[0],"loadlist") || !strcmp(args[0],"loadfile") ||
        !strcmp(args[0],"sub-add")) snprintf(path,sizeof(path),"%s",args[1]);
    if (!strcmp(args[0],"loadlist")) {
        FILE *f=fopen(path,"rb");
        char buf[64]={0};
        parsed=f && fread(buf,1,sizeof(buf)-1,f) && !strcmp(buf,"/tmp/a.mkv\n/tmp/b.mkv\n");
        if (f) fclose(f);
    }
    ++commands;
    if (!strcmp(args[0],"loadfile")) ++loads;
    if (!strcmp(args[0],"loadlist")) ++lists;
    return 0;
}
int mpv_command_async(player *p,uint64_t id,const char **args) {return -1;}

static int vm_mode, vm_count;
int vm_reset(void) { vm_count=0; return vm_mode=0; }
int vm_probes(void) { return vm_count; }
int vm_refuse(void) { return vm_mode=1; }
int vm_allow(void) { return vm_mode=2; }
void *MediaKitAndroidHelperGetJavaVM(void) {
    ++vm_count;
    return vm_mode==0 ? NULL : &vm_count;
}
int mpv_lavc_set_java_vm(void *vm) {return vm_mode==2 && vm==&vm_count ? 0 : -1;}
int8_t MediaKitAndroidHelperIsEmulator(void) {return 1;}
