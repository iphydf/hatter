{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
-- | Mobile entry point for the gallery demo app.
--
-- Shows the widgets of a messenger, for looking at them in screenshots. The
-- environment variable GALLERY_PAGE chooses between "chats", "chat",
-- "controls", and "changing", "embedded", "touches", "calls", "turning" and
-- "layout" for the UI tests.
module Main where

import Data.IORef (atomicModifyIORef', modifyIORef', newIORef, readIORef, writeIORef)
import Data.Maybe (isJust, maybeToList)
import Data.Text (Text)
import Data.Text qualified as Text
import Foreign.Ptr (Ptr)
import Hatter
  ( Action
  , MobileApp(..)
  , MobileContext(..)
  , OnChange
  , OnScroll
  , SystemColors(..)
  , SystemFonts(..)
  , SystemStyle(..)
  , createAction
  , createOnChange
  , createOnScroll
  , loggingMobileContext
  , newActionState
  , platformLog
  , runActionM
  , startMobileApp
  , systemStyle
  )
import Hatter.AppContext (AppContext)
import Hatter.CallAudio (CallAudioConfig(..), startCallAudio, stopCallAudio)
import Hatter.DeviceInfo (DeviceInfo(..), getDeviceInfo)
import Hatter.LayoutCases (layoutCases)
import Hatter.Widget
import System.Environment (lookupEnv)

main :: IO (Ptr AppContext)
main = do
  platformLog "Gallery demo app registered"
  actionState <- newActionState
  page <- newIORef . maybe "chats" Text.pack =<< lookupEnv "GALLERY_PAGE"
  pressed <- newIORef []
  told <- newIORef ""
  (next, tap, loaded, change, heard, buttons) <- runActionM actionState $ (,,,,,)
    <$> createAction (modifyIORef' page (\now -> if now == "chats" then "controls" else "chat"))
    <*> createAction (platformLog "tapped")
    <*> createAction (modifyIORef' pressed ("Load" :))
    <*> createOnChange (writeIORef told)
    <*> createOnScroll (\at -> platformLog (shown at) >> writeIORef told (shown at))
    <*> mapM (\name -> (,) name <$> createAction (modifyIORef' pressed (name :))) ["Line", "End", "Older"]
  [swiped, held, tapped] <- runActionM actionState $ mapM (createAction . writeIORef told) ["swiped", "held", "tapped"]
  call <- newIORef Nothing
  frames <- newIORef (0 :: Int)
  let count new = atomicModifyIORef' frames (\now -> (new now, now))
  callButtons <- runActionM actionState $ mapM (\(name, act) -> (,) name <$> createAction act)
    [ ("Start", do
        _ <- count (const 0)
        started <- startCallAudio CallAudioConfig
          { caRate = 48000, caSamples = 960, caSpeaker = True
          , caOnFrame = const (() <$ count (+ 1)), caOnRoutes = \_ _ -> pure () }
        writeIORef call (Just started))
    , ("Count", count id >>= \n -> writeIORef told (if n > 50 then "recording" else "quiet"))
    , ("End", readIORef call >>= mapM_ stopCallAudio >> writeIORef call Nothing >> writeIORef told "")
    ]
  startMobileApp MobileApp
    { maContext     = loggingMobileContext { onBack = atomicModifyIORef' page (\now -> ("chats", now /= "chats")) }
    , maView        = \_userState -> do
        style <- systemStyle
        device <- getDeviceInfo
        readIORef page >>= \case
          "changing" -> changing buttons heard <$> readIORef told <*> readIORef pressed
          "embedded" -> embedded loaded change <$> readIORef told <*> (length <$> readIORef pressed)
          "touches"  -> touches swiped held tapped <$> readIORef told
          "calls"    -> column . (: map (uncurry button) callButtons) . text <$> readIORef told
          "turning"  -> pure (turning (diScreenWidth device > diScreenHeight device) change tap)
          shownPage  -> do
            sent <- length <$> readIORef pressed
            pure (gallery shownPage next tap loaded sent change heard style (* diLayoutDensity device))
    , maActionState = actionState
    }

-- | A list with buttons that change it. We also show where the list is.
changing :: [(Text, Action)] -> OnScroll -> Text -> [Text] -> Widget
changing buttons heard told pressed = column
  [ row (map (uncurry button) buttons ++ [text told])
  , Styled defaultStyle { wsWeight = Just 1 } $ LazyColumn LazyConfig
      { lcItems = keyedItem 0 (text "Today") : map entry ([-50 * times "Older" .. -1] ++ [1 .. 60])
      , lcAtEnd = False
      , lcOnScroll = Just heard
      , lcJump = Jump (times "End") Nothing
      }
  ]
  where
    times name = length (filter (== name) pressed)
    -- Older items are taller than the list expects.
    entry n = keyedItem n . column $ text ("Item " <> shown n)
      : replicate (times "Line") (text ("Line " <> shown n)) ++ [text (words' 60) | n < 0]

-- | Show events from a web page and a map.
embedded :: Action -> OnChange -> Text -> Int -> Widget
embedded loaded change told loads = column
  [ text ("Loaded " <> shown loads)
  , text told
  , half (WebView WebViewConfig { wvUrl = "data:text/html,Hello", wvOnPageLoad = Just loaded })
  , half (MapView MapViewConfig { mvLatitude = 52, mvLongitude = 5, mvZoom = 10, mvShowUserLocation = False, mvOnRegionChange = Just change })
  ]
  where half = Styled defaultStyle { wsWeight = Just 1 }

-- | A red button in a column with handlers for other touches. We also show the last
-- event.
touches :: Action -> Action -> Action -> Text -> Widget
touches swiped held tapped told = column
  [ text told
  , Swipeable swiped $ LongPressable held $ column
      [Styled defaultStyle { wsBackgroundColor = Just (Color 0xff 0 0 0xff) } (button "Button" tapped)]
  ]

-- | A page that only has a text field while the phone isn't turned.
turning :: Bool -> OnChange -> Action -> Widget
turning wide change tap = column
  [ if wide then text "Wide" else TextInput TextInputConfig
      { tiInputType = InputText, tiLabel = "Name", tiHint = "", tiValue = "", tiOnChange = change
      , tiFontConfig = Nothing, tiTextColor = Nothing, tiAutoFocus = False }
  , Styled defaultStyle { wsWeight = Just 1 } (text "")
  , button "Bottom" tap
  ]

gallery :: Text -> Action -> Action -> Action -> Int -> OnChange -> OnScroll -> SystemStyle -> (Double -> Double) -> Widget
gallery page next tap send sent change heard style dp =
  Styled defaultStyle { wsBackgroundColor = Just (scBackground colors) } . stack $
    Hidden (isJust other) (column [bar "Chats", grow (list False Nothing (map chat [1 .. 60]))]) : map column (maybeToList other)
  where
    -- The page in place of the chats.
    other = case page of
      "chat"     -> Just [bar "Alice", grow (list True (Just heard) (map message [1 .. 60])), composer]
      "controls" -> Just [bar "Controls", grow (scrollColumn controls)]
      "layout"   -> Just [grow (scrollColumn (map snd layoutCases))]
      _          -> Nothing
    colors = ssColors style
    fonts = ssFonts style
    said font color label = Text TextConfig { tcLabel = label, tcFontConfig = Just (font fonts), tcTextColor = Just (color colors) }
    padded across along = Styled defaultStyle { wsPadding = Just (dp across), wsPaddingY = Just (dp along) }
    grow = Styled defaultStyle { wsWeight = Just 1 }
    centred = Styled defaultStyle { wsAlignSelf = Just SelfCenter }
    oneLine = Styled defaultStyle { wsMaxLines = Just 1 }
    line = Styled defaultStyle { wsHeight = Just (dp 1), wsBackgroundColor = Just (scSeparator colors) } (text "")
    list atEnd onScroll entries = LazyColumn LazyConfig
      { lcItems = zipWith keyedItem [0 ..] entries, lcAtEnd = atEnd, lcOnScroll = onScroll, lcJump = Jump 0 Nothing }

    -- Tests on Android can't set the variable, so a tap on the title goes to the next page.
    bar title = Tappable next . Styled defaultStyle { wsBackgroundColor = Just (scSurface colors) } . padded 16 12 $ row
      [centred (grow (said sfTitle scText title)), centred (badge 12)]

    chat n = Swipeable tap . LongPressable tap . Tappable tap . padded 16 10 $ row
      [ centred (Styled defaultStyle { wsWidth = Just (dp 44), wsHeight = Just (dp 44) } (Stack [item (avatar n)]))
      , grow . padded 12 0 $ column
          [ row [grow (oneLine (said sfHeading scText ("Contact " <> shown n))), centred (said sfCaption scSecondaryText "12:34")]
          , row $ grow (oneLine (said sfSecondary scSecondaryText (words' (n * 3))))
              : [centred (Badge BadgeConfig { bdCount = n, bdQuiet = even n }) | n < 9] ] ]
    avatar n = Styled defaultStyle { wsBackgroundColor = Just (scAccentSoft colors), wsCorners = Just (rounded (dp 22)), wsPaddingY = Just (dp 10), wsTextAlign = Just AlignCenter }
      (said sfHeading scTextOnAccentSoft (Text.take 1 (shown n)))

    -- Every third message is ours. Send makes the last one longer.
    message n =
      let ours = n `mod` 3 == 0
          round' = dp 18
          corners = if ours then (rounded round') { cornerBottomRight = dp 4 } else (rounded round') { cornerBottomLeft = dp 4 }
      in padded 12 3 . column $
        [ Styled defaultStyle
            { wsAlignSelf = Just (if ours then SelfEnd else SelfStart), wsMaxWidth = Just (dp 280), wsCorners = Just corners
            , wsBackgroundColor = Just ((if ours then scAccent else scSurface) colors) }
            . padded 14 8 . column $
              said sfBody (if ours then scTextOnAccent else scText) ("Message " <> shown n <> ". " <> words' (n `mod` 17))
              : [ text ("Line " <> shown line') | n == 60, line' <- [1 .. 8 * sent] ]
              ++ [ Styled defaultStyle { wsAlignSelf = Just SelfEnd } (said sfCaption (if ours then scTextOnAccent else scSecondaryText) "12:34") ] ]
    composer = padded 12 8 $ row
      [grow (field InputMultiline "" "Message" "Two lines\nof a draft"), centred (button "Send" send)]

    controls = map (padded 16 6)
      [ row [centred (grow (said sfBody scText "A switch that is on")), centred (switch True tap)]
      , row [centred (grow (said sfBody scText "A switch that is off")), centred (switch False tap)]
      , line
      , row [emphasised Primary, emphasised Secondary]
      , row [emphasised Plain, emphasised Destructive]
      , Button (plain "Disabled") { bcEnabled = False }
      , field InputText "Name" "Your name" ""
      , field InputText "Name" "Your name" "Alice"
      , field InputPassword "" "Password" ""
      , Labelled "Search" (field InputText "" "A word" "")
      , Covered True (said sfSecondary scSecondaryText "Covered")
      , row (map (Styled defaultStyle { wsMargin = Just (dp 4) }) [badge 3, badge 42, badge 1234, Badge BadgeConfig { bdCount = 7, bdQuiet = True }])
      , column [ Styled defaultStyle { wsBorderColor = Just (scError colors), wsCorners = Just (rounded (dp 8)), wsPadding = Just (dp 12) }
                   (said sfSecondary scError "A border and an error") ]
      , row [ Text TextConfig { tcLabel = label, tcFontConfig = Just font, tcTextColor = Nothing }
            | let size = fontOfSize 15
            , (label, font) <- [ ("Bold ", size { fontWeight = FontBold }), ("Medium ", size { fontWeight = FontMedium })
                               , ("Italic ", size { fontSlant = FontItalic }), ("Mono", size { fontFamily = FontMonospace }) ] ]
      ]
    emphasised emphasis = grow . padded 4 0 $ Button (plain (shown emphasis)) { bcEmphasis = emphasis }
    plain label = ButtonConfig
      { bcLabel = label, bcAction = tap, bcFontConfig = Nothing, bcTextColor = Nothing, bcEmphasis = Primary, bcEnabled = True }
    field kind label hint value = TextInput TextInputConfig
      { tiInputType = kind, tiLabel = label, tiHint = hint, tiValue = value, tiOnChange = change
      , tiFontConfig = Nothing, tiTextColor = Nothing, tiAutoFocus = False }

shown :: Show a => a -> Text
shown = Text.pack . show

-- | This many words, for texts of different lengths.
words' :: Int -> Text
words' n = Text.unwords (take n (cycle ["some", "words", "of", "a", "message", "that", "may", "need", "more", "lines"]))
