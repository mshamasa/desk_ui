// The C side of root.zig: libwayland's protocol calls are static inline functions in the
// wayland-scanner header, easiest called from C. root.zig declares these functions and wraps them.

#include <stdlib.h>
#include <string.h>
#include <wayland-client.h>

#include "wlr-layer-shell-unstable-v1-client-protocol.h"

// What `get_popup` takes (build.zig points the generated code here). Only ever looked at if we
// sent `get_popup`, which we never do.
const struct wl_interface dk_layer_xdg_popup_stub = {"xdg_popup", 1, 0, NULL, 0, NULL};

// Mirrored by `State` in root.zig.
struct dk_layer_state {
    uint32_t width, height;
    int32_t configured, resized, closed;
};

// Mirrored by `CreateOptions` in root.zig.
struct dk_layer_options {
    const char *namespace_;
    uint32_t layer;
    uint32_t anchor;
    uint32_t width, height;
    int32_t margin_top, margin_right, margin_bottom, margin_left;
    int32_t exclusive_zone;
    uint32_t keyboard;
};

struct dk_layer {
    struct dk_layer_state state;
    struct wl_display *display;
    struct wl_event_queue *queue;
    struct wl_registry *registry;
    struct zwlr_layer_shell_v1 *shell;
    uint32_t shell_version;
    struct wl_surface *surface;
    struct zwlr_layer_surface_v1 *layer;
};

static void registry_global(void *data, struct wl_registry *registry, uint32_t name, const char *interface,
                            uint32_t version) {
    struct dk_layer *l = data;
    if (l->shell == NULL && strcmp(interface, zwlr_layer_shell_v1_interface.name) == 0) {
        l->shell_version = version < 4 ? version : 4;
        l->shell = wl_registry_bind(registry, name, &zwlr_layer_shell_v1_interface, l->shell_version);
    }
}

static void registry_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data, (void)registry, (void)name;
}

static const struct wl_registry_listener registry_listener = {registry_global, registry_global_remove};

static void layer_configure(void *data, struct zwlr_layer_surface_v1 *layer, uint32_t serial, uint32_t width,
                            uint32_t height) {
    struct dk_layer *l = data;
    zwlr_layer_surface_v1_ack_configure(layer, serial);
    if (!l->state.configured || width != l->state.width || height != l->state.height) l->state.resized = 1;
    l->state.width = width;
    l->state.height = height;
    l->state.configured = 1;
}

static void layer_closed(void *data, struct zwlr_layer_surface_v1 *layer) {
    struct dk_layer *l = data;
    (void)layer;
    l->state.closed = 1;
}

static const struct zwlr_layer_surface_v1_listener layer_listener = {layer_configure, layer_closed};

void dk_layer_free(struct dk_layer *l) {
    if (l == NULL) return;
    if (l->layer) zwlr_layer_surface_v1_destroy(l->layer);
    if (l->shell) {
        if (l->shell_version >= 3)
            zwlr_layer_shell_v1_destroy(l->shell);
        else
            wl_proxy_destroy((struct wl_proxy *)l->shell);
    }
    if (l->registry) wl_registry_destroy(l->registry);
    if (l->queue) wl_event_queue_destroy(l->queue);
    free(l);
}

// Everything we create lives on our own event queue: the display's owner (SDL) dispatches its
// queue, we dispatch ours, and neither sees the other's events.
struct dk_layer *dk_layer_new(struct wl_display *display, struct wl_surface *surface) {
    struct dk_layer *l = calloc(1, sizeof *l);
    if (l == NULL) return NULL;
    l->display = display;
    l->surface = surface;
    l->queue = wl_display_create_queue(display);
    struct wl_display *wrapper = wl_proxy_create_wrapper(display);
    if (l->queue == NULL || wrapper == NULL) {
        if (wrapper) wl_proxy_wrapper_destroy(wrapper);
        dk_layer_free(l);
        return NULL;
    }
    wl_proxy_set_queue((struct wl_proxy *)wrapper, l->queue);
    l->registry = wl_display_get_registry(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (l->registry == NULL) {
        dk_layer_free(l);
        return NULL;
    }
    wl_registry_add_listener(l->registry, &registry_listener, l);
    if (wl_display_roundtrip_queue(display, l->queue) < 0 || l->shell == NULL) {
        dk_layer_free(l);
        return NULL;
    }
    return l;
}

struct dk_layer_state *dk_layer_state(struct dk_layer *l) {
    return &l->state;
}

// Map: give the surface its layer role and wait for the compositor's first configure (its size).
int dk_layer_show(struct dk_layer *l, const struct dk_layer_options *o) {
    if (l->layer) return 0;
    l->state.configured = 0;
    l->state.closed = 0;
    l->layer = zwlr_layer_shell_v1_get_layer_surface(l->shell, l->surface, NULL, o->layer, o->namespace_);
    if (l->layer == NULL) return -1;
    zwlr_layer_surface_v1_add_listener(l->layer, &layer_listener, l);
    zwlr_layer_surface_v1_set_size(l->layer, o->width, o->height);
    zwlr_layer_surface_v1_set_anchor(l->layer, o->anchor);
    zwlr_layer_surface_v1_set_margin(l->layer, o->margin_top, o->margin_right, o->margin_bottom, o->margin_left);
    zwlr_layer_surface_v1_set_exclusive_zone(l->layer, o->exclusive_zone);
    // "On demand" is version 4; before it, 1 meant exclusive and that is all there was.
    uint32_t keyboard = o->keyboard;
    if (keyboard > 1 && l->shell_version < 4) keyboard = 1;
    zwlr_layer_surface_v1_set_keyboard_interactivity(l->layer, keyboard);
    // The first commit has no buffer: it asks for a configure.
    wl_surface_commit(l->surface);
    while (!l->state.configured && !l->state.closed) {
        if (wl_display_roundtrip_queue(l->display, l->queue) < 0) return -1;
    }
    return l->state.closed ? -1 : 0;
}

// Unmap: drop the role object and the buffer, so a later show starts from a clean surface.
void dk_layer_hide(struct dk_layer *l) {
    if (l->layer == NULL) return;
    zwlr_layer_surface_v1_destroy(l->layer);
    l->layer = NULL;
    l->state.configured = 0;
    wl_surface_attach(l->surface, NULL, 0, 0);
    wl_surface_commit(l->surface);
    wl_display_flush(l->display);
}

// Handle what arrived for us (configures, closed) since the display was last read.
int dk_layer_dispatch(struct dk_layer *l) {
    return wl_display_dispatch_queue_pending(l->display, l->queue);
}
