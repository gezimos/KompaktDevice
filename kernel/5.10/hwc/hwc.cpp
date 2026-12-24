// HWC2 for the Kompakt's e-ink panel: SurfaceFlinger composes everything on the GPU into the client
// target, and each present copies it into a DRM dumb buffer on the kompakt-drm device.
#include <android/log.h>
#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>
#include <errno.h>
#include <fcntl.h>
#include <hardware/hwcomposer2.h>
#include <linux/dma-buf.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <map>

#define TAG "kompakt-hwc"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, TAG, __VA_ARGS__)

namespace {

constexpr uint32_t W = 480, H = 800;
constexpr int64_t VSYNC_NS = 16666667;
constexpr hwc2_display_t DISPLAY = 0;
constexpr const char *DOZE = "/sys/bus/platform/devices/odm:kompakt-eink/doze";

struct Drm {
	int fd = -1;
	uint32_t crtc = 0, conn = 0, fb = 0, handle = 0, pitch = 0;
	uint64_t size = 0;
	uint8_t *map = nullptr;
	drm_mode_modeinfo mode = {};
	bool lit = false;
} drm;

struct State {
	pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
	pthread_cond_t cond = PTHREAD_COND_INITIALIZER;
	HWC2_PFN_HOTPLUG hotplug = nullptr;
	HWC2_PFN_VSYNC vsync = nullptr;
	HWC2_PFN_REFRESH refresh = nullptr;
	hwc2_callback_data_t hotplug_data = nullptr, vsync_data = nullptr, refresh_data = nullptr;
	bool vsync_on = false, thread = false;
	int power = HWC2_POWER_MODE_OFF;
	std::map<hwc2_layer_t, int32_t> layers;
	hwc2_layer_t next_layer = 1;
	buffer_handle_t target = nullptr;
	int target_fence = -1;
	unsigned frames = 0;
} st;

void write_str(const char *path, const char *v)
{
	int fd = open(path, O_WRONLY);

	if (fd < 0)
		return;
	if (write(fd, v, strlen(v)) < 0)
		LOGE("write %s: %s", path, strerror(errno));
	close(fd);
}

bool drm_init()
{
	drm.fd = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
	if (drm.fd < 0) {
		LOGE("open card0: %s", strerror(errno));
		return false;
	}
	drm_mode_card_res res = {};
	if (ioctl(drm.fd, DRM_IOCTL_MODE_GETRESOURCES, &res) < 0)
		return false;
	uint32_t crtcs[8] = {}, conns[8] = {};
	res.crtc_id_ptr = (uintptr_t)crtcs; res.count_crtcs = 8;
	res.connector_id_ptr = (uintptr_t)conns; res.count_connectors = 8;
	res.count_fbs = res.count_encoders = 0;
	if (ioctl(drm.fd, DRM_IOCTL_MODE_GETRESOURCES, &res) < 0 || !res.count_crtcs || !res.count_connectors) {
		LOGE("no crtc/connector");
		return false;
	}
	drm.crtc = crtcs[0];
	drm.conn = conns[0];

	drm_mode_modeinfo modes[8] = {};
	drm_mode_get_connector c = {};
	c.connector_id = drm.conn;
	ioctl(drm.fd, DRM_IOCTL_MODE_GETCONNECTOR, &c);     // zero counts: probes the modes
	c.modes_ptr = (uintptr_t)modes; c.count_modes = c.count_modes < 8 ? c.count_modes : 8;
	c.count_props = c.count_encoders = 0;
	if (ioctl(drm.fd, DRM_IOCTL_MODE_GETCONNECTOR, &c) < 0 || !c.count_modes) {
		LOGE("no mode");
		return false;
	}
	drm.mode = modes[0];

	drm_mode_create_dumb cd = {};
	cd.width = W; cd.height = H; cd.bpp = 32;
	if (ioctl(drm.fd, DRM_IOCTL_MODE_CREATE_DUMB, &cd) < 0) {
		LOGE("create dumb: %s", strerror(errno));
		return false;
	}
	drm.handle = cd.handle; drm.pitch = cd.pitch; drm.size = cd.size;
	drm_mode_fb_cmd2 fb = {};
	fb.width = W; fb.height = H; fb.pixel_format = DRM_FORMAT_XRGB8888;
	fb.handles[0] = drm.handle; fb.pitches[0] = drm.pitch;
	if (ioctl(drm.fd, DRM_IOCTL_MODE_ADDFB2, &fb) < 0) {
		LOGE("addfb2: %s", strerror(errno));
		return false;
	}
	drm.fb = fb.fb_id;
	drm_mode_map_dumb md = {};
	md.handle = drm.handle;
	if (ioctl(drm.fd, DRM_IOCTL_MODE_MAP_DUMB, &md) < 0)
		return false;
	drm.map = (uint8_t *)mmap(nullptr, drm.size, PROT_READ | PROT_WRITE, MAP_SHARED, drm.fd, md.offset);
	if (drm.map == MAP_FAILED) {
		LOGE("mmap dumb: %s", strerror(errno));
		return false;
	}
	memset(drm.map, 0xff, drm.size);
	LOGI("drm: crtc %u connector %u mode %ux%u fb %u pitch %u", drm.crtc, drm.conn, drm.mode.hdisplay,
	     drm.mode.vdisplay, drm.fb, drm.pitch);
	return true;
}

void drm_light(bool on)
{
	drm_mode_crtc c = {};

	c.crtc_id = drm.crtc;
	if (on) {
		c.fb_id = drm.fb;
		c.set_connectors_ptr = (uintptr_t)&drm.conn;
		c.count_connectors = 1;
		c.mode_valid = 1;
		c.mode = drm.mode;
	}
	if (ioctl(drm.fd, DRM_IOCTL_MODE_SETCRTC, &c) < 0)
		LOGE("setcrtc(%d): %s", on, strerror(errno));
	drm.lit = on;
}

void drm_dirty()
{
	drm_mode_fb_dirty_cmd d = {};

	d.fb_id = drm.fb;
	if (ioctl(drm.fd, DRM_IOCTL_MODE_DIRTYFB, &d) < 0)
		LOGE("dirtyfb: %s", strerror(errno));
}

void wait_fence(int fd)
{
	if (fd < 0)
		return;
	struct pollfd p = { fd, POLLIN, 0 };

	if (poll(&p, 1, 1000) <= 0)
		LOGE("acquire fence timed out");
	close(fd);
}

// The gralloc handle's first fd is the buffer's dma-buf. RGBA_8888 in, XRGB8888 (B,G,R,X) out.
bool blit(buffer_handle_t h)
{
	if (!h || h->numFds < 1)
		return false;
	int fd = -1;
	off_t size = 0;

	for (int i = 0; i < h->numFds && fd < 0; i++) {     // fd 0 is MediaTek's gralloc_extra metadata
		off_t sz = lseek(h->data[i], 0, SEEK_END);

		if (sz >= (off_t)(W * H * 4)) {
			fd = h->data[i];
			size = sz;
		}
	}
	if (fd < 0) {
		LOGE("client target has no buffer fd");
		return false;
	}
	uint32_t stride = size / H / 4;     // pixels; the allocator pads width and nothing else

	if (st.frames == 0)
		LOGI("target: %d fds %d ints, %ld bytes, stride %u px, ints %x %x %x %x %x %x", h->numFds, h->numInts,
		     (long)size, stride, h->numInts > 0 ? h->data[h->numFds] : 0, h->numInts > 1 ? h->data[h->numFds + 1] : 0,
		     h->numInts > 2 ? h->data[h->numFds + 2] : 0, h->numInts > 3 ? h->data[h->numFds + 3] : 0,
		     h->numInts > 4 ? h->data[h->numFds + 4] : 0, h->numInts > 5 ? h->data[h->numFds + 5] : 0);
	uint8_t *src = (uint8_t *)mmap(nullptr, size, PROT_READ, MAP_SHARED, fd, 0);

	if (src == MAP_FAILED) {
		LOGE("mmap target: %s", strerror(errno));
		return false;
	}
	struct dma_buf_sync s = { DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ };

	ioctl(fd, DMA_BUF_IOCTL_SYNC, &s);
	for (uint32_t y = 0; y < H; y++) {      // the panel is mounted upside down: turn the frame 180 degrees
		const uint32_t *in = (const uint32_t *)(src + (size_t)y * stride * 4);
		uint32_t *out = (uint32_t *)(drm.map + (size_t)(H - 1 - y) * drm.pitch);

		for (uint32_t x = 0; x < W; x++) {
			uint32_t p = in[x];                 // A B G R in a little-endian word
			out[W - 1 - x] = ((p & 0xff) << 16) | (p & 0xff00) | ((p >> 16) & 0xff);
		}
	}
	s.flags = DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ;
	ioctl(fd, DMA_BUF_IOCTL_SYNC, &s);
	munmap(src, size);
	return true;
}

void *vsync_thread(void *)
{
	for (;;) {
		pthread_mutex_lock(&st.lock);
		while (!st.vsync_on || !st.vsync)
			pthread_cond_wait(&st.cond, &st.lock);
		HWC2_PFN_VSYNC cb = st.vsync;
		hwc2_callback_data_t data = st.vsync_data;

		pthread_mutex_unlock(&st.lock);
		struct timespec t;

		clock_gettime(CLOCK_MONOTONIC, &t);
		int64_t now = t.tv_sec * 1000000000LL + t.tv_nsec;
		int64_t next = (now / VSYNC_NS + 1) * VSYNC_NS;

		t.tv_sec = next / 1000000000LL; t.tv_nsec = next % 1000000000LL;
		clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &t, nullptr);
		cb(data, DISPLAY, next);
	}
	return nullptr;
}

