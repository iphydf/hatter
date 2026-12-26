{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE OverloadedStrings #-}
-- | The functions that the platforms call. We describe them in
-- @include/Hatter.h@.
module Hatter.Entry
  ( newAppContext
  , newAppContextWith
  , currentWidget
  , errorWidget
  , haskellRenderUI
  , haskellOnUIEvent
  , haskellOnUITextChange
  , haskellOnLifecycle
  , haskellOnBack
  , haskellOnNotificationOpened
  , haskellOnCallButton
  , haskellOnPush
  , haskellOnLazyBind
  , haskellLazyItemKey
  , haskellLazyItemShape
  , haskellOnUIScroll
  , haskellOnFilePicked
  , haskellOnPicturePicked
  , haskellOnDialogResult
  , haskellOnBottomSheetResult
  , haskellOnHttpResult
  )
where

import Control.Exception (SomeException, catch)
import Control.Monad (forM_, unless, when)
import Data.ByteString qualified as BS
import Data.Int (Int64)
import Data.IORef (atomicModifyIORef', newIORef, readIORef, writeIORef)
import Data.Maybe (isNothing)
import Data.Text (pack)
import Data.Word (Word8)
import Foreign.C.String (CString)
import Foreign.C.Types (CDouble(..), CInt(..))
import Foreign.Ptr (Ptr, castPtr, nullPtr)
import Foreign.StablePtr (castStablePtrToPtr, newStablePtr)
import GHC.Clock (getMonotonicTimeNSec)
import Hatter.Action (Action, createAction, runActionM)
import Hatter.Animation (dispatchAnimationFrame, endAnimations, newAnimationState)
import Hatter.AppContext (AppContext(..), derefAppContext)
import Hatter.AuthSession (dispatchAuthSessionResult)
import Hatter.Ble
import Hatter.BottomSheet (dispatchBottomSheetResult)
import Hatter.Camera (dispatchAudioChunk, dispatchCameraResult, dispatchVideoFrame)
import Hatter.Dialog (dispatchDialogResult)
import Hatter.Http (dispatchHttpResult)
import Hatter.Lifecycle
import Hatter.Location (dispatchLocationUpdate, newLocationState)
import Hatter.Marshal (peekBytes, peekMaybeText, peekPath, peekText)
import Hatter.NetworkStatus (dispatchNetworkStatusChange, newNetworkStatusState)
import Hatter.Permission (dispatchPermissionResult)
import Hatter.PlatformSignIn (dispatchPlatformSignInResult)
import Hatter.Push (PushToken(..), pushEventFromInt)
import Hatter.Render
import Hatter.Requests (newRequests)
import Hatter.SecureStorage (dispatchSecureStorageResult)
import Hatter.Types (MobileApp(..), UserState(..))
import Hatter.Widget (ButtonConfig(..), Emphasis(..), TextConfig(..), Widget(..), column, fontOfSize)
import Unwitch.Convert.CInt qualified as CInt
import Unwitch.Convert.Int qualified as Int
import Unwitch.Convert.Int32 qualified as Int32

-- | Create a fresh 'AppContext' from a 'MobileApp', allocating a new
-- 'RenderState' and 'UserState' internally. Returns a typed pointer
-- suitable for passing through the C FFI (C sees @void *@).
--
-- Only C refers to the functions below, so a linker could leave them out. This is in
-- the same module to prevent that.
newAppContext :: MobileApp -> IO (Ptr AppContext)
newAppContext = newAppContextWith renderWidget

-- | Like 'newAppContext', for platforms that draw the widgets themselves. They
-- get the view of each render.
newAppContextWith :: (RenderState -> Widget -> IO ()) -> MobileApp -> IO (Ptr AppContext)
newAppContextWith render mobileApp = do
  let actionState = maActionState mobileApp
  context                 <- newIORef nullPtr
  userPermissionState     <- newRequests context
  userSecureStorageState  <- newRequests context
  userBleState            <- newBleState context
  userDialogState         <- newRequests context
  userLocationState       <- newLocationState context
  userAuthSessionState    <- newRequests context
  userCameraState         <- newRequests context
  userBottomSheetState    <- newRequests context
  userHttpState           <- newRequests context
  userNetworkStatusState  <- newNetworkStatusState context
  userAnimationState      <- newAnimationState context
  userPlatformSignInState <- newRequests context
  renderState             <- newRenderState actionState userAnimationState
  shownError              <- newIORef Nothing
  onUi                    <- newIORef []
  hidden                  <- newIORef False
  dismissAction           <- runActionM actionState (createAction (writeIORef shownError Nothing))
  let userRequestRedraw = c_requestRedraw =<< readIORef context
  ptr <- castStablePtrToPtr <$> newStablePtr AppContext
    { acMobileContext = maContext mobileApp
    , acRenderState   = renderState
    , acUserState     = UserState
        { userPermissionState
        , userSecureStorageState
        , userBleState
        , userDialogState
        , userLocationState
        , userAuthSessionState
        , userCameraState
        , userBottomSheetState
        , userHttpState
        , userNetworkStatusState
        , userAnimationState
        , userPlatformSignInState
        , userRequestRedraw
        , userOnUi = \action -> atomicModifyIORef' onUi (\waiting -> (action : waiting, ())) >> userRequestRedraw
        }
    , acView          = maView mobileApp
    , acShow          = render renderState
    , acError         = shownError
    , acDismissAction = dismissAction
    , acOnUi          = onUi
    , acHidden        = hidden
    }
  writeIORef context ptr
  c_redrawStoreCtx ptr
  pure (castPtr ptr)

-- | FFI import for the platform-agnostic redraw bridge.
-- On mobile, this posts to the main/UI thread; on desktop it calls
-- haskellRenderUI directly.
foreign import ccall "request_redraw" c_requestRedraw :: Ptr () -> IO ()
foreign import ccall "redraw_store_ctx" c_redrawStoreCtx :: Ptr () -> IO ()

-- | Run an entry point. If it throws, we show the exception to the user and
-- return the fallback.
entry :: a -> Ptr AppContext -> (AppContext -> IO a) -> IO a
entry fallback ctxPtr run = do
  app <- derefAppContext ctxPtr
  run app `catch` \exc -> fallback <$ failed app exc

-- | Run an entry point for something that the user did, and render at once. The
-- platform must call these on the UI thread.
did :: Ptr AppContext -> (AppContext -> IO ()) -> IO ()
did ctxPtr run = entry () ctxPtr $ \app -> run app >> renderView app

-- | Run an entry point for something that the app asked for, and render soon. The
-- platform can call these on any thread.
heard :: Ptr AppContext -> (AppContext -> IO ()) -> IO ()
heard ctxPtr run = entry () ctxPtr $ \app -> run app >> userRequestRedraw (acUserState app)

-- | Handle an uncaught exception from an FFI entry point: renders show it
-- until the user dismisses it. We only ask for the next one here, as this
-- may be another thread, or a list asking for a row while the platform lays
-- it out. Of several, the first is shown, as the others may come of it.
-- Also logs via 'platformLog' and best-effort fires 'onError'.
failed :: AppContext -> SomeException -> IO ()
failed app exc = do
  platformLog ("Uncaught exception: " <> pack (show exc))
  shown <- readIORef (acError app)
  when (isNothing shown) $ do
    writeIORef (acError app) (Just exc)
    userRequestRedraw (acUserState app)
  onError (acMobileContext app) exc `catch` \secondaryExc ->
    platformLog ("onError callback failed: " <> pack (show (secondaryExc :: SomeException)))

-- | Run all waiting actions, and render the current view if someone can see it.
renderView :: AppContext -> IO ()
renderView app = do
  waiting <- atomicModifyIORef' (acOnUi app) ([],)
  mapM_ (`catch` failed app) (reverse waiting)
  hidden <- readIORef (acHidden app)
  unless hidden . traced "Hatter render" $ do
    start <- getMonotonicTimeNSec
    acShow app =<< shownWidget app
    end <- getMonotonicTimeNSec
    onRendered (acMobileContext app) (end - start)

-- | Get the widget that the app shows now.
currentWidget :: Ptr AppContext -> IO Widget
currentWidget ctxPtr = shownWidget =<< derefAppContext ctxPtr

shownWidget :: AppContext -> IO Widget
shownWidget app =
  maybe (acView app (acUserState app)) (pure . errorWidget (acDismissAction app)) =<< readIORef (acError app)

-- | A widget that displays an error message with a dismiss button.
errorWidget :: Action -> SomeException -> Widget
errorWidget dismissAction exc = column
  [ Text TextConfig
      { tcLabel      = "An error occurred"
      , tcFontConfig = Just (fontOfSize 20.0)
      , tcTextColor  = Nothing
      }
  , Text TextConfig
      { tcLabel      = pack (show exc)
      , tcFontConfig = Nothing
      , tcTextColor  = Nothing
      }
  , Button ButtonConfig
      { bcLabel      = "Dismiss"
      , bcAction     = dismissAction
      , bcFontConfig = Nothing
      , bcTextColor  = Nothing
      , bcEmphasis   = Secondary
      , bcEnabled    = True
      }
  ]

haskellRenderUI :: Ptr AppContext -> IO ()
haskellRenderUI ctxPtr = did ctxPtr (\_ -> pure ())

foreign export ccall haskellRenderUI :: Ptr AppContext -> IO ()

haskellResetUI :: Ptr AppContext -> IO ()
haskellResetUI ctxPtr = entry () ctxPtr (resetRender . acRenderState)

foreign export ccall haskellResetUI :: Ptr AppContext -> IO ()

-- Events from the user.

haskellOnUIEvent :: Ptr AppContext -> CInt -> IO ()
haskellOnUIEvent ctxPtr callbackId = did ctxPtr $ \app ->
  dispatchEvent (acRenderState app) (CInt.toInt32 callbackId)

foreign export ccall haskellOnUIEvent :: Ptr AppContext -> CInt -> IO ()

-- | TextInput nodes are diffed in-place (see 'Hatter.Render.renderWidget')
-- to avoid destroying and recreating the native widget, which would
-- reset the cursor position and cause flicker on Android.
haskellOnUITextChange :: Ptr AppContext -> CInt -> CString -> IO ()
haskellOnUITextChange ctxPtr callbackId typed = did ctxPtr $ \app ->
  dispatchTextEvent (acRenderState app) (CInt.toInt32 callbackId) =<< peekText typed

foreign export ccall haskellOnUITextChange :: Ptr AppContext -> CInt -> CString -> IO ()

haskellOnUIScroll :: Ptr AppContext -> CInt -> CInt -> IO ()
haskellOnUIScroll ctxPtr callbackId position = did ctxPtr $ \app ->
  dispatchScrollEvent (acRenderState app) (CInt.toInt32 callbackId) (CInt.toInt position)

foreign export ccall haskellOnUIScroll :: Ptr AppContext -> CInt -> CInt -> IO ()

haskellOnBack :: Ptr AppContext -> IO CInt
haskellOnBack ctxPtr = entry 0 ctxPtr $ \app -> do
  handled <- onBack (acMobileContext app)
  if handled then 1 <$ haskellRenderUI ctxPtr else pure 0

foreign export ccall haskellOnBack :: Ptr AppContext -> IO CInt

-- Calls for drawing.

-- | Handle an animation frame from native code.  Ticks all active tweens,
-- applies interpolated properties, then re-renders the UI so that the
-- user's view function can confirm the target (Eq match → no new tween).
haskellOnAnimationFrame :: Ptr AppContext -> CDouble -> IO ()
haskellOnAnimationFrame ctxPtr (CDouble timestampMs) = did ctxPtr $ \app ->
  dispatchAnimationFrame (userAnimationState (acUserState app)) timestampMs

foreign export ccall haskellOnAnimationFrame :: Ptr AppContext -> CDouble -> IO ()

-- | End all animations at once, for platforms without a frame loop. This
-- doesn't render, because we start the loop in the middle of a render.
haskellEndAnimations :: Ptr AppContext -> IO ()
haskellEndAnimations ctxPtr = entry () ctxPtr (endAnimations . userAnimationState . acUserState)

foreign export ccall haskellEndAnimations :: Ptr AppContext -> IO ()

haskellOnLazyBind :: Ptr AppContext -> CInt -> CInt -> CInt -> IO CInt
haskellOnLazyBind ctxPtr listId rowId position = entry 0 ctxPtr $ \app -> traced "Hatter row" $
  Int32.toCInt <$> bindLazyRow (acRenderState app) (CInt.toInt32 listId) (CInt.toInt32 rowId) (CInt.toInt position)

foreign export ccall haskellOnLazyBind :: Ptr AppContext -> CInt -> CInt -> CInt -> IO CInt

haskellLazyItemKey :: Ptr AppContext -> CInt -> CInt -> IO Int64
haskellLazyItemKey ctxPtr listId position = entry (Int.toInt64 (CInt.toInt position)) ctxPtr $ \app ->
  Int.toInt64 <$> lazyItemKey (acRenderState app) (CInt.toInt32 listId) (CInt.toInt position)

foreign export ccall haskellLazyItemKey :: Ptr AppContext -> CInt -> CInt -> IO Int64

haskellLazyItemShape :: Ptr AppContext -> CInt -> CInt -> IO Int64
haskellLazyItemShape ctxPtr listId position = entry 0 ctxPtr $ \app ->
  Int.toInt64 <$> lazyItemShape (acRenderState app) (CInt.toInt32 listId) (CInt.toInt position)

foreign export ccall haskellLazyItemShape :: Ptr AppContext -> CInt -> CInt -> IO Int64

-- Answers to requests.

haskellOnNotificationOpened :: Ptr AppContext -> CString -> IO ()
haskellOnNotificationOpened ctxPtr key = heard ctxPtr $ \app ->
  onNotificationOpened (acMobileContext app) =<< peekText key

foreign export ccall haskellOnNotificationOpened :: Ptr AppContext -> CString -> IO ()

haskellOnCallButton :: Ptr AppContext -> CString -> CInt -> IO ()
haskellOnCallButton ctxPtr key code = heard ctxPtr $ \app -> do
  call <- peekText key
  onCallButton (acMobileContext app) call (callButtonFromInt code)

foreign export ccall haskellOnCallButton :: Ptr AppContext -> CString -> CInt -> IO ()

haskellOnFilePicked :: Ptr AppContext -> CString -> CString -> CString -> Int64 -> IO ()
haskellOnFilePicked ctxPtr purpose path name size = heard ctxPtr $ \app -> do
  picked <- PickedFile <$> peekText purpose <*> peekPath path <*> peekText name
  onFilePicked (acMobileContext app) (picked (toInteger size))

foreign export ccall haskellOnFilePicked :: Ptr AppContext -> CString -> CString -> CString -> Int64 -> IO ()

haskellOnPicturePicked :: Ptr AppContext -> Ptr Word8 -> CInt -> IO ()
haskellOnPicturePicked ctxPtr png len = heard ctxPtr $ \app ->
  onPicturePicked (acMobileContext app) =<< peekBytes png len

foreign export ccall haskellOnPicturePicked :: Ptr AppContext -> Ptr Word8 -> CInt -> IO ()

haskellOnPermissionResult :: Ptr AppContext -> CInt -> CInt -> IO ()
haskellOnPermissionResult ctxPtr requestId statusCode = heard ctxPtr $ \app ->
  dispatchPermissionResult (userPermissionState (acUserState app)) requestId statusCode

foreign export ccall haskellOnPermissionResult :: Ptr AppContext -> CInt -> CInt -> IO ()

haskellOnDialogResult :: Ptr AppContext -> CInt -> CInt -> IO ()
haskellOnDialogResult ctxPtr requestId actionCode = heard ctxPtr $ \app ->
  dispatchDialogResult (userDialogState (acUserState app)) requestId actionCode

foreign export ccall haskellOnDialogResult :: Ptr AppContext -> CInt -> CInt -> IO ()

haskellOnBottomSheetResult :: Ptr AppContext -> CInt -> CInt -> IO ()
haskellOnBottomSheetResult ctxPtr requestId actionCode = heard ctxPtr $ \app ->
  dispatchBottomSheetResult (userBottomSheetState (acUserState app)) requestId actionCode

foreign export ccall haskellOnBottomSheetResult :: Ptr AppContext -> CInt -> CInt -> IO ()

haskellOnSecureStorageResult :: Ptr AppContext -> CInt -> CInt -> CString -> IO ()
haskellOnSecureStorageResult ctxPtr requestId statusCode value = heard ctxPtr $ \app ->
  dispatchSecureStorageResult (userSecureStorageState (acUserState app)) requestId statusCode =<< peekMaybeText value

foreign export ccall haskellOnSecureStorageResult :: Ptr AppContext -> CInt -> CInt -> CString -> IO ()

haskellOnAuthSessionResult :: Ptr AppContext -> CInt -> CInt -> CString -> CString -> IO ()
haskellOnAuthSessionResult ctxPtr requestId statusCode redirectUrl errorMessage = heard ctxPtr $ \app -> do
  url <- peekMaybeText redirectUrl
  message <- peekMaybeText errorMessage
  dispatchAuthSessionResult (userAuthSessionState (acUserState app)) requestId statusCode url message

foreign export ccall haskellOnAuthSessionResult :: Ptr AppContext -> CInt -> CInt -> CString -> CString -> IO ()

haskellOnPlatformSignInResult :: Ptr AppContext -> CInt -> CInt -> CString -> CString -> CString -> CString -> CInt -> IO ()
haskellOnPlatformSignInResult ctxPtr requestId statusCode identityToken userId email fullName provider =
  heard ctxPtr $ \app -> do
    token <- peekMaybeText identityToken
    user <- peekMaybeText userId
    address <- peekMaybeText email
    name <- peekMaybeText fullName
    dispatchPlatformSignInResult (userPlatformSignInState (acUserState app))
      requestId statusCode token user address name provider

foreign export ccall haskellOnPlatformSignInResult
  :: Ptr AppContext -> CInt -> CInt -> CString -> CString -> CString -> CString -> CInt -> IO ()

haskellOnHttpResult :: Ptr AppContext -> CInt -> CInt -> CInt -> CString -> Ptr Word8 -> CInt -> IO ()
haskellOnHttpResult ctxPtr requestId resultCode httpStatus headers body bodyLen = heard ctxPtr $ \app -> do
  responseHeaders <- peekMaybeText headers
  responseBody <- peekBytes body bodyLen
  dispatchHttpResult (userHttpState (acUserState app)) requestId resultCode httpStatus responseHeaders responseBody

foreign export ccall haskellOnHttpResult
  :: Ptr AppContext -> CInt -> CInt -> CInt -> CString -> Ptr Word8 -> CInt -> IO ()

haskellOnCameraResult :: Ptr AppContext -> CInt -> CInt -> Ptr Word8 -> CInt -> CInt -> CInt -> IO ()
haskellOnCameraResult ctxPtr requestId statusCode imageData imageDataLen width height = heard ctxPtr $ \app -> do
  image <- peekBytes imageData imageDataLen
  dispatchCameraResult (userCameraState (acUserState app)) requestId statusCode
    (if BS.null image then Nothing else Just image) width height

foreign export ccall haskellOnCameraResult
  :: Ptr AppContext -> CInt -> CInt -> Ptr Word8 -> CInt -> CInt -> CInt -> IO ()

-- Events that can come many times a second. Apps ask for a redraw if they show
-- them.

haskellOnLifecycle :: Ptr AppContext -> CInt -> IO ()
haskellOnLifecycle ctxPtr code = entry () ctxPtr $ \app -> forM_ (lifecycleFromInt code) $ \event -> do
  -- Watches have no 'Start'.
  let visible = event `notElem` [Stop, Destroy, LowMemory]
  wasHidden <- readIORef (acHidden app)
  when visible $ writeIORef (acHidden app) False
  onLifecycle (acMobileContext app) event
  when (event == Stop) $ writeIORef (acHidden app) True
  -- We leave the first render of a new activity to the platform.
  when (wasHidden && visible && event /= Create) $ renderView app

foreign export ccall haskellOnLifecycle :: Ptr AppContext -> CInt -> IO ()

haskellOnPush :: Ptr AppContext -> CInt -> CString -> CString -> Ptr Word8 -> CInt -> IO ()
haskellOnPush ctxPtr kind token value message len = entry () ctxPtr $ \app -> do
  event <- pushEventFromInt kind . PushToken <$> peekText token <*> peekText value <*> peekBytes message len
  mapM_ (onPush (acMobileContext app)) event

foreign export ccall haskellOnPush :: Ptr AppContext -> CInt -> CString -> CString -> Ptr Word8 -> CInt -> IO ()

haskellOnVideoFrame :: Ptr AppContext -> CInt -> Ptr Word8 -> CInt -> CInt -> CInt -> IO ()
haskellOnVideoFrame ctxPtr requestId frameData frameDataLen width height = entry () ctxPtr $ \app -> do
  frame <- peekBytes frameData frameDataLen
  dispatchVideoFrame (userCameraState (acUserState app)) requestId frame width height

foreign export ccall haskellOnVideoFrame
  :: Ptr AppContext -> CInt -> Ptr Word8 -> CInt -> CInt -> CInt -> IO ()

haskellOnAudioChunk :: Ptr AppContext -> CInt -> Ptr Word8 -> CInt -> IO ()
haskellOnAudioChunk ctxPtr requestId audioData audioDataLen = entry () ctxPtr $ \app ->
  dispatchAudioChunk (userCameraState (acUserState app)) requestId =<< peekBytes audioData audioDataLen

foreign export ccall haskellOnAudioChunk :: Ptr AppContext -> CInt -> Ptr Word8 -> CInt -> IO ()

haskellOnLocationUpdate :: Ptr AppContext -> CDouble -> CDouble -> CDouble -> CDouble -> IO ()
haskellOnLocationUpdate ctxPtr lat lon alt acc = entry () ctxPtr $ \app ->
  dispatchLocationUpdate (userLocationState (acUserState app)) lat lon alt acc

foreign export ccall haskellOnLocationUpdate :: Ptr AppContext -> CDouble -> CDouble -> CDouble -> CDouble -> IO ()

haskellOnNetworkStatusChange :: Ptr AppContext -> CInt -> CInt -> IO ()
haskellOnNetworkStatusChange ctxPtr connected transport = entry () ctxPtr $ \app ->
  dispatchNetworkStatusChange (userNetworkStatusState (acUserState app)) connected transport

foreign export ccall haskellOnNetworkStatusChange :: Ptr AppContext -> CInt -> CInt -> IO ()

haskellOnBleScanResult :: Ptr AppContext -> CString -> CString -> CInt -> Ptr Word8 -> CInt -> IO ()
haskellOnBleScanResult ctxPtr name address rssi advertisement len = entry () ctxPtr $ \app ->
  dispatchBleScanResult (userBleState (acUserState app)) name address rssi advertisement len

foreign export ccall haskellOnBleScanResult
  :: Ptr AppContext -> CString -> CString -> CInt -> Ptr Word8 -> CInt -> IO ()

haskellOnBleConnectionEvent :: Ptr AppContext -> CInt -> IO ()
haskellOnBleConnectionEvent ctxPtr code = entry () ctxPtr $ \app ->
  case bleConnectionEventFromInt code of
    Nothing    -> platformLog ("haskellOnBleConnectionEvent: unknown event code " <> pack (show code))
    Just event -> dispatchBleConnectionEvent (userBleState (acUserState app)) event

foreign export ccall haskellOnBleConnectionEvent :: Ptr AppContext -> CInt -> IO ()

haskellOnBleCharacteristicDiscovered :: Ptr AppContext -> CString -> CString -> CInt -> IO ()
haskellOnBleCharacteristicDiscovered ctxPtr serviceUuid characteristicUuid properties = entry () ctxPtr $ \app -> do
  service <- peekText serviceUuid
  characteristic <- peekText characteristicUuid
  dispatchBleCharacteristicDiscovered (userBleState (acUserState app))
    BleDiscoveredCharacteristic
      { bdcService        = BleServiceUuid service
      , bdcCharacteristic = BleCharacteristicUuid characteristic
      , bdcProperties     = bleCharacteristicPropertiesFromBits properties
      }

foreign export ccall haskellOnBleCharacteristicDiscovered
  :: Ptr AppContext -> CString -> CString -> CInt -> IO ()

haskellOnBleGattResult :: Ptr AppContext -> CInt -> CInt -> Ptr Word8 -> CInt -> IO ()
haskellOnBleGattResult ctxPtr code status payload len = entry () ctxPtr $ \app ->
  case bleGattOperationFromInt code of
    Nothing -> platformLog ("haskellOnBleGattResult: unknown operation code " <> pack (show code))
    Just operation -> do
      -- With a payload the length field is the payload size; without
      -- one it carries the granted MTU (nonzero only for MTU
      -- completions, see BleBridge.h).
      value <- peekBytes payload len
      dispatchBleGattCompletion (userBleState (acUserState app)) BleGattCompletion
        { bgcOperation  = operation
        , bgcStatusCode = CInt.toInt status
        , bgcPayload    = BleCharacteristicValue value
        , bgcGrantedMtu = BleMtu (if payload == nullPtr then CInt.toInt len else 0)
        }

foreign export ccall haskellOnBleGattResult
  :: Ptr AppContext -> CInt -> CInt -> Ptr Word8 -> CInt -> IO ()

haskellOnBleNotification :: Ptr AppContext -> CString -> CString -> Ptr Word8 -> CInt -> IO ()
haskellOnBleNotification ctxPtr serviceUuid characteristicUuid payload len = entry () ctxPtr $ \app -> do
  service <- peekText serviceUuid
  characteristic <- peekText characteristicUuid
  value <- peekBytes payload len
  dispatchBleNotification (userBleState (acUserState app))
    (BleServiceUuid service) (BleCharacteristicUuid characteristic) (BleCharacteristicValue value)

foreign export ccall haskellOnBleNotification
  :: Ptr AppContext -> CString -> CString -> Ptr Word8 -> CInt -> IO ()
