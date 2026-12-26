{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE OverloadedStrings #-}
-- | Notifications, which may be shown and cancelled from any thread, also
-- while no screen is open.  Tapping one opens the app and calls
-- 'Hatter.Lifecycle.onNotificationOpened' with its key.
--
-- Without a platform's implementation, the calls are logged.
module Hatter.Notification
  ( Notification(..)
  , NotificationKind(..)
  , showNotification
  , updateNotification
  , NotificationShow
  , cancelNotification
  , hidePushes
  , setIconNumber
  , setOngoingCall
  , setShowOverLockScreen
  , setKeepScreenOn
  , setRunInBackground
  , setServiceStatus
  , stopBackground
  , notificationsAllowed
  , allowNotifications
  , fullScreenAllowed
  , allowFullScreen
  ) where

import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime)
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Foreign.C.String (CString)
import Foreign.C.Types (CInt(..), CLLong(..))
import Foreign.Marshal.Utils (fromBool, toBool)
import Hatter.Marshal (withText)

data Notification = Notification
  { notificationKey     :: Text
    -- ^ Shown again with the same key, it replaces the one before.
  , notificationChannel :: Text
    -- ^ The name of its channel, which the user can mute in the settings.
  , notificationIcon    :: Text
    -- ^ The name of the app's drawable for the status bar.
  , notificationTitle   :: Text
  , notificationLines   :: [Text]
    -- ^ Oldest first, each on one line.  Folded away, it shows the last.
  , notificationKind    :: NotificationKind
  } deriving (Show, Eq)

-- | What a notification is about, which the platform may sort and let
-- through Do Not Disturb by.
data NotificationKind
  = MessageNotification
  | RingingCall
    -- ^ Its channel plays the ringtone, over and over until it is cancelled
    -- or tapped.  A channel keeps the sound it was made with.
  | MissedCall
  deriving (Show, Eq, Enum, Bounded)

-- | The C function that shows a notification (see @NotificationBridge.h@):
-- key, channel, icon, title, text, kind and alert.
type NotificationShow = CString -> CString -> CString -> CString -> CString -> CInt -> CInt -> IO ()

foreign import ccall "notification_show"                c_show              :: NotificationShow
foreign import ccall "notification_cancel"              c_cancel            :: CString -> IO ()
foreign import ccall "notification_ongoing"             c_ongoing           :: CString -> CString -> CLLong -> IO ()
foreign import ccall "notification_status"              c_status            :: CString -> IO ()
foreign import ccall "notification_run_in_background"   c_runInBackground   :: CInt -> IO ()
foreign import ccall "notification_over_lock_screen"    c_overLockScreen    :: CInt -> IO ()
foreign import ccall "notification_full_screen_allowed" c_fullScreenAllowed :: IO CInt
foreign import ccall "notification_allowed"             c_allowed           :: IO CInt
foreign import ccall "notification_keep_screen_on"      c_keepScreenOn      :: CInt -> IO ()
foreign import ccall "notification_hide_pushes"         c_hidePushes        :: CString -> IO ()
foreign import ccall "notification_badge"               c_badge             :: CInt -> IO ()

-- | Show a notification and alert the user.
showNotification :: Notification -> IO ()
showNotification = post 1

-- | Quietly change the notification with the same key. This does nothing if the
-- user dismissed it.
updateNotification :: Notification -> IO ()
updateNotification = post 0

post :: CInt -> Notification -> IO ()
post alert n =
  withText (notificationKey n) $ \key ->
  withText (notificationChannel n) $ \channel ->
  withText (notificationIcon n) $ \icon ->
  withText (notificationTitle n) $ \title ->
  -- The platforms split the lines at newlines.
  withText (Text.intercalate "\n" (map (Text.replace "\n" " ") (notificationLines n))) $ \text ->
    c_show key channel icon title text (fromIntegral (fromEnum (notificationKind n))) alert

-- | Remove all pushes with a key prefix, and hide new ones until the app is
-- closed. This does nothing in the background. Pushes without a key only have the
-- empty prefix. Only iOS shows pushes without the app ("Hatter.Push").
hidePushes :: Text -> IO ()
hidePushes prefix = withText prefix c_hidePushes

-- | Show a number on the app icon, or none for 0. Only iOS has this.
setIconNumber :: Int -> IO ()
setIconNumber = c_badge . fromIntegral

-- | The call going on, with the key 'Hatter.Lifecycle.onCallButton' gets
-- when its hang-up is pressed, whom it is with and since when, or none,
-- for the platform to show while it goes on.
setOngoingCall :: Text -> Maybe (Text, UTCTime) -> IO ()
setOngoingCall key call =
  withText key $ \ckey ->
  withText (maybe "" fst call) $ \title ->
    c_ongoing ckey title (maybe 0 (round . (* 1000) . utcTimeToPOSIXSeconds . snd) call)

-- | What the app says it is doing while it runs in the background, for the
-- platform to show.
setServiceStatus :: Text -> IO ()
setServiceStatus text = withText text c_status

-- | Whether the app runs in the background, kept so that it does again
-- after the device starts or the app is updated.
setRunInBackground :: Bool -> IO ()
setRunInBackground = c_runInBackground . fromBool

-- | Stops the app running in the background, which ends the process.
foreign import ccall "notification_stop_background" stopBackground :: IO ()

-- | Whether the user lets the app show notifications. On iOS, this is also 'True'
-- if iOS hasn't asked the user yet.
notificationsAllowed :: IO Bool
notificationsAllowed = toBool <$> c_allowed

-- | Open the setting that lets the app show notifications.
foreign import ccall "notification_allow" allowNotifications :: IO ()

-- | While set, the app shows over the lock screen and turns the screen on,
-- as while a call shows: what it shows then is open to anyone holding the
-- phone.  From any thread.
setShowOverLockScreen :: Bool -> IO ()
setShowOverLockScreen = c_overLockScreen . fromBool

-- | While set, the screen doesn't turn off by itself while the app shows, as
-- during a call.  Near the ear, the call's audio still turns it off.  From
-- any thread.
setKeepScreenOn :: Bool -> IO ()
setKeepScreenOn = c_keepScreenOn . fromBool

-- | Whether a ringing notification may show the app over the lock screen,
-- which the user may forbid.
fullScreenAllowed :: IO Bool
fullScreenAllowed = toBool <$> c_fullScreenAllowed

-- | Opens the setting that lets a ringing notification show the app over
-- the lock screen.
foreign import ccall "notification_allow_full_screen" allowFullScreen :: IO ()

cancelNotification :: Text -> IO ()
cancelNotification key = withText key c_cancel
