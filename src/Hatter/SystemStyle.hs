{-# LANGUAGE StrictData #-}
-- | The platform's colours and text styles, for what an app draws itself,
-- such as chat bubbles: standard controls take them on their own.
module Hatter.SystemStyle
  ( SystemStyle(..)
  , SystemColors(..)
  , SystemFonts(..)
  , systemStyle
  , baselineStyle
  )
where

import Data.Bits (shiftR)
import Data.Maybe (fromMaybe)
import Data.Word (Word32, Word8)
import Hatter.UIBridge qualified as Bridge
import Hatter.Widget (Color(..), FontConfig(..), FontWeight(..), fontOfSize)

-- | The colours and text styles of the platform.
data SystemStyle = SystemStyle
  { ssColors :: SystemColors
  , ssFonts  :: SystemFonts
  } deriving (Show, Eq)

-- | The platform's colours, named for what they are for.
data SystemColors = SystemColors
  { scAccent           :: Color
    -- ^ Main actions and what is chosen.
  , scTextOnAccent     :: Color
  , scAccentSoft       :: Color
    -- ^ A quieter accent.
  , scTextOnAccentSoft :: Color
  , scBackground       :: Color
    -- ^ Behind everything.
  , scSurface          :: Color
    -- ^ Bars, cards and sheets.
  , scText             :: Color
  , scSecondaryText    :: Color
    -- ^ Times, hints and supporting text.
  , scSeparator        :: Color
  , scError            :: Color
  } deriving (Show, Eq)

-- | The platform's text styles, named for what they are for.
data SystemFonts = SystemFonts
  { sfTitle     :: FontConfig
    -- ^ A screen's title.
  , sfHeading   :: FontConfig
    -- ^ A section's or a list item's headline.
  , sfBody      :: FontConfig
  , sfSecondary :: FontConfig
    -- ^ Supporting text, such as times and statuses.
  , sfLabel     :: FontConfig
    -- ^ Buttons and other controls.
  , sfCaption   :: FontConfig
    -- ^ Small print.
  } deriving (Show, Eq)

-- | Get the platform's style now, from a view, as 'Hatter.UIBridge.isDarkMode'.
-- It renders again when this changes. Where the platform can't say,
-- Material's baseline colours for light or dark and its type scale.
systemStyle :: IO SystemStyle
systemStyle = do
  dark <- Bridge.isDarkMode
  colors <- Bridge.systemColors
  sizes <- Bridge.systemFontSizes
  pure SystemStyle
    { ssColors = fromMaybe (baselineColors dark) (colorsOf . map argb =<< colors)
    , ssFonts  = fromMaybe baselineFonts (fontsOf =<< sizes)
    }

-- | Get Material 3's baseline style for light or dark mode. 'systemStyle'
-- falls back to it, and tests can use it as a fixed style.
baselineStyle :: Bool -> SystemStyle
baselineStyle dark = SystemStyle (baselineColors dark) baselineFonts

-- | The colours in the order of @UI_COLOR_*@.
colorsOf :: [Color] -> Maybe SystemColors
colorsOf [accent, onAccent, soft, onSoft, background, surface, textColor, secondary, separator, err] =
  Just (SystemColors accent onAccent soft onSoft background surface textColor secondary separator err)
colorsOf _ = Nothing

-- | The fonts of the sizes in the order of @UI_FONT_*@.
fontsOf :: [Double] -> Maybe SystemFonts
fontsOf [title, heading, body, secondary, label, caption] =
  Just (fonts title heading body secondary label caption)
fontsOf _ = Nothing

-- | The fonts of these sizes: headings and labels bold, the rest regular.
fonts :: Double -> Double -> Double -> Double -> Double -> Double -> SystemFonts
fonts title heading body secondary label caption = SystemFonts
  { sfTitle     = fontOfSize title
  , sfHeading   = bold heading
  , sfBody      = fontOfSize body
  , sfSecondary = fontOfSize secondary
  , sfLabel     = bold label
  , sfCaption   = fontOfSize caption
  }
  where
    bold size = (fontOfSize size) { fontWeight = FontBold }

-- | Material 3's baseline colours, for light or dark.
baselineColors :: Bool -> SystemColors
baselineColors False = SystemColors
  { scAccent           = argb 0xFF6750A4
  , scTextOnAccent     = argb 0xFFFFFFFF
  , scAccentSoft       = argb 0xFFEADDFF
  , scTextOnAccentSoft = argb 0xFF21005D
  , scBackground       = argb 0xFFFEF7FF
  , scSurface          = argb 0xFFF3EDF7
  , scText             = argb 0xFF1D1B20
  , scSecondaryText    = argb 0xFF49454F
  , scSeparator        = argb 0xFFCAC4D0
  , scError            = argb 0xFFB3261E
  }
baselineColors True = SystemColors
  { scAccent           = argb 0xFFD0BCFF
  , scTextOnAccent     = argb 0xFF381E72
  , scAccentSoft       = argb 0xFF4F378B
  , scTextOnAccentSoft = argb 0xFFEADDFF
  , scBackground       = argb 0xFF141218
  , scSurface          = argb 0xFF211F26
  , scText             = argb 0xFFE6E0E9
  , scSecondaryText    = argb 0xFFCAC4D0
  , scSeparator        = argb 0xFF49454F
  , scError            = argb 0xFFF2B8B5
  }

-- | Material 3's type scale.
baselineFonts :: SystemFonts
baselineFonts = fonts 22 16 16 14 14 12

-- | A colour as the bridge gives it, alpha first.
argb :: Word32 -> Color
argb value = Color (byte 16) (byte 8) (byte 0) (byte 24)
  where
    byte :: Int -> Word8
    byte shift = fromIntegral (value `shiftR` shift)