// ---- HWC2 entry points

#define FN(name, ...) int32_t name(hwc2_device_t *, __VA_ARGS__)
#define OK HWC2_ERROR_NONE

int32_t bad_display(hwc2_display_t d) { return d == DISPLAY ? OK : HWC2_ERROR_BAD_DISPLAY; }

void get_capabilities(hwc2_device_t *, uint32_t *n, int32_t *) { *n = 0; }
FN(create_virtual, uint32_t, uint32_t, int32_t *, hwc2_display_t *) { return HWC2_ERROR_UNSUPPORTED; }
FN(destroy_virtual, hwc2_display_t) { return HWC2_ERROR_UNSUPPORTED; }
void dump(hwc2_device_t *, uint32_t *n, char *) { *n = 0; }
uint32_t max_virtual(hwc2_device_t *) { return 0; }

FN(register_callback, int32_t desc, hwc2_callback_data_t data, hwc2_function_pointer_t fn)
{
	pthread_mutex_lock(&st.lock);
	switch (desc) {
	case HWC2_CALLBACK_HOTPLUG: st.hotplug = (HWC2_PFN_HOTPLUG)fn; st.hotplug_data = data; break;
	case HWC2_CALLBACK_REFRESH: st.refresh = (HWC2_PFN_REFRESH)fn; st.refresh_data = data; break;
	case HWC2_CALLBACK_VSYNC: st.vsync = (HWC2_PFN_VSYNC)fn; st.vsync_data = data; break;
	}
	HWC2_PFN_HOTPLUG hp = st.hotplug;
	hwc2_callback_data_t hd = st.hotplug_data;

	pthread_cond_broadcast(&st.cond);
	pthread_mutex_unlock(&st.lock);
	if (desc == HWC2_CALLBACK_HOTPLUG && hp)
		hp(hd, DISPLAY, HWC2_CONNECTION_CONNECTED);
	return OK;
}

