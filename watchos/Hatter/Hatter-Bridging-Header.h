#include "Absent.h"
#include "Hatter.h"
#include "UIBridge.h"
#include "PermissionBridge.h"
#include "SecureStorageBridge.h"
#include "BleBridge.h"
#include "DialogBridge.h"
#include "LocationBridge.h"
#include "AuthSessionBridge.h"
#include "CameraBridge.h"
#include "BottomSheetBridge.h"
#include "NetworkStatusBridge.h"
#include "AnimationBridge.h"
#include "PlatformSignInBridge.h"
#include "RedrawBridge.h"

/* Set up the watchOS bridges before haskellRunMain */
void setup_watchos_ui_bridge(void);
void setup_watchos_redraw_bridge(void);
