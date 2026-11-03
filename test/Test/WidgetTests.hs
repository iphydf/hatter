-- | Widget rendering and callback dispatch tests:
-- UI, ScrollView, Stack, TextInput, Image, WebView, Styled, TextAlignment, Colors.
module Test.WidgetTests
  ( uiTests
  , scrollViewTests
  , stackTests
  , textInputTests
  , imageTests
  , webViewTests
  , mapViewTests
  , styledTests
  , textAlignTests
  , colorTests
  ) where

import Test.Tasty
import Test.Tasty.HUnit

import Data.ByteString qualified as BS
import Data.IORef (newIORef, readIORef, modifyIORef')
import Data.List (isInfixOf)
import Hatter
  ( MobileApp(..)
  , UserState(..)
  , Action(..)
  , OnChange(..)
  , OnScroll(..)
  , ListPosition(..)
  , createAction
  , createOnChange
  , createOnScroll
  )
import Hatter.Widget
  ( ButtonConfig(..)
  , Emphasis(..)
  , BadgeConfig(..)
  , badge
  , Color(..)
  , coloredText
  , FontConfig(..)
  , FontWeight(..)
  , fontOfSize
  , ImageConfig(..)
  , ImageSource(..)
  , InputType(..)
  , LayoutSettings(..)
  , MapViewConfig(..)
  , ResourceName(..)
  , ScaleType(..)
  , TextAlignment(..)
  , TextConfig(..)
  , TextInputConfig(..)
  , WebViewConfig(..)
  , Widget(..)
  , WidgetStyle(..)
  , colorFromText
  , colorToHex
  , column
  , switch
  , defaultStyle
  , item
  , row
  , scrollColumn
  , scrollRow
  , button
  )
import Hatter.Render (RenderState(..), renderWidget, renderedNodeId, dispatchEvent, dispatchTextEvent, dispatchScrollEvent)
import Hatter.Permission (newPermissionState)
import Hatter.PlatformSignIn (newPlatformSignInState)
import Hatter.SecureStorage (newSecureStorageState)
import Hatter.Ble (newBleState)
import Hatter.Dialog (newDialogState)
import Hatter.Location (newLocationState)
import Hatter.AuthSession (newAuthSessionState)
import Hatter.Camera (newCameraState)
import Hatter.BottomSheet (newBottomSheetState)
import Hatter.Http (newHttpState)
import Hatter.Animation (newAnimationState)
import Hatter.NetworkStatus (newNetworkStatusState)
import Hatter.SystemStyle (SystemColors(..), SystemFonts(..), SystemStyle(..), baselineStyle, systemStyle)
import Test.Helpers (captureStderr, withActions, testApp)

uiTests :: TestTree
uiTests = testGroup "UI"
  [ testCase "callback dispatch fires registered action" $ do
      ref <- newIORef (0 :: Int)
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      let widget = button "click me" clickHandle
      renderWidget rs widget
      dispatchEvent rs (actionId clickHandle)
      count <- readIORef ref
      count @?= 1

  , testCase "multiple callbacks each fire independently" $ do
      refA <- newIORef False
      refB <- newIORef False
      ((handleA, handleB), rs) <- withActions $ do
        hA <- createAction (modifyIORef' refA (const True))
        hB <- createAction (modifyIORef' refB (const True))
        pure (hA, hB)
      let widget = row
            [ button "A" handleA
            , button "B" handleB
            ]
      renderWidget rs widget
      -- Only fire A
      dispatchEvent rs (actionId handleA)
      a <- readIORef refA
      b <- readIORef refB
      a @?= True
      b @?= False
      -- Now fire B
      dispatchEvent rs (actionId handleB)
      b' <- readIORef refB
      b' @?= True

  , testCase "re-render preserves callback handles" $ do
      ref <- newIORef (0 :: Int)
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      -- First render
      renderWidget rs (button "old" clickHandle)
      -- Second render (same handle)
      renderWidget rs (button "new" clickHandle)
      dispatchEvent rs (actionId clickHandle)
      count <- readIORef ref
      count @?= 1

  , testCase "dispatching unknown callback ID logs error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs (Text TextConfig { tcLabel = "no buttons", tcFontConfig = Nothing, tcTextColor = Nothing })
      -- Should not throw (logs to stderr)
      dispatchEvent rs 42
      dispatchEvent rs 999

  , testCase "nested widget tree renders without error" $ do
      ((handleA, handleB), rs) <- withActions $ do
        hA <- createAction (pure ())
        hB <- createAction (pure ())
        pure (hA, hB)
      let widget = column
            [ Text TextConfig { tcLabel = "header", tcFontConfig = Nothing, tcTextColor = Nothing }
            , row
              [ button "a" handleA
              , column
                [ Text TextConfig { tcLabel = "nested", tcFontConfig = Nothing, tcTextColor = Nothing }
                , button "b" handleB
                ]
              ]
            , Text TextConfig { tcLabel = "footer", tcFontConfig = Nothing, tcTextColor = Nothing }
            ]
      -- Should not throw — exercises all node types
      renderWidget rs widget

  , testCase "testApp view returns a widget" $ do
      dummyPermState <- newPermissionState
      dummySecureStorageState <- newSecureStorageState
      dummyBleState  <- newBleState
      dummyDialogState <- newDialogState
      dummyLocationState <- newLocationState
      dummyAuthSessionState <- newAuthSessionState
      dummyCameraState <- newCameraState
      dummyBottomSheetState <- newBottomSheetState
      dummyHttpState <- newHttpState
      dummyNetworkStatusState <- newNetworkStatusState
      dummyAnimationState <- newAnimationState
      dummyPlatformSignInState <- newPlatformSignInState
      let dummyUserState = UserState
            { userPermissionState    = dummyPermState
            , userSecureStorageState = dummySecureStorageState
            , userBleState           = dummyBleState
            , userDialogState        = dummyDialogState
            , userLocationState      = dummyLocationState
            , userAuthSessionState   = dummyAuthSessionState
            , userCameraState        = dummyCameraState
            , userBottomSheetState   = dummyBottomSheetState
            , userHttpState          = dummyHttpState
            , userNetworkStatusState = dummyNetworkStatusState
            , userAnimationState     = dummyAnimationState
            , userPlatformSignInState = dummyPlatformSignInState
            , userRequestRedraw      = pure ()
            }
      app <- testApp
      widget <- maView app dummyUserState
      -- testApp returns a Text widget
      case widget of
        Text _ -> pure ()
        other  -> assertFailure ("expected Text, got " ++ show other)
  ]

-- | Tests for scrollable Column (formerly ScrollView).
-- These exercise the Haskell render path shared by both Android and iOS —
-- the platform bridge (JNI / UIKit) receives UI_NODE_SCROLL_VIEW (5) and
-- is responsible for mapping it to a native scroll container.
scrollViewTests :: TestTree
scrollViewTests = testGroup "ScrollView"
  [ testCase "scrollable Column renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs (Column (LayoutSettings
        [ item (Text TextConfig { tcLabel = "item 1", tcFontConfig = Nothing, tcTextColor = Nothing })
        , item (Text TextConfig { tcLabel = "item 2", tcFontConfig = Nothing, tcTextColor = Nothing })
        ] True))

  , testCase "a switch fires its action as it's flipped" $ do
      ref <- newIORef False
      (flipHandle, rs) <- withActions $
        createAction (modifyIORef' ref not)
      renderWidget rs $ column [switch False flipHandle]
      dispatchEvent rs (actionId flipHandle)
      flipped <- readIORef ref
      flipped @?= True

  , testCase "button inside scrollable Column fires its callback" $ do
      ref <- newIORef (0 :: Int)
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      renderWidget rs $ Column (LayoutSettings
        [ item (button "press me" clickHandle) ]
        True)
      dispatchEvent rs (actionId clickHandle)
      count <- readIORef ref
      count @?= 1

  , testCase "scrollable Column with nested Column renders and dispatches correctly" $ do
      ref <- newIORef False
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (const True))
      renderWidget rs $ Column (LayoutSettings
        [ item (column
          [ Text TextConfig { tcLabel = "header", tcFontConfig = Nothing, tcTextColor = Nothing }
          , button "action" clickHandle
          ])
        ] True)
      dispatchEvent rs (actionId clickHandle)
      fired <- readIORef ref
      fired @?= True

  , testCase "re-render inside scrollable Column preserves callbacks" $ do
      ref <- newIORef (0 :: Int)
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      renderWidget rs $ Column (LayoutSettings [item (button "old" clickHandle)] True)
      renderWidget rs $ Column (LayoutSettings [item (button "new" clickHandle)] True)
      dispatchEvent rs (actionId clickHandle)
      count <- readIORef ref
      count @?= 1

  , testCase "scrollable flag change recreates native node" $ do
      ((), rs) <- withActions (pure ())
      let nonScrollable = column [Text TextConfig { tcLabel = "a", tcFontConfig = Nothing, tcTextColor = Nothing }]
      renderWidget rs nonScrollable
      tree1 <- readIORef (rsRenderedTree rs)
      let nodeId1 = maybe (-1) renderedNodeId tree1
      let scrollable = Column (LayoutSettings [item (Text TextConfig { tcLabel = "a", tcFontConfig = Nothing, tcTextColor = Nothing })] True)
      renderWidget rs scrollable
      tree2 <- readIORef (rsRenderedTree rs)
      let nodeId2 = maybe (-2) renderedNodeId tree2
      assertBool "node ID should change when scrollable changes" (nodeId1 /= nodeId2)

  , testCase "scrollColumn creates a scrollable Column" $ do
      let widget = scrollColumn
            [ Text TextConfig { tcLabel = "a", tcFontConfig = Nothing, tcTextColor = Nothing }
            , Text TextConfig { tcLabel = "b", tcFontConfig = Nothing, tcTextColor = Nothing }
            ]
      widget @?= Column (LayoutSettings
        [ item (Text TextConfig { tcLabel = "a", tcFontConfig = Nothing, tcTextColor = Nothing })
        , item (Text TextConfig { tcLabel = "b", tcFontConfig = Nothing, tcTextColor = Nothing })
        ] True)

  , testCase "scrollRow creates a scrollable Row" $ do
      let widget = scrollRow
            [ Text TextConfig { tcLabel = "a", tcFontConfig = Nothing, tcTextColor = Nothing }
            , Text TextConfig { tcLabel = "b", tcFontConfig = Nothing, tcTextColor = Nothing }
            ]
      widget @?= Row (LayoutSettings
        [ item (Text TextConfig { tcLabel = "a", tcFontConfig = Nothing, tcTextColor = Nothing })
        , item (Text TextConfig { tcLabel = "b", tcFontConfig = Nothing, tcTextColor = Nothing })
        ] True)

  , testCase "scrollColumn button dispatches correctly" $ do
      ref <- newIORef False
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (const True))
      renderWidget rs $ scrollColumn
        [ button "click" clickHandle
        ]
      dispatchEvent rs (actionId clickHandle)
      fired <- readIORef ref
      fired @?= True
  ]

