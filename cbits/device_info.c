/*
 * Device information globals.
 *
 * Uses a set/get pattern: platform bridges call setDevice*() during
 * initialization, and Haskell code reads values via getDevice*().
 *
 * Android: jni_bridge.c calls setters in JNI_OnLoad after querying
 *          Build.MODEL, Build.VERSION.RELEASE, and DisplayMetrics.
 * iOS:     UIBridgeIOS.mm calls setters in setup_ios_platform_globals
 *          after querying utsname, UIDevice, and UIScreen.
 * Qt:      qt_main.c calls setters, the graphics too.
 * Desktop: falls back to sensible defaults ("desktop", "unknown", etc.).
 *
 * The name is the one the user gave the device: Android's device name
 * setting, the host name with Qt and in the terminal. The model stands in
 * where a platform sets none.
 */

#include "Hatter.h"

/* Define setDeviceModel and getDeviceModel for SETTER_AND_GETTER(DeviceModel, "desktop").
 * The getter returns "desktop" if the platform didn't set a value. */
#define SETTER_AND_GETTER(name, otherwise) \
    static const char *g_##name = NULL; \
    void set##name(const char *value) { g_##name = value; } \
    const char *get##name(void) { return g_##name ? g_##name : (otherwise); }

SETTER_AND_GETTER(DeviceModel, "desktop")
SETTER_AND_GETTER(DeviceName, getDeviceModel())
SETTER_AND_GETTER(DeviceSystem, "")
SETTER_AND_GETTER(DeviceOsVersion, "unknown")
SETTER_AND_GETTER(DeviceScreenDensity, "1.0")
/* Android lays out in pixels, so there it's the screen's density. */
SETTER_AND_GETTER(DeviceLayoutDensity, getDeviceScreenDensity())
SETTER_AND_GETTER(DeviceScreenWidth, "0")
SETTER_AND_GETTER(DeviceScreenHeight, "0")
SETTER_AND_GETTER(DeviceGraphics, "")
