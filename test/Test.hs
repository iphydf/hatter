module Main where

import System.IO (BufferMode(..), hSetBuffering, stderr)
import Test.Tasty

import Hatter (UserState(..), startMobileApp)
import Hatter.AppContext (AppContext(..), derefAppContext)
import Hatter.Ble (BleState)
import Hatter.Permission (PermissionState)
import Hatter.SecureStorage (SecureStorageState)
import Hatter.Dialog (DialogState)
import Hatter.AuthSession (AuthSessionState)
import Hatter.BottomSheet (BottomSheetState)
import Hatter.Http (HttpState)
import Hatter.PlatformSignIn (PlatformSignInState)
import Test.Helpers (testApp)
import Test.CoreTests (lifecycleTests, localeTests, i18nTests)
import Test.WidgetTests (eventTests, sendingTests, constructorTests, colorTests)
import Test.PlatformTests (requestsTests, permissionTests, secureStorageTests, bleTests, dialogTests, authSessionTests, platformSignInTests, locationTests, notificationTests, bottomSheetTests, cameraTests, httpTests, networkStatusTests, absentTests)
import Test.AppContextTests (registrationTests, exceptionHandlerTests)
import Test.ActionTests (actionTests, widgetEqTests, incrementalRenderTests)
import Test.AnimationTests (animationTests)
import Test.FilesDirTests (filesDirTests)
import Test.DeviceInfoTests (deviceInfoTests)
import Test.EncodingTests (encodingTests)
import Test.NumberTests (numberTests)

main :: IO ()
main = do
  -- Tests run at once and log: whole lines, not their letters mixed.
  hSetBuffering stderr LineBuffering
  -- Create a single FFI context for permission round-trip tests.
  -- The C desktop stub uses a process-wide g_permission_ctx, so only
  -- one context can be active for FFI permission dispatch.
  ffiCtxPtr <- startMobileApp =<< testApp
  user <- acUserState <$> derefAppContext ffiCtxPtr
  defaultMain $ sequentialTestGroup "All" AllFinish
    [ tests
        (userPermissionState user)
        (userSecureStorageState user)
        (userBleState user)
        (userDialogState user)
        (userAuthSessionState user)
        (userPlatformSignInState user)
        (userBottomSheetState user)
        (userHttpState user)
    -- These must be last, because they replace the stubs.
    , absentTests
    ]

tests :: PermissionState -> SecureStorageState -> BleState -> DialogState -> AuthSessionState -> PlatformSignInState -> BottomSheetState -> HttpState -> TestTree
tests ffiPermState ffiSecureStorageState ffiBleState ffiDialogState ffiAuthSessionState ffiPlatformSignInState ffiBottomSheetState ffiHttpState =
  testGroup "Tests"
    [ lifecycleTests
    , eventTests
    , sendingTests
    , constructorTests
    , colorTests
    , registrationTests
    , localeTests
    , i18nTests
    , requestsTests
    , permissionTests ffiPermState
    , secureStorageTests ffiSecureStorageState
    , bleTests ffiBleState
    , dialogTests ffiDialogState
    , locationTests
    , cameraTests
    , authSessionTests ffiAuthSessionState
    , platformSignInTests ffiPlatformSignInState
    , notificationTests
    , bottomSheetTests ffiBottomSheetState
    , httpTests ffiHttpState
    , networkStatusTests
    , exceptionHandlerTests
    , actionTests
    , widgetEqTests
    , incrementalRenderTests
    , animationTests
    , filesDirTests
    , deviceInfoTests
    , encodingTests
    , numberTests
    ]