-- | Tests for the Stack widget (z-order overlay container).
stackTests :: TestTree
stackTests = testGroup "Stack"
  [ testCase "Stack renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs (Stack
        [ item (Text TextConfig { tcLabel = "background", tcFontConfig = Nothing, tcTextColor = Nothing })
        , item (Text TextConfig { tcLabel = "foreground", tcFontConfig = Nothing, tcTextColor = Nothing })
        ])

  , testCase "button inside Stack fires its callback" $ do
      ref <- newIORef (0 :: Int)
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      renderWidget rs $ Stack
        [ item (Text TextConfig { tcLabel = "bg", tcFontConfig = Nothing, tcTextColor = Nothing })
        , item (button "overlay" clickHandle)
        ]
      dispatchEvent rs (actionId clickHandle)
      count <- readIORef ref
      count @?= 1

  , testCase "Stack with nested Column renders and dispatches correctly" $ do
      ref <- newIORef False
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (const True))
      renderWidget rs $ Stack
        [ item (Text TextConfig { tcLabel = "bg", tcFontConfig = Nothing, tcTextColor = Nothing })
        , item (column
          [ Text TextConfig { tcLabel = "header", tcFontConfig = Nothing, tcTextColor = Nothing }
          , button "action" clickHandle
          ])
        ]
      dispatchEvent rs (actionId clickHandle)
      fired <- readIORef ref
      fired @?= True

  , testCase "re-render inside Stack preserves callbacks" $ do
      ref <- newIORef (0 :: Int)
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      renderWidget rs $ Stack [item (button "old" clickHandle)]
      renderWidget rs $ Stack [item (button "new" clickHandle)]
      dispatchEvent rs (actionId clickHandle)
      count <- readIORef ref
      count @?= 1
  ]

