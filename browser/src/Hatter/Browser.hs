{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE ImportQualifiedPost      #-}
-- | Runs a Hatter app in a browser page. The page's Angular host makes
-- Angular Material components of the app's widgets, and gives the app what
-- the user does.
--
-- The app's module exports its start for the page:
--
-- > foreign export javascript "start" start :: IO ()
-- >
-- > start :: IO ()
-- > start = runBrowser app
module Hatter.Browser
  ( runBrowser
  ) where

import Control.Concurrent.MVar (newMVar, withMVar)
import Control.Monad (join)
import Data.Int (Int64)
import Data.Text qualified as Text
import Foreign.C.String (CString)
import Foreign.C.Types (CInt (..))
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Ptr (Ptr)
import GHC.Wasm.Prim (JSString (..), JSVal, fromJSString, toJSString)
import Hatter (MobileApp, startMobileApp)
import Hatter.Entry
  ( haskellLazyItemKey
  , haskellOnBack
  , haskellOnBottomSheetResult
  , haskellOnDialogResult
  , haskellOnFilePicked
  , haskellOnLifecycle
  , haskellOnLazyBind
  , haskellOnPicturePicked
  , haskellOnUIEvent
  , haskellOnUIScroll
  , haskellOnUITextChange
  , haskellRenderUI
  )
import Hatter.Lifecycle (LifecycleEvent (..), lifecycleToInt)
import Hatter.Marshal (withText)

-- | Register the functions of the page with Hatter's bridges.
foreign import ccall "hatter_browser_register"
  c_register :: IO ()

foreign import ccall "hatter_browser_set_size"
  c_setSize :: CInt -> CInt -> IO ()

-- | Pass a recorded frame of 16-bit samples to the call.
foreign import ccall safe "hatter_browser_call_audio_frame"
  c_callAudioFrame :: Ptr a -> CInt -> IO ()

-- | Pass a filmed I420 frame to the call, with its length, width and height.
foreign import ccall safe "hatter_browser_camera_frame"
  c_cameraFrame :: Ptr a -> CInt -> CInt -> CInt -> IO ()

foreign import javascript unsafe "window.innerWidth"
  js_width :: IO CInt

foreign import javascript unsafe "window.innerHeight"
  js_height :: IO CInt

-- | Whether the tab is visible.
foreign import javascript unsafe "document.visibilityState === 'visible'"
  js_visible :: IO Bool

foreign import javascript unsafe "$1.byteLength"
  js_byteLength :: JSVal -> IO Int

-- | Copies a typed array's bytes from the page into the app's memory.
foreign import javascript unsafe "new Uint8Array(__exports.memory.buffer, $2, $1.byteLength).set(new Uint8Array($1.buffer, $1.byteOffset, $1.byteLength))"
  js_copyBytes :: JSVal -> Ptr a -> IO ()

foreign import javascript unsafe "({})"
  js_newObject :: IO JSVal

foreign import javascript unsafe "$1[$2] = $3"
  js_setMember :: JSVal -> JSString -> JSVal -> IO ()

-- | Start the host with the functions of the app (App in host.ts).
foreign import javascript unsafe "globalThis.hatter.start($1)"
  js_start :: JSVal -> IO ()

-- | Call a function of the page. It may call us, so we return to JavaScript first.
foreign import javascript safe "Promise.resolve().then($1)"
  js_call :: JSVal -> IO ()

-- What the user does comes as calls that may wait for the page. Lazy
-- columns ask for their rows while the page draws, so those calls answer
-- at once.

foreign import javascript "wrapper"
  js_action :: IO () -> IO JSVal

foreign import javascript "wrapper"
  js_number :: (CInt -> IO ()) -> IO JSVal

foreign import javascript "wrapper"
  js_numbers :: (CInt -> CInt -> IO ()) -> IO JSVal

foreign import javascript "wrapper"
  js_text :: (CInt -> JSString -> IO ()) -> IO JSVal

foreign import javascript "wrapper"
  js_back :: IO CInt -> IO JSVal

-- | A file the user picked: the purpose, path, name and size.
foreign import javascript "wrapper"
  js_picked :: (JSString -> JSString -> JSString -> Double -> IO ()) -> IO JSVal

foreign import javascript "wrapper"
  js_value :: (JSVal -> IO ()) -> IO JSVal

-- | A frame the camera filmed: its width and height, and its I420 bytes.
foreign import javascript "wrapper"
  js_cameraFrame :: (CInt -> CInt -> JSVal -> IO ()) -> IO JSVal

-- | Whether the tab is shown now.
foreign import javascript "wrapper"
  js_shown :: (Bool -> IO ()) -> IO JSVal

foreign import javascript "wrapper sync"
  js_bind :: (CInt -> CInt -> CInt -> IO CInt) -> IO JSVal

foreign import javascript "wrapper sync"
  js_key :: (CInt -> CInt -> IO Int64) -> IO JSVal

-- | Text from the page, in UTF-8 for the app.
withUtf8 :: JSString -> (CString -> IO a) -> IO a
withUtf8 = withText . Text.pack . fromJSString

-- | Run an action with a copy of a typed array from the page.
withBytes :: JSVal -> (Ptr b -> CInt -> IO a) -> IO a
withBytes array action = do
  size <- js_byteLength array
  allocaBytes size $ \bytes -> js_copyBytes array bytes >> action bytes (fromIntegral size)

-- | Shows the app in the page, and gives it what the user does from then
-- on. Calls from the page take turns, as they would on a phone's UI
-- thread.
runBrowser :: IO MobileApp -> IO ()
runBrowser makeApp = do
  c_register
  join (c_setSize <$> js_width <*> js_height)
  ptr <- startMobileApp =<< makeApp
  turn <- newMVar ()
  app <- js_newObject
  let inTurn :: IO a -> IO a
      inTurn = withMVar turn . const
      -- Define a function of App in host.ts.
      define name function = js_setMember app (toJSString name) =<< function
      lifecycle = inTurn . mapM_ (haskellOnLifecycle ptr . lifecycleToInt)
  define "render" $ js_action $ inTurn (haskellRenderUI ptr)
  define "turn" $ js_value $ inTurn . js_call
  define "event" $ js_number $ inTurn . haskellOnUIEvent ptr
  define "text" $ js_text $ \callback value -> inTurn $ withUtf8 value (haskellOnUITextChange ptr callback)
  define "scroll" $ js_numbers $ \callback position -> inTurn (haskellOnUIScroll ptr callback position)
  define "back" $ js_back $ inTurn (haskellOnBack ptr)
  define "dialog" $ js_numbers $ \request action -> inTurn (haskellOnDialogResult ptr request action)
  define "sheet" $ js_numbers $ \request action -> inTurn (haskellOnBottomSheetResult ptr request action)
  define "picked" $ js_picked $ \purpose path name size -> inTurn $
    withUtf8 purpose $ \cpurpose -> withUtf8 path $ \cpath -> withUtf8 name $ \cname ->
      haskellOnFilePicked ptr cpurpose cpath cname (truncate size)
  define "picture" $ js_value $ \png -> withBytes png $ \bytes size -> inTurn (haskellOnPicturePicked ptr bytes size)
  -- Not in turn: it isn't the UI's, and mustn't wait behind a render.
  define "callFrame" $ js_value $ \samples -> withBytes samples $ \bytes size -> c_callAudioFrame bytes (size `div` 2)
  define "cameraFrame" $ js_cameraFrame $ \width height i420 ->
    withBytes i420 $ \bytes size -> c_cameraFrame bytes size width height
  define "bind" $ js_bind $ haskellOnLazyBind ptr
  define "key" $ js_key $ haskellLazyItemKey ptr
  define "size" $ js_numbers $ \width height -> inTurn (c_setSize width height)
  -- Shown while the tab is, as Android's activity between Start and Stop.
  define "shown" $ js_shown $ \now -> lifecycle (if now then [Start, Resume] else [Pause, Stop])
  js_start app
  visible <- js_visible
  lifecycle (Create : if visible then [Start, Resume] else [])
  inTurn (haskellRenderUI ptr)