FN(accept_changes, hwc2_display_t d) { return bad_display(d); }

FN(create_layer, hwc2_display_t d, hwc2_layer_t *out)
{
	if (d != DISPLAY)
		return HWC2_ERROR_BAD_DISPLAY;
	pthread_mutex_lock(&st.lock);
	*out = st.next_layer++;
	st.layers[*out] = HWC2_COMPOSITION_CLIENT;
	pthread_mutex_unlock(&st.lock);
	return OK;
}

FN(destroy_layer, hwc2_display_t d, hwc2_layer_t l)
{
	pthread_mutex_lock(&st.lock);
	size_t n = st.layers.erase(l);

	pthread_mutex_unlock(&st.lock);
	return d != DISPLAY ? HWC2_ERROR_BAD_DISPLAY : n ? OK : HWC2_ERROR_BAD_LAYER;
}

FN(get_active_config, hwc2_display_t d, hwc2_config_t *c) { *c = 1; return bad_display(d); }

FN(get_changed_types, hwc2_display_t d, uint32_t *n, hwc2_layer_t *layers, int32_t *types)
{
	uint32_t i = 0, want = 0;

	pthread_mutex_lock(&st.lock);
	for (auto &l : st.layers)
		if (l.second != HWC2_COMPOSITION_CLIENT) {
			if (layers && i < *n) {
				layers[i] = l.first;
				types[i] = HWC2_COMPOSITION_CLIENT;
				i++;
			}
			want++;
		}
	pthread_mutex_unlock(&st.lock);
	*n = layers ? i : want;
	return bad_display(d);
}

