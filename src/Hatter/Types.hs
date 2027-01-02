-- | Core types for the mobile app framework.
-- Separated from "Hatter" so that downstream modules
-- (e.g. "Hatter.App") can import 'MobileApp' without
-- creating an import cycle through the main facade.
module Hatter.Types
  ( MobileApp(..)
  , UserState(..)
  )
where

import Hatter.Action (ActionState)
import Hatter.Animation (AnimationState)
import Hatter.AuthSession (AuthSessionState)
import Hatter.Ble (BleState)
import Hatter.Camera (CameraState)
import Hatter.BottomSheet (BottomSheetState)
import Hatter.Dialog (DialogState)
import Hatter.Http (HttpState)
import Hatter.Lifecycle (MobileContext)
import Hatter.Location (LocationState)
import Hatter.NetworkStatus (NetworkStatusState)
import Hatter.Permission (PermissionState)
import Hatter.PlatformSignIn (PlatformSignInState)
import Hatter.SecureStorage (SecureStorageState)
import Hatter.Widget (Widget)

-- | State made available to the view function by the framework.
-- Contains handles to platform subsystems that the user's UI code
-- may need (e.g. requesting permissions).  Extended as the framework
-- gains new capabilities.
data UserState = UserState
  { userPermissionState    :: PermissionState
  , userSecureStorageState :: SecureStorageState
  , userBleState           :: BleState
  , userDialogState        :: DialogState
  , userLocationState      :: LocationState
  , userAuthSessionState   :: AuthSessionState
  , userCameraState        :: CameraState
  , userBottomSheetState   :: BottomSheetState
  , userHttpState              :: HttpState
  , userNetworkStatusState    :: NetworkStatusState
  , userAnimationState        :: AnimationState
  , userPlatformSignInState   :: PlatformSignInState
  , userRequestRedraw         :: IO ()
    -- ^ Request a UI re-render from a background thread.
    -- On mobile, this posts to the main/UI thread; on desktop
    -- it calls haskellRenderUI directly. We already do this after
    -- events and after answers to requests.
  , userOnUi                  :: IO () -> IO ()
    -- ^ Run an action on the UI thread, before the next render. All threads
    -- can use this. We only need it in background threads, because
    -- callbacks and 'maView' already run on the UI thread. Functions of
    -- the platform, like dialogs and permissions, only work there.
  }

-- | Application definition record. Downstream apps create one of these
-- and pass it to 'startMobileApp'.
data MobileApp = MobileApp
  { maContext     :: MobileContext
  , maView        :: UserState -> IO Widget
    -- ^ Get the widgets to show. We don't call this while the app is hidden, for
    -- example in the background.
  , maActionState :: ActionState
    -- ^ Shared callback registry for 'Action' / 'OnChange' handles.
  }
