{-# LANGUAGE OverloadedStrings #-}
-- | Mobile entry point for the system-style demo app.
--
-- Shows the platform's colours and text styles, and a button of each
-- emphasis. Logs the style with each render, for the emulator test. A tap
-- on a button gives it a red background, and the next takes it away.
module Main where

import Control.Monad (guard)
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Foreign.Ptr (Ptr)
import Hatter
  ( Action
  , MobileApp(..)
  , SystemColors(..)
  , SystemFonts(..)
  , SystemStyle(..)
  , createAction
  , loggingMobileContext
  , newActionState
  , platformLog
  , runActionM
  , startMobileApp
  , systemStyle
  )
import Hatter.AppContext (AppContext)
import Hatter.Widget
  ( BadgeConfig(..)
  , ButtonConfig(..)
  , Color(..)
  , Emphasis(..)
  , FontConfig(..)
  , TextConfig(..)
  , Widget(..)
  , WidgetStyle(..)
  , colorToHex
  , defaultStyle
  , badge
  , row
  , scrollColumn
  )

main :: IO (Ptr AppContext)
main = do
  platformLog "System style demo app registered"
  actionState <- newActionState
  red <- newIORef Nothing
  buttons <- runActionM actionState $
    traverse (\emphasis -> (,) emphasis <$> createAction (tap red emphasis)) [minBound .. maxBound]
  startMobileApp MobileApp
    { maContext     = loggingMobileContext
    , maView        = \_userState -> systemStyleView buttons =<< readIORef red
    , maActionState = actionState
    }
  where
    tap red emphasis = do
      platformLog ("tapped " <> name emphasis)
      modifyIORef' red (\was -> if was == Just emphasis then Nothing else Just emphasis)

-- | The style, and a red background on the button tapped last.
systemStyleView :: [(Emphasis, Action)] -> Maybe Emphasis -> IO Widget
systemStyleView buttons red = do
  style <- systemStyle
  platformLog ("system style: " <> describe style)
  let colors = ssColors style
      fonts = ssFonts style
      line font color label = Text TextConfig
        { tcLabel = label, tcFontConfig = Just font, tcTextColor = Just color }
      swatch background foreground label =
        Styled defaultStyle { wsBackgroundColor = Just background, wsPadding = Just 24 }
          (line (sfBody fonts) foreground label)
      emphasised (emphasis, action) =
        Styled defaultStyle { wsBackgroundColor = Color 0xff 0 0 0xff <$ guard (red == Just emphasis) } $
          Button ButtonConfig
            { bcLabel = name emphasis, bcAction = action, bcFontConfig = Nothing
            , bcTextColor = Nothing, bcEmphasis = emphasis, bcEnabled = True }
  pure $ Styled defaultStyle { wsBackgroundColor = Just (scBackground colors), wsPadding = Just 32 } $ scrollColumn $
    [ line (sfTitle fonts) (scText colors) "Title"
    , line (sfHeading fonts) (scText colors) "Heading"
    , line (sfBody fonts) (scText colors) "Body"
    , line (sfSecondary fonts) (scSecondaryText colors) "Secondary text"
    , line (sfLabel fonts) (scText colors) "Label"
    , line (sfCaption fonts) (scSecondaryText colors) "Caption"
    , swatch (scAccent colors) (scTextOnAccent colors) "Accent"
    , swatch (scAccentSoft colors) (scTextOnAccentSoft colors) "Accent soft"
    , swatch (scSurface colors) (scText colors) "Surface"
    , swatch (scSeparator colors) (scText colors) "Separator"
    , swatch (scBackground colors) (scError colors) "Error"
    , row $ map (Styled defaultStyle { wsMargin = Just 8 })
        [badge 3, badge 42, badge 1234, Badge BadgeConfig { bdCount = 7, bdQuiet = True }]
    ] ++ map emphasised buttons

name :: Emphasis -> Text
name = Text.pack . show

-- | The style on one line: the colours in the order of @UI_COLOR_*@, then
-- the text sizes in the order of @UI_FONT_*@.
describe :: SystemStyle -> Text
describe style = Text.unwords (map colorToHex colors ++ map (Text.pack . show . fontSize) fonts)
  where
    c = ssColors style
    f = ssFonts style
    colors :: [Color]
    colors =
      [ scAccent c, scTextOnAccent c, scAccentSoft c, scTextOnAccentSoft c, scBackground c
      , scSurface c, scText c, scSecondaryText c, scSeparator c, scError c ]
    fonts = [sfTitle f, sfHeading f, sfBody f, sfSecondary f, sfLabel f, sfCaption f]
