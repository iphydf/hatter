{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE ImportQualifiedPost #-}
-- | Runtime permission management for mobile platforms.
--
-- Provides a callback-based API for requesting and checking dangerous
-- permissions at runtime.  On desktop (no platform bridge registered)
-- the C stub auto-grants every permission so that @cabal test@ works
-- without native code.
--
-- Results come back by request number, as for the other platform
-- requests ("Hatter.Requests").
module Hatter.Permission
  ( Permission(..)
  , PermissionStatus(..)
  , PermissionState
  , permissionToInt
  , permissionStatusFromInt
  , requestPermission
  , checkPermission
  , dispatchPermissionResult
  )
where

import Data.Text (pack)
import Foreign.C.Types (CInt(..))
import Foreign.Ptr (Ptr)
import Hatter.Lifecycle (platformLog)
import Hatter.Requests (Requests, answer, request)

-- | Dangerous permissions that require runtime consent on mobile.
data Permission
  = PermissionLocation
    -- ^ Precise or approximate, as the user allows.
  | PermissionBluetooth
  | PermissionCamera
  | PermissionMicrophone
  | PermissionContacts
  | PermissionStorage
  deriving (Show, Eq, Ord, Enum, Bounded)

-- | Result of a permission request or check.
data PermissionStatus
  = PermissionGranted
  | PermissionDenied
  deriving (Show, Eq, Ord, Enum, Bounded)

-- | What waits for the platform's permission requests.
type PermissionState = Requests PermissionStatus

-- | Convert a 'Permission' to its C bridge integer code.
-- Must match the @PERMISSION_*@ constants in @PermissionBridge.h@.
permissionToInt :: Permission -> CInt
permissionToInt PermissionLocation   = 0
permissionToInt PermissionBluetooth  = 1
permissionToInt PermissionCamera     = 2
permissionToInt PermissionMicrophone = 3
permissionToInt PermissionContacts   = 4
permissionToInt PermissionStorage    = 5

-- | Convert a C bridge status code to 'PermissionStatus'.
-- Returns 'Nothing' for unknown codes.
permissionStatusFromInt :: CInt -> Maybe PermissionStatus
permissionStatusFromInt 0 = Just PermissionGranted
permissionStatusFromInt 1 = Just PermissionDenied
permissionStatusFromInt _ = Nothing

-- | Request a runtime permission.  Registers @callback@ and calls the
-- C bridge asynchronously.  The callback fires when the platform
-- responds (or synchronously on desktop via the auto-grant stub).
requestPermission :: PermissionState -> Permission -> (PermissionStatus -> IO ()) -> IO ()
requestPermission permissionState permission callback =
  request permissionState callback $ \ctx ->
    c_permissionRequest ctx (permissionToInt permission)

-- | Check whether a permission is currently granted (synchronous).
checkPermission :: Permission -> IO PermissionStatus
checkPermission permission = do
  result <- c_permissionCheck (permissionToInt permission)
  case permissionStatusFromInt result of
    Just status -> pure status
    Nothing     -> do
      platformLog ("checkPermission: unknown status code " <> pack (show result))
      pure PermissionDenied

-- | Dispatch a permission result from the platform back to the
-- registered Haskell callback.  Removes the callback after firing.
-- Unknown request IDs or status codes are logged.
dispatchPermissionResult :: PermissionState -> CInt -> CInt -> IO ()
dispatchPermissionResult permissionState requestId statusCode =
  answer "dispatchPermissionResult" permissionState requestId statusCode
    (permissionStatusFromInt statusCode)

-- | FFI import: request a permission via the C bridge.
-- Takes an opaque context pointer, permission code, and request ID.
foreign import ccall "permission_request"
  c_permissionRequest :: Ptr () -> CInt -> CInt -> IO ()

-- | FFI import: check a permission via the C bridge.
foreign import ccall "permission_check"
  c_permissionCheck :: CInt -> IO CInt