FN(client_target_support, hwc2_display_t d, uint32_t w, uint32_t h, int32_t format, int32_t)
{
	if (d != DISPLAY)
		return HWC2_ERROR_BAD_DISPLAY;
	return w == W && h == H && format == HAL_PIXEL_FORMAT_RGBA_8888 ? OK : HWC2_ERROR_UNSUPPORTED;
}

FN(get_color_modes, hwc2_display_t d, uint32_t *n, int32_t *modes)
{
	if (modes)
		modes[0] = HAL_COLOR_MODE_NATIVE;
	*n = 1;
	return bad_display(d);
}

FN(get_attribute, hwc2_display_t d, hwc2_config_t, int32_t attr, int32_t *v)
{
	switch (attr) {
	case HWC2_ATTRIBUTE_WIDTH: *v = W; break;
	case HWC2_ATTRIBUTE_HEIGHT: *v = H; break;
	case HWC2_ATTRIBUTE_VSYNC_PERIOD: *v = VSYNC_NS; break;
	case HWC2_ATTRIBUTE_DPI_X:
	case HWC2_ATTRIBUTE_DPI_Y: *v = 213000; break;
	default: *v = -1;
	}
	return bad_display(d);
}

FN(get_configs, hwc2_display_t d, uint32_t *n, hwc2_config_t *c)
{
	if (c)
		c[0] = 1;
	*n = 1;
	return bad_display(d);
}

FN(get_name, hwc2_display_t d, uint32_t *size, char *name)
{
	static const char n[] = "Kompakt e-ink";

	if (!name)
		*size = sizeof(n) - 1;
	else {
		uint32_t k = *size < sizeof(n) - 1 ? *size : sizeof(n) - 1;

		memcpy(name, n, k);
		*size = k;
	}
	return bad_display(d);
}

FN(get_requests, hwc2_display_t d, int32_t *r, uint32_t *n, hwc2_layer_t *, int32_t *) { *r = 0; *n = 0; return bad_display(d); }
FN(get_type, hwc2_display_t d, int32_t *t) { *t = HWC2_DISPLAY_TYPE_PHYSICAL; return bad_display(d); }
FN(get_doze, hwc2_display_t d, int32_t *s) { *s = 1; return bad_display(d); }

FN(get_hdr, hwc2_display_t d, uint32_t *n, int32_t *, float *a, float *b, float *c)
{
	*n = 0; *a = *b = *c = 0;
	return bad_display(d);
}

FN(get_release_fences, hwc2_display_t d, uint32_t *n, hwc2_layer_t *, int32_t *) { *n = 0; return bad_display(d); }

FN(set_active_config, hwc2_display_t d, hwc2_config_t c) { return d != DISPLAY ? HWC2_ERROR_BAD_DISPLAY : c == 1 ? OK : HWC2_ERROR_BAD_CONFIG; }

FN(set_client_target, hwc2_display_t d, buffer_handle_t t, int32_t fence, int32_t, hwc_region_t)
{
	if (st.target_fence >= 0)
		close(st.target_fence);
	st.target = t;
	st.target_fence = fence;
	return bad_display(d);
}

FN(set_color_mode, hwc2_display_t d, int32_t m) { return d != DISPLAY ? HWC2_ERROR_BAD_DISPLAY : m == HAL_COLOR_MODE_NATIVE ? OK : HWC2_ERROR_UNSUPPORTED; }
FN(set_color_transform, hwc2_display_t d, const float *, int32_t) { return bad_display(d); }
FN(set_output_buffer, hwc2_display_t, buffer_handle_t, int32_t f) { if (f >= 0) close(f); return HWC2_ERROR_UNSUPPORTED; }