textInputTests :: TestTree
textInputTests = testGroup "TextInput"
  [ testCase "text callback fires with correct value" $ do
      ref <- newIORef ("" :: String)
      (changeHandle, rs) <- withActions $
        createOnChange (\t -> modifyIORef' ref (const (show t)))
      let widget = TextInput TextInputConfig
            { tiInputType = InputText, tiHint = "hint", tiValue = ""
            , tiOnChange = changeHandle
            , tiFontConfig = Nothing
            , tiTextColor  = Nothing, tiAutoFocus = False }
      renderWidget rs widget
      dispatchTextEvent rs (onChangeId changeHandle) "hello"
      val <- readIORef ref
      val @?= show ("hello" :: String)

  , testCase "text callback receives updated value" $ do
      ref <- newIORef ("" :: String)
      (changeHandle, rs) <- withActions $
        createOnChange (\t -> modifyIORef' ref (const (show t)))
      let widget = TextInput TextInputConfig
            { tiInputType = InputText, tiHint = "enter weight", tiValue = "80"
            , tiOnChange = changeHandle
            , tiFontConfig = Nothing
            , tiTextColor  = Nothing, tiAutoFocus = False }
      renderWidget rs widget
      dispatchTextEvent rs (onChangeId changeHandle) "95.5"
      val <- readIORef ref
      val @?= show ("95.5" :: String)

  , testCase "dispatchTextEvent with unknown ID does not crash" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs (Text TextConfig { tcLabel = "no inputs", tcFontConfig = Nothing, tcTextColor = Nothing })
      -- Should not throw
      dispatchTextEvent rs 42 "ignored"
      dispatchTextEvent rs 999 "also ignored"

  , testCase "text and click callbacks share ID space without collision" $ do
      clickRef <- newIORef False
      textRef  <- newIORef ("" :: String)
      ((clickHandle, changeHandle), rs) <- withActions $ do
        ch <- createAction (modifyIORef' clickRef (const True))
        th <- createOnChange (\t -> modifyIORef' textRef (const (show t)))
        pure (ch, th)
      let widget = column
            [ button "ok" clickHandle
            , TextInput TextInputConfig
                { tiInputType = InputText, tiHint = "hint", tiValue = ""
                , tiOnChange = changeHandle
                , tiFontConfig = Nothing
                , tiTextColor  = Nothing, tiAutoFocus = False }
            ]
      renderWidget rs widget
      dispatchEvent rs (actionId clickHandle)
      dispatchTextEvent rs (onChangeId changeHandle) "typed"
      click <- readIORef clickRef
      text  <- readIORef textRef
      click @?= True
      text  @?= show ("typed" :: String)

  , testCase "a held widget that is also tapped fires each its own action, again after a re-render" $ do
      fired <- newIORef ([] :: [String])
      ((tap, hold), rs) <- withActions $
        (,) <$> createAction (modifyIORef' fired ("tap" :)) <*> createAction (modifyIORef' fired ("hold" :))
      let widget = Tappable tap (LongPressable hold
            (Text TextConfig { tcLabel = "message", tcFontConfig = Nothing, tcTextColor = Nothing }))
      renderWidget rs widget
      renderWidget rs widget
      dispatchEvent rs (actionId hold)
      dispatchEvent rs (actionId tap)
      readIORef fired >>= (@?= ["tap", "hold"])

  , testCase "a label goes to its child's node, and again only when it changes" $ do
      ((), rs) <- withActions (pure ())
      let back l = Labelled l (Image ImageConfig
            { icSource = ImageResource (ResourceName "ic_arrow_back"), icScaleType = ScaleFit })
          -- As the stub prints a text property 8; a number one has no quotes.
          labelled = "prop=8, value=\""
          said l = labelled <> l <> "\""
      ((), first) <- captureStderr (renderWidget rs (back "Back"))
      ((), again) <- captureStderr (renderWidget rs (back "Back"))
      ((), changed) <- captureStderr (renderWidget rs (back "Close"))
      assertBool first (said "Back" `isInfixOf` first)
      assertBool again (not (labelled `isInfixOf` again))
      assertBool changed (said "Close" `isInfixOf` changed)

  , testCase "a list tells where it is, and scrolls to its end on a new number" $ do
      heard <- newIORef []
      (change, rs) <- withActions $ createOnScroll (\p -> modifyIORef' heard (p :))
      let list n = Scrolled change n (LazyColumn [item (Text TextConfig { tcLabel = "a", tcFontConfig = Nothing, tcTextColor = Nothing })])
      renderWidget rs (list 0)
      renderWidget rs (list 1)
      mapM_ (dispatchScrollEvent rs (onScrollId change)) [1, 0, 2, 3, 4]
      readIORef heard >>= (@?= [ListBoth, ListEnd, ListStart, ListMiddle])

  , testCase "re-render preserves text callbacks" $ do
      ref <- newIORef ("" :: String)
      (changeHandle, rs) <- withActions $
        createOnChange (\t -> modifyIORef' ref (const (show t)))
      renderWidget rs $ TextInput TextInputConfig
        { tiInputType = InputText, tiHint = "old", tiValue = ""
        , tiOnChange = changeHandle
        , tiFontConfig = Nothing
        , tiTextColor  = Nothing, tiAutoFocus = False }
      renderWidget rs $ TextInput TextInputConfig
        { tiInputType = InputText, tiHint = "new", tiValue = ""
        , tiOnChange = changeHandle
        , tiFontConfig = Nothing
        , tiTextColor  = Nothing, tiAutoFocus = False }
      dispatchTextEvent rs (onChangeId changeHandle) "val"
      val <- readIORef ref
      val @?= show ("val" :: String)

  , testCase "InputNumber callback fires correctly" $ do
      ref <- newIORef ("" :: String)
      (changeHandle, rs) <- withActions $
        createOnChange (\t -> modifyIORef' ref (const (show t)))
      let widget = TextInput TextInputConfig
            { tiInputType = InputNumber, tiHint = "weight", tiValue = ""
            , tiOnChange = changeHandle
            , tiFontConfig = Nothing
            , tiTextColor  = Nothing, tiAutoFocus = False }
      renderWidget rs widget
      dispatchTextEvent rs (onChangeId changeHandle) "72.5"
      val <- readIORef ref
      val @?= show ("72.5" :: String)

  , testCase "InputText and InputNumber coexist with independent callbacks" $ do
      textRef   <- newIORef ("" :: String)
      numberRef <- newIORef ("" :: String)
      ((textHandle, numberHandle), rs) <- withActions $ do
        th <- createOnChange (\t -> modifyIORef' textRef (const (show t)))
        nh <- createOnChange (\t -> modifyIORef' numberRef (const (show t)))
        pure (th, nh)
      let widget = column
            [ TextInput TextInputConfig
                { tiInputType = InputText, tiHint = "name", tiValue = ""
                , tiOnChange = textHandle
                , tiFontConfig = Nothing
                , tiTextColor  = Nothing, tiAutoFocus = False }
            , TextInput TextInputConfig
                { tiInputType = InputNumber, tiHint = "weight", tiValue = ""
                , tiOnChange = numberHandle
                , tiFontConfig = Nothing
                , tiTextColor  = Nothing, tiAutoFocus = False }
            ]
      renderWidget rs widget
      dispatchTextEvent rs (onChangeId textHandle) "Alice"
      dispatchTextEvent rs (onChangeId numberHandle) "60.0"
      tVal <- readIORef textRef
      nVal <- readIORef numberRef
      tVal @?= show ("Alice" :: String)
      nVal @?= show ("60.0" :: String)
  ]

-- | Tests for the Image widget binding.
imageTests :: TestTree
imageTests = testGroup "Image"
  [ testCase "Image with resource renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Image ImageConfig
        { icSource = ImageResource (ResourceName "ic_launcher"), icScaleType = ScaleFit }

  , testCase "Image with ByteString data renders without error" $ do
      ((), rs) <- withActions (pure ())
      let bytes = BS.pack [0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x00, 0x00]
      renderWidget rs $ Image ImageConfig
        { icSource = ImageData bytes, icScaleType = ScaleFill }

  , testCase "Image with file path renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Image ImageConfig
        { icSource = ImageFile "/nonexistent/test.png", icScaleType = ScaleNone }

  , testCase "Image inside Column renders" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ column
        [ Text TextConfig { tcLabel = "header", tcFontConfig = Nothing, tcTextColor = Nothing }
        , Image ImageConfig
            { icSource = ImageResource (ResourceName "logo"), icScaleType = ScaleFit }
        ]

  , testCase "Styled Image renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Styled defaultStyle
        (Image ImageConfig
          { icSource = ImageResource (ResourceName "icon"), icScaleType = ScaleNone })

  , testCase "ScaleFit renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Image ImageConfig
        { icSource = ImageResource (ResourceName "fit_test"), icScaleType = ScaleFit }

  , testCase "ScaleFill renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Image ImageConfig
        { icSource = ImageResource (ResourceName "fill_test"), icScaleType = ScaleFill }

  , testCase "ScaleNone renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Image ImageConfig
        { icSource = ImageResource (ResourceName "none_test"), icScaleType = ScaleNone }
  ]

-- | Tests for the WebView widget.
webViewTests :: TestTree
webViewTests = testGroup "WebView"
  [ testCase "WebView renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ WebView WebViewConfig
        { wvUrl = "https://example.com", wvOnPageLoad = Nothing }

  , testCase "WebView with callback registers handler and fires" $ do
      ref <- newIORef (0 :: Int)
      (pageLoadHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      renderWidget rs $ WebView WebViewConfig
        { wvUrl = "https://example.com"
        , wvOnPageLoad = Just pageLoadHandle
        }
      dispatchEvent rs (actionId pageLoadHandle)
      count <- readIORef ref
      count @?= 1

  , testCase "WebView without callback does not register handler" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ WebView WebViewConfig
        { wvUrl = "https://example.com", wvOnPageLoad = Nothing }
      -- No callbacks registered, dispatching should log error but not crash
      dispatchEvent rs 0

  , testCase "WebView inside Column renders" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ column
        [ Text TextConfig { tcLabel = "header", tcFontConfig = Nothing, tcTextColor = Nothing }
        , WebView WebViewConfig
            { wvUrl = "https://example.com", wvOnPageLoad = Nothing }
        ]

  , testCase "Styled WebView renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Styled defaultStyle
        (WebView WebViewConfig
          { wvUrl = "https://example.com", wvOnPageLoad = Nothing })
  ]

-- | Tests for the Styled widget wrapper.
styledTests :: TestTree
styledTests = testGroup "Styled"
  [ testCase "Styled Text renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Styled (defaultStyle { wsPadding = Just 8.0 })
        (Text TextConfig { tcLabel = "styled", tcFontConfig = Just (fontOfSize 20.0), tcTextColor = Nothing })

  , testCase "Styled Button fires callback" $ do
      ref <- newIORef (0 :: Int)
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      renderWidget rs $ Styled (defaultStyle)
        (Button ButtonConfig
          { bcLabel = "tap", bcAction = clickHandle
          , bcFontConfig = Just (fontOfSize 16.0), bcTextColor = Nothing, bcEmphasis = Secondary })
      dispatchEvent rs (actionId clickHandle)
      count <- readIORef ref
      count @?= 1

  , testCase "Styled Column renders children and dispatches" $ do
      ref <- newIORef False
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (const True))
      renderWidget rs $ Styled defaultStyle
        (column [ Text TextConfig { tcLabel = "info", tcFontConfig = Nothing, tcTextColor = Nothing }
                , button "go" clickHandle
                ])
      dispatchEvent rs (actionId clickHandle)
      fired <- readIORef ref
      fired @?= True

  , testCase "nested Styled applies both styles" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $
        Styled (defaultStyle { wsPadding = Just 12.0 })
          (Styled (defaultStyle)
            (Text TextConfig { tcLabel = "double styled", tcFontConfig = Just (fontOfSize 18.0), tcTextColor = Nothing }))

  , testCase "defaultStyle is a no-op" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Styled defaultStyle
        (Text TextConfig { tcLabel = "plain", tcFontConfig = Nothing, tcTextColor = Nothing })

  , testCase "re-render preserves callbacks through Styled" $ do
      ref <- newIORef (0 :: Int)
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      renderWidget rs $ Styled defaultStyle
        (button "old" clickHandle)
      renderWidget rs $ Styled defaultStyle
        (button "new" clickHandle)
      dispatchEvent rs (actionId clickHandle)
      count <- readIORef ref
      count @?= 1
  ]

-- | Tests for TextAlignment support in Styled widgets.
textAlignTests :: TestTree
textAlignTests = testGroup "TextAlignment"
  [ testCase "Styled with AlignCenter renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Styled (defaultStyle { wsTextAlign = Just AlignCenter })
        (Text TextConfig { tcLabel = "centered", tcFontConfig = Nothing, tcTextColor = Nothing })

  , testCase "Styled with AlignCenter on Button fires callback" $ do
      ref <- newIORef (0 :: Int)
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      renderWidget rs $ Styled (defaultStyle { wsTextAlign = Just AlignCenter })
        (button "tap" clickHandle)
      dispatchEvent rs (actionId clickHandle)
      count <- readIORef ref
      count @?= 1

  , testCase "defaultStyle has no text alignment" $
      wsTextAlign defaultStyle @?= Nothing

  , testCase "Styled with AlignEnd renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Styled (defaultStyle { wsTextAlign = Just AlignEnd })
        (Text TextConfig { tcLabel = "end aligned", tcFontConfig = Nothing, tcTextColor = Nothing })
  ]

-- | Tests for color support in Styled widgets.
colorTests :: TestTree
colorTests = testGroup "Colors"
  [ testCase "a Button label color renders and the callback fires" $ do
      ref <- newIORef (0 :: Int)
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      renderWidget rs $ Button ButtonConfig
        { bcLabel = "red", bcAction = clickHandle
        , bcFontConfig = Nothing, bcTextColor = Just (Color 255 0 0 255), bcEmphasis = Secondary }
      dispatchEvent rs (actionId clickHandle)
      count <- readIORef ref
      count @?= 1

  , testCase "a button sends its emphasis when it is new and when it changes" $ do
      (clickHandle, rs) <- withActions $
        createAction (pure ())
      let go label emphasis = Button ButtonConfig
            { bcLabel = label, bcAction = clickHandle
            , bcFontConfig = Nothing, bcTextColor = Nothing, bcEmphasis = emphasis }
      ((), new) <- captureStderr (renderWidget rs (go "go" Secondary))
      node <- maybe (-1) renderedNodeId <$> readIORef (rsRenderedTree rs)
      let emphasis value = "setNumProp(node=" ++ show node ++ ", prop=31, value=" ++ value
      assertBool new (emphasis "1.00)" `isInfixOf` new)
      ((), primary) <- captureStderr (renderWidget rs (go "go" Primary))
      assertBool primary (emphasis "0.00)" `isInfixOf` primary)
      ((), relabelled) <- captureStderr (renderWidget rs (go "went" Primary))
      assertBool relabelled (not (emphasis "" `isInfixOf` relabelled))

  , testCase "a badge sends its count and quietness when it is new and when they change" $ do
      ((), rs) <- withActions (pure ())
      let quietly count = Badge BadgeConfig { bdCount = count, bdQuiet = True }
      ((), new) <- captureStderr (renderWidget rs (badge 3))
      node <- maybe (-1) renderedNodeId <$> readIORef (rsRenderedTree rs)
      let sets prop value out = ("setNumProp(node=" ++ show node ++ ", prop=" ++ prop ++ ", value=" ++ value ++ ")") `isInfixOf` out
          setsAny prop out = ("setNumProp(node=" ++ show node ++ ", prop=" ++ prop ++ ",") `isInfixOf` out
      assertBool new (sets "32" "3.00" new && sets "33" "0.00" new)
      ((), muted) <- captureStderr (renderWidget rs (quietly 3))
      assertBool muted (sets "33" "1.00" muted && not (setsAny "32" muted))
      ((), more) <- captureStderr (renderWidget rs (quietly 4))
      kept <- maybe (-1) renderedNodeId <$> readIORef (rsRenderedTree rs)
      assertBool more (sets "32" "4.00" more && kept == node)

  , testCase "the system style is Material's baseline where the platform can't say" $ do
      style <- systemStyle
      style @?= baselineStyle False
      scAccent (ssColors style) @?= Color 0x67 0x50 0xA4 0xFF
      sfLabel (ssFonts style) @?= (fontOfSize 14) { fontWeight = FontBold }

  , testCase "coloredText renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ coloredText (Color 255 0 0 255) "red text"

  , testCase "Styled with backgroundColor renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Styled (defaultStyle { wsBackgroundColor = Just (Color 0 255 0 255) })
        (Text TextConfig { tcLabel = "green bg", tcFontConfig = Nothing, tcTextColor = Nothing })

  , testCase "config text color and styled background together" $ do
      ref <- newIORef (0 :: Int)
      (clickHandle, rs) <- withActions $
        createAction (modifyIORef' ref (+ 1))
      renderWidget rs $ Styled (defaultStyle { wsBackgroundColor = Just (Color 0 255 0 255) })
        (Button ButtonConfig
          { bcLabel = "colored", bcAction = clickHandle
          , bcFontConfig = Nothing, bcTextColor = Just (Color 255 0 0 255), bcEmphasis = Secondary })
      dispatchEvent rs (actionId clickHandle)
      count <- readIORef ref
      count @?= 1

  , testCase "defaultStyle has no colors" $ do
      wsBackgroundColor defaultStyle @?= Nothing

  , testCase "defaultStyle has no width" $
      wsWidth defaultStyle @?= Nothing

  , testCase "Styled with a fixed width renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ Styled (defaultStyle { wsWidth = Just 120.0 })
        (Text TextConfig { tcLabel = "cell", tcFontConfig = Nothing, tcTextColor = Nothing })

  , testCase "nested Styled with a colored text child renders" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $
        Styled (defaultStyle { wsPadding = Just 4.0 })
          (Styled (defaultStyle { wsBackgroundColor = Just (Color 0 0 255 255) })
            (coloredText (Color 255 0 0 255) "nested colors"))

  , testCase "colorFromText parses #RRGGBB" $
      colorFromText "#FF0000" @?= Just (Color 255 0 0 255)

  , testCase "colorFromText parses #RGB" $
      colorFromText "#F00" @?= Just (Color 255 0 0 255)

  , testCase "colorFromText parses #AARRGGBB" $
      colorFromText "#80FF0000" @?= Just (Color 255 0 0 128)

  , testCase "colorFromText rejects invalid input" $ do
      colorFromText "" @?= Nothing
      colorFromText "FF0000" @?= Nothing
      colorFromText "#GG0000" @?= Nothing

  , testCase "colorToHex roundtrips through colorFromText" $ do
      let color = Color 255 128 0 255
      colorFromText (colorToHex color) @?= Just color
  ]

-- | Tests for the MapView widget.
mapViewTests :: TestTree
mapViewTests = testGroup "MapView"
  [ testCase "MapView renders without error" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ MapView MapViewConfig
        { mvLatitude = 52.3676, mvLongitude = 4.9041
        , mvZoom = 12.0, mvShowUserLocation = False
        , mvOnRegionChange = Nothing
        }

  , testCase "region change callback registered and fires via dispatchTextEvent" $ do
      ref <- newIORef ("" :: String)
      (changeHandle, rs) <- withActions $
        createOnChange (\t -> modifyIORef' ref (const (show t)))
      renderWidget rs $ MapView MapViewConfig
        { mvLatitude = 52.3676, mvLongitude = 4.9041
        , mvZoom = 12.0, mvShowUserLocation = False
        , mvOnRegionChange = Just changeHandle
        }
      dispatchTextEvent rs (onChangeId changeHandle) "51.5074,-0.1278,10.0"
      val <- readIORef ref
      val @?= show ("51.5074,-0.1278,10.0" :: String)

  , testCase "MapView without callback renders cleanly" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ MapView MapViewConfig
        { mvLatitude = 0.0, mvLongitude = 0.0
        , mvZoom = 1.0, mvShowUserLocation = True
        , mvOnRegionChange = Nothing
        }
      -- Dispatching unknown ID should not crash
      dispatchTextEvent rs 999 "ignored"

  , testCase "MapView inside Column renders" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs $ column
        [ Text TextConfig { tcLabel = "header", tcFontConfig = Nothing, tcTextColor = Nothing }
        , MapView MapViewConfig
            { mvLatitude = 52.3676, mvLongitude = 4.9041
            , mvZoom = 12.0, mvShowUserLocation = False
            , mvOnRegionChange = Nothing
            }
        ]

  , testCase "re-render preserves region change callback" $ do
      ref <- newIORef ("" :: String)
      (changeHandle, rs) <- withActions $
        createOnChange (\t -> modifyIORef' ref (const (show t)))
      let config = MapViewConfig
            { mvLatitude = 52.3676, mvLongitude = 4.9041
            , mvZoom = 12.0, mvShowUserLocation = False
            , mvOnRegionChange = Just changeHandle
            }
      renderWidget rs $ MapView config
      renderWidget rs $ MapView config { mvZoom = 14.0 }
      dispatchTextEvent rs (onChangeId changeHandle) "52.3676,4.9041,14.0"
      val <- readIORef ref
      val @?= show ("52.3676,4.9041,14.0" :: String)
  ]
