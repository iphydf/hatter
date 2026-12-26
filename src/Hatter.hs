{-# LANGUAGE OverloadedStrings #-}
-- |
-- Module      : Hatter
-- Description : Cross-platform mobile UI framework for Haskell
--
-- Hatter lets you build native apps in Haskell.  Define your UI as a
-- pure 'Widget' tree, wire up callbacks with 'Action' handles, and the
-- framework takes care of rendering on Android, iOS, watchOS, desktops
-- (Qt), terminals and browsers.
--
-- = Getting started
--
-- @
-- import Hatter
-- import Hatter.Widget
--
-- main :: IO ()
-- main = do
--   acts <- 'newActionState'
--   greet <- 'runActionM' acts $ 'createAction' (putStrLn \"tapped!\")
--   _ <- 'startMobileApp' MobileApp
--     { maContext     = 'defaultMobileContext'
--     , maView        = \\_ -> pure ('button' greet \"Tap me\")
--     , maActionState = acts
--     }
--   pure ()
-- @
--
-- = Platform subsystems
--
-- Domain-specific APIs live in their own modules.  Import them when you
-- need a particular capability:
--
-- * "Hatter.Permission" — runtime permission requests
-- * "Hatter.SecureStorage" — encrypted key-value storage
-- * "Hatter.Ble" — Bluetooth Low Energy scanning
-- * "Hatter.Dialog" — native alert dialogs
-- * "Hatter.Location" — GPS \/ location updates
-- * "Hatter.AuthSession" — OAuth browser sessions
-- * "Hatter.PlatformSignIn" — native platform sign-in (Apple\/Google)
-- * "Hatter.Camera" — photo & video capture
-- * "Hatter.BottomSheet" — modal bottom sheets
-- * "Hatter.Http" — HTTP requests
-- * "Hatter.NetworkStatus" — connectivity monitoring
-- * "Hatter.Notification" — notifications and ringing calls
-- * "Hatter.Push" — messages to an app that isn't running
-- * "Hatter.CallAudio" and "Hatter.CallVideo" — sound and video of a call
-- * "Hatter.Picture" — shrinking and reading picture files
-- * "Hatter.DatabaseKey" — a key for the app's database
-- * "Hatter.DeviceInfo" — device model, system & screen
-- * "Hatter.Locale" — device locale & language
-- * "Hatter.I18n" — internationalisation helpers
-- * "Hatter.FilesDir" — app-private file storage path
-- * "Hatter.AppContext" — low-level context pointer (advanced)
module Hatter
  ( -- * App setup
    MobileApp(..)
  , UserState(..)
  , startMobileApp
    -- * Widgets and animations
  , module Hatter.Widget
    -- * Actions
  , module Hatter.Action
    -- * Lifecycle and errors
  , module Hatter.Lifecycle
  , errorWidget
    -- * Platform
  , module Hatter.SystemStyle
  , isDarkMode
  , is24HourClock
  , copyToClipboard
  , openUri
  , openFile
  , MimeType(..)
  , pickFile
  , pickFiles
  , pickPicture
  , capturePicture
  , saveFile
  , imageSize
  )
where

import Foreign.Ptr (Ptr)
import Hatter.Action
  ( Action(..)
  , OnChange(..)
  , OnScroll(..)
  , ListPosition(..)
  , ActionState
  , ActionM
  , createAction
  , createOnChange
  , createOnScroll
  , createPerKey
  , newActionState
  , runActionM
  )
import Hatter.AppContext (AppContext)
import Hatter.DeviceInfo ()  -- for foreign export ccall haskellLogDeviceInfo
import Hatter.Entry (errorWidget, newAppContext)
import Hatter.Lifecycle
  ( LifecycleEvent(..)
  , MobileContext(..)
  , CallButton(..)
  , PickedFile(..)
  , defaultMobileContext
  , loggingMobileContext
  , platformLog
  )
import Hatter.Locale ()  -- for foreign export ccall haskellLogLocale
import Hatter.SystemStyle
import Hatter.Types (MobileApp(..), UserState(..))
import Hatter.UIBridge
  ( MimeType(..)
  , capturePicture
  , copyToClipboard
  , imageSize
  , is24HourClock
  , isDarkMode
  , openFile
  , openUri
  , pickFile
  , pickFiles
  , pickPicture
  , saveFile
  )
import Hatter.Widget hiding (interpolateColor, interpolateCorners, lerpWord8, resolveKeyAtIndex, sameRadius, zipStyles)

-- | Create an 'AppContext' from a 'MobileApp' and return it as a typed
-- pointer suitable for the C FFI. This is the user-facing API: the user's
-- @main@ calls this to initialise the framework.
startMobileApp :: MobileApp -> IO (Ptr AppContext)
startMobileApp = newAppContext