FN(set_power_mode, hwc2_display_t d, int32_t mode)
{
	if (d != DISPLAY)
		return HWC2_ERROR_BAD_DISPLAY;
	pthread_mutex_lock(&st.lock);
	if (mode == st.power) {
		pthread_mutex_unlock(&st.lock);
		return OK;
	}
	switch (mode) {
	case HWC2_POWER_MODE_ON:
		write_str(DOZE, "0");
		if (st.frames)      // at boot the logo stays until there is a frame
			drm_light(true);
		break;
	case HWC2_POWER_MODE_OFF:
		write_str(DOZE, "0");
		drm_light(false);
		break;
	case HWC2_POWER_MODE_DOZE:
	case HWC2_POWER_MODE_DOZE_SUSPEND:
		write_str(DOZE, "1");
		drm_light(false);
		break;
	default:
		pthread_mutex_unlock(&st.lock);
		return HWC2_ERROR_BAD_PARAMETER;
	}
	st.power = mode;
	pthread_mutex_unlock(&st.lock);
	LOGI("power mode %d", mode);
	return OK;
}

FN(set_vsync, hwc2_display_t d, int32_t on)
{
	pthread_mutex_lock(&st.lock);
	st.vsync_on = on == HWC2_VSYNC_ENABLE;
	pthread_cond_broadcast(&st.cond);
	pthread_mutex_unlock(&st.lock);
	return bad_display(d);
}

FN(validate, hwc2_display_t d, uint32_t *types, uint32_t *requests)
{
	uint32_t n = 0;

	pthread_mutex_lock(&st.lock);
	for (auto &l : st.layers)
		if (l.second != HWC2_COMPOSITION_CLIENT)
			n++;
	pthread_mutex_unlock(&st.lock);
	*types = n;
	*requests = 0;
	if (d != DISPLAY)
		return HWC2_ERROR_BAD_DISPLAY;
	return n ? HWC2_ERROR_HAS_CHANGES : OK;
}

FN(present, hwc2_display_t d, int32_t *fence)
{
	*fence = -1;
	if (d != DISPLAY)
		return HWC2_ERROR_BAD_DISPLAY;
	wait_fence(st.target_fence);
	st.target_fence = -1;
	pthread_mutex_lock(&st.lock);
	if (st.power == HWC2_POWER_MODE_ON && st.target && blit(st.target)) {
		drm.lit ? drm_dirty() : drm_light(true);
		if (++st.frames % 20 == 1)
			LOGI("presented %u frames", st.frames);
	}
	pthread_mutex_unlock(&st.lock);
	return OK;
}

FN(layer_buffer, hwc2_display_t, hwc2_layer_t, buffer_handle_t, int32_t f) { if (f >= 0) close(f); return OK; }
FN(layer_type, hwc2_display_t, hwc2_layer_t l, int32_t type)
{
	pthread_mutex_lock(&st.lock);
	auto it = st.layers.find(l);
	bool ok = it != st.layers.end();

	if (ok)
		it->second = type;
	pthread_mutex_unlock(&st.lock);
	return ok ? OK : HWC2_ERROR_BAD_LAYER;
}
FN(layer_noop_cursor, hwc2_display_t, hwc2_layer_t, int32_t, int32_t) { return OK; }
FN(layer_noop_region, hwc2_display_t, hwc2_layer_t, hwc_region_t) { return OK; }
FN(layer_noop_i32, hwc2_display_t, hwc2_layer_t, int32_t) { return OK; }
FN(layer_noop_color, hwc2_display_t, hwc2_layer_t, hwc_color_t) { return OK; }
FN(layer_noop_rect, hwc2_display_t, hwc2_layer_t, hwc_rect_t) { return OK; }
FN(layer_noop_frect, hwc2_display_t, hwc2_layer_t, hwc_frect_t) { return OK; }
FN(layer_noop_float, hwc2_display_t, hwc2_layer_t, float) { return OK; }
FN(layer_noop_u32, hwc2_display_t, hwc2_layer_t, uint32_t) { return OK; }
FN(layer_noop_stream, hwc2_display_t, hwc2_layer_t, const native_handle_t *) { return HWC2_ERROR_UNSUPPORTED; }

