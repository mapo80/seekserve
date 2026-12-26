// Fixed mpv_node ABI slice used by the video capability check.
#include <stdint.h>
#include <string.h>

typedef struct node node;
typedef struct { int num; node *values; char **keys; } list;
struct node { union { list *items; char *text; double number; } value; int format; };
static int reads, releases;
int property_reads(void) { return reads; }
int property_releases(void) { return releases; }

int mpv_get_property(void *handle, const char *name, int format, node *out) {
    ++reads;
    if (strcmp(name, "decoder-list") || format != 6 || (uintptr_t)handle == 1) return -1;
    static char *keys[] = {"driver", "codec"};
    static node fields[] = {{{.text = "lavc"}, 1}, {{.text = "h264"}, 1}};
    static list map = {2, fields, keys};
    static node decoder = {{.items = &map}, 8};
    static list array = {1, &decoder, 0};
    fields[1].value.text = (uintptr_t)handle == 2 ? "aac" : "h264";
    *out = (node){{.items = &array},7};
    return 0;
}
void mpv_free_node_contents(node *out) {
    if (out->format == 7) ++releases;
}
