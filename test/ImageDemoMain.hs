{-# LANGUAGE OverloadedStrings #-}
-- | Mobile entry point for the image-demo test app.
--
-- Used by the emulator and simulator Image integration tests.
-- Starts directly in image-demo mode so no runtime switching is needed.
module Main where

import Data.ByteString qualified as BS
import Foreign.Ptr (Ptr)
import Hatter (startMobileApp, platformLog, loggingMobileContext, MobileApp(..), newActionState)
import Hatter.AppContext (AppContext)
import Hatter.Widget (ImageConfig(..), ImageSource(..), ResourceName(..), ScaleType(..), TextConfig(..), Widget(..), column)

main :: IO (Ptr AppContext)
main = do
  platformLog "Image demo app registered"
  actionState <- newActionState
  startMobileApp MobileApp
    { maContext     = loggingMobileContext
    , maView        = \_userState -> imageDemoView
    , maActionState = actionState
    }

-- | Builds a Column with a label and four Image widgets (resource, data, file, huge).
imageDemoView :: IO Widget
imageDemoView = pure $ column
  [ Text TextConfig { tcLabel = "Image Demo", tcFontConfig = Nothing, tcTextColor = Nothing }
  , Image ImageConfig
      { icSource    = ImageResource (ResourceName "ic_launcher")
      , icScaleType = ScaleFit
      }
  , Image ImageConfig
      { icSource    = ImageData onePixelRedPng
      , icScaleType = ScaleFill
      }
  , Image ImageConfig
      { icSource    = ImageFile "/nonexistent/test.png"
      , icScaleType = ScaleNone
      }
  , Image ImageConfig
      { icSource    = ImageData hugePng
      , icScaleType = ScaleFit
      }
  ]

-- | A minimal 1x1 red PNG image (67 bytes).
-- Used for integration testing of the ImageData source path.
onePixelRedPng :: BS.ByteString
onePixelRedPng = BS.pack
  [ 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A  -- PNG signature
  , 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52  -- IHDR chunk
  , 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01  -- 1x1
  , 0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53  -- 8-bit RGB
  , 0xDE                                              -- IHDR CRC
  , 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54  -- IDAT chunk
  , 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00  -- zlib red pixel
  , 0x00, 0x02, 0x00, 0x01, 0xE2, 0x21, 0xBC, 0x33  -- IDAT CRC
  , 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44  -- IEND chunk
  , 0xAE, 0x42, 0x60, 0x82                           -- IEND CRC
  ]

-- | A black 5500x5500 PNG image (3751 bytes). Decoding all pixels needs 121 MB.
hugePng :: BS.ByteString
hugePng = BS.concat
  [ BS.pack
      [ 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A  -- PNG signature
      , 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52  -- IHDR chunk
      , 0x00, 0x00, 0x15, 0x7C, 0x00, 0x00, 0x15, 0x7C  -- 5500x5500
      , 0x01, 0x00, 0x00, 0x00, 0x00                    -- 1-bit grey
      , 0x69, 0x22, 0x32, 0xF3                          -- IHDR CRC
      , 0x00, 0x00, 0x0E, 0x6E, 0x49, 0x44, 0x41, 0x54  -- IDAT chunk
      , 0x78, 0xDA, 0xED, 0xC1, 0x01, 0x01, 0x00, 0x00  -- zlib black pixels
      , 0x00, 0x82, 0x20, 0xFF, 0xAF, 0x6E, 0x48, 0x40, 0x01
      ]
  , BS.replicate 3671 0
  , BS.pack
      [ 0xCF, 0x06, 0xD6, 0x13, 0x00, 0x01
      , 0x76, 0x42, 0x7A, 0xEB                          -- IDAT CRC
      , 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44  -- IEND chunk
      , 0xAE, 0x42, 0x60, 0x82                          -- IEND CRC
      ]
  ]
