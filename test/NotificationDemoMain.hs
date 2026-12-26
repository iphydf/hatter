{-# LANGUAGE OverloadedStrings #-}
-- | Mobile entry point for the notification demo app.
--
-- Used by the emulator notification integration test. Three buttons show,
-- change and cancel a notification. loggingMobileContext logs taps on it.
-- Another button calls the other functions of our bridges that use Java,
-- except those that start and stop a call. This finds calls that fail. The
-- last one stops the background service, which ends the app.
module Main where

import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (getCurrentTime)
import Foreign.Ptr (Ptr)
import Hatter
  ( MobileApp(..)
  , startMobileApp
  , platformLog
  , loggingMobileContext
  , newActionState
  , runActionM
  , createAction
  )
import Hatter.AppContext (AppContext)
import Hatter.CallAudio (CallRoute(Speaker), CallTone(Quiet), callAudioLatency, playCallAudio, setCallRoute, setCallTone)
import Hatter.CallVideo (VideoFrame(..), showVideoFrame)
import Hatter.FilesDir (getAppFilesDir)
import Hatter.Notification
import Hatter.Push (pushDistributors, registerPush, unregisterPush)
import Hatter.UIBridge (openFile)
import Hatter.Widget (button, column)

main :: IO (Ptr AppContext)
main = do
  actionState <- newActionState
  buttons <- runActionM actionState $ traverse (\(label, act) -> button label <$> createAction act)
    [ ("Show", showNotification (hello ["First message"]))
    , ("Change", updateNotification (hello ["First message", "Second message"]))
    , ("Cancel", cancelNotification "demo")
    , ("Call the rest", callTheRest)
    , ("Stop", stopBackground)
    ]
  setServiceStatus "Ready"
  startMobileApp MobileApp
    { maContext     = loggingMobileContext
    , maView        = \_userState -> pure (column buttons)
    , maActionState = actionState
    }

hello :: [Text] -> Notification
hello texts = Notification
  { notificationKey     = "demo"
  , notificationChannel = "Demo"
  , notificationIcon    = "ic_demo"
  , notificationTitle   = "Hello"
  , notificationLines   = texts
  , notificationKind    = MessageNotification
  }

callTheRest :: IO ()
callTheRest = do
  now <- getCurrentTime
  setOngoingCall "call" (Just ("Demo", now))
  setOngoingCall "call" Nothing
  setServiceStatus "Running"
  setRunInBackground True
  setShowOverLockScreen True
  setKeepScreenOn True
  hidePushes "demo"
  setIconNumber 1
  registerPush "org.example.distributor" "demo"
  unregisterPush "org.example.distributor" "demo"
  setCallTone Quiet
  setCallRoute Speaker
  showVideoFrame "demo" (VideoFrame 2 2 "yyyyuv")
  answers <- (,,,,) <$> notificationsAllowed <*> fullScreenAllowed <*> pushDistributors <*> callAudioLatency
    <*> playCallAudio 48000 1 "\0\0"
  -- Do these last because they open other apps.
  file <- (<> "/hello") <$> getAppFilesDir
  writeFile file "Hello"
  openFile file "hello.txt"
  allowNotifications
  allowFullScreen
  platformLog ("Called the rest: " <> Text.pack (show answers))
