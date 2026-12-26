{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE OverloadedStrings #-}
module Hatter.DeviceInfo
  ( DeviceInfo(..)
  , getDeviceInfo
  , haskellLogDeviceInfo
  ) where

import Data.Text (Text)
import Data.Text qualified as Text
import Foreign.C.String (CString)
import Hatter.Lifecycle (platformLog)
import Hatter.Marshal (peekText)
import Text.Read (readMaybe)

-- | Device information collected from the host platform.
data DeviceInfo = DeviceInfo
  { diModel         :: Text    -- ^ Device model name (e.g. @\"Pixel 7\"@, @\"iPhone15,2\"@)
  , diName          :: Text    -- ^ Name the user gave the device (e.g. @\"Kitchen tablet\"@, a host name), or the model where the platform has none
  , diSystem        :: Text    -- ^ OS name (e.g. @\"Android\"@, @\"iOS\"@), or empty where the platform doesn't say. On iOS, @System.Info.os@ is @\"darwin\"@.
  , diOsVersion     :: Text    -- ^ OS version string (e.g. @\"14\"@, @\"17.0\"@)
  , diScreenDensity :: Double  -- ^ Screen density / scale factor (e.g. @2.75@, @3.0@)
  , diLayoutDensity :: Double  -- ^ Layout units per dp. Android lays out in pixels, so there this is 'diScreenDensity'. On iOS it's 1.
  , diScreenWidth   :: Int     -- ^ Screen width in physical pixels (e.g. @1080@)
  , diScreenHeight  :: Int     -- ^ Screen height in physical pixels (e.g. @2400@)
  , diGraphics      :: Text    -- ^ What draws the window (e.g. @\"OpenGL: Mesa Intel(R) UHD Graphics 620\"@, @\"software\"@), or empty where the platform doesn't say
  } deriving (Show, Eq)

foreign import ccall "getDeviceModel" c_getDeviceModel :: IO CString
foreign import ccall "getDeviceName" c_getDeviceName :: IO CString
foreign import ccall "getDeviceSystem" c_getDeviceSystem :: IO CString
foreign import ccall "getDeviceOsVersion" c_getDeviceOsVersion :: IO CString
foreign import ccall "getDeviceScreenDensity" c_getDeviceScreenDensity :: IO CString
foreign import ccall "getDeviceLayoutDensity" c_getDeviceLayoutDensity :: IO CString
foreign import ccall "getDeviceScreenWidth" c_getDeviceScreenWidth :: IO CString
foreign import ccall "getDeviceScreenHeight" c_getDeviceScreenHeight :: IO CString
foreign import ccall "getDeviceGraphics" c_getDeviceGraphics :: IO CString

-- | Query all device information from the host platform.
--
-- * Android: values set from @Build.MODEL@, @Build.VERSION.RELEASE@, @DisplayMetrics@,
--   and the name from the device name setting
-- * iOS: values set from @utsname@, @UIDevice@, @UIScreen@
-- * Qt: values set from @QSysInfo@ (the name is the host name), and what draws the window
-- * Desktop: returns fallback values (@\"desktop\"@, @\"unknown\"@, @1.0@, @0@, @0@, @\"\"@)
getDeviceInfo :: IO DeviceInfo
getDeviceInfo = do
  model         <- peekText =<< c_getDeviceModel
  name          <- peekText =<< c_getDeviceName
  system        <- peekText =<< c_getDeviceSystem
  osVersion     <- peekText =<< c_getDeviceOsVersion
  densityStr    <- peekString =<< c_getDeviceScreenDensity
  layoutStr     <- peekString =<< c_getDeviceLayoutDensity
  widthStr      <- peekString =<< c_getDeviceScreenWidth
  heightStr     <- peekString =<< c_getDeviceScreenHeight
  graphics      <- peekText =<< c_getDeviceGraphics
  pure DeviceInfo
    { diModel         = model
    , diName          = name
    , diSystem        = system
    , diOsVersion     = osVersion
    , diScreenDensity = parseDouble densityStr
    , diLayoutDensity = parseDouble layoutStr
    , diScreenWidth   = parseInt widthStr
    , diScreenHeight  = parseInt heightStr
    , diGraphics      = graphics
    }

-- | Log all device info fields via 'platformLog'.
-- Called from platform bridges after device info setters are invoked.
haskellLogDeviceInfo :: IO ()
haskellLogDeviceInfo = do
  info <- getDeviceInfo
  platformLog ("DeviceInfo model: " <> diModel info)
  platformLog ("DeviceInfo osVersion: " <> diOsVersion info)
  platformLog ("DeviceInfo screenDensity: " <> Text.pack (show (diScreenDensity info)))
  platformLog ("DeviceInfo screenWidth: " <> Text.pack (show (diScreenWidth info)))
  platformLog ("DeviceInfo screenHeight: " <> Text.pack (show (diScreenHeight info)))
  platformLog ("DeviceInfo graphics: " <> diGraphics info)

foreign export ccall haskellLogDeviceInfo :: IO ()

peekString :: CString -> IO String
peekString = fmap Text.unpack . peekText

-- | Parse a Double from a string, defaulting to 0.0.
parseDouble :: String -> Double
parseDouble str = case readMaybe str of
  Just value -> value
  Nothing    -> 0.0

-- | Parse an Int from a string, defaulting to 0.
parseInt :: String -> Int
parseInt str = case readMaybe str of
  Just value -> value
  Nothing    -> 0
