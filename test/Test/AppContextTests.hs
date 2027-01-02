-- | Tests for AppContext registration, lifecycle dispatch, and exception handling.
module Test.AppContextTests
  ( registrationTests
  , exceptionHandlerTests
  ) where

import Test.Tasty
import Test.Tasty.HUnit

import Control.Exception (ErrorCall, IOException, throwIO, try)
import Data.IORef (newIORef, readIORef, writeIORef, modifyIORef')
import Data.List (isInfixOf)
import Foreign.C.String (withCString)
import Foreign.Ptr (castPtr)
import Data.ByteString qualified as BS
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text
import Hatter
  ( MobileApp(..)
  , UserState(..)
  , Action(..)
  , createAction
  , newActionState
  , runActionM
  , PickedFile(..)
  )
import Hatter.AppContext (AppContext(..), freeAppContext, derefAppContext)
import Hatter.AuthSession (startAuthSession)
import Hatter.BottomSheet (BottomSheetConfig(..), showBottomSheet)
import Hatter.Camera (startVideoCapture)
import Hatter.Dialog (DialogConfig(..), showDialog)
import Hatter.Entry
import Hatter.Http (HttpMethod(..), HttpRequest(..), performRequest)
import Hatter.Location (startLocationUpdates)
import Hatter.NetworkStatus (startNetworkMonitoring)
import Hatter.Permission (Permission(..), requestPermission)
import Hatter.PlatformSignIn (SignInProvider(..), startPlatformSignIn)
import Hatter.SecureStorage (secureStorageWrite)
import Unwitch.Convert.Int32 qualified as Int32
import Hatter.Lifecycle
  ( LifecycleEvent(..)
  , CallButton(..)
  , MobileContext(..)
  , defaultMobileContext
  , lifecycleToInt
  )
import Hatter.Push (PushEvent(..))
import Hatter.Render (RenderState(..), RenderedNode(..), renderWidget)
import Hatter.Widget (TextConfig(..), Widget(..), button, column, text)
import Test.Helpers (makeSimpleApp, viewIsErrorWidget, withActions, withAppContext)

-- | Tests for the AppContext-based registration.
-- Each test creates its own context, so no shared global state.
registrationTests :: TestTree
registrationTests = testGroup "Registration"
  [ testCase "view function produces a widget through AppContext" $ do
      actionState <- newActionState
      let customApp = MobileApp
            { maContext     = defaultMobileContext { onLifecycle = \_ -> pure (), onError = \_ -> pure () }
            , maView        = \_userState -> pure (Text TextConfig { tcLabel = "custom", tcFontConfig = Nothing, tcTextColor = Nothing })
            , maActionState = actionState
            }
      ctxPtr <- newAppContext customApp
      widget <- currentWidget ctxPtr
      case widget of
        Text config -> tcLabel config @?= "custom"
        _           -> assertFailure "expected Text \"custom\""
      freeAppContext ctxPtr

  , testCase "two contexts are independent" $ do
      actionStateA <- newActionState
      actionStateB <- newActionState
      let appA = MobileApp
            { maContext     = defaultMobileContext
            , maView        = \_userState -> pure (Text TextConfig { tcLabel = "A", tcFontConfig = Nothing, tcTextColor = Nothing })
            , maActionState = actionStateA
            }
          appB = MobileApp
            { maContext     = defaultMobileContext
            , maView        = \_userState -> pure (Text TextConfig { tcLabel = "B", tcFontConfig = Nothing, tcTextColor = Nothing })
            , maActionState = actionStateB
            }
      ctxPtrA <- newAppContext appA
      ctxPtrB <- newAppContext appB
      widgetA <- currentWidget ctxPtrA
      widgetB <- currentWidget ctxPtrB
      case widgetA of
        Text config -> tcLabel config @?= "A"
        _           -> assertFailure "expected Text \"A\""
      case widgetB of
        Text config -> tcLabel config @?= "B"
        _           -> assertFailure "expected Text \"B\""
      freeAppContext ctxPtrA
      freeAppContext ctxPtrB

  , testCase "a platform can draw the widgets itself" $ do
      actionState <- newActionState
      count <- newIORef (0 :: Int)
      shown <- newIORef []
      more <- runActionM actionState (createAction (modifyIORef' count (+ 1)))
      let numbered n = button (Text.pack (show (n :: Int))) more
      ctxPtr <- newAppContextWith (\_ widget -> modifyIORef' shown (widget :)) MobileApp
        { maContext     = defaultMobileContext
        , maView        = \_userState -> numbered <$> readIORef count
        , maActionState = actionState
        }
      haskellRenderUI ctxPtr
      haskellOnUIEvent ctxPtr (Int32.toCInt (actionId more))
      readIORef shown >>= (@?= [numbered 1, numbered 0])
      freeAppContext ctxPtr
  ]

-- | Tests for the default exception handler that wraps FFI entry points.
-- Each test creates its own context, so no shared global mutation.
exceptionHandlerTests :: TestTree
exceptionHandlerTests = testGroup "ExceptionHandler"
  [ testCase "exception in view is caught and view replaced with error widget" $ do
      actionState <- newActionState
      let crashingApp = MobileApp
            { maContext     = defaultMobileContext
            , maView        = \_userState -> throwIO (userError "test-boom")
            , maActionState = actionState
            }
      ctxPtr <- newAppContext crashingApp
      haskellRenderUI ctxPtr
      isError <- viewIsErrorWidget ctxPtr
      assertBool "view should be replaced with error widget" isError
      freeAppContext ctxPtr

  , testCase "exception in button callback is caught" $ do
      actionState <- newActionState
      crashHandle <- runActionM actionState $
        createAction (throwIO (userError "button-boom"))
      let crashingApp = MobileApp
            { maContext     = defaultMobileContext
            , maView        = \_userState -> pure $ button "crash" crashHandle
            , maActionState = actionState
            }
      ctxPtr <- newAppContext crashingApp
      -- First render to register the button callback
      haskellRenderUI ctxPtr
      -- Dispatch the button, which throws — handler overwrites view
      haskellOnUIEvent ctxPtr (Int32.toCInt (actionId crashHandle))
      isError <- viewIsErrorWidget ctxPtr
      assertBool "view should be error widget after button callback exception" isError
      freeAppContext ctxPtr

  , testCase "dismiss restores original view after transient error" $ do
      -- Transient error: throws once, then succeeds
      shouldThrow <- newIORef True
      actionState <- newActionState
      let transientView _userState = do
            throwing <- readIORef shouldThrow
            if throwing
              then do
                writeIORef shouldThrow False
                throwIO (userError "transient-error")
              else pure $ Text TextConfig { tcLabel = "recovered", tcFontConfig = Nothing, tcTextColor = Nothing }
          transientApp = MobileApp
            { maContext     = defaultMobileContext
            , maView        = transientView
            , maActionState = actionState
            }
      ctxPtr <- newAppContext transientApp
      -- First render throws, error widget shown, flag cleared
      haskellRenderUI ctxPtr
      isError <- viewIsErrorWidget ctxPtr
      assertBool "should show error widget" isError
      -- Dispatch the dismiss action (pre-registered during newAppContext).
      appCtx <- derefAppContext ctxPtr
      let dismissId = actionId (acDismissAction appCtx)
      haskellOnUIEvent ctxPtr (Int32.toCInt dismissId)
      isStillError <- viewIsErrorWidget ctxPtr
      assertBool "should no longer show error widget after dismiss" (not isStillError)
      freeAppContext ctxPtr

  , testCase "one Dismiss leads back after two exceptions" $ do
      actionState <- newActionState
      ctxPtr <- newAppContext MobileApp
        { maContext     = defaultMobileContext { onLifecycle = \_ -> throwIO (userError "lifecycle-boom") }
        , maView        = \_userState -> pure (text "view")
        , maActionState = actionState
        }
      haskellOnLifecycle ctxPtr 0 >> haskellOnLifecycle ctxPtr 2
      viewIsErrorWidget ctxPtr >>= assertBool "should show error widget"
      appCtx <- derefAppContext ctxPtr
      haskellOnUIEvent ctxPtr (Int32.toCInt (actionId (acDismissAction appCtx)))
      viewIsErrorWidget ctxPtr >>= assertBool "should show the view again" . not
      freeAppContext ctxPtr

  , testCase "after a render that failed half-way, the next makes all views again" $ do
      ((), rs) <- withActions (pure ())
      let root = fmap renderedNodeId <$> readIORef (rsRenderedTree rs)
      renderWidget rs (column [text "a", text "b"])
      first <- root
      failed <- try @ErrorCall (renderWidget rs (column [text "c", text (error "boom")]))
      assertBool "should throw" (either (const True) (const False) failed)
      renderWidget rs (column [text "a", text "b"])
      again <- root
      assertBool "should have a new root" (first /= again)

  , testCase "Back the app handles renders again" $ do
      renders <- newIORef (0 :: Int)
      actionState <- newActionState
      ctxPtr <- newAppContext MobileApp
        { maContext     = defaultMobileContext { onBack = pure True }
        , maView        = \_userState -> do
            modifyIORef' renders (+ 1)
            pure (Text TextConfig { tcLabel = "back", tcFontConfig = Nothing, tcTextColor = Nothing })
        , maActionState = actionState
        }
      handled <- haskellOnBack ctxPtr
      handled @?= 1
      readIORef renders >>= (@?= 1)
      freeAppContext ctxPtr

  , testCase "A tapped notification tells the app its key and renders again" $ do
      opened <- newIORef []
      renders <- newIORef (0 :: Int)
      actionState <- newActionState
      ctxPtr <- newAppContext MobileApp
        { maContext     = defaultMobileContext
            { onNotificationOpened = \key -> modifyIORef' opened (++ [key]) }
        , maView        = \_userState -> do
            modifyIORef' renders (+ 1)
            pure (Text TextConfig { tcLabel = "opened", tcFontConfig = Nothing, tcTextColor = Nothing })
        , maActionState = actionState
        }
      withCString "chat-1" (haskellOnNotificationOpened ctxPtr)
      readIORef opened >>= (@?= ["chat-1"])
      readIORef renders >>= (@?= 1)
      freeAppContext ctxPtr

  , testCase "The app renders again after answers, but not after frames and locations" $ do
      renders <- newIORef (0 :: Int)
      app <- makeSimpleApp (\_userState -> text "a" <$ modifyIORef' renders (+ 1))
      withAppContext app $ \ctx -> do
        user <- acUserState <$> derefAppContext ctx
        let rendersOf ask = writeIORef renders 0 >> ask >> readIORef renders
            nothing _ = pure ()
        counts <- mapM rendersOf
          [ requestPermission (userPermissionState user) PermissionCamera nothing
          , showDialog (userDialogState user) (DialogConfig "" "" "OK" Nothing Nothing) nothing
          , showBottomSheet (userBottomSheetState user) (BottomSheetConfig "" ["a"]) nothing
          , secureStorageWrite (userSecureStorageState user) "key" "value" nothing
          , startAuthSession (userAuthSessionState user) "https://example.com/" "app" nothing
          , startPlatformSignIn (userPlatformSignInState user) AppleSignIn nothing
          , performRequest (userHttpState user) (HttpRequest HttpGet "http://localhost/" [] "") nothing
          , startVideoCapture (userCameraState user) nothing nothing nothing
          , startLocationUpdates (userLocationState user) nothing
          , startNetworkMonitoring (userNetworkStatusState user) nothing
          ]
        counts @?= replicate 8 1 <> [0, 0]

  , testCase "What waits for the UI thread runs in order before the view, also after one fails" $ do
      done <- newIORef []
      let did name = modifyIORef' done (<> [name :: String])
      app <- makeSimpleApp (\_userState -> text "a" <$ did "view")
      withAppContext app $ \ctx -> do
        onUi <- userOnUi . acUserState <$> derefAppContext ctx
        -- The stub renders at once, so we ask for more in the first one.
        onUi (did "first" >> onUi (did "nested"))
        onUi (throwIO (userError "failed") >> did "never")
        onUi (did "last")
      order <- readIORef done
      filter (/= "view") order @?= ["first", "nested", "last"]
      take 2 order @?= ["first", "nested"]

  , testCase "We don't render an app that nobody sees, but still run what waits for the UI thread" $ do
      renders <- newIORef (0 :: Int)
      ran <- newIORef False
      app <- makeSimpleApp (\_userState -> text "a" <$ modifyIORef' renders (+ 1))
      withAppContext app $ \ctx -> do
        let event = haskellOnLifecycle ctx . lifecycleToInt
            rendersAfter run = writeIORef renders 0 >> run >> readIORef renders
        mapM_ event [Create, Start, Resume]
        rendersAfter (haskellRenderUI ctx) >>= (@?= 1)
        mapM_ event [Pause, Stop]
        onUi <- userOnUi . acUserState <$> derefAppContext ctx
        rendersAfter (haskellRenderUI ctx >> onUi (writeIORef ran True)) >>= (@?= 0)
        readIORef ran >>= (@?= True)
        -- It may have changed.
        rendersAfter (event Start) >>= (@?= 1)
        rendersAfter (event Resume) >>= (@?= 0)
        -- Watches don't send Start.
        event Stop
        rendersAfter (event Resume) >>= (@?= 1)

  , testCase "A call's buttons reach the app, and it renders again after each" $ do
      pressed <- newIORef []
      renders <- newIORef (0 :: Int)
      actionState <- newActionState
      ctxPtr <- newAppContext MobileApp
        { maContext     = defaultMobileContext
            { onCallButton = \key pushed -> modifyIORef' pressed (++ [(key, pushed)]) }
        , maView        = \_userState -> do
            modifyIORef' renders (+ 1)
            pure (Text TextConfig { tcLabel = "call", tcFontConfig = Nothing, tcTextColor = Nothing })
        , maActionState = actionState
        }
      withCString "call" $ \key -> haskellOnCallButton ctxPtr key 1 >> haskellOnCallButton ctxPtr key 0
      readIORef pressed >>= (@?= [("call", Decline), ("call", Answer)])
      readIORef renders >>= (@?= 2)
      freeAppContext ctxPtr

  , testCase "What a push app sends reaches the app with its token" $ do
      pushes <- newIORef []
      actionState <- newActionState
      ctxPtr <- newAppContext MobileApp
        { maContext     = defaultMobileContext { onPush = \event -> modifyIORef' pushes (++ [event]) }
        , maView        = \_userState -> pure (Text TextConfig { tcLabel = "push", tcFontConfig = Nothing, tcTextColor = Nothing })
        , maActionState = actionState
        }
      withCString "t" $ \token -> withCString "https://push.example/up/1" $ \endpoint ->
        withCString "" $ \none -> BS.useAsCStringLen "\x01\x02" $ \(message, len) -> do
          haskellOnPush ctxPtr 0 token endpoint (castPtr message) 0
          haskellOnPush ctxPtr 1 token none (castPtr message) (fromIntegral len)
          haskellOnPush ctxPtr 2 token none (castPtr message) 0
          -- A kind this version doesn't know.
          haskellOnPush ctxPtr 9 token none (castPtr message) 0
      readIORef pushes >>= (@?= [NewEndpoint "t" "https://push.example/up/1", Pushed "t" "\x01\x02", Unregistered "t" Nothing])
      freeAppContext ctxPtr

  , testCase "A picked file reaches the app with its purpose and name, and renders again" $ do
      picked <- newIORef []
      renders <- newIORef (0 :: Int)
      actionState <- newActionState
      ctxPtr <- newAppContext MobileApp
        { maContext     = defaultMobileContext
            { onFilePicked = \file -> modifyIORef' picked (++ [file]) }
        , maView        = \_userState -> do
            modifyIORef' renders (+ 1)
            pure (Text TextConfig { tcLabel = "picked", tcFontConfig = Nothing, tcTextColor = Nothing })
        , maActionState = actionState
        }
      BS.useAsCString "avatar" $ \purpose ->
        BS.useAsCString "/cache/picked/1/caf_.txt" $ \path ->
          BS.useAsCString (Text.encodeUtf8 "caf\233.txt") $ \name ->
            haskellOnFilePicked ctxPtr purpose path name 12
      readIORef picked >>= (@?= [PickedFile "avatar" "/cache/picked/1/caf_.txt" "caf\233.txt" 12])
      readIORef renders >>= (@?= 1)
      freeAppContext ctxPtr

  , testCase "Back the app leaves alone goes to the platform" $ do
      renders <- newIORef (0 :: Int)
      actionState <- newActionState
      ctxPtr <- newAppContext MobileApp
        { maContext     = defaultMobileContext
        , maView        = \_userState -> do
            modifyIORef' renders (+ 1)
            pure (Text TextConfig { tcLabel = "back", tcFontConfig = Nothing, tcTextColor = Nothing })
        , maActionState = actionState
        }
      handled <- haskellOnBack ctxPtr
      handled @?= 0
      readIORef renders >>= (@?= 0)
      freeAppContext ctxPtr

  , testCase "onError callback fires on exception" $ do
      ref <- newIORef (Nothing :: Maybe String)
      actionState <- newActionState
      let ctx = defaultMobileContext
            { onLifecycle = \_ -> pure ()
            , onError     = \exc -> writeIORef ref (Just (show exc))
            }
          crashingApp = MobileApp
            { maContext     = ctx
            , maView        = \_userState -> throwIO (userError "onError-test")
            , maActionState = actionState
            }
      ctxPtr <- newAppContext crashingApp
      haskellRenderUI ctxPtr
      firedValue <- readIORef ref
      case firedValue of
        Nothing  -> assertFailure "onError callback should have been fired"
        Just msg -> assertBool "onError should receive the exception" ("onError-test" `isInfixOf` msg)
      freeAppContext ctxPtr

  , testCase "exception in onError does not crash" $ do
      actionState <- newActionState
      let ctx = defaultMobileContext
            { onLifecycle = \_ -> pure ()
            , onError     = \_ -> throwIO (userError "secondary-boom")
            }
          crashingApp = MobileApp
            { maContext     = ctx
            , maView        = \_userState -> throwIO (userError "primary-boom")
            , maActionState = actionState
            }
      ctxPtr <- newAppContext crashingApp
      -- Should not crash despite both view and onError throwing
      result <- try @IOException (haskellRenderUI ctxPtr)
      case result of
        Left exc -> assertFailure ("haskellRenderUI should not throw, but got: " ++ show exc)
        Right () -> pure ()
      freeAppContext ctxPtr

  , testCase "exception in lifecycle handler is caught" $ do
      actionState <- newActionState
      let crashingApp = MobileApp
            { maContext     = defaultMobileContext
                { onLifecycle = \_ -> throwIO (userError "lifecycle-boom")
                , onError     = \_ -> pure ()
                }
            , maView        = \_userState -> pure (Text TextConfig { tcLabel = "dummy", tcFontConfig = Nothing, tcTextColor = Nothing })
            , maActionState = actionState
            }
      ctxPtr <- newAppContext crashingApp
      result <- try @IOException (haskellOnLifecycle ctxPtr 0)
      case result of
        Left exc -> assertFailure ("haskellOnLifecycle should not throw, but got: " ++ show exc)
        Right () -> pure ()
      freeAppContext ctxPtr
  ]