hwc2_function_pointer_t get_function(hwc2_device_t *, int32_t d)
{
#define F(id, fn) case HWC2_FUNCTION_##id: return (hwc2_function_pointer_t)fn
	switch (d) {
	F(CREATE_VIRTUAL_DISPLAY, create_virtual);
	F(DESTROY_VIRTUAL_DISPLAY, destroy_virtual);
	F(DUMP, dump);
	F(GET_MAX_VIRTUAL_DISPLAY_COUNT, max_virtual);
	F(REGISTER_CALLBACK, register_callback);
	F(ACCEPT_DISPLAY_CHANGES, accept_changes);
	F(CREATE_LAYER, create_layer);
	F(DESTROY_LAYER, destroy_layer);
	F(GET_ACTIVE_CONFIG, get_active_config);
	F(GET_CHANGED_COMPOSITION_TYPES, get_changed_types);
	F(GET_CLIENT_TARGET_SUPPORT, client_target_support);
	F(GET_COLOR_MODES, get_color_modes);
	F(GET_DISPLAY_ATTRIBUTE, get_attribute);
	F(GET_DISPLAY_CONFIGS, get_configs);
	F(GET_DISPLAY_NAME, get_name);
	F(GET_DISPLAY_REQUESTS, get_requests);
	F(GET_DISPLAY_TYPE, get_type);
	F(GET_DOZE_SUPPORT, get_doze);
	F(GET_HDR_CAPABILITIES, get_hdr);
	F(GET_RELEASE_FENCES, get_release_fences);
	F(PRESENT_DISPLAY, present);
	F(SET_ACTIVE_CONFIG, set_active_config);
	F(SET_CLIENT_TARGET, set_client_target);
	F(SET_COLOR_MODE, set_color_mode);
	F(SET_COLOR_TRANSFORM, set_color_transform);
	F(SET_OUTPUT_BUFFER, set_output_buffer);
	F(SET_POWER_MODE, set_power_mode);
	F(SET_VSYNC_ENABLED, set_vsync);
	F(VALIDATE_DISPLAY, validate);
	F(SET_CURSOR_POSITION, layer_noop_cursor);
	F(SET_LAYER_BUFFER, layer_buffer);
	F(SET_LAYER_SURFACE_DAMAGE, layer_noop_region);
	F(SET_LAYER_BLEND_MODE, layer_noop_i32);
	F(SET_LAYER_COLOR, layer_noop_color);
	F(SET_LAYER_COMPOSITION_TYPE, layer_type);
	F(SET_LAYER_DATASPACE, layer_noop_i32);
	F(SET_LAYER_DISPLAY_FRAME, layer_noop_rect);
	F(SET_LAYER_PLANE_ALPHA, layer_noop_float);
	F(SET_LAYER_SIDEBAND_STREAM, layer_noop_stream);
	F(SET_LAYER_SOURCE_CROP, layer_noop_frect);
	F(SET_LAYER_TRANSFORM, layer_noop_i32);
	F(SET_LAYER_VISIBLE_REGION, layer_noop_region);
	F(SET_LAYER_Z_ORDER, layer_noop_u32);
	default: return nullptr;
	}
}

hwc2_device_t device;

int close_device(hw_device_t *) { return 0; }

int open_device(const hw_module_t *module, const char *name, hw_device_t **out)
{
	if (strcmp(name, HWC_HARDWARE_COMPOSER))
		return -EINVAL;
	if (drm.fd < 0 && !drm_init())
		return -ENODEV;
	if (!st.thread) {
		pthread_t t;

		pthread_create(&t, nullptr, vsync_thread, nullptr);
		pthread_detach(t);
		st.thread = true;
	}
	device.common.tag = HARDWARE_DEVICE_TAG;
	device.common.version = HWC_DEVICE_API_VERSION_2_0;
	device.common.module = const_cast<hw_module_t *>(module);
	device.common.close = close_device;
	device.getCapabilities = get_capabilities;
	device.getFunction = get_function;
	*out = &device.common;
	LOGI("opened");
	return 0;
}

hw_module_methods_t methods = { open_device };

} // namespace

extern "C" __attribute__((visibility("default"))) hw_module_t HAL_MODULE_INFO_SYM = {
	.tag = HARDWARE_MODULE_TAG,
	.module_api_version = HWC_MODULE_API_VERSION_0_1,
	.hal_api_version = HARDWARE_HAL_API_VERSION,
	.id = HWC_HARDWARE_MODULE_ID,
	.name = "Kompakt e-ink composer",
	.author = "KompaktDevice",
	.methods = &methods,
};
