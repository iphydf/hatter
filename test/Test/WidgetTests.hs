-- | Tests for widgets. We check the calls to the platform and the events from it.
module Test.WidgetTests
  ( eventTests
  , sendingTests
  , constructorTests
  , colorTests
  ) where

import Test.Tasty
import Test.Tasty.HUnit

import Control.Monad (forM_)
import Data.IORef (newIORef, readIORef, modifyIORef')
import Data.List (isInfixOf)
import Hatter
  ( Action(..)
  , OnChange(..)
  , OnScroll(..)
  , ListPosition(..)
  , createAction
  , createOnChange
  , createOnScroll
  )
import Hatter.UIBridge (EventType(..), FontStyle(..), NumProp(..), StrProp(..), styleCode, unlimited)
import Hatter.Widget
import Hatter.Render (RenderState(..), RenderedNode(..), renderWidget, dispatchEvent, dispatchTextEvent, dispatchScrollEvent)
import Hatter.SystemStyle (SystemColors(..), SystemFonts(..), SystemStyle(..), baselineStyle, systemStyle)
import Test.Helpers (callsFor, captureStderr, withActions)
import Text.Printf (printf)

eventTests :: TestTree
eventTests = testGroup "Events"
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

  , testCase "text callback fires with correct value" $ do
      ref <- newIORef ("" :: String)
      (changeHandle, rs) <- withActions $
        createOnChange (\t -> modifyIORef' ref (const (show t)))
      renderWidget rs (TextInput field { tiOnChange = changeHandle })
      dispatchTextEvent rs (onChangeId changeHandle) "hello"
      val <- readIORef ref
      val @?= show ("hello" :: String)

  , testCase "events for unknown callbacks and positions are only logged" $ do
      ((), rs) <- withActions (pure ())
      ((), out) <- captureStderr $ do
        dispatchEvent rs 90001
        dispatchTextEvent rs 90001 "ignored"
        dispatchScrollEvent rs 90001 0
        dispatchScrollEvent rs 1 90001
      -- Other tests write to stderr at the same time, so we look for our number.
      length (filter ("90001" `isInfixOf`) (lines out)) @?= 4

  , testCase "a list tells where it is" $ do
      heard <- newIORef []
      (change, rs) <- withActions $ createOnScroll (\p -> modifyIORef' heard (p :))
      mapM_ (dispatchScrollEvent rs (onScrollId change)) [1, 0, 2, 3, 4]
      readIORef heard >>= (@?= [ListBoth, ListEnd, ListStart, ListMiddle])
  ]

field :: TextInputConfig
field = TextInputConfig
  { tiInputType = InputText, tiLabel = "", tiHint = "", tiValue = "", tiOnChange = OnChange 1
  , tiFontConfig = Nothing, tiTextColor = Nothing, tiAutoFocus = False }

-- | Get the calls of the UI stub for the node of a widget, without the node ID. If
-- there are more widgets, they come before this one.
sent :: [Widget] -> Widget -> IO [String]
sent before widget = do
  ((), rs) <- withActions (pure ())
  mapM_ (renderWidget rs) before
  ((), out) <- captureStderr (renderWidget rs widget)
  node <- maybe (assertFailure "nothing is rendered") (pure . renderedNodeId) =<< readIORef (rsRenderedTree rs)
  pure (map (clean . break (== '(') . drop (length ("[UIBridge stub] " :: String))) (callsFor node out))
  where
    clean (function, arguments) = function <> "(" <> withoutSign (drop 1 (dropWhile (/= ' ') arguments))
    -- C prints NaN as nan, -nan or -nan(ind).
    withoutSign arguments
      | "nan" `isInfixOf` arguments = reverse (dropWhile (/= '=') (reverse arguments)) <> "nan)"
      | otherwise = arguments

string :: StrProp -> String -> String
string prop = printf "setStrProp(prop=%d, value=\"%s\")" (fromEnum prop)

number :: NumProp -> Double -> String
number prop value = printf "setNumProp(prop=%d, value=%s)" (fromEnum prop) (if isNaN value then "nan" else printf "%.2f" value :: String)

handler :: EventType -> Int -> String
handler event = printf "setHandler(event=%d, callback=%d)" (fromEnum event)

sendingTests :: TestTree
sendingTests = testGroup "What widgets send to the platform"
  [ testCase "a new widget sends all fields" $ forM_
      [ ( Text TextConfig { tcLabel = "a", tcFontConfig = Just (fontOfSize 12) { fontWeight = FontBold, fontSlant = FontItalic }, tcTextColor = Just red }
        , [string PropText "a", number PropFontSize 12, number PropFontStyle (styleCode [StyleBold, StyleItalic]), string PropColor "#ffff0000"] )
      , (go Destructive False, [string PropText "go", number PropEmphasis 3, number PropEnabled 0, handler EventClick 1])
      , (switch True (Action 1), [number PropChecked 1, handler EventClick 1])
      , (Badge BadgeConfig { bdCount = 3, bdQuiet = True }, [number PropCount 3, number PropQuiet 1])
      , ( TextInput field { tiInputType = InputNumber, tiLabel = "name", tiHint = "hint", tiValue = "80", tiAutoFocus = True }
        , [ string PropFieldLabel "name", string PropText "80", string PropHint "hint", number PropInputType 1, number PropAutoFocus 1
          , handler EventTextChange 1 ] )
      , (picture (ImageResource (ResourceName "icon")), [string PropImageResource "icon", number PropScaleType 1])
      , (picture (ImageIcon (ResourceName "icon") red), [string PropImageResource "icon", string PropColor "#ffff0000", number PropScaleType 1])
      , (picture (ImageData "png"), ["setImageData(3 bytes)", number PropScaleType 1])
      , (picture (ImageFile "a.png"), [string PropImageFile "a.png", number PropScaleType 1])
      , (picture (ImageStream "call"), [string PropImageStream "call", number PropScaleType 1])
      , (WebView WebViewConfig { wvUrl = "https://example.com", wvOnPageLoad = Just (Action 1) }, [string PropWebViewUrl "https://example.com", handler EventClick 1])
      , ( MapView MapViewConfig { mvLatitude = 52.5, mvLongitude = 4.5, mvZoom = 12, mvShowUserLocation = True, mvOnRegionChange = Just (OnChange 1) }
        , [ number PropMapLat 52.5, number PropMapLon 4.5, number PropMapZoom 12, number PropMapShowUserLoc 1, handler EventTextChange 1 ] )
      , ( LazyColumn LazyConfig { lcItems = map (item . text) ["a", "b"], lcAtEnd = True, lcOnScroll = Just (OnScroll 1), lcJump = Jump 1 Nothing }
        , [number PropItemCount 2, number PropKeepAtEnd 1, handler EventScrolled 1] )
      , ( Labelled "name" . Swipeable (Action 3) . LongPressable (Action 2) . Tappable (Action 1) $ text "a"
        , [string PropText "a", string PropLabel "name", handler EventClick 1, handler EventLongPress 2, handler EventSwipe 3] )
      , (Covered True (text "a"), [string PropText "a", number PropCovered 1])
      , (Covered False (text "a"), [string PropText "a"])
      , (Hidden False (text "a"), [string PropText "a"])
      , (Hidden True (text "a"), [number PropHidden 1])
      , (Styled defaultStyle { wsTouchPassthrough = Just True } (text "a"), [string PropText "a", number PropTouchPassthrough 1])
      , (Styled defaultStyle (text "a"), [string PropText "a"])
      ] $ \(widget, calls) -> sent [] widget >>= (@?= calls)

  , testCase "a widget that changes only sends the changed fields" $ forM_
      [ (text "a", text "a", [])
      , (text "a", text "b", [string PropText "b"])
      , ( Text TextConfig { tcLabel = "a", tcFontConfig = Just (fontOfSize 12), tcTextColor = Just red }, text "a"
        , [number PropFontSize nan, string PropColor ""] )
      , (go Secondary True, go Primary True, [number PropEmphasis 0])
      , (go Primary False, go Primary True, [number PropEnabled 1])
      , (go Primary True, button "went" (Action 1), [string PropText "went", number PropEmphasis 1])
      , (switch True (Action 1), switch True (Action 1), [])
      , (switch True (Action 1), switch False (Action 2), [number PropChecked 0, handler EventClick 2])
      , (badge 3, Badge BadgeConfig { bdCount = 3, bdQuiet = True }, [number PropQuiet 1])
      , (badge 3, badge 4, [number PropCount 4])
      , (Labelled "Back" (text "a"), Labelled "Back" (text "a"), [])
      , (Labelled "Back" (text "a"), Labelled "Close" (text "a"), [string PropLabel "Close"])
      , (text "a", Covered True (text "a"), [number PropCovered 1])
      , (Covered True (text "a"), Covered False (text "a"), [number PropCovered 0])
      , (text "a", Hidden True (text "b"), [number PropHidden 1])
      , (Hidden True (text "a"), Hidden True (button "b" (Action 1)), [])
      , (Hidden True (text "a"), text "a", [string PropText "a"])
      , (TextInput field, TextInput field { tiAutoFocus = True }, [number PropAutoFocus 1])
      , (TextInput field { tiAutoFocus = True }, TextInput field { tiAutoFocus = True, tiValue = "b" }, [string PropText "b"])
      , (TextInput field { tiAutoFocus = True }, TextInput field, [])
      , (list (Jump 0 Nothing), list (Jump 0 Nothing), [])
      , (list (Jump 0 Nothing), list (Jump 1 Nothing), [number PropScrollToEnd 1])
      , (list (Jump 0 Nothing), list (Jump 1 (Just 9)), [number PropScrollToItem 1])
      , (list (Jump 0 Nothing), list (Jump 1 (Just 8)), [])
      ] $ \(old, new, calls) -> sent [old] new >>= (@?= calls)

  , testCase "a widget that was hidden is up to date when we show it again" $
      sent [text "a", Hidden True (text "b"), Hidden True (text "c")] (text "c") >>= (@?= [string PropText "c", number PropHidden 0])

  , testCase "a style sends its fields, and the defaults when they are gone" $ forM_
      [ (defaultStyle { wsPadding = Just 8 }, [number PropPadding 8, number PropPaddingY 8], [number PropPadding 0, number PropPaddingY 0])
      , (defaultStyle { wsPaddingY = Just 8 }, [number PropPaddingY 8], [number PropPaddingY 0])
      , (defaultStyle { wsTextAlign = Just AlignEnd }, [number PropGravity 2], [number PropGravity 0])
      , (defaultStyle { wsWidth = Just 8 }, [number PropWidth 8], [number PropWidth nan])
      , (defaultStyle { wsHeight = Just 8 }, [number PropHeight 8], [number PropHeight nan])
      , (defaultStyle { wsWeight = Just 2 }, [number PropWeight 2], [number PropWeight nan])
      , (defaultStyle { wsAlignSelf = Just SelfStretch }, [number PropAlignSelf 3], [number PropAlignSelf nan])
      , (defaultStyle { wsMargin = Just 8 }, [number PropMargin 8], [number PropMargin nan])
      , (defaultStyle { wsMaxWidth = Just 8 }, [number PropMaxWidth 8], [number PropMaxWidth unlimited])
      , (defaultStyle { wsMaxLines = Just 2 }, [number PropMaxLines 2], [number PropMaxLines unlimited])
      , (defaultStyle { wsTranslateX = Just 8 }, [number PropTranslateX 8], [number PropTranslateX 0])
      , (defaultStyle { wsTranslateY = Just 8 }, [number PropTranslateY 8], [number PropTranslateY 0])
      , (defaultStyle { wsBackgroundColor = Just red }, [string PropBgColor "#ffff0000"], [string PropBgColor ""])
      , (defaultStyle { wsBorderColor = Just red }, [string PropBorderColor "#ffff0000"], [string PropBorderColor ""])
      , (defaultStyle { wsCorners = Just (rounded 8) }, corners 8 [nan, nan, nan, nan], corners 0 [nan, nan, nan, nan])
      , (defaultStyle { wsCorners = Just (Corners 1 2 3 4) }, corners 0 [1, 2, 3, 4], corners 0 [nan, nan, nan, nan])
      ] $ \(style, calls, gone) -> do
        sent [text "a"] (Styled style (text "a")) >>= (@?= calls)
        sent [Styled style (text "a")] (text "a") >>= (@?= gone)
  ]
  where
    red = Color 255 0 0 255
    nan = 0 / 0
    go emphasis enabled = Button ButtonConfig
      { bcLabel = "go", bcAction = Action 1, bcFontConfig = Nothing, bcTextColor = Nothing, bcEmphasis = emphasis, bcEnabled = enabled }
    list jump = LazyColumn LazyConfig
      { lcItems = [keyedItem 7 (text "a"), keyedItem 9 (text "b")], lcAtEnd = False, lcOnScroll = Nothing, lcJump = jump }
    picture source = Image ImageConfig { icSource = source, icScaleType = ScaleFill }
    corners radius each = number PropCornerRadius radius
      : zipWith number [PropCornerTopLeft, PropCornerTopRight, PropCornerBottomRight, PropCornerBottomLeft] each

constructorTests :: TestTree
constructorTests = testGroup "Constructors"
  [ testCase "scrollColumn creates a scrollable Column" $ do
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
  ]

colorTests :: TestTree
colorTests = testGroup "Colors"
  [ testCase "the system style is Material's baseline where the platform can't say" $ do
      style <- systemStyle
      style @?= baselineStyle False
      scAccent (ssColors style) @?= Color 0x67 0x50 0xA4 0xFF
      sfLabel (ssFonts style) @?= (fontOfSize 14) { fontWeight = FontBold }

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
