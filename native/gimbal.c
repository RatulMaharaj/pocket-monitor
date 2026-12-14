// Gimbal and zoom control for the DJI Osmo Pocket 3 in webcam mode.
//
// The camera exposes standard UVC camera controls: pan/tilt (arc-seconds),
// zoom (100-400) and roll (whole degrees). macOS owns the video interface, so
// the requests go to the USB control pipe through IOKit, which works while
// video is streaming and needs no special rights.
//
// Reads one command per line on stdin and answers with one JSON line:
//   get | pt <pan> <tilt> | zoom <n> | roll <deg>
// Build: clang -O2 -o gimbal gimbal.c -framework IOKit -framework CoreFoundation
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

enum { VID = 0x2ca3, PID = 0x0023, CAMERA = 1, IFACE = 0 };
enum { SEL_ZOOM = 0x0B, SEL_PANTILT = 0x0D, SEL_ROLL = 0x0F };
enum { SET_CUR = 0x01, GET_CUR = 0x81, GET_MIN = 0x82, GET_MAX = 0x83 };

static IOUSBDeviceInterface **dev;
static double pan_min, pan_max, tilt_min, tilt_max, roll_min, roll_max;
static int zoom_min, zoom_max;

static void drop(void) { if (dev) { (*dev)->Release(dev); dev = NULL; } }

static int ctrl(int request, int selector, void *data, int len) {
  if (!dev) return -1;
  IOUSBDevRequest r = {.bmRequestType = request == SET_CUR ? 0x21 : 0xA1, .bRequest = request,
                       .wValue = selector << 8, .wIndex = (CAMERA << 8) | IFACE, .wLength = len, .pData = data};
  if ((*dev)->DeviceRequest(dev, &r) != kIOReturnSuccess) { drop(); return -1; }
  return 0;
}
static int pantilt(int request, double *pan, double *tilt) {
  int32_t v[2];
  if (ctrl(request, SEL_PANTILT, v, sizeof v)) return -1;
  *pan = v[0] / 3600.0; *tilt = v[1] / 3600.0;
  return 0;
}
static int get16(int request, int selector, int is_signed, double *out) {
  uint16_t v;
  if (ctrl(request, selector, &v, sizeof v)) return -1;
  *out = is_signed ? (int16_t)v : v;
  return 0;
}

static int connect_camera(void) {
  if (dev) return 0;
  CFMutableDictionaryRef m = IOServiceMatching(kIOUSBDeviceClassName);
  int vid = VID, pid = PID;
  CFNumberRef v = CFNumberCreate(NULL, kCFNumberIntType, &vid), p = CFNumberCreate(NULL, kCFNumberIntType, &pid);
  CFDictionarySetValue(m, CFSTR(kUSBVendorID), v);
  CFDictionarySetValue(m, CFSTR(kUSBProductID), p);
  CFRelease(v); CFRelease(p);
  io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, m);
  if (!svc) return -1;
  IOCFPlugInInterface **plugin = NULL;
  SInt32 score;
  kern_return_t kr = IOCreatePlugInInterfaceForService(svc, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plugin, &score);
  IOObjectRelease(svc);
  if (kr != KERN_SUCCESS || !plugin) return -1;
  (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID), (LPVOID *)&dev);
  (*plugin)->Release(plugin);
  if (!dev) return -1;
  double zmin, zmax;
  if (pantilt(GET_MIN, &pan_min, &tilt_min) || pantilt(GET_MAX, &pan_max, &tilt_max) ||
      get16(GET_MIN, SEL_ZOOM, 0, &zmin) || get16(GET_MAX, SEL_ZOOM, 0, &zmax) ||
      get16(GET_MIN, SEL_ROLL, 1, &roll_min) || get16(GET_MAX, SEL_ROLL, 1, &roll_max)) { drop(); return -1; }
  zoom_min = (int)zmin; zoom_max = (int)zmax;
  return 0;
}

static double clamp(double x, double lo, double hi) { return x < lo ? lo : x > hi ? hi : x; }

static void report(void) {
  double pan, tilt, zoom, roll;
  if (connect_camera() || pantilt(GET_CUR, &pan, &tilt) || get16(GET_CUR, SEL_ZOOM, 0, &zoom) || get16(GET_CUR, SEL_ROLL, 1, &roll)) {
    puts("{\"ok\":false}");
  } else {
    printf("{\"ok\":true,\"pan\":%.2f,\"tilt\":%.2f,\"zoom\":%d,\"roll\":%d,"
           "\"range\":{\"pan\":[%.0f,%.0f],\"tilt\":[%.0f,%.0f],\"zoom\":[%d,%d],\"roll\":[%.0f,%.0f]}}\n",
           pan, tilt, (int)zoom, (int)roll, pan_min, pan_max, tilt_min, tilt_max, zoom_min, zoom_max, roll_min, roll_max);
  }
  fflush(stdout);
}

int main(void) {
  char line[128];
  while (fgets(line, sizeof line, stdin)) {
    double a, b;
    if (connect_camera() == 0) {
      if (sscanf(line, "pt %lf %lf", &a, &b) == 2) {
        int32_t v[2] = {(int32_t)lround(clamp(a, pan_min, pan_max) * 3600), (int32_t)lround(clamp(b, tilt_min, tilt_max) * 3600)};
        ctrl(SET_CUR, SEL_PANTILT, v, sizeof v);
      } else if (sscanf(line, "zoom %lf", &a) == 1) {
        uint16_t v = (uint16_t)lround(clamp(a, zoom_min, zoom_max));
        ctrl(SET_CUR, SEL_ZOOM, &v, sizeof v);
      } else if (sscanf(line, "roll %lf", &a) == 1) {
        int16_t v = (int16_t)lround(clamp(a, roll_min, roll_max));
        ctrl(SET_CUR, SEL_ROLL, &v, sizeof v);
      }
    }
    report();
  }
  return 0;
}
